import Foundation
import simd

/// glTF 2.0 (.gltf with embedded or side-by-side buffers, and binary .glb).
enum GLTFLoader {
    static func load(_ data: Data, sidecars: [String: Data]) throws -> MeshData {
        var json = data
        var bin: Data?
        if isGLB(data) {
            (json, bin) = try parseGLB(data)
        }
        let root: GLTFRoot
        do {
            root = try JSONDecoder().decode(GLTFRoot.self, from: json)
        } catch {
            throw ImportError.invalid("Could not read the glTF file: \(error.localizedDescription)")
        }
        let required = Set(root.extensionsRequired ?? [])
        if required.contains("KHR_draco_mesh_compression") || required.contains("EXT_meshopt_compression") {
            throw ImportError.unsupported("Compressed glTF (Draco/meshopt) isn't supported. Export again without mesh compression.")
        }
        return try GLTFReader(root: root, bin: bin, sidecars: sidecars).build()
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    private static func isGLB(_ data: Data) -> Bool {
        data.count >= 12 && readU32(data, 0) == 0x4654_6C67 // "glTF"
    }

    private static func parseGLB(_ data: Data) throws -> (Data, Data?) {
        var json: Data?
        var bin: Data?
        var offset = 12
        while offset + 8 <= data.count {
            let length = Int(readU32(data, offset))
            let type = readU32(data, offset + 4)
            let start = offset + 8
            guard start + length <= data.count else { break }
            let chunk = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + length))
            if type == 0x4E4F_534A { json = chunk }        // "JSON"
            else if type == 0x004E_4942 { bin = chunk }    // "BIN\0"
            offset = start + length
        }
        guard let j = json else { throw ImportError.invalid("The GLB file has no JSON chunk.") }
        return (j, bin)
    }
}

// MARK: - JSON structure (only what we use)

struct GLTFRoot: Decodable {
    var scene: Int?
    var scenes: [GLTFScene]?
    var nodes: [GLTFNode]?
    var meshes: [GLTFMesh]?
    var accessors: [GLTFAccessor]?
    var bufferViews: [GLTFBufferView]?
    var buffers: [GLTFBuffer]?
    var materials: [GLTFMaterial]?
    var textures: [GLTFTexture]?
    var images: [GLTFImage]?
    var samplers: [GLTFSampler]?
    var extensionsRequired: [String]?
}

struct GLTFTextureRef: Decodable { var index: Int }
struct GLTFTexture: Decodable { var source: Int?; var sampler: Int? }
struct GLTFSampler: Decodable { var magFilter: Int? }
struct GLTFImage: Decodable {
    var uri: String?
    var bufferView: Int?
    var mimeType: String?
}
struct GLTFPBR: Decodable {
    var baseColorFactor: [Float]?
    var baseColorTexture: GLTFTextureRef?
    var metallicFactor: Float?
    var roughnessFactor: Float?
    var metallicRoughnessTexture: GLTFTextureRef?
}

struct GLTFScene: Decodable { var nodes: [Int]? }

struct GLTFNode: Decodable {
    struct Metadata:Decodable {
        var attachment:String?
        var sharedUV:Bool?
        var uvNames:[String]?
        var sharedMaps:[Bool]?
        var collisionBox:[String:[Float]]?

        // Other exporters may store any JSON in extras. Ignore unrelated payloads.
        enum Key:String,CodingKey { case attachment,sharedUV,uvNames,sharedMaps,collisionBox }
        init(from decoder:Decoder) throws {
            guard let c = try? decoder.container(keyedBy:Key.self) else { return }
            attachment = try? c.decode(String.self,forKey:.attachment)
            sharedUV = try? c.decode(Bool.self,forKey:.sharedUV)
            uvNames = try? c.decode([String].self,forKey:.uvNames)
            sharedMaps = try? c.decode([Bool].self,forKey:.sharedMaps)
            collisionBox = try? c.decode([String:[Float]].self,forKey:.collisionBox)
        }
    }
    var extras:Metadata?
    var name: String?
    var children: [Int]?
    var mesh: Int?
    var matrix: [Float]?
    var translation: [Float]?
    var rotation: [Float]?
    var scale: [Float]?
}

struct GLTFMesh: Decodable { var primitives: [GLTFPrimitive] }

struct GLTFPrimitive: Decodable {
    var attributes: [String: Int]
    var indices: Int?
    var material: Int?
    var mode: Int?
}

struct GLTFAccessor: Decodable {
    var bufferView: Int?
    var byteOffset: Int?
    var componentType: Int
    var normalized: Bool?
    var count: Int
    var type: String
}

struct GLTFBufferView: Decodable {
    var buffer: Int
    var byteOffset: Int?
    var byteLength: Int
    var byteStride: Int?
}

struct GLTFBuffer: Decodable {
    var uri: String?
    var byteLength: Int
}

struct GLTFMaterial: Decodable {
    var name: String?
    var pbrMetallicRoughness: GLTFPBR?
    var normalTexture: GLTFTextureRef?
    var occlusionTexture: GLTFTextureRef?
    var emissiveTexture: GLTFTextureRef?
    var emissiveFactor: [Float]?
}

// MARK: - Reader

private final class GLTFReader {
    let root: GLTFRoot
    let bin: Data?
    let sidecars: [String: Data]
    private var bufferCache: [Int: Data] = [:]

    private var vertices: [Vertex] = []
    private var objects = [SceneItem]()
    private var indices = [UInt32]()
    private var subs = [Submesh]()
    private var metadata = [UUID:GLTFNode.Metadata]()
    private var visited = Set<Int>()
    private var names: [String] = []
    private var imported: [ImportedMaterial] = []
    private var slotForMaterial: [Int: Int] = [:]
    private var anyUV = false
    private var extraUV = [[UVPoint]]()

    init(root: GLTFRoot, bin: Data?, sidecars: [String: Data]) {
        self.root = root
        self.bin = bin
        self.sidecars = sidecars
    }

    func build() throws -> MeshData {
        let nodes = root.nodes ?? []
        if nodes.isEmpty {
            for i in 0..<(root.meshes?.count ?? 0) { try appendMesh(i, matrix_identity_float4x4) }
        } else {
            var roots: [Int]
            if let scenes = root.scenes, !scenes.isEmpty {
                roots = scenes[min(root.scene ?? 0, scenes.count - 1)].nodes ?? []
            } else {
                let children = Set(nodes.flatMap { $0.children ?? [] })
                roots = nodes.indices.filter { !children.contains($0) }
            }
            for r in roots { try visit(r, matrix_identity_float4x4, depth: 0) }
        }
        var mesh = MeshData()
        mesh.vertices = vertices
        mesh.indices = indices
        mesh.objects = objects
        mesh.materialNames = names
        mesh.imported = imported
        mesh.submeshes = subs
        mesh.hasUVs = anyUV
        if !extraUV.isEmpty {
            mesh.ensureScene("Model")
            for i in mesh.objects.indices where !mesh.objects[i].group {
                let range = mesh.objects[i].indices
                let info = metadata[mesh.objects[i].id]
                mesh.objects[i].otherUVs = extraUV.indices.map { j in
                    let points = indices[range].map { extraUV[j][Int($0)] }
                    let title = info?.uvNames?.dropFirst(j+1).first ?? "UVMap \(j+2)"
                    return StoredUV(name:title,coordinates:points,marks:nil,shared:info?.sharedMaps?.dropFirst(j).first)
                }
            }
        }
        return mesh
    }

    /// Texture images and base values of a glTF material. Missing images are skipped.
    private func importedMaterial(_ mi: Int?) -> ImportedMaterial {
        var out = ImportedMaterial()
        guard let mi = mi, let mats = root.materials, mi >= 0, mi < mats.count else { return out }
        let m = mats[mi]
        if let pbr = m.pbrMetallicRoughness {
            if let f = pbr.baseColorFactor, f.count >= 4 { out.factors.baseColor = SIMD4(f[0], f[1], f[2], f[3]) }
            out.factors.metallic = pbr.metallicFactor ?? 1
            out.factors.roughness = pbr.roughnessFactor ?? 1
            out.textures[.baseColor] = pbr.baseColorTexture.flatMap { imageData($0.index) }
            out.textures[.metallicRoughness] = pbr.metallicRoughnessTexture.flatMap { imageData($0.index) }
        }
        if let e = m.emissiveFactor, e.count >= 3 { out.factors.emissive = SIMD3(e[0], e[1], e[2]) }
        out.textures[.normal] = m.normalTexture.flatMap { imageData($0.index) }
        out.textures[.occlusion] = m.occlusionTexture.flatMap { imageData($0.index) }
        out.textures[.emissive] = m.emissiveTexture.flatMap { imageData($0.index) }
        out.factors.hasValues = true
        let used = [m.pbrMetallicRoughness?.baseColorTexture, m.pbrMetallicRoughness?.metallicRoughnessTexture, m.normalTexture,
                    m.occlusionTexture, m.emissiveTexture]
        out.smooth = used.contains { $0.map { isLinear($0.index) } ?? false }
        return out
    }

    /// The texture asks to be blended up close. One that doesn't say stays as it is.
    private func isLinear(_ textureIndex: Int) -> Bool {
        guard let textures = root.textures, textures.indices.contains(textureIndex), let i = textures[textureIndex].sampler,
              let samplers = root.samplers, samplers.indices.contains(i) else { return false }
        return samplers[i].magFilter == 9729
    }

    private func imageData(_ textureIndex: Int) -> Data? {
        guard let textures = root.textures, textureIndex >= 0, textureIndex < textures.count,
              let src = textures[textureIndex].source, let images = root.images,
              src >= 0, src < images.count else { return nil }
        let img = images[src]
        if let bv = img.bufferView, let views = root.bufferViews, bv >= 0, bv < views.count {
            let view = views[bv]
            guard let buf = try? buffer(view.buffer) else { return nil }
            let start = view.byteOffset ?? 0
            guard start >= 0, start + view.byteLength <= buf.count else { return nil }
            return buf.subdata(in: (buf.startIndex + start)..<(buf.startIndex + start + view.byteLength))
        }
        if let uri = img.uri {
            if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",") {
                return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
            }
            let name = (uri.removingPercentEncoding ?? uri).split(separator: "/").last.map(String.init) ?? uri
            return sidecars[name.lowercased()]
        }
        return nil
    }

    private func visit(_ index: Int, _ parent: simd_float4x4, depth: Int, parentID: UUID? = nil) throws {
        guard depth < 64, let nodes = root.nodes, index >= 0, index < nodes.count else { return }
        let node = nodes[index]
        let world = parent * localMatrix(node)
        guard visited.insert(index).inserted else { throw ImportError.invalid("Repeated scene node.") }
        let start = vertices.count, first = indices.count
        if let mesh = node.mesh { try appendMesh(mesh, world) }
        if first == indices.count && start < vertices.count {
            vertices.removeSubrange(start...)
            for j in extraUV.indices { extraUV[j].removeSubrange(start...) }
        }
        let origin = world.columns.3
        var item = SceneItem(name:node.name ?? "Part \(index+1)",parent:parentID,
                             vertices:start..<vertices.count, indices:first..<indices.count)
        item.origin = SIMD3(origin.x,origin.y,origin.z)
        let x = SIMD3(world.columns.0.x,world.columns.0.y,world.columns.0.z)
        let y = SIMD3(world.columns.1.x,world.columns.1.y,world.columns.1.z)
        let z = simd_cross(x,y)
        if simd_length_squared(z) > 1e-15 {
            let a = simd_normalize(x), c = simd_normalize(z)
            let basis = simd_float3x3(columns:(a,simd_cross(c,a),c))
            item.orientation = simd_quatf(basis).vector
            item.transform = ObjectTransform(basis,item.origin ?? .zero)
        }
        if let info = node.extras {
            metadata[item.id] = info
            item.sharedUV = info.sharedUV
            item.uvName = info.uvNames?.first
            item.collisionBox = info.collisionBox != nil
            item.attachmentName = info.attachment
        }
        objects.append(item)
        for child in node.children ?? [] { try visit(child, world, depth: depth + 1, parentID:item.id) }
    }

    private func localMatrix(_ node: GLTFNode) -> simd_float4x4 {
        if let m = node.matrix, m.count == 16 {
            return simd_float4x4(columns: (
                SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
        }
        var result = matrix_identity_float4x4
        if let t = node.translation, t.count == 3 {
            result.columns.3 = SIMD4(t[0], t[1], t[2], 1)
        }
        if let r = node.rotation, r.count == 4 {
            result = result * simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]))
        }
        if let s = node.scale, s.count == 3 {
            result = result * simd_float4x4(diagonal: SIMD4(s[0], s[1], s[2], 1))
        }
        return result
    }

    private func slot(for material: Int?) -> Int {
        let key = material ?? -1
        if let s = slotForMaterial[key] { return s }
        var name = "Default"
        if let mi = material {
            name = root.materials.flatMap { mi < $0.count ? $0[mi].name : nil } ?? "Material \(mi)"
        }
        names.append(name)
        imported.append(importedMaterial(material))
        slotForMaterial[key] = names.count - 1
        return names.count - 1
    }

    private func appendMesh(_ meshIndex: Int, _ world: simd_float4x4) throws {
        guard let meshes = root.meshes, meshIndex >= 0, meshIndex < meshes.count else { return }
        let m3 = simd_float3x3(SIMD3(world.columns.0.x, world.columns.0.y, world.columns.0.z),
                               SIMD3(world.columns.1.x, world.columns.1.y, world.columns.1.z),
                               SIMD3(world.columns.2.x, world.columns.2.y, world.columns.2.z))
        let normalMatrix = abs(m3.determinant) > 1e-12 ? m3.inverse.transpose : m3

        for prim in meshes[meshIndex].primitives {
            guard (prim.mode ?? 4) == 4, let posIndex = prim.attributes["POSITION"] else { continue }
            let pos = try floats(posIndex)
            guard pos.comps >= 3 else { continue }
            let count = pos.values.count / pos.comps
            let nor = try prim.attributes["NORMAL"].map { try floats($0) }
            let uv = try prim.attributes["TEXCOORD_0"].map { try floats($0) }
            if uv != nil { anyUV = true }

            let base = UInt32(vertices.count)
            for i in 0..<count {
                let p = SIMD3(pos.values[i * pos.comps], pos.values[i * pos.comps + 1], pos.values[i * pos.comps + 2])
                let wp = world * SIMD4(p, 1)
                var n = SIMD3<Float>.zero
                if let nor = nor, nor.comps >= 3, (i + 1) * nor.comps <= nor.values.count {
                    let raw = SIMD3(nor.values[i * nor.comps], nor.values[i * nor.comps + 1], nor.values[i * nor.comps + 2])
                    let t = normalMatrix * raw
                    n = simd_length_squared(t) > 1e-20 ? simd_normalize(t) : .zero
                }
                var tex = SIMD2<Float>.zero
                if let uv = uv, uv.comps >= 2, (i + 1) * uv.comps <= uv.values.count {
                    tex = SIMD2(uv.values[i * uv.comps], uv.values[i * uv.comps + 1])
                }
                vertices.append(Vertex(position: SIMD3(wp.x, wp.y, wp.z), normal: n, uv: tex))
            }

            var j = 0
            while j < 15, let accessor = prim.attributes["TEXCOORD_\(j+1)"] {
                let data = try floats(accessor)
                guard data.comps == 2, data.values.count == count*2 else { throw ImportError.invalid("Invalid UV map.") }
                if j == extraUV.count { extraUV.append(vertices.prefix(Int(base)).map(\.uv)) }
                for k in 0..<count { extraUV[j].append(UVPoint(data.values[2*k],data.values[2*k+1])) }
                j += 1
            }
            for missing in j..<extraUV.count {
                extraUV[missing].append(contentsOf:vertices.suffix(count).map(\.uv))
            }
            let s = slot(for: prim.material)
            let first = indices.count
            if let ia = prim.indices {
                let idx = try uints(ia)
                for i in idx where i >= UInt32(count) {
                    throw ImportError.invalid("A glTF index (\(i)) is out of range.")
                }
                indices.append(contentsOf: idx.map { $0 + base })
            } else {
                indices.append(contentsOf: (0..<UInt32(count)).map { $0 + base })
            }
            let countAdded = indices.count - first
            guard countAdded % 3 == 0 else { throw ImportError.invalid("Incomplete triangle.") }
            if countAdded > 0 { subs.append(Submesh(indexStart:first,indexCount:countAdded,materialIndex:s)) }
        }
    }

    // MARK: Accessors

    private func buffer(_ index: Int) throws -> Data {
        if let cached = bufferCache[index] { return cached }
        guard let buffers = root.buffers, index >= 0, index < buffers.count else {
            throw ImportError.invalid("A glTF buffer is missing.")
        }
        let b = buffers[index]
        var data: Data?
        if let uri = b.uri {
            if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",") {
                data = Data(base64Encoded: String(uri[uri.index(after: comma)...]))
            } else {
                let name = (uri.removingPercentEncoding ?? uri).split(separator: "/").last.map(String.init) ?? uri
                data = sidecars[name.lowercased()]
                if data == nil {
                    throw ImportError.invalid("This glTF needs \"\(name)\". Select it together with the .gltf file, or export as .glb.")
                }
            }
        } else {
            data = bin
        }
        guard let d = data else { throw ImportError.invalid("A glTF buffer could not be read.") }
        bufferCache[index] = d
        return d
    }

    private func componentCount(_ type: String) -> Int {
        switch type {
        case "SCALAR": return 1
        case "VEC2": return 2
        case "VEC3": return 3
        case "VEC4": return 4
        case "MAT4": return 16
        default: return 1
        }
    }

    private func componentSize(_ type: Int) -> Int {
        switch type {
        case 5120, 5121: return 1
        case 5122, 5123: return 2
        default: return 4
        }
    }

    private struct Layout {
        let data: Data
        let base: Int
        let stride: Int
        let count: Int
        let comps: Int
        let compSize: Int
        let componentType: Int
        let normalized: Bool
    }

    private func layout(_ index: Int) throws -> Layout? {
        guard let accessors = root.accessors, index >= 0, index < accessors.count else {
            throw ImportError.invalid("A glTF accessor is missing.")
        }
        let acc = accessors[index]
        let comps = componentCount(acc.type)
        let compSize = componentSize(acc.componentType)
        guard let bvIndex = acc.bufferView else { return nil }
        guard let views = root.bufferViews, bvIndex >= 0, bvIndex < views.count else {
            throw ImportError.invalid("A glTF buffer view is missing.")
        }
        let view = views[bvIndex]
        let data = try buffer(view.buffer)
        let stride = view.byteStride ?? comps * compSize
        let base = (view.byteOffset ?? 0) + (acc.byteOffset ?? 0)
        if acc.count > 0 {
            let end = base + stride * (acc.count - 1) + comps * compSize
            guard end <= data.count else { throw ImportError.invalid("glTF data runs past the end of its buffer.") }
        }
        return Layout(data: data, base: base, stride: stride, count: acc.count, comps: comps,
                      compSize: compSize, componentType: acc.componentType, normalized: acc.normalized ?? false)
    }

    private func floats(_ index: Int) throws -> (values: [Float], comps: Int) {
        guard let accessors = root.accessors, index >= 0, index < accessors.count else {
            throw ImportError.invalid("A glTF accessor is missing.")
        }
        guard let l = try layout(index) else {
            let acc = accessors[index]
            let comps = componentCount(acc.type)
            return ([Float](repeating: 0, count: acc.count * comps), comps)
        }
        var out = [Float]()
        out.reserveCapacity(l.count * l.comps)
        l.data.withUnsafeBytes { raw in
            for i in 0..<l.count {
                for c in 0..<l.comps {
                    let o = l.base + i * l.stride + c * l.compSize
                    switch l.componentType {
                    case 5126: out.append(raw.loadUnaligned(fromByteOffset: o, as: Float.self))
                    case 5121:
                        let v = Float(raw.load(fromByteOffset: o, as: UInt8.self))
                        out.append(l.normalized ? v / 255 : v)
                    case 5123:
                        let v = Float(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self))
                        out.append(l.normalized ? v / 65535 : v)
                    case 5120:
                        let v = Float(raw.load(fromByteOffset: o, as: Int8.self))
                        out.append(l.normalized ? max(v / 127, -1) : v)
                    case 5122:
                        let v = Float(raw.loadUnaligned(fromByteOffset: o, as: Int16.self))
                        out.append(l.normalized ? max(v / 32767, -1) : v)
                    case 5125: out.append(Float(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                    default: out.append(0)
                    }
                }
            }
        }
        return (out, l.comps)
    }

    private func uints(_ index: Int) throws -> [UInt32] {
        guard let l = try layout(index) else { return [] }
        var out = [UInt32]()
        out.reserveCapacity(l.count)
        l.data.withUnsafeBytes { raw in
            for i in 0..<l.count {
                let o = l.base + i * l.stride
                switch l.componentType {
                case 5121: out.append(UInt32(raw.load(fromByteOffset: o, as: UInt8.self)))
                case 5123: out.append(UInt32(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self)))
                default: out.append(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                }
            }
        }
        return out
    }
}
