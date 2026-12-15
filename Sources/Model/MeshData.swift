import simd

/// GPU vertex. Layout matches `Vertex` in Shaders.metal (48-byte stride).
struct Vertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    /// UV with v = 0 at the TOP of the texture (glTF convention, matches texture row 0).
    var uv: SIMD2<Float>
}

struct Submesh {
    var indexStart: Int
    var indexCount: Int
    var materialIndex: Int
}

struct MeshData {
    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    var submeshes: [Submesh] = []
    var materialNames: [String] = []
    var hasUVs = true

    func bounds() -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard let first = vertices.first else { return (SIMD3(repeating: -0.5), SIMD3(repeating: 0.5)) }
        var lo = first.position, hi = first.position
        for v in vertices {
            lo = simd_min(lo, v.position)
            hi = simd_max(hi, v.position)
        }
        return (lo, hi)
    }

    /// Builds a mesh from per-material triangle index lists, dropping unused materials.
    static func assemble(vertices: [Vertex], perMaterial: [[UInt32]], names: [String], hasUVs: Bool) -> MeshData {
        var mesh = MeshData()
        mesh.vertices = vertices
        mesh.hasUVs = hasUVs
        for (i, list) in perMaterial.enumerated() {
            let tris = Array(list.prefix(list.count - list.count % 3))
            if tris.isEmpty { continue }
            let slot = mesh.materialNames.count
            mesh.materialNames.append(i < names.count ? names[i] : "Material \(i)")
            mesh.submeshes.append(Submesh(indexStart: mesh.indices.count, indexCount: tris.count, materialIndex: slot))
            mesh.indices.append(contentsOf: tris)
        }
        return mesh
    }

    /// Fills in smooth normals for vertices that have none.
    mutating func computeNormalsIfMissing() {
        let missing = vertices.indices.filter { simd_length_squared(vertices[$0].normal) < 1e-12 }
        guard !missing.isEmpty else { return }
        var acc = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        var t = 0
        while t + 2 < indices.count {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            t += 3
            let n = simd_cross(vertices[b].position - vertices[a].position,
                               vertices[c].position - vertices[a].position)
            acc[a] += n; acc[b] += n; acc[c] += n
        }
        for i in missing {
            let n = acc[i]
            vertices[i].normal = simd_length_squared(n) > 1e-20 ? simd_normalize(n) : SIMD3(0, 1, 0)
        }
    }

    /// A unit cube with a cross-shaped UV layout on a 4x4 grid (square texels, real seams).
    static func sampleCube() -> MeshData {
        struct Face {
            var normal: SIMD3<Float>
            var corners: [SIMD3<Float>] // bl, br, tr, tl as seen from outside
            var col: Int
            var row: Int
        }
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3<Float>(x, y, z) }
        var faces: [Face] = []
        faces.append(Face(normal: p(0, 0, 1), corners: [p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1)], col: 1, row: 1))     // front
        faces.append(Face(normal: p(1, 0, 0), corners: [p(1, -1, 1), p(1, -1, -1), p(1, 1, -1), p(1, 1, 1)], col: 2, row: 1))     // right
        faces.append(Face(normal: p(0, 0, -1), corners: [p(1, -1, -1), p(-1, -1, -1), p(-1, 1, -1), p(1, 1, -1)], col: 3, row: 1)) // back
        faces.append(Face(normal: p(-1, 0, 0), corners: [p(-1, -1, -1), p(-1, -1, 1), p(-1, 1, 1), p(-1, 1, -1)], col: 0, row: 1)) // left
        faces.append(Face(normal: p(0, 1, 0), corners: [p(-1, 1, 1), p(1, 1, 1), p(1, 1, -1), p(-1, 1, -1)], col: 1, row: 0))     // top
        faces.append(Face(normal: p(0, -1, 0), corners: [p(-1, -1, -1), p(1, -1, -1), p(1, -1, 1), p(-1, -1, 1)], col: 1, row: 2)) // bottom

        var vertices: [Vertex] = []
        var indices: [UInt32] = []
        for face in faces {
            let col = face.col, row = face.row
            let u0 = Float(col) / 4, u1 = Float(col + 1) / 4
            let v0 = Float(row) / 4, v1 = Float(row + 1) / 4
            let uvs = [SIMD2<Float>(u0, v1), SIMD2(u1, v1), SIMD2(u1, v0), SIMD2(u0, v0)]
            let base = UInt32(vertices.count)
            for k in 0..<4 {
                vertices.append(Vertex(position: face.corners[k] * 0.5, normal: face.normal, uv: uvs[k]))
            }
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return assemble(vertices: vertices, perMaterial: [indices], names: ["Cube"], hasUVs: true)
    }
}
