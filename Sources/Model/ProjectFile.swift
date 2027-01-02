import Foundation
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// The .pxpaint project format:
///   "PXPT" | UInt32 version | UInt32 JSON length | JSON manifest | blobs...
/// Vertex and index data are zlib-compressed, pictures as in BlockCoding; the manifest
/// lists their offsets. Everything needed to keep painting is stored: the mesh, every
/// material's layer tree and fill values, and the brush settings.
enum ProjectFile {
    static let magic: [UInt8] = Array("PXPT".utf8)
    static let version: UInt32 = 9
    /// For projects with 16-bit images. Apps that only know version 9 say so instead of calling the file damaged.
    static let deepVersion: UInt32 = 10

    enum LoadError: LocalizedError {
        case notAProject, newerVersion, damaged(String)
        var errorDescription: String? {
            switch self {
            case .notAProject: return "That file isn't a PixelPaint project."
            case .newerVersion: return "This project was saved by a newer version of PixelPaint."
            case .damaged(let what): return "The project file is damaged (\(what))."
            }
        }
    }

    // MARK: Manifest

    struct BlobInfo: Codable {
        var offset: Int
        var length: Int
        /// Or one of the marks below.
        var rawLength: Int

        /// Stored as it is, when compressing wouldn't make it smaller.
        static let plain = -1
        /// A picture in blocks. Before version 9 they were compressed as a whole.
        static let blocks = -2
        /// A picture whose blocks are in the autosave's other file.
        static let elsewhere = -3
    }

    struct SourceRec: Codable {
        let width: Int
        let height: Int
        let blob: Int
        let mapping: TextureMapping?
    }

    struct LayerRec: Codable {
        var id: UUID
        var name: String
        var isGroup: Bool
        var children: [LayerRec]
        var images: [String: Int]
        var mask: Int?
        var visible: Bool
        var opacity: Float
        /// Version 1 only: one blend for the whole layer (legacy numbering).
        var blend: Int?
        /// Version 2: non-default per-channel blends, keyed by channel name.
        var channelBlend: [String: ChannelBlend]?
        var lockAlpha: Bool
        var enabledChannels: [String]
        var isExpanded: Bool
        var fill: BrushMaterial?
        var adjustment: Adjustment?
        /// Version 3: the node graph of a node layer.
        var nodeGraph: NodeGraph?
        /// Full layer lock (optional: older files load unlocked).
        var locked: Bool? = nil
        var mapping: TextureMapping? = nil
        var mappingSource: [String: Int]? = nil
        var sources: [String: SourceRec]? = nil
        var generatedMask: Int? = nil
        var maskCorrections: Int? = nil
        var maskInverted: Bool? = nil
        var processed: [String: Int]? = nil
        var processedMask: Int? = nil
        /// Only for what baking made.
        var bake: BakeRecord? = nil
        var bakedMap: BakedMap? = nil
    }

    struct MaterialRec: Codable {
        var name: String
        var width: Int
        var height: Int
        var fill: [String: [Float]]
        var normalStrength: Float
        var emissiveStrength: Float
        var layers: [LayerRec]
        var activeLayerID: UUID?
        var editingMask: Bool
        var layerCounter: Int
        var groupCounter: Int
        /// Only for a material with a shader of its own.
        var shader: ShaderGraph? = nil
        /// Only for the Smooth texture style.
        var smooth: Bool? = nil
        /// Only for Height and Normal with 16 bits.
        var deep: Bool? = nil
    }

    struct SubmeshRec: Codable {
        var start: Int
        var count: Int
        var material: Int
    }

    struct Settings: Codable {
        var brush: BrushMaterial
        var brushSize: Int
        /// Older projects had one size for both.
        var eraserSize: Int? = nil
        var roundBrush: Bool
        var pressureMode: String
        var activeMaterial: Int
        var viewMode: Int
        var dynamics: BrushDynamics? = nil
        /// What sizes are shown in. Older projects show meters.
        var unit: String? = nil
    }

    struct Manifest: Codable {
        var modelName: String
        var vertexCount: Int
        var vertexBlob: Int   // 8 floats per vertex: position, normal, uv
        var indexBlob: Int
        var quads: [SIMD2<Int>]?
        var objects: [SceneItem]?
        var submeshes: [SubmeshRec]
        var materialNames: [String]
        var hasUVs: Bool
        var materials: [MaterialRec]
        var settings: Settings
        var blobs: [BlobInfo]
        /// World-space direction toward the light (optional: older files have none).
        var lightDir: [Float]?
        /// The floating picture to work from, if there is one.
        var reference: ReferencePicture.Record?
        /// Objects folded in the hierarchy.
        var collapsed: [UUID]?
        var postProcess: ShaderGraph?
        /// Only in the autosave: which project file the session belongs to.
        var session: SessionRec?
        /// Only in the autosave: the file with the blocks of its pictures.
        var blockFile: String?
    }

    struct SessionRec: Codable, Equatable {
        /// Its entry among the recent projects.
        var project: UUID?
        var unsaved: Bool
    }

    // MARK: Snapshot (taken on the main thread; encoding can then run anywhere)

    struct Snapshot {
        var manifest: Manifest
        var blobs: [Blob]
    }

    /// Nothing here is a copy: what's changed later is copied then.
    enum Blob {
        case data(Data)
        case vertices([Vertex])
        case indices([UInt32])
        case picture(Picture)
    }

    struct Picture {
        let id: UInt64
        let width: Int
        let height: Int
        let store: BlockStore

        init(_ image: PixelImage) {
            id = image.id
            width = image.width
            height = image.height
            store = image.store
        }
    }

    static func snapshot(_ doc: PaintDocument, preset: LayerNode? = nil, presetSize: Int? = nil) -> Snapshot {
        var blobs: [Blob] = []
        func add(_ d: Blob) -> Int {
            blobs.append(d)
            return blobs.count - 1
        }
        // Copies that are still the same are written once.
        var stores: [ObjectIdentifier: Int] = [:]
        func addImage(_ img: PixelImage) -> Int {
            let key = ObjectIdentifier(img.store)
            if let i = stores[key] { return i }
            let i = add(.picture(Picture(img)))
            stores[key] = i
            return i
        }
        func rec(_ n: LayerNode) -> LayerRec {
            LayerRec(id: n.id, name: n.name, isGroup: n.isGroup, children: n.children.map(rec),
                     images: Dictionary(uniqueKeysWithValues: n.images.map { ($0.key.rawValue, addImage($0.value)) }),
                     mask: n.mask.map(addImage), visible: n.visible, opacity: n.opacity, blend: nil,
                     channelBlend: n.channelBlend.isEmpty ? nil : Dictionary(uniqueKeysWithValues: n.channelBlend.filter { !$0.value.isDefault }.map { ($0.key.rawValue, $0.value) }),
                     lockAlpha: n.lockAlpha, enabledChannels: n.enabledChannels.map(\.rawValue).sorted(),
                     isExpanded: n.isExpanded, fill: n.fillMaterial, adjustment: n.adjustment,
                     nodeGraph: n.nodeGraph, locked: n.locked ? true : nil,
                     mapping: n.mappingSource == nil && n.sources.isEmpty ? nil : n.mapping,
                     mappingSource: n.mappingSource.map { source in
                         Dictionary(uniqueKeysWithValues: source.map { ($0.key.rawValue, addImage($0.value)) })
                     }, sources: n.sources.isEmpty ? nil : Dictionary(uniqueKeysWithValues: n.sources.map { ch, image in
                         (ch.rawValue, SourceRec(width: image.width, height: image.height, blob: addImage(image),
                                                mapping: n.overrides[ch]))
                     }), generatedMask: n.procedural.map { addImage($0.generated) },
                     maskCorrections: n.procedural.map { addImage($0.corrections) },
                     maskInverted: n.procedural?.inverted,
                     processed: n.processed.isEmpty ? nil : Dictionary(uniqueKeysWithValues: n.processed.map {
                         ($0.key.rawValue, addImage($0.value))
                     }), processedMask: n.processedMask.map(addImage), bake: n.bake, bakedMap: n.bakedMap)
        }

        var mesh = preset == nil ? doc.mesh : MeshData.sampleCube()
        if preset == nil {
            doc.currentEditor?.saveWorkspace()
            for i in mesh.objects.indices {
                let id = mesh.objects[i].id
                mesh.objects[i].components = doc.session.memory[id]
            }
        }
        let vb = add(.vertices(mesh.vertices))
        let ib = add(.indices(mesh.indices))

        let mats = (preset == nil ? doc.materials : [doc.activeMaterialObject]).map { m in
            MaterialRec(name: m.name, width: presetSize ?? m.width, height: presetSize ?? m.height,
                        fill: Dictionary(uniqueKeysWithValues: m.fill.map { ($0.key.rawValue, [$0.value.x, $0.value.y, $0.value.z, $0.value.w]) }),
                        normalStrength: m.normalStrength, emissiveStrength: m.emissiveStrength,
                        layers: preset.map { [rec($0)] } ?? m.layers.map(rec), activeLayerID: preset?.id ?? m.activeLayerID, editingMask: m.editingMask,
                        layerCounter: m.layerCounter, groupCounter: m.groupCounter,
                        shader: preset == nil ? m.shader : nil, smooth: m.smooth ? true : nil,
                        deep: m.deep ? true : nil)
        }
        let settings = Settings(brush: preset == nil ? doc.brush : BrushMaterial(name: "Custom"), brushSize: doc.paintSize, eraserSize: doc.eraserSize, roundBrush: doc.brushShape == .round,
                                pressureMode: doc.pressureMode.rawValue, activeMaterial: preset == nil ? doc.activeMaterial : 0,
                                viewMode: doc.viewMode.rawValue, dynamics: preset == nil ? doc.dynamics : nil,
                                unit: preset == nil ? doc.unit.rawValue : nil)
        let picture = preset == nil ? doc.reference.map {
            ReferencePicture.Record(blob: add(.data($0.data)), place: $0.place, shown: doc.referenceShown)
        } : nil
        let closed = preset == nil ? mesh.objects.map(\.id).filter(doc.collapsedObjects.contains) : []
        let manifest = Manifest(modelName: preset?.name ?? doc.modelName, vertexCount: mesh.vertices.count, vertexBlob: vb,
                                indexBlob: ib, quads: mesh.quads.isEmpty ? nil : mesh.quads, objects: mesh.objects.isEmpty ? nil : mesh.objects,
                                submeshes: mesh.submeshes.map { SubmeshRec(start: $0.indexStart, count: $0.indexCount, material: $0.materialIndex) },
                                materialNames: mesh.materialNames, hasUVs: mesh.hasUVs, materials: mats,
                                settings: settings, blobs: [],
                                lightDir: [doc.lightDirection.x, doc.lightDirection.y, doc.lightDirection.z], reference: picture,
                                collapsed: closed.isEmpty ? nil : closed, postProcess: preset == nil ? doc.postProcess : nil)
        return Snapshot(manifest: manifest, blobs: blobs)
    }

    // MARK: Encode / decode

    /// `log`: the autosave's file for the blocks of pictures.
    static func encode(_ snap: Snapshot, log: BlockLog? = nil) throws -> Data {
        var manifest = snap.manifest
        var body = Data()
        func put(_ data: Data, _ kind: Int) {
            manifest.blobs.append(BlobInfo(offset: body.count, length: data.count, rawLength: kind))
            body.append(data)
        }
        func pack(_ raw: Data) {
            if let packed = try? (raw as NSData).compressed(using: .zlib) as Data, packed.count < raw.count { put(packed, raw.count) }
            else { put(raw, BlobInfo.plain) }
        }
        var places: [[BlockLog.Place]] = []
        if let log {
            places = try log.write(snap.blobs.compactMap { if case .picture(let p) = $0 { return p } else { return nil } })
            manifest.blockFile = log.name
        }
        var pictures = 0
        for blob in snap.blobs {
            switch blob {
            case .data(let data): pack(data)
            case .vertices(let vertices):
                var floats: [Float] = []
                floats.reserveCapacity(vertices.count * 8)
                for v in vertices {
                    floats.append(v.position.x)
                    floats.append(v.position.y)
                    floats.append(v.position.z)
                    floats.append(v.normal.x)
                    floats.append(v.normal.y)
                    floats.append(v.normal.z)
                    floats.append(v.uv.x)
                    floats.append(v.uv.y)
                }
                pack(floats.withUnsafeBytes { Data($0) })
            case .indices(let indices): pack(indices.withUnsafeBytes { Data($0) })
            case .picture(let p):
                guard log != nil else {
                    put(BlockCoding.encode(width: p.width, height: p.height, p.store), BlobInfo.blocks)
                    continue
                }
                var data = BlockCoding.head(width: p.width, height: p.height, p.store)
                for place in places[pictures] { BlockCoding.append(&data, place.length) }
                for place in places[pictures] {
                    BlockCoding.append(&data, UInt32(truncatingIfNeeded: place.offset))
                    BlockCoding.append(&data, UInt32(place.offset >> 32))
                }
                put(data, BlobInfo.elsewhere)
                pictures += 1
            }
        }
        let json = try JSONEncoder().encode(manifest)
        var out = Data(magic)
        let deep = snap.blobs.contains { if case .picture(let p) = $0 { return p.store.kind.isDeep } else { return false } }
        appendU32(&out, deep ? deepVersion : version)
        appendU32(&out, UInt32(json.count))
        out.append(json)
        out.append(body)
        return out
    }

    /// Per-channel blends for a stored layer. Version 1 files had one legacy blend for the
    /// whole layer; it becomes the same mode on every channel.
    static func resolveBlend(_ rec: LayerRec, fileVersion: UInt32) -> [Channel: ChannelBlend] {
        if let cb = rec.channelBlend {
            var out: [Channel: ChannelBlend] = [:]
            for (k, v) in cb {
                if let ch = Channel(rawValue: k), !v.isDefault { out[ch] = v }
            }
            return out
        }
        guard fileVersion < 2, let legacy = rec.blend else { return [:] }
        let mode = BlendMode.fromLegacy(legacy)
        guard mode != .normal else { return [:] }
        return Dictionary(uniqueKeysWithValues: Channel.allCases.map { ($0, ChannelBlend(mode: mode)) })
    }

    struct Decoded {
        var mesh: MeshData
        var materials: [PaintMaterial]
        var settings: Settings
        var modelName: String
        var lightDirection = SunGizmo.defaultDirection
        var reference: ReferencePicture?
        var referenceShown = false
        var collapsed = Set<UUID>()
        var postProcess: ShaderGraph?
        var session: SessionRec?
    }

    /// `folder`: where the autosave's other file is.
    static func decode(_ whole: Data, folder: URL? = nil) throws -> Decoded {
        // Counted from 0, also if it's part of something else. Nothing is copied.
        let bytes = whole.startIndex == 0 ? whole : Data(whole)
        guard bytes.count >= 12, Array(bytes[0..<4]) == magic else { throw LoadError.notAProject }
        let ver = readU32(bytes, 4)
        guard ver <= deepVersion else { throw LoadError.newerVersion }
        let jsonLen = Int(readU32(bytes, 8))
        guard 12 + jsonLen <= bytes.count else { throw LoadError.damaged("header") }
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: bytes.subdata(in: 12..<(12 + jsonLen)))
        } catch {
            throw LoadError.damaged("manifest")
        }
        let bodyStart = 12 + jsonLen

        var others: Data?
        if let name = manifest.blockFile {
            guard let folder, name == (name as NSString).lastPathComponent,
                  let file = try? Data(contentsOf: folder.appendingPathComponent(name), options: .alwaysMapped) else {
                throw LoadError.damaged("missing data")
            }
            others = file
        }

        func blob(_ i: Int) throws -> Data {
            guard i >= 0, i < manifest.blobs.count else { throw LoadError.damaged("missing data") }
            let b = manifest.blobs[i]
            guard b.offset >= 0, b.offset <= bytes.count - bodyStart, b.length >= 0,
                  b.length <= bytes.count - bodyStart - b.offset else { throw LoadError.damaged("truncated") }
            let s = bodyStart + b.offset
            let stored = bytes[s..<(s + b.length)]
            // A small piece isn't worth keeping the whole file for.
            if b.rawLength < 0 { return b.rawLength == BlobInfo.plain ? Data(stored) : stored }
            guard let raw = try? (stored as NSData).decompressed(using: .zlib) as Data, raw.count == b.rawLength else {
                throw LoadError.damaged("pixel data")
            }
            return raw
        }

        func picture(_ i: Int, _ width: Int, _ height: Int, gray: Bool) throws -> PixelImage {
            let d = try blob(i), kind = manifest.blobs[i].rawLength
            if kind == BlobInfo.blocks { return try BlockCoding.decode(d, width: width, height: height) }
            if kind == BlobInfo.elsewhere {
                guard let others else { throw LoadError.damaged("missing data") }
                return try BlockCoding.decode(d, elsewhere: others, width: width, height: height)
            }
            guard d.count == width * height * 4 else { throw LoadError.damaged("layer pixels") }
            let image = PixelImage(width: width, height: height, gray: gray)
            image.pixels = [UInt8](d)
            return image
        }

        // Mesh
        let vdata = try blob(manifest.vertexBlob)
        guard vdata.count % 32 == 0, vdata.count / 32 == manifest.vertexCount else { throw LoadError.damaged("vertices") }
        var vertices: [Vertex] = []
        vertices.reserveCapacity(manifest.vertexCount)
        vdata.withUnsafeBytes { raw in
            func f(_ k: Int) -> Float { raw.loadUnaligned(fromByteOffset: k * 4, as: Float.self) }
            for i in 0..<manifest.vertexCount {
                let o = i * 8
                let position = SIMD3(f(o), f(o + 1), f(o + 2)), normal = SIMD3(f(o + 3), f(o + 4), f(o + 5))
                vertices.append(Vertex(position: position, normal: normal, uv: SIMD2(f(o + 6), f(o + 7))))
            }
        }
        let idata = try blob(manifest.indexBlob)
        let indices: [UInt32] = idata.withUnsafeBytes { raw in
            (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
        }
        guard indices.allSatisfy({ Int($0) < vertices.count }) else { throw LoadError.damaged("indices") }
        var mesh = MeshData()
        mesh.vertices = vertices
        mesh.indices = indices
        mesh.submeshes = manifest.submeshes.map { Submesh(indexStart: $0.start, indexCount: $0.count, materialIndex: $0.material) }
        guard mesh.submeshes.allSatisfy({ $0.indexStart >= 0 && $0.indexCount >= 0 && $0.indexStart <= indices.count - $0.indexCount }) else {
            throw LoadError.damaged("submeshes")
        }
        mesh.quads = manifest.quads ?? []
        guard mesh.validQuads() else { throw LoadError.damaged("quad faces") }
        if let items = manifest.objects {
            mesh.objects = items
            guard mesh.validScene() else { throw LoadError.damaged("object hierarchy") }
        }
        mesh.materialNames = manifest.materialNames
        mesh.hasUVs = manifest.hasUVs

        // Materials
        var materials: [PaintMaterial] = []
        for mr in manifest.materials {
            guard mr.width > 0, mr.height > 0, mr.width <= 4096, mr.height <= 4096 else {
                throw LoadError.damaged("texture size")
            }
            var cache: [Int: PixelImage] = [:]
            // What was written once can be several images, which change on their own.
            func image(_ i: Int, gray: Bool = true) throws -> PixelImage {
                if let c = cache[i] { return c.copy() }
                let img = try picture(i, mr.width, mr.height, gray: gray)
                cache[i] = img
                return img
            }
            func node(_ r: LayerRec) throws -> LayerNode {
                var imgs: [Channel: PixelImage] = [:]
                for (k, v) in r.images {
                    if let ch = Channel(rawValue: k) { imgs[ch] = try image(v, gray: ch.isGray) }
                }
                var n = LayerNode(id: r.id, name: r.name, isGroup: r.isGroup, children: try r.children.map(node),
                                  images: imgs, mask: try r.mask.map { try image($0) }, visible: r.visible,
                                  opacity: r.opacity, channelBlend: resolveBlend(r, fileVersion: ver),
                                  lockAlpha: r.lockAlpha, locked: r.locked ?? false,
                                  enabledChannels: Set(r.enabledChannels.compactMap(Channel.init(rawValue:))),
                                  isExpanded: r.isExpanded)
                n.fillMaterial = r.fill
                n.adjustment = r.adjustment
                n.nodeGraph = r.nodeGraph
                n.bake = r.bake
                n.bakedMap = r.bakedMap
                if ver < 8 { n.addNormalChannel() }
                if n.hasPaintSource {
                    for (key, index) in r.processed ?? [:] {
                        if let ch = Channel(rawValue: key) { n.processed[ch] = try image(index, gray: ch.isGray) }
                    }
                    n.processedMask = try r.processedMask.map { try image($0) }
                }
                if let index = r.generatedMask {
                    guard let corrections = r.maskCorrections, n.mask != nil, n.nodeGraph != nil, !n.isGroup else {
                        throw LoadError.damaged("procedural mask")
                    }
                    n.procedural = try ProceduralMask(generated: image(index), corrections: image(corrections),
                                                      inverted: r.maskInverted ?? false)
                }
                for (key, record) in r.sources ?? [:] {
                    guard let ch = Channel(rawValue: key), imgs[ch] != nil,
                          (1...8192).contains(record.width), (1...8192).contains(record.height) else {
                        throw LoadError.damaged("texture source")
                    }
                    n.sources[ch] = try picture(record.blob, record.width, record.height, gray: ch.isGray)
                    n.overrides[ch] = record.mapping
                    n.mapping = r.mapping ?? TextureMapping()
                }
                if let mapping = r.mapping, let source = r.mappingSource, n.canMapTexture {
                    var originals: [Channel: PixelImage] = [:]
                    for ch in imgs.keys {
                        guard let index = source[ch.rawValue] else { throw LoadError.damaged("mapping source") }
                        originals[ch] = try image(index, gray: ch.isGray)
                    }
                    n.mappingSource = originals
                    n.mapping = mapping
                }
                return n
            }
            let m = PaintMaterial(name: mr.name, width: mr.width, height: mr.height)
            m.layers = try mr.layers.map(node)
            m.activeLayerID = mr.activeLayerID
            m.editingMask = mr.editingMask
            m.layerCounter = mr.layerCounter
            m.groupCounter = mr.groupCounter
            m.normalStrength = mr.normalStrength
            m.emissiveStrength = mr.emissiveStrength
            m.shader = mr.shader
            m.smooth = mr.smooth == true
            m.deep = mr.deep == true
            for (k, v) in mr.fill where v.count == 4 {
                if let ch = Channel(rawValue: k) { m.fill[ch] = SIMD4(v[0], v[1], v[2], v[3]) }
            }
            materials.append(m)
        }
        // A picture that can't be read is no reason to lose the project.
        let reference = manifest.reference.flatMap { record in
            (try? blob(record.blob)).flatMap { ReferencePicture(data: $0, place: record.place) }
        }
        return Decoded(mesh: mesh, materials: materials, settings: manifest.settings, modelName: manifest.modelName,
                       lightDirection: SunGizmo.direction(saved: manifest.lightDir), reference: reference,
                       referenceShown: reference != nil && manifest.reference?.shown == true,
                       collapsed: Set(manifest.collapsed ?? []), postProcess: manifest.postProcess, session: manifest.session)
    }

    private static func appendU32(_ d: inout Data, _ v: UInt32) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }

    private static func readU32(_ b: Data, _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
}

// MARK: - Autosave

/// Writes the open project to the app's private storage a few seconds after each change,
/// and when the app goes to the background. On launch, the last autosave is reopened.
final class AutosaveStore {
    static let shared = AutosaveStore()
    private let queue = DispatchQueue(label: "autosave", qos: .utility)
    private var writing = false
    private var pending: ProjectFile.Snapshot?
    let folder: URL
    private let log: BlockLog

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Autosave", isDirectory: true)) {
        self.folder = folder
        log = BlockLog(folder: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    var url: URL { folder.appendingPathComponent("autosave.pxpaint") }

    /// Queues a write. If one is running, only the newest snapshot is written after it.
    func save(_ snap: ProjectFile.Snapshot) {
        queue.async {
            self.pending = snap
            guard !self.writing else { return }
            self.writing = true
            while let next = self.pending {
                self.pending = nil
                let started = CACurrentMediaTime()
                defer { Timing.add("Autosave, in the background", CACurrentMediaTime() - started) }
                self.write(next)
            }
            self.writing = false
        }
    }

    /// The blocks are in their file before what says where they are replaces the one from last time.
    private func write(_ snap: ProjectFile.Snapshot) {
        guard let data = try? ProjectFile.encode(snap, log: log), (try? data.write(to: url, options: .atomic)) != nil else { return }
        if cleared { log.settled() } else { log.sweep() }
        cleared = true
    }

    private var cleared = false

    /// Waits for what `save` was given last.
    func finish() { queue.sync {} }

    func load() -> ProjectFile.Decoded? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? ProjectFile.decode(data, folder: folder)
    }
}

// MARK: - Files app documents

extension UTType {
    static let pixelPaintProject = UTType(filenameExtension: "pxpaint", conformingTo: .data) ?? .data
}

/// A project file handed to SwiftUI's file exporter.
struct ProjectDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pixelPaintProject, .data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let d = configuration.file.regularFileContents else { throw ProjectFile.LoadError.notAProject }
        data = d
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// A folder of exported files handed to SwiftUI's file exporter.
struct FolderDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.folder] }
    var wrapper: FileWrapper

    init(wrapper: FileWrapper) {
        self.wrapper = wrapper
    }

    init(configuration: ReadConfiguration) throws {
        wrapper = configuration.file
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        wrapper
    }
}

extension ProjectFile {
    static func overwrite(_ data:Data,at url:URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordination:NSError?
        var failure:Error?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&coordination) { destination in
            do { try data.write(to:destination,options:.atomic) }
            catch { failure = error }
        }
        if let error = coordination { throw error }
        if let failure { throw failure }
    }
}
