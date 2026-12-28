import simd

extension EditTopology {
    func merge(_ mesh: MeshData, selected: Set<Int>, destination: Int? = nil) throws -> MeshResult {
        let bad = ModelingError.invalid("Select connected vertices on a single object.")
        guard selected.count >= 2, let first = selected.min() else { throw bad }
        var reached: Set<Int> = [first]
        var adj = [Int:[Int]]()
        for e in edges where selected.contains(e.x) && selected.contains(e.y) {
            adj[e.x,default: []].append(e.y)
            adj[e.y,default: []].append(e.x)
        }
        var queue = [first]
        while let v = queue.popLast() {
            for n in adj[v] ?? [] where reached.insert(n).inserted { queue.append(n) }
        }
        guard reached == selected else { throw bad }
        let mean = selected.sorted().reduce(SIMD3<Float>.zero) { $0+mesh.vertices[$1].position } / Float(selected.count)
        let center = destination.map { mesh.vertices[$0].position } ?? mean
        var builder = MeshBuilder(mesh)
        for f in faceID.indices where faceID[f] == f {
            let path = boundary(f)
            guard path.contains(where: { selected.contains(points[$0]) }) else { continue }
            guard let sub = mesh.submeshes.first(where: { $0.indexStart <= 3*f && 3*f < $0.indexStart+$0.indexCount }),
                  let owner = mesh.owner(sub) else { throw bad }
            builder.removed.formUnion(triangleIDs(f))
            let moving = path.filter { selected.contains(points[$0]) }
            let uv = moving.reduce(SIMD2<Float>.zero) { $0+mesh.vertices[Int(mesh.indices[$1])].uv } / Float(moving.count)
            var ids = [UInt32](), inserted = false
            for i in path {
                if selected.contains(points[i]) {
                    if !inserted { ids.append(builder.vertex(Vertex(position:center,normal:.zero,uv:uv))) }
                    inserted = true
                } else {
                    var v = mesh.vertices[Int(mesh.indices[i])]
                    v.normal = .zero
                    ids.append(builder.vertex(v))
                }
            }
            guard ids.count >= 3 else { continue }
            let a = builder.vertices[Int(ids[0])].position
            for k in 2..<ids.count {
                let b = builder.vertices[Int(ids[k-1])].position, c = builder.vertices[Int(ids[k])].position
                guard simd_dot(simd_cross(b-a,c-a),normal(f,in:mesh)) > 0 else {
                    throw ModelingError.invalid("Merge would fold or collapse a face.")
                }
            }
            builder.insertions[owner,default: []].append(MeshPatch(ids:ids,slot:sub.materialIndex,from:3*f))
        }
        var result = try builder.build()
        let t = EditTopology(result.mesh)
        guard let obj = mesh.objects.firstIndex(where: { $0.vertices.contains(first) }) else { throw bad }
        let hits = Set(result.mesh.objects[obj].vertices.filter { result.mesh.vertices[$0].position == center }.map { t.corner[$0] })
        guard hits.count == 1, !t.sideMap().contains(where: { $0.count > 2 }) else { throw bad }
        result.mode = .vertex
        result.selection = hits
        return result
    }

    /// Dissolve interior edges in a strip. Remove collinear subdivisions only
    /// when both neighboring polygons also lose the corner.
    func dissolve(_ mesh: MeshData, selected: Set<Int>) throws -> MeshResult {
        let map = sideMap()
        let bad = ModelingError.invalid("Choose interior edges that dissolve to triangles or quads.")
        var adjacent = [Int:[Int]](), degree = [Int:Int]()
        for i in edges.indices {
            if selected.contains(i) {
                guard map[i].count == 2 else { throw bad }
                let a = map[i][0], b = map[i][1]
                guard mesh.indices[a] == mesh.indices[Self.next(b)], mesh.indices[b] == mesh.indices[Self.next(a)] else {
                    throw ModelingError.invalid("Cannot dissolve a UV seam or sharp split.")
                }
                let x = faceID[a/3], y = faceID[b/3]
                adjacent[x,default: []].append(y)
                adjacent[y,default: []].append(x)
            } else {
                degree[edges[i].x,default: 0] += 1
                degree[edges[i].y,default: 0] += 1
            }
        }
        var builder = MeshBuilder(mesh)
        var visited = Set<Int>()
        for seed in adjacent.keys.sorted() where visited.insert(seed).inserted {
            var queue = [seed], path = [Int:Int]()
            guard let sub = mesh.submeshes.first(where: { $0.indexStart <= 3*seed && 3*seed < $0.indexStart+$0.indexCount }),
                  let obj = mesh.owner(sub) else { throw bad }
            while let f = queue.popLast() {
                guard sub.indexStart <= 3*f && 3*f < sub.indexStart+sub.indexCount else { throw bad }
                builder.removed.formUnion(triangleIDs(f))
                for i in boundary(f) where !selected.contains(sides[i]) {
                    guard path[points[i]] == nil else { throw bad }
                    path[points[i]] = i
                }
                for other in adjacent[f] ?? [] where visited.insert(other).inserted { queue.append(other) }
            }
            guard let start = path.keys.min() else { throw bad }
            var v = start, polygon = [Int]()
            repeat {
                guard let i = path.removeValue(forKey:v) else { throw bad }
                polygon.append(i)
                v = points[Self.next(i)]
            } while v != start
            guard path.isEmpty else { throw bad }
            var ids = [UInt32]()
            for k in polygon.indices {
                let i = polygon[k]
                let a = points[polygon[(k+polygon.count-1)%polygon.count]]
                let b = points[polygon[(k+1)%polygon.count]]
                let p = mesh.vertices[points[i]].position
                let u = simd_normalize(mesh.vertices[a].position-p), w = simd_normalize(mesh.vertices[b].position-p)
                if degree[points[i]] == 2 && simd_dot(u,w) < -0.99999 { continue }
                ids.append(mesh.indices[i])
            }
            guard (3...4).contains(ids.count) else { throw bad }
            builder.insertions[obj,default: []].append(MeshPatch(ids:ids,slot:sub.materialIndex,from:3*seed))
        }
        return try builder.build()
    }

    /// Pair two disjoint oriented boundary chains, reversing one side to
    /// maintain winding. Closed loops use the nearest cyclic alignment.
    func bridge(_ mesh: MeshData, selected: Set<Int>) throws -> MeshResult {
        let map = sideMap()
        let bad = ModelingError.invalid("Select two equal open boundary runs or loops on one object.")
        var links = [Int:Int](), sides = [Int:Int](), incoming = Set<Int>(), owners = Set<Int>()
        for edge in selected {
            guard map[edge].count == 1 else { throw bad }
            let i = map[edge][0], a = points[i], b = points[Self.next(i)]
            guard links[a] == nil, incoming.insert(b).inserted,
                  let obj = mesh.objects.firstIndex(where: { $0.indices.contains(i) }) else { throw bad }
            links[a] = b
            sides[a] = i
            owners.insert(obj)
        }
        guard owners.count == 1, let owner = owners.first else { throw bad }
        var paths = [[Int]]()
        while !links.isEmpty {
            guard paths.count < 2, let start = links.keys.filter({ !incoming.contains($0) }).min() ?? links.keys.min() else { throw bad }
            var path = [start]
            while let next = links.removeValue(forKey:path.last!) { path.append(next) }
            paths.append(path)
        }
        guard paths.count == 2, paths[0].count == paths[1].count else { throw bad }
        let a = paths[0]
        var b = Array(paths[1].reversed())
        let closed = a.first == a.last
        guard closed == (b.first == b.last) else { throw bad }
        func pos(_ i: Int) -> SIMD3<Float> { mesh.vertices[i].position }
        if closed {
            b.removeLast()
            guard let k = b.indices.min(by: { simd_distance_squared(pos(a[0]),pos(b[$0])) < simd_distance_squared(pos(a[0]),pos(b[$1])) }) else { throw bad }
            b = Array(b[k...]) + Array(b[...k])
        }
        let existing = Set(edges)
        for i in a.indices where existing.contains(SIMD2(min(a[i],b[i]),max(a[i],b[i]))) { throw bad }
        var builder = MeshBuilder(mesh)
        for i in 1..<a.count {
            guard let near = sides[a[i-1]], let far = sides[b[i]] else { throw bad }
            let from = builder.grownFrom([near,far])
            let start = builder.grownUV(from), end = builder.grownUV(Self.next(from))
            try builder.surface([pos(a[i]),pos(a[i-1]),pos(b[i-1]),pos(b[i])],object:owner,
                                uvs:from == near ? [end,start,start,end] : [start,end,end,start],from:from)
        }
        return try builder.build(selectWalls:true)
    }
}
