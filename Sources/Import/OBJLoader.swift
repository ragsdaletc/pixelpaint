import Foundation
import simd

/// Wavefront OBJ: v / vt / vn / f (polygons are fan-triangulated) / usemtl.
enum OBJLoader {
    static func load(_ data: Data, sidecars: [String: Data] = [:]) throws -> MeshData {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ImportError.invalid("The OBJ file could not be read as text.")
        }

        var positions: [SIMD3<Float>] = []
        var texcoords: [SIMD2<Float>] = []
        var normals: [SIMD3<Float>] = []
        var vertices: [Vertex] = []
        var lookup: [SIMD3<Int32>: UInt32] = [:]
        var quads: [Int: [Int]] = [:]
        var perMaterial: [[UInt32]] = [[]]
        var names = ["Default"]
        var materialIndex: [String: Int] = [:]
        var current = 0
        var anyUV = false
        var mtlLibs: [String] = []

        func resolve(_ token: Substring, count: Int) -> Int? {
            guard let i = Int(token), i != 0 else { return nil }
            let r = i > 0 ? i - 1 : count + i
            return (r >= 0 && r < count) ? r : nil
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.prefix { $0 != "#" }.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            switch head {
            case "v" where parts.count >= 4:
                positions.append(SIMD3(Float(parts[1]) ?? 0, Float(parts[2]) ?? 0, Float(parts[3]) ?? 0))
            case "vt" where parts.count >= 3:
                // OBJ has v = 0 at the bottom; flip to v = 0 at the top.
                texcoords.append(SIMD2(Float(parts[1]) ?? 0, 1 - (Float(parts[2]) ?? 0)))
            case "vn" where parts.count >= 4:
                normals.append(SIMD3(Float(parts[1]) ?? 0, Float(parts[2]) ?? 0, Float(parts[3]) ?? 1))
            case "mtllib":
                mtlLibs.append(parts.dropFirst().joined(separator: " "))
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
                if corners.count == 4 && parts.count == 5 {
                    quads[current, default: []].append(perMaterial[current].count/3)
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

        // Texture maps from the .mtl, if it (and the images) were selected too.
        var maps: [String: ImportedMaterial] = [:]
        for lib in mtlLibs {
            if let mtl = sidecars[fileName(lib)] { maps.merge(parseMTL(mtl, sidecars)) { a, _ in a } }
        }
        let imported = names.map { maps[$0] ?? ImportedMaterial() }
        return MeshData.assemble(vertices: vertices, perMaterial: perMaterial, names: names, hasUVs: anyUV,
                                 imported: imported, quadStarts: quads)
    }

    private static func fileName(_ path: String) -> String {
        let last = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? path
        return last.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func parseMTL(_ data: Data, _ sidecars: [String: Data]) -> [String: ImportedMaterial] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [:] }
        var out: [String: ImportedMaterial] = [:]
        var current: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first?.lowercased(), parts.count >= 2 else { continue }
            if head == "newmtl" {
                current = parts.dropFirst().joined(separator: " ")
                out[current!] = ImportedMaterial()
                continue
            }
            guard let name = current else { continue }
            // The file name is the last token (options like -bm 1.0 come first).
            let file = fileName(String(parts.last!))
            switch head {
            case "map_kd": out[name]?.textures[.baseColor] = sidecars[file]
            case "map_ke": out[name]?.textures[.emissive] = sidecars[file]
            case "map_ao": out[name]?.textures[.occlusion] = sidecars[file]
            case "norm", "map_kn", "map_bump", "bump":
                if let picture = sidecars[file] { out[name]?.textures[.normal] = picture }
            default: break
            }
        }
        return out
    }

}
