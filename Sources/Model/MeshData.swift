import Foundation
import simd

/// GPU vertex. Layout matches `Vertex` in Shaders.metal (64-byte stride).
struct Vertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    /// UV with v = 0 at the TOP of the texture (glTF convention, matches texture row 0).
    var uv: SIMD2<Float>
    /// xyz = direction of increasing u; w = sign so cross(normal, xyz) * w points along
    /// increasing v (down the texture).
    var tangent = SIMD4<Float>(1, 0, 0, 1)
}

struct Submesh {
    // Reserved picking value, exactly representable even in half precision.
    // Never use it to index the document's texture stacks.
    static let unassigned = 65504
    var indexStart: Int
    var indexCount: Int
    var materialIndex: Int
}

/// Texture images a model file brings along for one material.
enum TextureSlot: String, Codable, CaseIterable {
    case baseColor, metallicRoughness, normal, emissive, occlusion
}

/// A material's base values from the model file (used where it has no texture).
struct MaterialFactors {
    var baseColor = SIMD4<Float>(1, 1, 1, 1) // linear, as glTF stores it
    var metallic: Float = 1
    var roughness: Float = 1
    var emissive = SIMD3<Float>(0, 0, 0)
    var hasValues = false
}

/// What the importer found for one material: image files (encoded) and base values.
struct ImportedMaterial {
    var textures: [TextureSlot: Data] = [:]
    var factors = MaterialFactors()
    /// The file asks for its textures to be blended, not shown with hard pixels.
    var smooth = false
}

struct MeshData {
    var quads: [SIMD2<Int>] = []
    var objects: [SceneItem] = []
    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    var submeshes: [Submesh] = []
    var materialNames: [String] = []
    var hasUVs = true
    /// Per material slot, same order as `materialNames`. May be empty.
    var imported: [ImportedMaterial] = []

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
    static func assemble(vertices: [Vertex], perMaterial: [[UInt32]], names: [String], hasUVs: Bool,
                         imported: [ImportedMaterial] = [], quadStarts: [Int: [Int]] = [:]) -> MeshData {
        var mesh = MeshData()
        mesh.vertices = vertices
        mesh.hasUVs = hasUVs
        for (i, list) in perMaterial.enumerated() {
            let tris = Array(list.prefix(list.count - list.count % 3))
            if tris.isEmpty { continue }
            let slot = mesh.materialNames.count
            mesh.imported.append(i < imported.count ? imported[i] : ImportedMaterial())
            mesh.materialNames.append(i < names.count ? names[i] : "Material \(i)")
            mesh.submeshes.append(Submesh(indexStart: mesh.indices.count, indexCount: tris.count, materialIndex: slot))
            let base = mesh.indices.count / 3
            mesh.indices.append(contentsOf: tris)
            for local in quadStarts[i] ?? [] {
                let pair = SIMD2(base + local, base + local + 1)
                if mesh.diagonal(pair) != nil { mesh.quads.append(pair) }
            }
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

    /// Per-vertex tangents from UV directions, for normal mapping.
    mutating func computeTangents() {
        var tan = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        var bit = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        var t = 0
        while t + 2 < indices.count {
            let i0 = Int(indices[t]), i1 = Int(indices[t + 1]), i2 = Int(indices[t + 2])
            t += 3
            let v0 = vertices[i0], v1 = vertices[i1], v2 = vertices[i2]
            let e1 = v1.position - v0.position, e2 = v2.position - v0.position
            let du1 = v1.uv.x - v0.uv.x, dv1 = v1.uv.y - v0.uv.y
            let du2 = v2.uv.x - v0.uv.x, dv2 = v2.uv.y - v0.uv.y
            let det = du1 * dv2 - du2 * dv1
            if abs(det) < 1e-12 { continue }
            let r = 1 / det
            let sdir = (e1 * dv2 - e2 * dv1) * r   // dP/du
            let tdir = (e2 * du1 - e1 * du2) * r   // dP/dv
            for i in [i0, i1, i2] {
                tan[i] += sdir
                bit[i] += tdir
            }
        }
        for i in vertices.indices {
            let n = vertices[i].normal
            var tv = tan[i] - n * simd_dot(n, tan[i])
            if simd_length_squared(tv) < 1e-20 {
                // No usable UV direction: pick any vector perpendicular to the normal.
                let axis: SIMD3<Float> = abs(n.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
                tv = simd_cross(n, axis)
            }
            tv = simd_normalize(tv)
            let w: Float = simd_dot(simd_cross(n, tv), bit[i]) < 0 ? -1 : 1
            vertices[i].tangent = SIMD4(tv, w)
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
        return assemble(vertices: vertices, perMaterial: [indices], names: ["Cube"], hasUVs: true, quadStarts: [0: [0,2,4,6,8,10]])
    }
}
