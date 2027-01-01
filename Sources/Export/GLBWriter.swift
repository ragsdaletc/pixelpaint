import Foundation
import simd

/// Writes the model and its painted materials as one binary glTF (.glb). Textures are
/// embedded as PNGs. Pixel ones ask for NEAREST sampling, so engines and viewers keep the pixels hard.
enum GLBWriter {
    struct MaterialImages {
        var name: String
        var baseColor: Data?
        var orm: Data?
        var normal: Data?
        var emissive: Data?
        var alphaMask: Bool
        /// Some texels are partly see-through, so a cutout would lose them.
        var alphaBlend = false
        var emissiveStrength: Float
        var smooth = false
    }

    static func write(mesh: MeshData, materials: [MaterialImages]) throws -> Data {
        // Split only where an additional UV set needs a distinct vertex.
        var mesh = mesh
        var extra = [[Float]]()
        if !mesh.objects.isEmpty {
            let source = mesh
            let maps = source.objects.map { $0.otherUVs?.count ?? 0 }.max() ?? 0
            extra = Array(repeating:[],count:maps)
            mesh.submeshes = source.submeshes.filter { sub in
                guard let owner = source.owner(sub) else { return false }
                return !([owner]+source.ancestors(owner)).contains { source.objects[$0].excludeFromExport == true }
            }
            guard !mesh.submeshes.isEmpty else { throw ModelingError.invalid("Include a mesh in export.") }
            if maps > 0 || mesh.submeshes.count != source.submeshes.count {
                struct Variant:Hashable { let id:UInt32; let uv:[UVPoint] }
                var lookup = [Variant:UInt32]()
                mesh.vertices = []
                for sub in mesh.submeshes {
                    guard let i = source.owner(sub) else { continue }
                    let item = source.objects[i]
                    for k in sub.indexStart..<(sub.indexStart+sub.indexCount) {
                        let id = source.indices[k], vertex = source.vertices[Int(id)]
                        var coords = [UVPoint]()
                        for j in 0..<maps {
                            if let sets = item.otherUVs, sets.indices.contains(j),
                               sets[j].coordinates.count == item.indices.count {
                                coords.append(sets[j].coordinates[k-item.indices.lowerBound])
                            } else { coords.append(vertex.uv) }
                        }
                        let key = Variant(id:id,uv:coords)
                        if let index = lookup[key] { mesh.indices[k] = index }
                        else {
                            let index = UInt32(mesh.vertices.count)
                            mesh.vertices.append(vertex)
                            mesh.indices[k] = index
                            lookup[key] = index
                            for j in coords.indices { extra[j] += [coords[j].x,coords[j].y] }
                        }
                    }
                }
            }
        }
        var bin = Data()
        var bufferViews: [[String: Any]] = []
        var accessors: [[String: Any]] = []

        func align4() { while bin.count % 4 != 0 { bin.append(0) } }
        func addView(_ d: Data, target: Int?) -> Int {
            align4()
            var v: [String: Any] = ["buffer": 0, "byteOffset": bin.count, "byteLength": d.count]
            if let t = target { v["target"] = t }
            bin.append(d)
            bufferViews.append(v)
            return bufferViews.count - 1
        }
        func floatData(_ f: [Float]) -> Data { f.withUnsafeBytes { Data($0) } }

        // Shared vertex attributes for the whole mesh; one primitive per material.
        var pos: [Float] = [], nor: [Float] = [], uv: [Float] = []
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for v in mesh.vertices {
            pos += [v.position.x, v.position.y, v.position.z]
            let n = simd_length_squared(v.normal) > 0 ? simd_normalize(v.normal) : SIMD3<Float>(0, 1, 0)
            nor += [n.x, n.y, n.z]
            uv += [v.uv.x, v.uv.y]
            lo = simd_min(lo, v.position)
            hi = simd_max(hi, v.position)
        }
        let count = mesh.vertices.count
        accessors.append(["bufferView": addView(floatData(pos), target: 34962), "componentType": 5126, "count": count,
                          "type": "VEC3", "min": [lo.x, lo.y, lo.z], "max": [hi.x, hi.y, hi.z]])
        accessors.append(["bufferView": addView(floatData(nor), target: 34962), "componentType": 5126, "count": count,
                          "type": "VEC3"])
        accessors.append(["bufferView": addView(floatData(uv), target: 34962), "componentType": 5126, "count": count,
                          "type": "VEC2"])

        var attributes = ["POSITION":0,"NORMAL":1,"TEXCOORD_0":2]
        for j in extra.indices {
            attributes["TEXCOORD_\(j+1)"] = accessors.count
            accessors.append(["bufferView":addView(floatData(extra[j]),target:34962),
                              "componentType":5126,"count":count,"type":"VEC2"])
        }
        var images: [[String: Any]] = []
        var textures: [[String: Any]] = []
        func addTexture(_ png: Data?, smooth: Bool) -> Int? {
            guard let png = png else { return nil }
            images.append(["bufferView": addView(png, target: nil), "mimeType": "image/png"])
            textures.append(["source": images.count - 1, "sampler": smooth ? 1 : 0])
            return textures.count - 1
        }

        var gltfMaterials: [[String: Any]] = []
        var primitives: [[String: Any]] = []
        for (mi, m) in materials.enumerated() {
            var pbr: [String: Any] = ["metallicFactor": 1, "roughnessFactor": 1]
            var mat: [String: Any] = ["name": m.name]
            if let t = addTexture(m.baseColor, smooth: m.smooth) { pbr["baseColorTexture"] = ["index": t] }
            if let t = addTexture(m.orm, smooth: m.smooth) {
                pbr["metallicRoughnessTexture"] = ["index": t]
                mat["occlusionTexture"] = ["index": t]
            }
            if let t = addTexture(m.normal, smooth: m.smooth) { mat["normalTexture"] = ["index": t] }
            if let t = addTexture(m.emissive, smooth: m.smooth) {
                mat["emissiveTexture"] = ["index": t]
                mat["emissiveFactor"] = [1, 1, 1]
                if m.emissiveStrength > 1 {
                    mat["extensions"] = ["KHR_materials_emissive_strength": ["emissiveStrength": m.emissiveStrength]]
                }
            }
            mat["pbrMetallicRoughness"] = pbr
            if m.alphaBlend {
                mat["alphaMode"] = "BLEND"
            } else if m.alphaMask {
                mat["alphaMode"] = "MASK"
                mat["alphaCutoff"] = 0.5
            }
            mat["doubleSided"] = true
            gltfMaterials.append(mat)

            // Indices of every submesh that uses this material.
            var idx: [UInt32] = []
            for sub in mesh.submeshes where sub.materialIndex == mi {
                idx.append(contentsOf: mesh.indices[sub.indexStart..<(sub.indexStart + sub.indexCount)])
            }
            guard !idx.isEmpty else { continue }
            accessors.append(["bufferView": addView(idx.withUnsafeBytes { Data($0) }, target: 34963),
                              "componentType": 5125, "count": idx.count, "type": "SCALAR"])
            primitives.append(["attributes": attributes,
                               "indices": accessors.count - 1, "material": mi])
        }
        // glTF primitives with no material use the viewer's default surface.
        var bare = [UInt32]()
        for sub in mesh.submeshes where sub.materialIndex == Submesh.unassigned {
            bare.append(contentsOf:mesh.indices[sub.indexStart..<(sub.indexStart+sub.indexCount)])
        }
        if !bare.isEmpty {
            accessors.append(["bufferView":addView(bare.withUnsafeBytes { Data($0) },target:34963),
                              "componentType":5125,"count":bare.count,"type":"SCALAR"])
            primitives.append(["attributes":attributes,"indices":accessors.count-1])
        }
        align4()

        // 9728 = NEAREST, 9729 = LINEAR, 9987 = LINEAR_MIPMAP_LINEAR, 10497 = REPEAT.
        var samplers = [["magFilter": 9728, "minFilter": 9728, "wrapS": 10497, "wrapT": 10497]]
        if materials.contains(where: { $0.smooth }) { samplers.append(["magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497]) }
        var root: [String: Any] = [
            "asset": ["version": "2.0", "generator": "PixelPaint"],
            "scene": 0,
            "scenes": [["nodes": [0]]],
            "nodes": [["mesh": 0, "name": "Model"]],
            "meshes": [["primitives": primitives]],
            "accessors": accessors,
            "bufferViews": bufferViews,
            "buffers": [["byteLength": bin.count]],
            "materials": gltfMaterials,
            "samplers": samplers,
        ]
        if !images.isEmpty {
            root["images"] = images
            root["textures"] = textures
        }
        if materials.contains(where: { $0.emissive != nil && $0.emissiveStrength > 1 }) {
            root["extensionsUsed"] = ["KHR_materials_emissive_strength"]
        }

        var json = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        while json.count % 4 != 0 { json.append(0x20) }

        var out = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        u32(0x46546C67) // "glTF"
        u32(2)
        u32(12 + 8 + json.count + 8 + bin.count)
        u32(json.count)
        u32(0x4E4F534A) // "JSON"
        out.append(json)
        u32(bin.count)
        u32(0x004E4942) // "BIN\0"
        out.append(bin)
        return out
    }
}
