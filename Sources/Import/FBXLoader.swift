import Foundation
import simd

/// FBX via ufbx (see Sources/FBX/pp_fbx.c), then merged into shared vertices.
enum FBXLoader {
    private struct CornerKey: Hashable {
        var bits: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
        static func == (a: CornerKey, b: CornerKey) -> Bool {
            a.bits.0 == b.bits.0 && a.bits.1 == b.bits.1 && a.bits.2 == b.bits.2 && a.bits.3 == b.bits.3
                && a.bits.4 == b.bits.4 && a.bits.5 == b.bits.5 && a.bits.6 == b.bits.6 && a.bits.7 == b.bits.7
        }
        func hash(into h: inout Hasher) {
            h.combine(bits.0); h.combine(bits.1); h.combine(bits.2); h.combine(bits.3)
            h.combine(bits.4); h.combine(bits.5); h.combine(bits.6); h.combine(bits.7)
        }
    }

    static func load(_ data: Data) throws -> MeshData {
        var result = pp_fbx_result()
        let ok = data.withUnsafeBytes { raw in
            pp_fbx_load(raw.baseAddress, raw.count, &result)
        }
        defer { pp_fbx_free(&result) }
        guard ok == 1 else {
            let message = withUnsafeBytes(of: result.error) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            throw ImportError.invalid("Could not read the FBX file: \(message)")
        }

        let triCount = Int(result.triangle_count)
        guard triCount > 0, let pos = result.positions, let nor = result.normals,
              let uvs = result.uvs, let mats = result.materials else {
            throw ImportError.invalid("The FBX file contains no triangles.")
        }

        var names: [String] = []
        for i in 0..<Int(result.material_count) {
            if let cstr = result.material_names?[i] {
                names.append(String(cString: cstr))
            } else {
                names.append("Material \(i)")
            }
        }

        var vertices: [Vertex] = []
        var lookup: [CornerKey: UInt32] = [:]
        var quads: [Int: [Int]] = [:]
        var perMaterial = [[UInt32]](repeating: [], count: max(1, names.count))

        for t in 0..<triCount {
            let slot = min(Int(mats[t]), perMaterial.count - 1)
            if let starts = result.quad_start, starts[t] != 0 {
                quads[slot, default: []].append(perMaterial[slot].count/3)
            }
            for c in 0..<3 {
                let k = t * 3 + c
                let p = SIMD3<Float>(pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2])
                let n = SIMD3<Float>(nor[k * 3], nor[k * 3 + 1], nor[k * 3 + 2])
                let uv = SIMD2<Float>(uvs[k * 2], uvs[k * 2 + 1])
                let key = CornerKey(bits: (p.x.bitPattern, p.y.bitPattern, p.z.bitPattern,
                                           n.x.bitPattern, n.y.bitPattern, n.z.bitPattern,
                                           uv.x.bitPattern, uv.y.bitPattern))
                if let existing = lookup[key] {
                    perMaterial[slot].append(existing)
                } else {
                    let index = UInt32(vertices.count)
                    vertices.append(Vertex(position: p, normal: n, uv: uv))
                    lookup[key] = index
                    perMaterial[slot].append(index)
                }
            }
        }

        return MeshData.assemble(vertices: vertices, perMaterial: perMaterial, names: names,
                                 hasUVs: result.has_uvs != 0, quadStarts: quads)
    }
}
