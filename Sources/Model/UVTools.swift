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

    func align(_ axis: Int?) {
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
        commit(values)
    }

    func splitUV() {
        var cuts = chart.markedEdges
        var part = Set<Int>()
        if mode == .edge {
            cuts.formUnion(selected)
            let divided = UVChart(doc.mesh,material:chart.material,topo:model.topology,seams:cuts)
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
