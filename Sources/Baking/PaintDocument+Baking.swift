import Foundation
import Metal
import Observation
import simd

/// One bake, from the button to the layer.
@Observable final class BakeWork {
    let layer: UUID
    let preview: Bool
    fileprivate(set) var progress = 0.0
    fileprivate let baker: MapBaker

    fileprivate init(layer: UUID, preview: Bool, baker: MapBaker) {
        self.layer = layer
        self.preview = preview
        self.baker = baker
    }
}

struct BakeView {
    let layer: UUID
    let picture: PixelImage
    /// The share of the texture where nothing was found.
    let missed: Double
}

struct BakeFile {
    let name: String
    let mesh: MeshData
}

extension PaintDocument {
    static let bakedName = "Baked maps"

    /// Adds the group that baked maps go in, below everything else, or goes back to the one there is.
    func addBakedMaps() {
        let m = activeMaterialObject
        if let old = m.layers.firstBake {
            selectLayer(old.id)
            return
        }
        editLayers { m in
            var group = LayerNode.group(name: Self.bakedName, children: [])
            group.bake = BakeRecord(settings: .starting(smooth: m.smooth))
            group.channelBlend = [.ao: ChannelBlend(mode: .multiply)]
            m.layers.append(group)
            m.activeLayerID = group.id
            m.editingMask = false
        }
    }

    func setBake(_ id: UUID, _ change: (inout BakeSettings) -> Void) {
        guard !refusedByLock(id), var record = activeMaterialObject.layers.find(id)?.bake else { return }
        let before = record
        change(&record.settings)
        guard record != before else { return }
        activeMaterialObject.layers.update(id) { $0.bake = record }
        markEdited()
        noteChange()
    }

    /// Everything a bake needs. Throws what to tell people.
    func bakeJob(_ id: UUID, preview: Bool = false) throws -> MapBaker.Job {
        let m = activeMaterialObject
        guard let settings = m.layers.find(id)?.bake?.settings else { throw BakeError.gone }
        var job = MapBaker.Job(mesh: paintMesh, material: activeMaterial, width: m.width, height: m.height, settings: settings)
        job.deep = m.deep
        job.preview = preview
        switch settings.source {
        case .itself: break
        case .object(let object):
            guard let i = job.mesh.objects.firstIndex(where: { $0.id == object }) else { throw BakeError.noObject }
            job.denseObjects = job.mesh.branch([i])
            guard job.denseObjects.contains(where: { !job.mesh.objects[$0].indices.isEmpty }) else { throw BakeError.noObject }
        case .file(let name):
            guard let file = bakeFile, file.name == name else { throw BakeError.noFile(name) }
            job.dense = file.mesh
            job.denseObjects = Set(file.mesh.objects.indices)
        }
        guard !MapBaker.painted(job).isEmpty else { throw BakeError.unused }
        if preview {
            // Enough to see gaps, and quick enough to follow a slider.
            let down = max(1, Float(max(m.width, m.height)) / 512)
            job.width = max(1, Int(Float(m.width) / down))
            job.height = max(1, Int(Float(m.height) / down))
        }
        return job
    }

    func startBake(_ id: UUID, preview: Bool = false) {
        guard !refusedByLock(id), !preview || baking?.preview != false else { return }
        let job: MapBaker.Job
        do { job = try bakeJob(id, preview: preview) } catch {
            flash(error.localizedDescription)
            return
        }
        guard preview || !job.settings.made.isEmpty else { flash("Turn on a map to bake."); return }
        stopBaking()
        let m = activeMaterialObject, work = BakeWork(layer: id, preview: preview, baker: MapBaker(job))
        baking = work
        work.baker.progress = { [weak work] now in
            DispatchQueue.main.async { if let work { work.progress = max(work.progress, now) } }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = work.baker.run()
            let stamps = preview || result == nil ? nil : MapBaker.stamps(job)
            DispatchQueue.main.async { self?.finish(work, result, stamps, m) }
        }
    }

    func stopBaking() {
        baking?.baker.stop()
        baking = nil
    }

    private func finish(_ work: BakeWork, _ result: MapBaker.Result?, _ stamps: (model: UInt64, dense: UInt64?)?, _ m: PaintMaterial) {
        guard baking === work else { return }
        // A layer can't change in the middle of a stroke.
        if strokeInProgress {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.finish(work, result, stamps, m) }
            return
        }
        baking = nil
        guard let result, m === materials[safe: activeMaterial], m.layers.find(work.layer) != nil else {
            if result != nil { flash("Baking stopped: its layer or material isn't open any more.") }
            return
        }
        let missed = result.covered == 0 ? 0 : Double(result.missed) / Double(result.covered)
        if let bytes = result.preview {
            let picture = PixelImage(width: result.width, height: result.height)
            picture.replacePixels(bytes)
            bakeView = BakeView(layer: work.layer, picture: picture, missed: missed)
            requestRedraw()
            return
        }
        guard m.width == result.width, m.height == result.height else {
            flash("The texture size changed while baking. Bake again.")
            return
        }
        bakeView = nil
        takeBake(result, layer: work.layer, stamps: stamps)
        // The model may have changed while this was under way.
        Task { @MainActor in await self.checkBakes(after: 0) }
        flash(missed > 0.001 ? "Baked. Nothing was found for \(Self.share(missed)) of the texture." : "Maps baked.")
    }

    static func share(_ part: Double) -> String { part < 0.01 ? "under 1%" : "\(Int((part * 100).rounded()))%" }

    /// Puts baked maps in their layers. Layers from an earlier bake keep their settings, and what reads them keeps working.
    func takeBake(_ result: MapBaker.Result, layer id: UUID, stamps: (model: UInt64, dense: UInt64?)?) {
        editLayers { m in
            m.layers.update(id) { group in
                group.bake?.model = stamps?.model
                group.bake?.dense = stamps?.dense
                group.children.removeAll { child in child.bakedMap.map { result.maps[$0] == nil } ?? false }
                for map in BakedMap.allCases {
                    guard let bytes = result.maps[map] else { continue }
                    let picture = PixelImage(width: result.width, height: result.height, gray: map.channel.isGray,
                                             deep: bytes.count == result.width * result.height * 8)
                    picture.replacePixels(bytes)
                    if let k = group.children.firstIndex(where: { $0.bakedMap == map }) {
                        group.children[k].images[map.channel] = picture
                        continue
                    }
                    var child = LayerNode(id: UUID(), name: map.label, isGroup: false, images: [map.channel: picture])
                    child.bakedMap = map
                    child.enabledChannels = [map.channel]
                    // Curvature and colors are for other layers to read. Height bends the light too, so with
                    // a normal map the same detail would show twice.
                    child.visible = map == .normal || map == .ao || (map == .height && result.maps[.normal] == nil)
                    group.children.append(child)
                }
            }
        }
    }

    /// Opens a model only to bake from it.
    func openBakeFile(_ urls: [URL], layer id: UUID) {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Result { try ModelImporter.load(urls: urls) }
            DispatchQueue.main.async {
                self.isLoading = false
                switch loaded {
                case .success(let (model, name)):
                    var mesh = model
                    mesh.ensureScene(name)
                    mesh.imported = []
                    self.bakeFile = BakeFile(name: name, mesh: mesh)
                    self.setBake(id) { $0.source = .file(name) }
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// The preview, while its layer is the one that's selected.
    func bakeViewTexture(material: Int) -> MTLTexture? {
        guard let view = bakeView, material == activeMaterial, materials[safe: material]?.activeLayerID == view.layer else { return nil }
        return view.picture.gpuTexture()
    }

    /// Finds the baked layers of the active material that no longer fit the model.
    /// `after`: seconds to wait first, so a drag isn't measured at every step.
    @MainActor func checkBakes(after delay: Double = 0.5) async {
        if delay > 0 {
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { return }
        }
        let layers = materials.isEmpty ? [] : activeMaterialObject.layers.allBakes.filter { $0.bake?.model != nil }
        guard !layers.isEmpty else {
            if !outdatedBakes.isEmpty { outdatedBakes = [] }
            return
        }
        let m = activeMaterialObject, jobs = layers.map { layer -> (UUID, BakeRecord, MapBaker.Job) in
            let record = layer.bake!
            // Without its dense object or file, the painted model can still be checked.
            var job = MapBaker.Job(mesh: paintMesh, material: activeMaterial, width: m.width, height: m.height, settings: record.settings)
            if case .object(let object) = record.settings.source, let i = job.mesh.objects.firstIndex(where: { $0.id == object }) {
                job.denseObjects = job.mesh.branch([i])
            }
            return (layer.id, record, job)
        }
        let old = await Task.detached(priority: .utility) { () -> Set<UUID> in
            var out = Set<UUID>()
            for (id, record, job) in jobs {
                let now = MapBaker.stamps(job)
                if now.model != record.model || (now.dense != nil && now.dense != record.dense) { out.insert(id) }
            }
            return out
        }.value
        guard !Task.isCancelled, m === materials[safe: activeMaterial], old != outdatedBakes else { return }
        outdatedBakes = old
    }
}

enum BakeError: LocalizedError {
    case gone, noObject, noFile(String), unused

    var errorDescription: String? {
        switch self {
        case .gone: return "Select the baked maps first."
        case .noObject: return "Choose the object to bake from."
        case .noFile(let name): return name.isEmpty ? "Choose a file to bake from." : "Choose \(name) again. The project only keeps its name."
        case .unused: return "No object uses this material, apart from the one to bake from."
        }
    }
}

extension Array where Element == LayerNode {
    var allBakes: [LayerNode] { flatMap { ($0.bake != nil ? [$0] : []) + $0.children.allBakes } }
    var firstBake: LayerNode? { allBakes.first }
}
