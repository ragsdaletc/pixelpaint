import simd

enum SurfaceTool: String { case slide = "Slide", extrude = "Extrude", inset = "Inset", cut = "Loop cut", bevel = "Bevel", merge = "Merge", dissolve = "Dissolve", bridge = "Bridge"
    var immediate: Bool { self == .merge || self == .dissolve || self == .bridge }
}

extension EditTopology {
    func extrude(_ mesh: MeshData, mode: MeshMode, selected: Set<Int>, distance: Float,
                 axis: Int?, individual: Bool, slot: Int) throws -> MeshResult {
        var builder = MeshBuilder(mesh,slot: slot)
        let map = sideMap()
        var shared = false
        func point(_ i: Int) -> SIMD3<Float> { mesh.vertices[points[i]].position }
        func direction(_ n: SIMD3<Float>) throws -> SIMD3<Float> {
            if let axis { return TransformGizmo.axes[axis] * distance }
            guard simd_length_squared(n) > 1e-20 else { throw ModelingError.invalid("Choose an axis for this selection.") }
            return simd_normalize(n) * distance
        }
        func owner(_ i: Int) throws -> Int {
            guard let o = mesh.objects.firstIndex(where: { $0.indices.contains(i) }) else { throw ModelingError.invalid("Missing object") }
            return o
        }
        if mode == .edge {
            var normals: [Int:SIMD3<Float>] = [:]
            for edge in selected.sorted() {
                let adjacent = map[edge]
                if adjacent.count > 1 { shared = true }
                for i in adjacent {
                    let n = normal(faceID[i/3],in: mesh)
                    normals[points[i],default: .zero] += n
                    normals[points[Self.next(i)],default: .zero] += n
                }
            }
            for edge in selected.sorted() {
                let i = map[edge][0], j = Self.next(i)
                let a = point(i), b = point(j)
                let da = try direction(normals[points[i]]!), db = try direction(normals[points[j]]!)
                try builder.surface([b,a,a+da,b+db],object: owner(i))
            }
            var result = try builder.build(selectOuterEdges: true)
            if shared { result.notice = "Shared edges will have more than two faces." }
            return result
        }
        builder.selected = selected
        for region in regions(selected,individual: individual,map: map) {
            let n = region.reduce(SIMD3<Float>.zero) { $0 + normal($1,in: mesh) }
            let delta = try direction(n)
            var moved: [UInt32:UInt32] = [:]
            var walls = 0
            for f in region {
                for t in triangleIDs(f) {
                    for i in t*3..<(t*3+3) {
                        let old = mesh.indices[i]
                        if moved[old] == nil {
                            var v = mesh.vertices[Int(old)]
                            v.position += delta
                            moved[old] = builder.vertex(v)
                        }
                        builder.indices[i] = moved[old]!
                    }
                }
                for i in boundary(f) {
                    let adjacent = map[sides[i]]
                    if !individual && adjacent.contains(where: { $0 != i && selected.contains(faceID[$0/3]) }) { continue }
                    let a = point(i), b = point(Self.next(i))
                    try builder.surface([a,b,b+delta,a+delta],object: owner(i))
                    walls += 1
                }
            }
            if walls == 0 { throw ModelingError.invalid("Select a region with an open perimeter.") }
        }
        return try builder.build()
    }
}
