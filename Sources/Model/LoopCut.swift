import simd

extension EditTopology {
    /// Traverse opposite edges only. A triangle or open boundary stops the ring.
    func ring(_ seed: Int) -> Set<Int> {
        let map = sideMap()
        var seen: Set<Int> = [seed], queue = [seed]
        while let e = queue.popLast() {
            for i in map[e] {
                let path = boundary(i/3)
                guard path.count == 4, let k = path.firstIndex(of:i) else { continue }
                let other = sides[path[(k+2)%4]]
                if seen.insert(other).inserted { queue.append(other) }
            }
        }
        return seen
    }

    /// At a regular quad vertex continue along the one edge sharing no face
    /// with the incoming edge. Stop at poles or ambiguous connections.
    func loop(_ seed: Int) -> Set<Int> {
        let map = sideMap()
        var incident: [Int:[Int]] = [:]
        for (i,e) in edges.enumerated() {
            incident[e.x,default: []].append(i)
            incident[e.y,default: []].append(i)
        }
        var seen: Set<Int> = [seed], queue = [seed]
        while let edge = queue.popLast() {
            let adjacent = Set(map[edge].map { faceID[$0/3] })
            for v in [edges[edge].x,edges[edge].y] {
                let candidates = (incident[v] ?? []).filter { e in
                    map[e].allSatisfy { !adjacent.contains(faceID[$0/3]) }
                }
                if candidates.count == 1, seen.insert(candidates[0]).inserted { queue.append(candidates[0]) }
            }
        }
        return seen
    }

    /// Propagate the direction of the seed across quads so a noncentral slide
    /// lands on the same point of the shared edge from both adjacent faces.
    func cut(_ mesh: MeshData, seed: Int, count: Int, slide: Float, slot: Int) throws -> MeshResult {
        let map = sideMap()
        var origins = [seed: edges[seed].x], queue = [seed]
        var visited = Set<Int>()
        var positions: [SIMD2<Int>: SIMD3<Float>] = [:]
        var builder = MeshBuilder(mesh,slot: slot)
        let invalid = ModelingError.invalid("Choose an edge along a continuous quad strip.")
        guard (1...16).contains(count), abs(slide) <= 0.95 else { throw invalid }
        while let edge = queue.popLast() {
            guard map[edge].count <= 2 else { throw invalid }
            for i in map[edge] {
                let face = faceID[i/3]
                let path = boundary(face)
                guard path.count == 4, let k = path.firstIndex(of:i) else { continue }
                let ordered = (0..<4).map { path[(k+$0)%4] }
                let opposite = sides[ordered[2]]
                let forward = origins[edge] == points[i]
                let otherOrigin = points[ordered[forward ? 3 : 2]]
                if let existing = origins[opposite], existing != otherOrigin { throw invalid }
                if origins[opposite] == nil {
                    origins[opposite] = otherOrigin
                    queue.append(opposite)
                }
                if !visited.insert(face).inserted { continue }
                guard let sub = mesh.submeshes.first(where: { $0.indexStart <= i && i < $0.indexStart+$0.indexCount }),
                      let owner = mesh.owner(sub) else { throw invalid }
                builder.removed.formUnion(triangleIDs(face))
                let v = ordered.map { mesh.vertices[Int(mesh.indices[$0])] }
                func blend(_ a: Vertex, _ b: Vertex, _ t: Float) -> Vertex {
                    let n = a.normal + (b.normal-a.normal)*t
                    return Vertex(position: a.position+(b.position-a.position)*t,
                                  normal: simd_length_squared(n) > 0 ? simd_normalize(n) : .zero,
                                  uv: a.uv+(b.uv-a.uv)*t)
                }
                var low = mesh.indices[ordered[0]], high = mesh.indices[ordered[3]]
                for step in 1...count+1 {
                    let t = (Float(step)+(forward ? slide : -slide))/Float(count+1)
                    let end = step > count
                    func cutVertex(_ edgeID: Int, _ a: Vertex, _ b: Vertex) -> Vertex {
                        var v = blend(a,b,t)
                        let key = SIMD2(edgeID,forward ? step : count+1-step)
                        if let p = positions[key] { v.position = p }
                        else { positions[key] = v.position }
                        return v
                    }
                    let a = end ? mesh.indices[ordered[1]] : builder.vertex(cutVertex(edge,v[0],v[1]))
                    let b = end ? mesh.indices[ordered[2]] : builder.vertex(cutVertex(opposite,v[3],v[2]))
                    builder.insertions[owner,default: []].append(MeshPatch(ids:[low,a,b,high],slot:sub.materialIndex,edge:end ? nil : 1))
                    low = a
                    high = b
                }
            }
        }
        guard !visited.isEmpty else { throw invalid }
        return try builder.build(selectOuterEdges: true)
    }
}
