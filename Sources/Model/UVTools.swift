import simd

extension UVEditor {
    /// Fit the movable selection as one unit, preserving the other coordinate.
    func stretchToFit(_ axis: Int) {
        let movable = affected.subtracting(chart.pinned)
        let coordinates = movable.map { uv[$0][axis] }
        guard let low = coordinates.min(), let high = coordinates.max(), high - low > 1e-8 else {
            doc.errorMessage = "Select unpinned UVs at different positions along this axis."
            return
        }
        if low == 0 && high == 1 { return }
        var values = uv
        for i in movable { values[i][axis] = (uv[i][axis] - low) / (high - low) }
        commit(values)
    }

    /// Lines the selection up along U or V, or along its own slant when `axis` is nil. Island mode
    /// moves whole islands; the other modes move points.
    func align(_ axis: Int?) {
        if mode == .island {
            guard let axis else { doc.errorMessage = "Straighten works on vertices, edges or faces."; return }
            alignIslands(axis)
            return
        }
        let movable = affected.subtracting(chart.pinned)
        let ids = Set(affected.map { chart.vertex[$0] })
        guard ids.count > 1 else { return }
        var values = uv
        if let axis {
            let mean = ids.reduce(Float(0)) { $0+uv[$1][axis] }/Float(ids.count)
            for i in movable { values[i][axis] = mean }
        } else {
            guard let first = ids.min() else { return }
            func far(_ a: Int) -> Int {
                ids.max { simd_distance_squared(uv[$0],uv[a]) < simd_distance_squared(uv[$1],uv[a]) }!
            }
            let a = uv[far(first)], b = uv[far(far(first))]
            guard simd_distance_squared(a,b) > 1e-12 else { return }
            let axis = simd_normalize(b-a)
            for i in movable { values[i] = a+axis*simd_dot(uv[i]-a,axis) }
        }
        if values != uv { commit(values) }
    }

    func splitUV() {
        var cuts = chart.markedEdges
        var part = Set<Int>()
        if mode == .edge {
            cuts.formUnion(selected)
            let divided = UVChart(doc.mesh,material:chart.material,topo:model.topology,seams:cuts,batches:chart.batches)
            guard let edge = selected.min(), let side = chart.pairs[edge].last else { return }
            let group = divided.island[side/3]
            part = Set(chart.corners.filter { divided.island[$0/3] == group })
            if chart.pairs[edge].allSatisfy({ divided.island[$0/3] == group }) {
                doc.errorMessage = "Select an edge path that divides the island."
                return
            }
        } else {
            part = Set(chart.corners.filter { selected.contains(key($0)) })
            for (id,pair) in chart.pairs.enumerated() where pair.count == 2 {
                if part.contains(pair[0]) != part.contains(pair[1]) { cuts.insert(id) }
            }
        }
        guard part.isDisjoint(with:chart.pinned) else { doc.errorMessage = "Unpin the side being split first."; return }
        var values = uv
        for i in part { values[i].x += 0.02 }
        commit(values,seams:cuts)
    }

    func stitch() {
        guard let e = selected.first, selected.count == 1, chart.pairs[e].count == 2 else {
            doc.errorMessage = "Select one shared edge within this material."
            return
        }
        let sides = chart.pairs[e]
        var a = sides[0], b = sides[1]
        let groups = chart.groups, pins = chart.pinned
        if !(groups[chart.island[b/3]] ?? []).allSatisfy({ !pins.contains($0) }) { swap(&a,&b) }
        let target = chart.island[b/3]
        let same = target == chart.island[a/3]
        let x = EditTopology.next(a), y = EditTopology.next(b)
        let from = uv[y]-uv[b], to = uv[a]-uv[x]
        let length = simd_length_squared(from)
        guard length > 1e-14 && simd_length_squared(to) > 1e-14 else { doc.errorMessage = "Choose a nonzero UV edge."; return }
        let c = simd_dot(from,to)/length, s = (from.x*to.y-from.y*to.x)/length
        var result = uv
        for i in groups[target] ?? [] {
            if chart.vertex[i] == chart.vertex[b] { result[i] = uv[x] }
            else if chart.vertex[i] == chart.vertex[y] { result[i] = uv[a] }
            else if !same {
                let p = uv[i]-uv[b]
                result[i] = uv[x]+UVPoint(c*p.x-s*p.y,s*p.x+c*p.y)
            }
            if pins.contains(i) && result[i] != uv[i] { doc.errorMessage = "Unpin the moving island first."; return }
        }
        commit(result,seams:chart.markedEdges.subtracting([e]))
    }
}

extension UVEditor {
    private struct IslandSpan {
        let corners: [Int]
        let low: Float, high: Float
        let pinned: Bool
        var middle: Float { (low+high)/2 }
    }

    /// Where each selected island sits along an axis, in order.
    private func islandSpans(_ axis: Int) -> [IslandSpan] {
        let groups = chart.groups
        return Set(affected.map { chart.island[$0/3] }).sorted().compactMap { id -> IslandSpan? in
            guard let corners = groups[id] else { return nil }
            let places = corners.map { uv[$0][axis] }
            guard let low = places.min(), let high = places.max() else { return nil }
            return IslandSpan(corners:corners,low:low,high:high,pinned:!chart.pinned.isDisjoint(with:corners))
        }.sorted { $0.middle < $1.middle }
    }

    /// Puts the islands' centers in line: with the pinned ones if there are any, since those can't move.
    private func alignIslands(_ axis: Int) {
        let islands = islandSpans(axis)
        guard islands.count > 1 else { doc.errorMessage = "Select two or more islands."; return }
        let pinned = islands.filter(\.pinned)
        let guides = (pinned.isEmpty ? islands : pinned).map(\.middle)
        let goal = guides.reduce(0,+)/Float(guides.count)
        var values = uv
        for island in islands where !island.pinned {
            for i in island.corners { values[i][axis] += goal-island.middle }
        }
        if values != uv { commit(values) }
    }

    /// Leaves the first and last island in place and makes the gaps between all of them equal.
    private func distributeIslands(_ axis: Int) {
        let islands = islandSpans(axis)
        guard islands.count > 2 else { doc.errorMessage = "Select three or more islands."; return }
        let between = islands.dropFirst().dropLast()
        guard !between.contains(where:\.pinned) else { doc.errorMessage = "Unpin the islands between the first and last."; return }
        let filled = between.reduce(Float(0)) { $0+$1.high-$1.low }
        let gap = (islands.last!.low-islands[0].high-filled)/Float(islands.count-1)
        var values = uv, edge = islands[0].high
        for island in between {
            for i in island.corners { values[i][axis] += edge+gap-island.low }
            edge += gap+island.high-island.low
        }
        if values != uv { commit(values) }
    }

    enum Alignment {
        case flip(Int), distribute(Int), square, follow
    }

    func arrange(_ operation: Alignment) {
        if mode == .island, case .distribute(let axis) = operation { distributeIslands(axis); return }
        let ids = Set(affected.map { chart.vertex[$0] })
        guard ids.count > 1 else { return }
        var values = uv
        let low = ids.reduce(UVPoint(repeating: .infinity)) { simd_min($0,uv[$1]) }
        let high = ids.reduce(UVPoint(repeating: -.infinity)) { simd_max($0,uv[$1]) }
        let mid = (low+high)/2
        var targets = [Int:UVPoint]()
        switch operation {
        case .flip(let axis):
            for i in ids { var p = uv[i]; p[axis] = 2*mid[axis]-p[axis]; targets[i] = p }
        case .distribute(let axis):
            let positions = Set(ids.map { uv[$0][axis] }).sorted()
            guard positions.count > 2 else { return }
            let step = (high[axis]-low[axis])/Float(positions.count-1)
            let ranks = Dictionary(uniqueKeysWithValues: positions.enumerated().map { ($1,$0) })
            for i in ids {
                var p = uv[i]
                if let rank = ranks[p[axis]] { p[axis] = low[axis]+Float(rank)*step }
                targets[i] = p
            }
        case .square:
            guard ids.count == 4 else { doc.errorMessage = "Select four UV vertices."; return }
            let radius = max(high.x-low.x,high.y-low.y)/2
            for i in ids {
                targets[i] = mid + UVPoint(uv[i].x < mid.x ? -radius : radius, uv[i].y < mid.y ? -radius : radius)
            }
            guard Set(targets.values).count == 4 else {
                doc.errorMessage = "Rotate the selection so each corner occupies a different quadrant."
                return
            }
        case .follow:
            guard mode == .face, selected.count > 1, let seed = activeFace ?? selected.min() else {
                doc.errorMessage = "Select adjacent quad faces and tap the reference face last."
                return
            }
            let topo = chart.topo
            let first = topo.boundary(seed)
            guard first.count == 4 else { doc.errorMessage = "Choose a quad as the reference face."; return }
            for i in first { targets[chart.vertex[i]] = uv[i] }
            var seen: Set<Int> = [seed], queue = [seed]
            while let face = queue.popLast() {
                let corners = topo.boundary(face)
                for k in 0..<4 {
                    let i = corners[k], j = corners[(k+1)%4]
                    let a = chart.vertex[i], b = chart.vertex[j]
                    let edge = topo.sides[i]
                    guard edge >= 0, chart.pairs[edge].count == 2,
                          let side = chart.pairs[edge].first(where: { $0 != i }),
                          chart.vertex[side] == b, chart.vertex[EditTopology.next(side)] == a else { continue }
                    let other = topo.faceID[side/3]
                    let next = topo.boundary(other)
                    guard selected.contains(other), !seen.contains(other), next.count == 4,
                          let offset = next.firstIndex(of:side) else { continue }
                    for n in 0...1 {
                        let root = chart.vertex[next[(offset+2+n)%4]]
                        let opposite = chart.vertex[corners[(k+3-n)%4]]
                        guard let end = targets[n == 0 ? a : b], let start = targets[opposite] else { return }
                        let point = end+(end-start)
                        if let old = targets[root], simd_distance_squared(old,point) > 1e-10 {
                            doc.errorMessage = "Select a regular quad strip or grid without wrapping loops."
                            return
                        }
                        targets[root] = point
                    }
                    seen.insert(other)
                    queue.append(other)
                }
            }
            guard seen == selected else { doc.errorMessage = "Choose connected quads within one UV island."; return }
        }
        let fixed = Set(chart.pinned.map { chart.vertex[$0] })
        for i in affected where !fixed.contains(chart.vertex[i]) {
            if let p = targets[chart.vertex[i]] { values[i] = p }
        }
        if values != uv { commit(values) }
    }
}
