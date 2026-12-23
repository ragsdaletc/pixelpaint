import simd

extension EditTopology {
    /// Trim the faces incident to each endpoint. A single shared cut position
    /// per unselected half-edge keeps hard normals and UV seams watertight. Edges with a face on
    /// one side only (the rim of an open shape) have nothing to round, so they are left alone.
    func bevel(_ mesh: MeshData, selected picked: Set<Int>, width: Float, segments: Int,
               profile: Float, slot: Int) throws -> MeshResult {
        typealias P = SIMD3<Float>
        let map = sideMap()
        let invalid = ModelingError.invalid("Reduce the width or select a different edge.")
        guard width > 0, (1...12).contains(segments) else { throw invalid }
        let selected = picked.filter { map[$0].count != 1 }
        guard !selected.isEmpty, selected.allSatisfy({ map[$0].count == 2 }) else {
            throw ModelingError.invalid("Bevel needs two faces on each selected edge.")
        }
        let ends = targets(.edge,selected)
        let openings = targets(.edge,Set(map.indices.filter { map[$0].count == 1 }))
        var builder = MeshBuilder(mesh,slot: slot)
        var trim = [Int:(P,P)]()
        var gaps = [Int:[(P,P)]]()
        var owners = [Int:Int]()
        func position(_ i: Int) -> P { mesh.vertices[points[i]].position }
        func cut(_ i: Int, toward j: Int) throws -> Vertex {
            let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[j])]
            let d = b.position-a.position
            let t = width / simd_length(d)
            guard t < (ends.contains(points[j]) ? 0.49999 : 0.99999) else { throw invalid }
            return Vertex(position: a.position+d*t,normal: a.normal,uv: a.uv+(b.uv-a.uv)*t)
        }
        for f in faceID.indices where faceID[f] == f {
            let path = boundary(f)
            guard path.contains(where: { ends.contains(points[$0]) }) else { continue }
            guard let sub = mesh.submeshes.first(where: { $0.indexStart <= 3*f && 3*f < $0.indexStart+$0.indexCount }),
                  let obj = mesh.owner(sub) else { throw invalid }
            let n = normal(f,in: mesh)
            var polygon: [Vertex] = []
            var start = [Int:P]()
            for k in path.indices {
                let i = path[k], prev = path[(k+path.count-1)%path.count], next = path[(k+1)%path.count]
                let v = points[i]
                var corner = mesh.vertices[Int(mesh.indices[i])]
                guard ends.contains(v) else { polygon.append(corner); continue }
                owners[v] = obj
                let left = selected.contains(sides[prev]), right = selected.contains(sides[i])
                if left && right {
                    let u = simd_normalize(position(prev)-corner.position)
                    let w = simd_normalize(position(next)-corner.position)
                    let c = simd_length(simd_cross(u,w))
                    guard c > 0.0001 else { throw invalid }
                    let d = width/c
                    let a = mesh.vertices[Int(mesh.indices[prev])]
                    let b = mesh.vertices[Int(mesh.indices[next])]
                    let s = d/simd_distance(a.position,corner.position)
                    let t = d/simd_distance(b.position,corner.position)
                    guard s < 0.5, t < 0.5 else { throw invalid }
                    corner.uv += (a.uv-corner.uv)*s + (b.uv-corner.uv)*t
                    corner.position += (u+w)*d
                } else if left || right {
                    corner = try cut(i,toward: left ? next : prev)
                } else {
                    let first = try cut(i,toward: prev)
                    corner = try cut(i,toward: next)
                    polygon.append(first)
                    gaps[v,default: []].append((corner.position,first.position))
                }
                polygon.append(corner)
                start[i] = corner.position
            }
            for k in path.indices where selected.contains(sides[path[k]]) {
                let i = path[k], j = path[(k+1)%path.count]
                guard let a = start[i], let b = start[j], simd_dot(b-a,position(j)-position(i)) > 0 else { throw invalid }
                trim[i] = (a,b)
            }
            for k in polygon.indices {
                let a = polygon[k].position, b = polygon[(k+1)%polygon.count].position
                let c = polygon[(k+2)%polygon.count].position
                guard simd_dot(simd_cross(b-a,c-b),n) > 0 else { throw invalid }
            }
            builder.removed.formUnion(triangleIDs(f))
            let ids = polygon.map { builder.vertex($0) }
            if ids.count <= 4 {
                builder.insertions[obj,default: []].append(MeshPatch(ids:ids,slot:sub.materialIndex))
            } else {
                for k in 2..<ids.count {
                    builder.insertions[obj,default: []].append(MeshPatch(ids:[ids[0],ids[k-1],ids[k]],slot:sub.materialIndex))
                }
            }
        }
        for e in selected.sorted() {
            let i = map[e][0], j = map[e][1]
            guard let (a,b) = trim[i], let (d,c) = trim[j], let obj = owners[points[i]] else { throw invalid }
            let axis = simd_normalize(position(j)-position(i))
            func curve(_ x: P, _ y: P, _ p: P, _ t: Float) -> P {
                if t == 1 { return y }
                let mid = (x+y)*0.5
                let control = p + axis * simd_dot(mid-p,axis)
                return x+(y-x)*t+(control-mid)*(4*t*(1-t)*profile)
            }
            var lo = a, hi = b
            for k in 1...segments {
                let t = Float(k)/Float(segments)
                let u = curve(a,c,position(i),t), v = curve(b,d,position(j),t)
                try builder.surface([hi,lo,u,v],object:obj)
                gaps[points[i],default: []].append((u,lo))
                gaps[points[j],default: []].append((hi,v))
                lo = u
                hi = v
            }
        }
        for v in gaps.keys.sorted() {
            guard var links = gaps[v], let obj = owners[v] else { continue }
            // On an open edge the faces don't go all the way around, so the gap is a chain
            // with two ends instead of a ring.
            let total = links.count
            let open = openings.contains(v) ? links.firstIndex { a in !links.contains { $0.1 == a.0 } } : nil
            let first = links.remove(at:open ?? total-1)
            var ring = [first.0], point = first.1
            while point != first.0 {
                guard let index = links.firstIndex(where: { $0.0 == point }) else {
                    if open != nil && links.isEmpty { ring.append(point); break }
                    throw ModelingError.invalid("Bevel requires a closed corner fan.")
                }
                ring.append(point)
                point = links.remove(at:index).1
            }
            guard links.isEmpty else { throw invalid }
            // A single rounded edge ending at the opening leaves no gap: the opening follows its curve.
            if open != nil && total == segments { continue }
            if ring.count == 3 { try builder.surface(ring,object:obj) }
            if ring.count > 3 {
                let center = ring.reduce(P.zero,+)/Float(ring.count)
                for k in ring.indices {
                    try builder.surface([center,ring[k],ring[(k+1)%ring.count]],object:obj)
                }
            }
        }
        return try builder.build(selectWalls:true)
    }
}
