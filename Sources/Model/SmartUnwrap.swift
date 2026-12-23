import simd
import Foundation

extension UVChart {
    /// Cuts the faces into islands that each face roughly one way, flattens every island
    /// upright and packs them. `chosen` empty means every face; otherwise the rest of the sheet
    /// is untouched. Returns the new coordinates and the complete set of seams.
    func smartUnwrapped(_ chosen: Set<Int>, angle: Float, keepSeams: Bool,
                        margin: UVPoint) throws -> (values: [UVPoint], seams: Set<Int>) {
        typealias P = SIMD3<Float>
        let held = Set(pinned.map { island[$0/3] })
        let faces = Set(triangles.map { topo.faceID[$0] })
            .filter { (chosen.isEmpty || chosen.contains($0)) && !held.contains(island[$0]) }
        guard !faces.isEmpty else { throw ModelingError.invalid("Every face here is pinned. Unpin an island to unwrap it.") }
        // Length is twice the area, so sums are weighted by size.
        let normals = Dictionary(uniqueKeysWithValues:faces.map { ($0,topo.normal($0,in:mesh)) })
        let size = normals.mapValues { simd_length($0) }
        let limit = cosf(min(max(angle,1),89) * .pi/180) - 1e-4
        let walls = keepSeams ? markedEdges : []

        func aligned(_ a: P, _ b: P) -> Bool {
            let la = simd_length(a), lb = simd_length(b)
            return la < 1e-12 || lb < 1e-12 || simd_dot(a,b) >= limit*la*lb
        }
        /// The face across the edge starting at corner i, when the surface continues there.
        func across(_ i: Int) -> Int? {
            let e = topo.sides[i]
            guard e >= 0, pairs[e].count == 2 else { return nil }
            let j = pairs[e][0] == i ? pairs[e][1] : pairs[e][0]
            guard topo.points[i] == topo.points[EditTopology.next(j)],
                  topo.points[EditTopology.next(i)] == topo.points[j] else { return nil }
            return topo.faceID[j/3]
        }

        // Grow each island from the largest face left, while faces stay within the limit of
        // both their neighbor and the island's average direction.
        var owner = [Int:Int]()
        var direction = [Int:P]()
        for seed in faces.sorted(by:{ size[$0]! != size[$1]! ? size[$0]! > size[$1]! : $0 < $1 }) where owner[seed] == nil {
            owner[seed] = seed
            var sum = normals[seed]!, queue = [seed], index = 0
            while index < queue.count {
                let f = queue[index]
                index += 1
                for i in topo.boundary(f) {
                    guard let g = across(i), faces.contains(g), owner[g] == nil, !walls.contains(topo.sides[i]),
                          aligned(normals[g]!,normals[f]!), aligned(normals[g]!,sum) else { continue }
                    owner[g] = seed
                    sum += normals[g]!
                    queue.append(g)
                }
            }
            direction[seed] = sum
        }

        // Old seams stay outside the unwrapped faces, and inside them only when asked.
        var seams = walls
        for (e,list) in pairs.enumerated() where !list.isEmpty {
            let owners = list.map { owner[topo.faceID[$0/3]] }
            if owners.allSatisfy({ $0 == nil }) {
                if markedEdges.contains(e) { seams.insert(e) }
            } else if list.count == 2 && owners[0] != owners[1] {
                seams.insert(e)
            }
        }

        let flat = UVChart(mesh,material:material,topo:topo,seams:seams,respectUV:false,batches:batches)
        var values = coordinates
        var skipped = Set<Int>()
        for (key,ids) in flat.groups {
            guard let seed = owner[topo.faceID[ids[0]/3]], let way = direction[seed] else {
                if !chosen.isEmpty { skipped.insert(key) }
                continue
            }
            guard simd_length(way) > 1e-12 else {
                // Only zero-area faces: nothing to lay out.
                for i in ids { values[i] = UVPoint(repeating:0.5) }
                skipped.insert(key)
                continue
            }
            flat.settle(ids,facing:simd_normalize(way),into:&values)
        }
        values = try flat.packed(values,margin:margin,normalize:true,fixed:chosen.isEmpty ? pinned : [],ignoring:skipped)
        return (values,seams)
    }

    /// The corners as seen from straight in front, upright, with v counting down like a texture.
    func front(_ ids: [Int], facing n: SIMD3<Float>) -> [UVPoint] {
        let up: SIMD3<Float> = abs(n.y) < 0.95 ? [0,1,0] : [0,0,n.y > 0 ? -1 : 1]
        let right = simd_normalize(simd_cross(up,n)), top = simd_cross(n,right)
        return ids.map { UVPoint(simd_dot(position($0),right),-simd_dot(position($0),top)) }
    }

    /// The rotation (cosine, sine) that best lines one set of points up with another.
    static func turn(_ from: [UVPoint], onto to: [UVPoint]) -> UVPoint {
        let count = Float(max(1,from.count))
        let a = from.reduce(UVPoint.zero,+)/count, b = to.reduce(UVPoint.zero,+)/count
        var sum = UVPoint.zero
        for k in from.indices {
            let p = from[k]-a, q = to[k]-b
            sum += UVPoint(simd_dot(p,q),uvCross(p,q))
        }
        let length = simd_length(sum)
        return length > 0 ? sum/length : UVPoint(1,0)
    }

    /// Flattens one island with as little stretch as possible, turned the way it looks from
    /// straight in front. Falls back to that front view if flattening folds a face over.
    private func settle(_ ids: [Int], facing n: SIMD3<Float>, into values: inout [UVPoint]) {
        let front = self.front(ids,facing:n)
        var result = values
        guard (try? flatten(ids,fixed:[],into:&result)) != nil else {
            for (k,i) in ids.enumerated() { values[i] = front[k] }
            return
        }
        let raw = ids.map { result[$0] }
        let a = raw.reduce(UVPoint.zero,+)/Float(ids.count)
        let c = Self.turn(raw,onto:front)
        let turned = raw.map { UVPoint(($0-a).x*c.x-($0-a).y*c.y,($0-a).x*c.y+($0-a).y*c.x) }
        let folded = stride(from:0,to:ids.count,by:3).contains { k in
            uvCross(turned[k+1]-turned[k],turned[k+2]-turned[k]) >= 0
        }
        for (k,i) in ids.enumerated() { values[i] = folded ? front[k] : turned[k] }
    }
}

extension UVEditor {
    /// The faces smart unwrap works on; empty means the whole material.
    var smartFaces: Set<Int> {
        guard mode == .face || mode == .island, !selected.isEmpty else { return [] }
        return Set(affected.map { chart.topo.faceID[$0/3] })
    }

    func smartUnwrap() {
        guard !processing else { return }
        let source = chart, gap = paddingUV, faces = smartFaces, angle = smartAngle, keep = keepSeams
        let revision = doc.geometryRevision
        processing = true
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try source.smartUnwrapped(faces,angle:angle,keepSeams:keep,margin:gap) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processing = false
                guard self.doc.geometryRevision == revision, self.chart.material == source.material else { return }
                do {
                    let made = try result.get()
                    self.commit(made.values,seams:made.seams)
                } catch ModelingError.invalid(let reason) { self.doc.errorMessage = reason }
                catch { self.doc.errorMessage = "Smart unwrap failed." }
            }
        }
    }
}
