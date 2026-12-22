import simd

extension MeshData {
    // Catmull-Clark positions share the welded editing topology. Interpolate UVs
    // per face so a seam never averages coordinates from unrelated islands.
    func subdividedSurface() throws -> MeshData {
        try checkGrowth(4)
        typealias P = SIMD3<Float>
        let topo = EditTopology(self)
        let adjacent = topo.sideMap()
        let invalid = ModelingError.invalid("Subdivision requires a manifold mesh.")
        func position(_ id: Int) -> P { vertices[id].position }
        let faces = topo.faceID.indices.filter { topo.faceID[$0] == $0 }
        var centers = [P](repeating:.zero,count:topo.faceID.count)
        var sums = [P](repeating:.zero,count:vertices.count)
        var counts = [Int](repeating:0,count:vertices.count)
        var boundary = [Int:[Int]]()
        var edgePoints = [P](repeating:.zero,count:topo.edges.count)
        for f in faces {
            let ring = topo.boundary(f)
            var center = P.zero
            for i in ring { center += position(topo.points[i]) }
            centers[f] = center/Float(ring.count)
            for i in ring { sums[topo.points[i]] += centers[f] }
        }
        for (k,edge) in topo.edges.enumerated() {
            let a = edge.x, b = edge.y
            let both = position(a)+position(b)
            sums[a] += both
            sums[b] += both
            counts[a] += 1
            counts[b] += 1
            let sides = adjacent[k]
            switch sides.count {
            case 1:
                edgePoints[k] = both/2
                boundary[a,default:[]].append(b)
                boundary[b,default:[]].append(a)
            case 2:
                let f = topo.faceID[sides[0]/3], g = topo.faceID[sides[1]/3]
                edgePoints[k] = (both + centers[f] + centers[g])/4
            default: throw invalid
            }
        }
        func corner(_ id: Int) throws -> P {
            let p = position(id)
            if let neighbors = boundary[id] {
                guard neighbors.count == 2 else { throw invalid }
                return (6*p + position(neighbors[0]) + position(neighbors[1]))/8
            }
            let n = Float(counts[id])
            guard n >= 3 else { throw invalid }
            return (sums[id]/n + p*(n-3))/n
        }

        var out = MeshData()
        out.materialNames = materialNames
        out.hasUVs = hasUVs
        for sub in submeshes {
            let start = out.indices.count
            for f in sub.indexStart/3..<(sub.indexStart+sub.indexCount)/3 where topo.faceID[f] == f {
                let ring = topo.boundary(f)
                let uv = ring.map { vertices[Int(indices[$0])].uv }
                let centerUV = uv.reduce(SIMD2<Float>.zero,+)/Float(ring.count)
                for k in ring.indices {
                    let previous = (k+ring.count-1)%ring.count
                    let next = (k+1)%ring.count
                    let base = UInt32(out.vertices.count)
                    let a = try corner(topo.points[ring[k]])
                    let b = edgePoints[topo.sides[ring[k]]]
                    let d = edgePoints[topo.sides[ring[previous]]]
                    out.vertices.append(Vertex(position:a,normal:.zero,uv:uv[k]))
                    out.vertices.append(Vertex(position:b,normal:.zero,uv:(uv[k]+uv[next])/2))
                    out.vertices.append(Vertex(position:centers[f],normal:.zero,uv:centerUV))
                    out.vertices.append(Vertex(position:d,normal:.zero,uv:(uv[k]+uv[previous])/2))
                    let t = out.indices.count/3
                    out.indices += [base,base+1,base+2,base,base+2,base+3]
                    out.quads.append(SIMD2(t,t+1))
                }
            }
            out.submeshes.append(Submesh(indexStart:start,indexCount:out.indices.count-start,materialIndex:sub.materialIndex))
        }
        out.objects = objects
        out.collapseCopies()
        let refined = EditTopology(out)
        var normals = [P](repeating:.zero,count:out.vertices.count)
        for pair in out.quads {
            let n = refined.normal(pair.x,in:out)
            for i in refined.boundary(pair.x) { normals[refined.points[i]] += n }
        }
        for i in out.vertices.indices {
            let n = normals[refined.corner[i]]
            out.vertices[i].normal = simd_length_squared(n) > 0 ? simd_normalize(n) : P(0,1,0)
        }
        return out
    }
}
