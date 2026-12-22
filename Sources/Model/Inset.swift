import simd

extension EditTopology {
    /// Offset each boundary edge within its incident face and intersect the
    /// neighboring offsets. Interior vertices remain shared across the region.
    func inset(_ mesh: MeshData, selected: Set<Int>, width: Float, individual: Bool, slot: Int) throws -> MeshResult {
        typealias P = SIMD3<Float>
        var builder = MeshBuilder(mesh,slot: slot)
        builder.selected = selected
        let map = sideMap()
        let invalid = ModelingError.invalid("Inset would collapse a face. Reduce the width.")
        for region in regions(selected,individual: individual,map: map) {
            var loops = [Int]()
            var offsets = [Int:[P]]()
            for f in region {
                let normal = simd_normalize(normal(f,in: mesh))
                for i in boundary(f) {
                    let adjacent = map[sides[i]]
                    if !individual && adjacent.contains(where: { $0 != i && selected.contains(faceID[$0/3]) }) { continue }
                    let a = points[i], b = points[Self.next(i)]
                    let tangent = mesh.vertices[b].position - mesh.vertices[a].position
                    let inward = simd_normalize(simd_cross(normal,tangent))
                    loops.append(i)
                    offsets[a,default: []].append(inward)
                    offsets[b,default: []].append(inward)
                }
            }
            guard !loops.isEmpty else { throw ModelingError.invalid("Select a region with a boundary.") }
            var delta = [Int:P]()
            for (v,d) in offsets {
                guard d.count == 2 else { throw ModelingError.invalid("The perimeter branches at a vertex.") }
                let divisor = 1 + simd_dot(d[0],d[1])
                guard divisor > 0.00001 else { throw invalid }
                delta[v] = (d[0]+d[1]) * (width/divisor)
            }
            var moved: [UInt32:UInt32] = [:]
            for f in region {
                for t in triangleIDs(f) {
                    let start = 3*t
                    for i in start...start+2 {
                        let old = mesh.indices[i]
                        if moved[old] == nil {
                            var v = mesh.vertices[Int(old)]
                            v.position += delta[points[i]] ?? .zero
                            moved[old] = builder.vertex(v)
                        }
                        builder.indices[i] = moved[old]!
                    }
                    func pos(_ k: Int) -> P { builder.vertices[Int(builder.indices[start+k])].position }
                    let n = simd_cross(pos(1)-pos(0),pos(2)-pos(0))
                    guard simd_dot(n,normal(f,in: mesh)) > 0 else { throw invalid }
                }
            }
            for i in loops {
                let x = points[i], y = points[Self.next(i)]
                let a = mesh.vertices[x].position, b = mesh.vertices[y].position
                let c = b + delta[y]!, d = a + delta[x]!
                guard simd_dot(b-a,c-d) > 0, let o = mesh.objects.firstIndex(where: { $0.indices.contains(i) }) else { throw invalid }
                try builder.surface([a,b,c,d],object: o)
            }
        }
        return try builder.build()
    }
}
