import simd

extension MeshBuilder {
    mutating func triangulate(_ ids: [UInt32], owner: Int, slot: Int, from: Int? = nil) throws {
        let polygon = ids.map { vertices[Int($0)].position }
        for tri in try polygonTriangles(polygon) {
            insertions[owner,default: []].append(MeshPatch(ids: tri.map { ids[$0] }, slot: slot, from: from))
        }
    }
}

extension EditTopology {
    // Fractions always follow the canonical edge order. Each side interpolates its own UVs.
    func splitFaces(_ mesh: MeshData, faces: Set<Int>, fractions: [Int:Float], knifeFaces: Set<Int> = []) throws -> MeshResult {
        var builder = MeshBuilder(mesh)
        for sub in mesh.submeshes {
            guard let obj = mesh.owner(sub) else { continue }
            let slot = sub.materialIndex
            for f in sub.indexStart/3..<(sub.indexStart+sub.indexCount)/3 where faceID[f] == f {
                let path = boundary(f)
                guard path.contains(where: { fractions[sides[$0]] != nil }) else { continue }
                builder.removed.formUnion(triangleIDs(f))
                var polygon = [UInt32](), mids = [UInt32]()
                let corners = path.map { mesh.indices[$0] }
                for i in path {
                    polygon.append(mesh.indices[i])
                    let e = sides[i]
                    guard let u = fractions[e] else { continue }
                    let pair = edges[e]
                    let a = mesh.vertices[Int(mesh.indices[i])]
                    let b = mesh.vertices[Int(mesh.indices[Self.next(i)])]
                    let t = points[i] == pair.x ? u : 1-u
                    let p = mesh.vertices[pair.x].position*(1-u) + mesh.vertices[pair.y].position*u
                    let id = builder.vertex(Vertex(position: p, normal: .zero, uv: a.uv*(1-t)+b.uv*t))
                    mids.append(id)
                    polygon.append(id)
                }
                if knifeFaces.contains(f), mids.count == 2,
                   let a = polygon.firstIndex(of: mids[0]), let b = polygon.firstIndex(of: mids[1]) {
                    let left = Array(polygon[a...b])
                    let right = Array(polygon[b...]) + Array(polygon[...a])
                    for piece in [left,right] {
                        if piece.count == 4 {
                            builder.insertions[obj,default: []].append(MeshPatch(ids:piece,slot:slot,from:3*f))
                        } else { try builder.triangulate(piece,owner:obj,slot:slot,from:3*f) }
                    }
                } else if faces.contains(f) && mids.count == path.count {
                    if path.count == 4 {
                        var center = SIMD3<Float>.zero, uv = SIMD2<Float>.zero
                        for id in corners {
                            center += mesh.vertices[Int(id)].position/4
                            uv += mesh.vertices[Int(id)].uv/4
                        }
                        let c = builder.vertex(Vertex(position: center, normal: .zero, uv: uv))
                        for k in 0..<4 {
                            let ids = [corners[k],mids[k],c,mids[(k+3)%4]]
                            builder.insertions[obj,default: []].append(MeshPatch(ids: ids,slot: slot,from: 3*f))
                        }
                    } else {
                        for k in 0..<3 {
                            let ids = [corners[k],mids[k],mids[(k+2)%3]]
                            builder.insertions[obj,default: []].append(MeshPatch(ids: ids,slot: slot,from: 3*f))
                        }
                        builder.insertions[obj,default: []].append(MeshPatch(ids: mids,slot: slot,from: 3*f))
                    }
                } else {
                    try builder.triangulate(polygon,owner: obj,slot: slot,from: 3*f)
                }
            }
        }
        return try builder.build()
    }

    func slide(_ mesh: MeshData, mode: MeshMode, id: Int, direction: Int, amount: Float) throws -> MeshResult {
        let bad = ModelingError.invalid("Choose a vertex or an edge with an adjacent face.")
        var moves = [Int:Int]()
        if mode == .vertex {
            let adjacent = edges.compactMap { pair -> Int? in
                if pair.x == id { return pair.y }
                if pair.y == id { return pair.x }
                return nil
            }.sorted()
            guard !adjacent.isEmpty else { throw bad }
            moves[id] = adjacent[direction % adjacent.count]
        } else {
            let map = sideMap()[id]
            guard !map.isEmpty else { throw bad }
            let i = map[direction % map.count]
            let ring = boundary(i/3)
            guard let k = ring.firstIndex(of: i) else { throw bad }
            moves[points[i]] = points[ring[(k+ring.count-1)%ring.count]]
            moves[points[Self.next(i)]] = points[ring[(k+2)%ring.count]]
        }
        var out = mesh
        for i in corner.indices {
            if let target = moves[corner[i]] {
                let p = mesh.vertices[i].position
                out.vertices[i].position = p + (mesh.vertices[target].position-p)*amount
            }
        }
        for i in stride(from: 0,to: points.count,by: 3) {
            let ids = (i...i+2).map { Int(mesh.indices[$0]) }
            guard ids.contains(where: { moves[corner[$0]] != nil }) else { continue }
            let p = ids.map { out.vertices[$0].position }
            guard simd_dot(simd_cross(p[1]-p[0],p[2]-p[0]),normal(i/3,in: mesh)) > 0 else {
                throw ModelingError.invalid("Slide would fold a face.")
            }
            for v in ids { out.vertices[v].normal = .zero }
        }
        out.computeNormalsIfMissing()
        out.computeTangents()
        return MeshResult(mesh: out, selection: [id], mode: mode)
    }
}

extension ModelEdit {
    func subdivide() throws -> MeshResult {
        let faces = mode == .face ? selection : []
        let ids = mode == .edge ? selection : Set(faces.flatMap { topology.boundary($0).map { topology.sides[$0] } })
        let fractions = Dictionary(uniqueKeysWithValues: ids.map { ($0,Float(0.5)) })
        return try topology.splitFaces(doc.mesh,faces: faces,fractions: fractions)
    }
}
