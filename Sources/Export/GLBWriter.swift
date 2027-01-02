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

    static func write(mesh: MeshData, materials: [MaterialImages], preserveParts: Bool = false) throws -> Data {
        // Split only where an additional UV set needs a distinct vertex.
        let sourcePositions = mesh.vertices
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

        var images: [[String: Any]] = []
        var textures: [[String: Any]] = []
        func addTexture(_ png: Data?, smooth: Bool) -> Int? {
            guard let png = png else { return nil }
            images.append(["bufferView": addView(png, target: nil), "mimeType": "image/png"])
            textures.append(["source": images.count - 1, "sampler": smooth ? 1 : 0])
            return textures.count - 1
        }

        var gltfMaterials: [[String: Any]] = []
        for m in materials {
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
        }

        // Vertices in the document already have world transforms baked in.
        // Recover a rigid local frame for every pivot, including empty parents.
        let parts = preserveParts && !mesh.objects.isEmpty
        var grouped = [Int:[Submesh]]()
        var included = Set<Int>()
        for sub in mesh.submeshes where sub.indexCount > 0 {
            let key = parts ? mesh.owner(sub) ?? -1 : -1
            grouped[key, default: []].append(sub)
            included.insert(key)
            if key >= 0 { included.formUnion(mesh.ancestors(key)) }
        }
        let order = included.sorted()
        let index = Dictionary(uniqueKeysWithValues:order.enumerated().map { ($1,$0) })
        var roots = [Int](), children = [Int:[Int]]()
        var nodes = [[String:Any]](), meshes = [[String:Any]]()
        var origins = [Int:SIMD3<Float>]()
        for i in order where i >= 0 {
            if let pivot = mesh.objects[i].origin { origins[i] = pivot; continue }
            var positions = Set<SIMD3<Float>>()
            var sum = SIMD3<Float>.zero
            for j in mesh.branch([i]).sorted() {
                for v in mesh.objects[j].vertices {
                    let point = sourcePositions[v].position
                    if positions.insert(point).inserted { sum += point }
                }
            }
            origins[i] = sum / Float(max(1,positions.count))
        }
        let identity = simd_quatf(real:1,imag:.zero)
        for (number,i) in order.enumerated() {
            let item: SceneItem? = i >= 0 ? mesh.objects[i] : nil
            let pivot = origins[i] ?? .zero
            let rotation = item?.rotation ?? identity
            let inverse = rotation.inverse
            let name = item?.name ?? "Model"
            var node: [String:Any] = ["name":name]
            var offset = pivot, local = rotation
            if i >= 0, let parent = mesh.ancestors(i).first, let n = index[parent] {
                children[n,default:[]].append(number)
                let back = mesh.objects[parent].rotation.inverse
                offset = back.act(pivot - (origins[parent] ?? .zero))
                local = back * rotation
            } else { roots.append(number) }
            if parts {
                let q = local.normalized.vector
                node["translation"] = [offset.x,offset.y,offset.z]
                node["rotation"] = [q.x,q.y,q.z,q.w]
            }
            guard let subs = grouped[i] else { nodes.append(node); continue }
            var ids = [UInt32](), remap = [UInt32:UInt32]()
            var byMaterial = [Int:[UInt32]]()
            for sub in subs {
                for id in mesh.indices[sub.indexStart..<(sub.indexStart+sub.indexCount)] {
                    if remap[id] == nil { remap[id] = UInt32(ids.count); ids.append(id) }
                    byMaterial[sub.materialIndex,default:[]].append(remap[id]!)
                }
            }
            // Shared vertex attributes for the whole mesh; one primitive per material.
            var pos: [Float] = [], nor: [Float] = [], uv: [Float] = []
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            for id in ids {
                var v = mesh.vertices[Int(id)]
                v.position = inverse.act(v.position - pivot)
                v.normal = inverse.act(v.normal)
                pos += [v.position.x, v.position.y, v.position.z]
                let n = simd_length_squared(v.normal) > 0 ? simd_normalize(v.normal) : SIMD3<Float>(0, 1, 0)
                nor += [n.x, n.y, n.z]
                uv += [v.uv.x, v.uv.y]
                lo = simd_min(lo, v.position)
                hi = simd_max(hi, v.position)
            }
            let count = ids.count
            let base = accessors.count
            accessors.append(["bufferView": addView(floatData(pos), target: 34962), "componentType": 5126, "count": count,
                              "type": "VEC3", "min": [lo.x, lo.y, lo.z], "max": [hi.x, hi.y, hi.z]])
            accessors.append(["bufferView": addView(floatData(nor), target: 34962), "componentType": 5126, "count": count,
                              "type": "VEC3"])
            accessors.append(["bufferView": addView(floatData(uv), target: 34962), "componentType": 5126, "count": count,
                              "type": "VEC2"])

            var attributes = ["POSITION":base,"NORMAL":base+1,"TEXCOORD_0":base+2]
            for j in extra.indices {
                attributes["TEXCOORD_\(j+1)"] = accessors.count
                accessors.append(["bufferView":addView(floatData(ids.flatMap { id -> [Float] in
                    let k = Int(id)*2
                    return [extra[j][k], extra[j][k+1]]
                }),target:34962),
                                  "componentType":5126,"count":count,"type":"VEC2"])
            }

            if let item {
                var metadata = [String:Any]()
                if item.collisionBox == true {
                    metadata["collisionBox"] = ["min":[lo.x,lo.y,lo.z],"max":[hi.x,hi.y,hi.z]]
                }
                if let socket = item.attachmentName { metadata["attachment"] = socket }
                if let shared = item.sharedUV { metadata["sharedUV"] = shared }
                metadata["uvNames"] = [item.uvName ?? "UVMap"] + (item.otherUVs ?? []).map(\.name)
                metadata["sharedMaps"] = (item.otherUVs ?? []).map { $0.shared == true }
                node["extras"] = metadata
            }
            var primitives = [[String:Any]]()
            for mi in byMaterial.keys.sorted() {
                guard let idx = byMaterial[mi] else { continue }
                let view = addView(idx.withUnsafeBytes { Data($0) },target:34963)
                accessors.append(["bufferView":view,"componentType":5125,"count":idx.count,"type":"SCALAR"])
                var prim: [String:Any] = ["attributes":attributes,"indices":accessors.count-1]
                if materials.indices.contains(mi) { prim["material"] = mi }
                primitives.append(prim)
            }
            node["mesh"] = meshes.count
            nodes.append(node)
            meshes.append(["name":name,"primitives":primitives])
        }
        for (n,list) in children { nodes[n]["children"] = list }
        guard !meshes.isEmpty else { throw ModelingError.invalid("Include a mesh in export.") }
        align4()

        // 9728 = NEAREST, 9729 = LINEAR, 9987 = LINEAR_MIPMAP_LINEAR, 10497 = REPEAT.
        var samplers = [["magFilter": 9728, "minFilter": 9728, "wrapS": 10497, "wrapT": 10497]]
        if materials.contains(where: { $0.smooth }) { samplers.append(["magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497]) }
        var root: [String: Any] = [
            "asset": ["version": "2.0", "generator": "PixelPaint"],
            "scene": 0,
            "scenes": [["nodes": roots]],
            "nodes": nodes,
            "meshes": meshes,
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
