import Foundation
import simd

/// Wavefront OBJ: v / vt / vn / f (polygons are fan-triangulated) / usemtl.
enum OBJLoader {
    static func load(_ data: Data) throws -> MeshData {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ImportError.invalid("The OBJ file could not be read as text.")
        }

        var positions: [SIMD3<Float>] = []
        var texcoords: [SIMD2<Float>] = []
        var normals: [SIMD3<Float>] = []
        var vertices: [Vertex] = []
        var lookup: [SIMD3<Int32>: UInt32] = [:]
        var perMaterial: [[UInt32]] = [[]]
        var names = ["Default"]
        var materialIndex: [String: Int] = [:]
        var current = 0
        var anyUV = false

        func resolve(_ token: Substring, count: Int) -> Int? {
            guard let i = Int(token), i != 0 else { return nil }
            let r = i > 0 ? i - 1 : count + i
            return (r >= 0 && r < count) ? r : nil
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            switch head {
            case "v" where parts.count >= 4:
                positions.append(SIMD3(Float(parts[1]) ?? 0, Float(parts[2]) ?? 0, Float(parts[3]) ?? 0))
            case "vt" where parts.count >= 3:
                // OBJ has v = 0 at the bottom; flip to v = 0 at the top.
                texcoords.append(SIMD2(Float(parts[1]) ?? 0, 1 - (Float(parts[2]) ?? 0)))
            case "vn" where parts.count >= 4:
                normals.append(SIMD3(Float(parts[1]) ?? 0, Float(parts[2]) ?? 0, Float(parts[3]) ?? 1))
            case "usemtl":
                let name = parts.dropFirst().joined(separator: " ")
                if let idx = materialIndex[name] {
                    current = idx
                } else {
                    names.append(name.isEmpty ? "Material" : name)
                    perMaterial.append([])
                    current = names.count - 1
                    materialIndex[name] = current
                }
            case "f" where parts.count >= 4:
                var corners: [UInt32] = []
                for token in parts.dropFirst() {
                    let fields = token.split(separator: "/", omittingEmptySubsequences: false)
                    guard let vi = resolve(fields[0], count: positions.count) else { continue }
                    let ti = fields.count > 1 ? resolve(fields[1], count: texcoords.count) : nil
                    let ni = fields.count > 2 ? resolve(fields[2], count: normals.count) : nil
                    let key = SIMD3<Int32>(Int32(vi), Int32(ti ?? -1), Int32(ni ?? -1))
                    if let existing = lookup[key] {
                        corners.append(existing)
                    } else {
                        if ti != nil { anyUV = true }
                        let v = Vertex(position: positions[vi],
                                       normal: ni.map { normals[$0] } ?? .zero,
                                       uv: ti.map { texcoords[$0] } ?? .zero)
                        let index = UInt32(vertices.count)
                        vertices.append(v)
                        lookup[key] = index
                        corners.append(index)
                    }
                }
                if corners.count >= 3 {
                    for k in 1..<(corners.count - 1) {
                        perMaterial[current] += [corners[0], corners[k], corners[k + 1]]
                    }
                }
            default:
                continue
            }
        }

        return MeshData.assemble(vertices: vertices, perMaterial: perMaterial, names: names, hasUVs: anyUV)
    }
}
