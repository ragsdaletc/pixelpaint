import simd

extension MeshData {
    var modifierOrigin: SIMD3<Float> {
        if let origin = objects.first?.origin { return origin }
        let box = bounds()
        return (box.min+box.max)/2
    }

    func mirrored(axis: SIMD3<Float>, settings: MeshModifier) throws -> MeshData {
        let plane = modifierOrigin + axis*settings.distance
        let normal = settings.flipSide ? -axis : axis
        let epsilon = settings.weld ? max(0,settings.threshold) : 0
        func side(_ p: SIMD3<Float>) -> Float { simd_dot(p-plane,normal) }
        var half = self
        if settings.clip {
            let topology = EditTopology(self)
            var builder = MeshBuilder(self,slot:0)
            var crossings = [Int:SIMD3<Float>]()
            for sub in submeshes {
                for f in sub.indexStart/3..<(sub.indexStart+sub.indexCount)/3 where topology.faceID[f] == f {
                    let path = topology.boundary(f)
                    let distances = path.map { side(vertices[Int(indices[$0])].position) }
                    if distances.allSatisfy({ $0 <= epsilon }) {
                        builder.removed.formUnion(topology.triangleIDs(f))
                        continue
                    }
                    guard distances.contains(where: { $0 < -epsilon }) else { continue }
                    builder.removed.formUnion(topology.triangleIDs(f))
                    var ids = [UInt32]()
                    for k in path.indices {
                        let i = path[k], j = path[(k+1)%path.count]
                        let da = distances[k], db = distances[(k+1)%path.count]
                        if da >= -epsilon { ids.append(indices[i]) }
                        if (da > epsilon && db < -epsilon) || (db > epsilon && da < -epsilon) {
                            let a = vertices[Int(indices[i])], b = vertices[Int(indices[j])]
                            let u = da/(da-db)
                            let edge = topology.sides[i]
                            let p = crossings[edge] ?? (a.position + (b.position-a.position)*u)
                            crossings[edge] = p
                            let n = a.normal*(1-u) + b.normal*u
                            let v = Vertex(position:p,normal:simd_length_squared(n)>0 ? simd_normalize(n) : .zero,
                                           uv:a.uv+(b.uv-a.uv)*u)
                            ids.append(builder.vertex(v))
                        }
                    }
                    if ids.count == 3 || ids.count == 4 {
                        builder.insertions[0,default:[]].append(MeshPatch(ids:ids,slot:sub.materialIndex))
                    } else if ids.count > 4 { try builder.triangulate(ids,owner:0,slot:sub.materialIndex) }
                }
            }
            half = try builder.build().mesh
        }
        try half.checkGrowth(2)
        var reflected = half
        var seam = Set<Int>()
        for (i,v) in half.vertices.enumerated() {
            let d = side(v.position)
            if settings.weld && abs(d) <= max(epsilon,Float.ulpOfOne*8) {
                seam.insert(i)
                half.vertices[i].position = v.position-normal*d
                let n = v.normal-normal*simd_dot(v.normal,normal)
                if simd_length_squared(n)>1e-12 { half.vertices[i].normal = simd_normalize(n) }
            }
            reflected.vertices[i].position = v.position-normal*(2*d)
            reflected.vertices[i].normal = v.normal-normal*(2*simd_dot(v.normal,normal))
        }
        for i in stride(from:0,to:reflected.indices.count,by:3) { reflected.indices.swapAt(i+1,i+2) }
        let base = half.vertices.count, first = half.indices.count
        half.appendItem(reflected.objects[0],from:reflected)
        half.collapseCopies()
        if !seam.isEmpty {
            for i in first..<half.indices.count {
                let old = Int(half.indices[i])-base
                if seam.contains(old) { half.indices[i] = UInt32(old) }
            }
            var compact = MeshBuilder(half,slot:0)
            return try compact.build().mesh
        }
        return half
    }
}
