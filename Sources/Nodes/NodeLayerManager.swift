import CoreGraphics
import Foundation
import Metal
import simd
import UIKit

/// Which node layers need re-evaluating, in what order, and when. Pure Swift (no GPU), so
/// the rules are testable; `NodeLayerManager` drives it.
struct NodeSchedule {
    /// What to re-run in one node layer.
    struct Dirt: Equatable {
        /// Every node (new evaluator, model maps or texture size changed).
        var full = false
        /// Something the graph reads changed: re-run its Layer input, Anchor and Everything below nodes.
        var inputs = false
        /// Nodes edited in the graph (the evaluator also finds param changes on its own).
        var nodes: Set<UUID> = []

        mutating func merge(_ other: Dirt) {
            full = full || other.full
            inputs = inputs || other.inputs
            nodes.formUnion(other.nodes)
        }

        /// The node ids to hand the evaluator as dirty: flattened ids (nodes inside groups
        /// as the evaluator sees them), plus top-level ids when everything is dirty.
        func dirtyNodes(in graph: NodeGraph) -> Set<UUID> {
            if full { return Set(graph.nodes.map { $0.id } + graph.flattenedNodes().map { $0.id }) }
            var out = nodes
            if inputs {
                for n in graph.flattenedNodes() where [.layerInput, .anchorInput, .everythingBelow].contains(n.kind) {
                    out.insert(n.id)
                }
            }
            return out
        }
    }

    /// Per material: node layer id -> what it needs.
    private(set) var dirty: [Int: [UUID: Dirt]] = [:]

    mutating func mark(material: Int, layer: UUID, _ d: Dirt) {
        dirty[material, default: [:]][layer, default: Dirt()].merge(d)
    }

    mutating func markGraphChanged(material: Int, layer: UUID, nodes: Set<UUID>) {
        mark(material: material, layer: layer, Dirt(nodes: nodes))
    }

    /// Every node layer that reads a changed layer, directly or through other node layers
    /// (and groups containing them), re-runs its inputs. Returns the layers marked.
    @discardableResult
    mutating func sourcesChanged(material: Int, layers changed: Set<UUID>, in tree: [LayerNode]) -> Set<UUID> {
        let readers = Self.readers(of: changed, in: tree)
        for id in readers { mark(material: material, layer: id, Dirt(inputs: true)) }
        return readers
    }

    /// Layers were shown or hidden: node layers that see them through a composite (Everything
    /// below, a group's children) re-run their inputs. Directly named layers don't count
    /// (hiding a source doesn't re-evaluate). Returns the layers marked.
    @discardableResult
    mutating func visibilityChanged(material: Int, layers changed: Set<UUID>, in tree: [LayerNode]) -> Set<UUID> {
        guard !changed.isEmpty else { return [] }
        var out = Set<UUID>()
        for id in Self.nodeLayerIDs(tree)
        where !NodeDependencies.compositeReads(of: id, in: tree).isDisjoint(with: changed) {
            out.insert(id)
            mark(material: material, layer: id, Dirt(inputs: true))
        }
        return out
    }

    /// Every node layer of the material re-runs every node.
    mutating func markAll(material: Int, in tree: [LayerNode]) {
        let read = Set(NodeDependencies.anchorReads(in: tree).values.flatMap { $0 }.map { $0.layer })
        for id in Self.nodeLayerIDs(tree) {
            if let graph = tree.find(id)?.nodeGraph, graph.paintID != nil, !graph.needsProcessing, !read.contains(id) { continue }
            mark(material: material, layer: id, Dirt(full: true))
        }
    }

    mutating func reset() {
        dirty = [:]
    }

    func hasPending(material: Int) -> Bool {
        !(dirty[material]?.isEmpty ?? true)
    }

    /// Pending node layers that still exist; a layer comes after any node layer it reads.
    func pending(material: Int, in tree: [LayerNode]) -> [UUID] {
        guard let map = dirty[material] else { return [] }
        let ids = Set(map.keys.filter { tree.find($0)?.hasGraph == true })
        return Self.ordered(ids, in: tree)
    }

    /// Pending layers that will evaluate (not waiting because they're hidden; the `open`
    /// layer, whose workspace is showing, always evaluates).
    func runnable(material: Int, in tree: [LayerNode], open: UUID? = nil) -> [UUID] {
        Self.awake(pending(material: material, in: tree), in: tree, open: open)
    }

    /// Without the layers nobody can see, unless one that can be seen reads them.
    private static func awake(_ ids: [UUID], in tree: [LayerNode], open: UUID?) -> [UUID] {
        let hidden = Set(ids.filter { $0 != open && isHidden($0, in: tree) })
        if hidden.isEmpty { return ids }
        let anchors = NodeDependencies.anchorReads(in: tree)
        var next = nodeLayerIDs(tree).filter { $0 == open || !isHidden($0, in: tree) }
        var read = Set<UUID>()
        while let id = next.popLast() {
            let reads = NodeDependencies.directReads(of: id, in: tree).union((anchors[id] ?? []).map(\.layer))
            for source in reads where read.insert(source).inserted { next.append(source) }
        }
        return ids.filter { !hidden.contains($0) || read.contains($0) }
    }

    /// Coalesce edits while the GPU is busy. Each layer can run again on the first
    /// frame after completion. Hidden layers stay pending until visible, unless one that's visible reads them.
    /// A layer that reads another pending or `busy` (awaiting readback) node layer waits for it,
    /// except for layers on a loop with it (they would wait for each other forever). The
    /// `open` layer is never held back by a hidden group.
    mutating func take(material: Int, in tree: [LayerNode], now: TimeInterval, strokeInProgress: Bool,
                       busy: Set<UUID> = [], open: UUID? = nil) -> [(layer: UUID, dirt: Dirt)] {
        guard var map = dirty[material], !map.isEmpty else { return [] }
        for id in Array(map.keys) where tree.find(id)?.hasGraph != true { map[id] = nil }
        let runnable = Self.awake(Self.ordered(Set(map.keys), in: tree), in: tree, open: open)
        let waiting = Set(runnable).union(busy)
        let loops = NodeDependencies.loopPeers(in: tree)
        var out: [(layer: UUID, dirt: Dirt)] = []
        for id in runnable where !busy.contains(id) {
            var reads = NodeDependencies.transitiveReads(of: id, in: tree)
            reads.remove(id)
            if let peers = loops[id] { reads.subtract(peers) }
            if !reads.isDisjoint(with: waiting) { continue }
            if let d = map.removeValue(forKey: id) { out.append((id, d)) }
        }
        dirty[material] = map.isEmpty ? nil : map
        return out
    }

    // MARK: Tree helpers

    static func nodeLayerIDs(_ tree: [LayerNode]) -> [UUID] {
        var out: [UUID] = []
        for n in tree {
            if n.hasGraph { out.append(n.id) }
            out += nodeLayerIDs(n.children)
        }
        return out
    }

    private static func allIDs(_ tree: [LayerNode]) -> [UUID] {
        var out: [UUID] = []
        for n in tree {
            out.append(n.id)
            out += allIDs(n.children)
        }
        return out
    }

    /// Node layers reading any of `changed`, transitively. A layer on a loop ignores changes
    /// coming round the loop (its own result), or it would re-run forever.
    static func readers(of changed: Set<UUID>, in tree: [LayerNode]) -> Set<UUID> {
        guard !changed.isEmpty else { return [] }
        let ids = nodeLayerIDs(tree)
        let loops = NodeDependencies.loopPeers(in: tree)
        var reads: [UUID: Set<UUID>] = [:]
        for id in ids {
            var r = NodeDependencies.directReads(of: id, in: tree)
            if let peers = loops[id] { r.subtract(peers) }
            reads[id] = r
        }
        var sources = changed
        var out = Set<UUID>()
        var grew = true
        while grew {
            grew = false
            for id in ids where !out.contains(id) {
                guard let r = reads[id], !r.isDisjoint(with: sources) else { continue }
                out.insert(id)
                sources.insert(id)
                grew = true
            }
        }
        return out
    }

    /// Bottom of the stack first, then reordered so readers follow what they read.
    static func ordered(_ ids: Set<UUID>, in tree: [LayerNode]) -> [UUID] {
        var remaining = allIDs(tree).reversed().filter { ids.contains($0) }
        var deps: [UUID: Set<UUID>] = [:]
        for id in remaining {
            var d = NodeDependencies.transitiveReads(of: id, in: tree).intersection(ids)
            d.remove(id)
            deps[id] = d
        }
        var out: [UUID] = []
        var done = Set<UUID>()
        while !remaining.isEmpty {
            guard let i = remaining.firstIndex(where: { (deps[$0] ?? []).isSubset(of: done) }) else {
                out += remaining
                break
            }
            let id = remaining.remove(at: i)
            out.append(id)
            done.insert(id)
        }
        return out
    }

    /// Each layer's own visibility flag.
    static func visibility(_ tree: [LayerNode]) -> [UUID: Bool] {
        var out: [UUID: Bool] = [:]
        for n in tree {
            out[n.id] = n.visible
            out.merge(visibility(n.children)) { a, _ in a }
        }
        return out
    }

    /// Switched off itself, or a group around it is.
    static func isHidden(_ id: UUID, in tree: [LayerNode]) -> Bool {
        tree.find(id)?.visible == false || insideHiddenGroup(id, in: tree)
    }

    static func insideHiddenGroup(_ id: UUID, in tree: [LayerNode]) -> Bool {
        var current = tree.location(of: id)?.parent
        while let p = current {
            if tree.find(p)?.visible == false { return true }
            current = tree.location(of: p)?.parent
        }
        return false
    }

    // MARK: Change detection

    struct ImageStamp: Equatable {
        let id: UInt64
        let revision: Int

        init(_ image: PixelImage) {
            id = image.id
            revision = image.revision
        }
    }

    /// What readers can see of a layer: everything except its name, visibility (hiding a
    /// source doesn't re-evaluate), expansion and node graph.
    struct LayerStamp: Equatable {
        var parent: UUID?
        var index: Int
        var raw: [Channel: ImageStamp]
        var rawMask: ImageStamp?
        var correction: ImageStamp?
        var inverted: Bool
        var images: [Channel: ImageStamp]
        var mask: ImageStamp?
        var opacity: Float
        var blend: [Channel: ChannelBlend]
        var enabled: Set<Channel>
        var adjustment: Adjustment?
        var adjustsStack = false
    }

    static func stamps(_ tree: [LayerNode]) -> [UUID: LayerStamp] {
        var out: [UUID: LayerStamp] = [:]
        addStamps(tree, parent: nil, into: &out)
        return out
    }

    private static func addStamps(_ nodes: [LayerNode], parent: UUID?, into out: inout [UUID: LayerStamp]) {
        for (i, n) in nodes.enumerated() {
            out[n.id] = LayerStamp(parent: parent, index: i,
                                   raw: n.hasPaintSource ? n.images.mapValues { ImageStamp($0) } : [:],
                                   rawMask: n.hasPaintSource ? n.mask.map { ImageStamp($0) } : nil,
                                   correction: n.procedural.map { ImageStamp($0.corrections) },
                                   inverted: n.procedural?.inverted ?? false,
                                   images: n.displayImages.mapValues { ImageStamp($0) },
                                   mask: n.resolvedMask.map { ImageStamp($0) }, opacity: n.opacity,
                                   blend: n.channelBlend, enabled: n.enabledChannels, adjustment: n.adjustment, adjustsStack: n.adjustsStack)
            addStamps(n.children, parent: n.id, into: &out)
        }
    }

    /// Layers that are new or look different to a reader.
    static func changedLayers(from old: [UUID: LayerStamp], to new: [UUID: LayerStamp]) -> Set<UUID> {
        var out = Set<UUID>()
        for (id, stamp) in new where old[id] != stamp { out.insert(id) }
        return out
    }

    /// A node graph's structure and params (images by size, to keep comparison cheap).
    struct GraphStamp: Equatable {
        let nodes: [GraphNode]
        let links: [NodeLink]
        let images: [UUID: Int]

        init(_ g: NodeGraph) {
            nodes = g.nodes
            links = g.links
            images = g.images.mapValues { $0.count }
        }
    }
}

/// Decides when each node layer re-evaluates, gives its evaluator inputs, and writes results
/// into the layer's ordinary images (not undo steps). Owned by `PaintDocument`; main thread.
///
/// Every frame `tick` compares each material's layers with the last frame, so painting,
/// undo, blend or mask changes on a source mark its readers without hooks at each call site.
final class NodeLayerManager {
    private(set) var schedule = NodeSchedule()
    /// The node layer whose workspace is open: it gets thumbnails and evaluates every node.
    /// Change it with `setOpenLayer`.
    private(set) var openLayer: UUID?

    private weak var doc: PaintDocument?
    private(set) var sceneAnalysis = AnalysisCache()
    private var surfaces = [UUID:SurfaceGraph]()
    private var surfaceWarnings = Set<String>()

    func normalPreview(_ inspect:NodeInspect)->Bool {
        guard let s = surfaces[inspect.layer], let ref = s.inspected(inspect) else { return false }
        return s.graph.node(ref.node)?.kind == .normal
    }

    func surfaceProgram(_ material:PaintMaterial,inspect:NodeInspect?) -> SurfaceProgram? {
        guard !surfaces.isEmpty else { return nil }
        let program = SurfaceProgram()
        do {
            if let inspect {
                guard let s = surfaces[inspect.layer] else { return nil }
                try program.inspect(s,inspect)
            } else {
                let graphs = surfaces.filter { material.layers.find($0.key)?.nodeGraph != nil }
                guard !graphs.isEmpty else { return nil }
                try program.compose(material,graphs)
            }
            if !program.analysisKinds.isEmpty && sceneAnalysis.failed { return nil }
            return program.code.isEmpty ? nil : program
        } catch {
            let reason:String
            switch error {
            case SurfaceProgram.Failure.unsupported(let name): reason = name
            case SurfaceProgram.Failure.capacity: reason = "Surface graph limit"
            default: reason = "Missing input"
            }
            if surfaceWarnings.insert(reason).inserted {
                doc?.flash(reason + " uses the UV fallback. Overlapping faces share pixels.")
            }
            return nil
        }
    }

    private var evaluators: [UUID: (material: Int, evaluator: NodeEvaluator)] = [:]
    /// Layers whose results are on the way back from the GPU: token and material.
    /// A readback whose token no longer matches (resize, reset) is dropped.
    private var busy: [UUID: (token: Int, material: Int)] = [:]
    private var nextToken = 0
    /// Graph shape at each layer's last evaluation (Everything below is rebuilt when it changes).
    private var lastShape: [UUID: GraphShape] = [:]
    /// The output pin the preview shows, per layer (applied while its workspace is open).
    private var previewSockets: [UUID: OutputRef] = [:]

    /// What makes the evaluator rebuild its structure (and so re-run Everything below): node
    /// ids and kinds, links, the anchors kept, and whether the workspace is open (all nodes, thumbnails). Taken
    /// from the expanded graph the evaluator runs, so splitting or combining a pin counts.
    struct GraphShape: Equatable {
        let ids: [UUID]
        let kinds: [NodeKind]
        let links: [NodeLink]
        let open: Bool
        let anchors: Set<OutputRef>

        init(_ source: NodeGraph, open: Bool, anchors: Set<OutputRef> = []) {
            self.anchors = anchors
            let g = source.expandedForEvaluation().graph
            ids = g.nodes.map { $0.id }
            kinds = g.nodes.map { $0.kind }
            links = g.links
            self.open = open
        }
    }

    /// Everything below only matters when that node will run: a new evaluator, a source
    /// change, or a structure change (opening or closing the workspace included); not a
    /// param-only edit (slider drags).
    static func needsBelow(newEvaluator: Bool, dirt: NodeSchedule.Dirt, last: GraphShape?,
                           now: GraphShape) -> Bool {
        newEvaluator || dirt.full || dirt.inputs || last != now
    }

    private struct Seen {
        var fill: [Channel: SIMD4<Float>]
        var stamps: [UUID: NodeSchedule.LayerStamp]
        var graphs: [UUID: NodeSchedule.GraphStamp]
        var reads: [UUID: Set<UUID>]
        var anchors: [UUID: Set<AnchorRef>]
        var visible: [UUID: Bool]
    }
    private var seen: [Int: Seen] = [:]
    private var lastPalette: [RGB8]?

    private struct Maps {
        let generation: Int
        let width: Int
        let height: Int
        let gpu: ModelMaps?
    }
    private var maps: [Int: Maps] = [:]
    private var mapsRequested = Set<Int>()
    /// Masks for Part mask nodes. Every change to the model changes the generation.
    private struct PartKey: Hashable {
        let part: PartMask
        let material: Int
        let generation: Int
        let width: Int
        let height: Int
    }
    private var parts: [PartKey: MTLTexture] = [:]
    private func partTexture(_ part: PartMask, material i: Int, _ m: PaintMaterial, mesh: MeshData, gpu: NodeGPU) -> MTLTexture? {
        let key = PartKey(part: part, material: i, generation: m.modelMapGeneration, width: m.width, height: m.height)
        if let done = parts[key] { return done }
        guard let bytes = part.bake(mesh, material: i, width: m.width, height: m.height) else { return nil }
        let texture = bytes.withUnsafeBytes {
            gpu.makeTexture(width: m.width, height: m.height, format: .r8Unorm, bytes: $0, bytesPerRow: m.width)
        }
        parts = parts.filter { $0.key.material != i || $0.key.generation == m.modelMapGeneration }
        parts[key] = texture
        return texture
    }

    /// Output channels wired at the last readback, so newly wired ones switch their chip on.
    private var lastConnected: [UUID: Set<Channel>] = [:]
    private var imageCache: [UUID: (count: Int, texture: MTLTexture)] = [:]

    private struct StraightKey: Hashable {
        let layer: UUID
        let channel: Channel
        let below: Bool
    }
    private var straight: [StraightKey: MTLTexture] = [:]
    /// Most straightened inputs kept (each can be 4096² half-float).
    static let straightCacheLimit = 16
    private var dummyOut: MTLTexture?

    /// The anchors each layer reads, and each layer's anchors that are read.
    private var anchorReads: [UUID: Set<AnchorRef>] = [:]
    private var anchorsRead: [UUID: Set<String>] = [:]
    /// What reached an anchor when its layer last ran; nothing when no wire leads there.
    private struct AnchorResult {
        let output: (texture: MTLTexture, type: SocketType)?
    }
    private var anchorResults: [AnchorRef: AnchorResult] = [:]
    /// A readback arrived during a stroke without telling SwiftUI; told at stroke end.
    private var changedDuringStroke = false
    private var memoryObserver: NSObjectProtocol?
    /// When each layer's evaluator last evaluated (or was made), for the idle drop.
    private var lastUsed: [UUID: TimeInterval] = [:]
    private var loggedForeignDevice = false
    /// Bumped by reset(): readbacks and bakes from before a load are ignored.
    private var epoch = 0
    private(set) var previewSerial = 0

    private enum MapState {
        case waiting
        case ready(ModelMaps?)
    }

    func attach(_ doc: PaintDocument) {
        self.doc = doc
        if memoryObserver == nil {
            memoryObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.releaseMemory()
                Compositor.shared.releaseInputTargets()
                PictureTextures.shared.releaseAll()
            }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    // MARK: - Marking

    /// The layer re-evaluates the changed nodes and everything downstream of them.
    func markGraphChanged(layer: UUID, nodes changed: Set<UUID>) {
        guard let i = material(of: layer) else { return }
        schedule.markGraphChanged(material: i, layer: layer, nodes: changed)
        doc?.requestRedraw()
    }

    /// Every node layer whose reads include these layers (transitively) re-evaluates.
    func sourcesChanged(material: Int, layers: Set<UUID>) {
        guard let tree = doc?.materials[safe: material]?.layers else { return }
        schedule.sourcesChanged(material: material, layers: layers, in: tree)
        doc?.requestRedraw()
    }

    /// Texture size, UVs or model changed: drop the material's evaluators and maps, and
    /// re-evaluate all its node layers.
    func sizeChanged(material: Int) {
        doc?.materials[safe: material]?.livePaint.removeAll()
        evaluators = evaluators.filter { $0.value.material != material }
        busy = busy.filter { $0.value.material != material }
        anchorResults = [:]
        maps[material] = nil
        if let tree = doc?.materials[safe: material]?.layers {
            schedule.markAll(material: material, in: tree)
        }
        doc?.requestRedraw()
    }

    /// Node layers of the material waiting to evaluate, in evaluation order.
    func pending(material: Int) -> [UUID] {
        guard let tree = doc?.materials[safe: material]?.layers else { return [] }
        return schedule.pending(material: material, in: tree)
    }

    /// A new node layer: remember which channels it starts with, so wiring more turns them on.
    func layerAdded(_ id: UUID, connected: Set<Channel>) {
        lastConnected[id] = connected
    }

    /// A new model or project: forget everything. Nothing re-evaluates until a source changes
    /// (a project opens showing its saved results).
    func reset(keepingSurfaces:Bool = false) {
        epoch += 1
        for m in doc?.materials ?? [] { m.livePaint.removeAll() }
        failedLayers.removeAll()
        schedule.reset()
        if !keepingSurfaces { surfaces = [:]; surfaceWarnings = []; sceneAnalysis = AnalysisCache() }
        evaluators = [:]
        anchorResults = [:]
        busy = [:]
        lastShape = [:]
        previewSockets = [:]
        lastPalette = nil
        imageCache = [:]
        openLayer = nil
        seen = [:]
        maps = [:]
        parts = [:]
        mapsRequested = []
        lastConnected = [:]
        straight = [:]
        changedDuringStroke = false
        if let doc {
            for (i, m) in doc.materials.enumerated() {
                seedConnected(m.layers)
                // They may have been waiting when this was saved.
                for id in NodeSchedule.nodeLayerIDs(m.layers) where NodeSchedule.isHidden(id, in: m.layers) {
                    schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
                }
            }
        }
    }

    /// Output channels wired at the layer's last readback (or when it was first seen).
    func connectedChannels(of layer: UUID) -> Set<Channel>? {
        lastConnected[layer]
    }

    /// Node layers with no record yet (loaded, reopened, duplicated) start from the channels
    /// their graph wires now, so wiring another one later turns its chip on.
    private func seedConnected(_ tree: [LayerNode]) {
        for id in NodeSchedule.nodeLayerIDs(tree) where lastConnected[id] == nil {
            if let g = tree.find(id)?.nodeGraph { lastConnected[id] = LayerNode.wiredChannels(g) }
        }
    }

    // MARK: - Memory

    /// An evaluator unused this long (no evaluation) is dropped, unless its layer is open or
    /// an exposed parameter of it is being dragged.
    static let idleDropDelay: TimeInterval = 2

    /// Whether a layer's evaluator (its GPU textures) should be dropped now. Rebuilding one at
    /// 4096² is costly, so only evaluators left idle go: not the open layer's, not the layer
    /// whose exposed parameter is being dragged, not one used in the last `idleDropDelay`.
    static func dropsIdleEvaluator(layer: UUID, open: UUID?, dragging: UUID?, lastUsed: TimeInterval?,
                                   now: TimeInterval) -> Bool {
        if layer == open || layer == dragging { return false }
        guard let lastUsed else { return true }
        return now - lastUsed >= idleDropDelay
    }

    /// Drops evaluators the policy calls idle (called every frame from `tick`). Layers awaiting
    /// a readback keep theirs. The next run of a dropped one makes a new evaluator and runs
    /// every node.
    func dropIdleEvaluators(now: TimeInterval) {
        let dragging = doc?.exposedDrag?.layer
        evaluators = evaluators.filter { id, _ in
            busy[id] != nil || !Self.dropsIdleEvaluator(layer: id, open: openLayer, dragging: dragging,
                                                        lastUsed: lastUsed[id], now: now)
        }
    }

    // MARK: Anchors

    /// Finds the anchors that other layers read. What was kept of others goes.
    private func findAnchors(_ doc: PaintDocument) {
        anchorReads = [:]
        anchorsRead = [:]
        for m in doc.materials {
            for (id, refs) in NodeDependencies.anchorReads(in: m.layers) {
                anchorReads[id] = refs
                for ref in refs { anchorsRead[ref.layer, default: []].insert(ref.anchor) }
            }
        }
        anchorResults = anchorResults.filter { anchorsRead[$0.key.layer]?.contains($0.key.anchor) == true }
    }

    /// Whether a layer is worked out while its workspace is closed. Paint that goes straight to Output only is for its anchors.
    private func evaluates(_ id: UUID, _ graph: NodeGraph) -> Bool {
        graph.paintID == nil || graph.needsProcessing || anchorsRead[id] != nil
    }

    /// The layers about to run need the anchors they read. What isn't kept is worked out first.
    private func requestAnchors(material i: Int, in tree: [LayerNode]) {
        guard !anchorReads.isEmpty else { return }
        var next = schedule.runnable(material: i, in: tree, open: openLayer)
        var asked = Set<UUID>()
        while let id = next.popLast() {
            for ref in anchorReads[id] ?? [] where anchorResults[ref] == nil && !asked.contains(ref.layer) {
                asked.insert(ref.layer)
                schedule.mark(material: i, layer: ref.layer, NodeSchedule.Dirt(full: true))
                next.append(ref.layer)
            }
        }
    }

    /// Keeps what reaches the layer's anchors. Layers that read one that ran again do too.
    private func keepAnchors(_ anchors: [Anchor], of id: UUID, material i: Int, from ev: NodeEvaluator) {
        var changed = Set<AnchorRef>()
        for a in anchors {
            let ref = AnchorRef(layer: id, anchor: a.id)
            let output = ev.resultTexture(for: a.output)
            if let kept = anchorResults[ref], (kept.output == nil) == (output == nil), !ev.didRun(a.output) { continue }
            anchorResults[ref] = AnchorResult(output: output)
            changed.insert(ref)
        }
        if changed.isEmpty { return }
        for (reader, refs) in anchorReads where !refs.isDisjoint(with: changed) {
            schedule.mark(material: i, layer: reader, NodeSchedule.Dirt(inputs: true))
        }
    }

    /// Anchors are kept while their layer or one that reads them is being worked on.
    private func dropIdleAnchors() {
        guard !anchorResults.isEmpty else { return }
        var active = Set(evaluators.keys)
        for waiting in schedule.dirty.values { active.formUnion(waiting.keys) }
        var read = Set<AnchorRef>()
        for id in active { read.formUnion(anchorReads[id] ?? []) }
        anchorResults = anchorResults.filter { active.contains($0.key.layer) || read.contains($0.key) }
    }

    /// Drops every evaluator except the open layer's (and, unless `includingDrag`, the one
    /// whose exposed parameter is being dragged).
    private func dropAllIdleEvaluators(includingDrag: Bool) {
        let dragging = includingDrag ? nil : doc?.exposedDrag?.layer
        evaluators = evaluators.filter { $0.key == openLayer || $0.key == dragging }
    }

    /// A stroke ended: idle evaluators are dropped. Returns true if a readback changed the
    /// document during the stroke without telling SwiftUI (the caller sends one change).
    @discardableResult
    func strokeEnded() -> Bool {
        // A completed preview may have consumed all dirty samples. Always publish
        // a final full-resolution result to the document, even in that case.
        if let doc {
            for (i,m) in doc.materials.enumerated() {
                for id in m.livePaint.keys {
                    schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
                }
                m.livePaint.removeAll()
            }
        }
        dropAllIdleEvaluators(includingDrag: false)
        let changed = changedDuringStroke
        changedDuringStroke = false
        return changed
    }

    /// Memory warning: drop idle evaluators and cached inputs (the compositor's are dropped
    /// by the observer).
    func releaseMemory() {
        dropAllIdleEvaluators(includingDrag: true)
        anchorResults = [:]
        straight = [:]
    }

    func hasEvaluator(for layer: UUID) -> Bool {
        evaluators[layer] != nil
    }

    /// Opens a layer's workspace (nil closes it). The opened layer re-runs every node, so
    /// each node gets a thumbnail.
    func setOpenLayer(_ id: UUID?) {
        guard openLayer != id else { return }
        openLayer = id
        guard let id, let i = material(of: id) else { return }
        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
        doc?.requestRedraw()
    }

    /// The open layer's per-node thumbnail from its last evaluation.
    func thumbnail(node: UUID) -> CGImage? {
        guard let id = openLayer else { return nil }
        return evaluators[id]?.evaluator.thumbnail(for: node)
    }

    /// The output a layer's preview shows (nil: none beyond each node's first output, which is
    /// always kept). A change re-runs the open layer so the texture exists.
    func setPreviewSocket(layer: UUID, _ ref: OutputRef?) {
        guard previewSockets[layer] != ref else { return }
        previewSockets[layer] = ref
        guard layer == openLayer, let i = material(of: layer) else { return }
        schedule.mark(material: i, layer: layer, NodeSchedule.Dirt(full: true))
        doc?.requestRedraw()
    }

    func previewSocket(layer: UUID) -> OutputRef? {
        previewSockets[layer]
    }

    /// An output's texture in a layer's evaluator (inspect a step), if it has run, and its type.
    /// `socket` nil: the node's first output.
    func resultTexture(layer: UUID, node: UUID, socket: String?) -> (texture: MTLTexture, type: SocketType)? {
        guard let ev = evaluators[layer]?.evaluator else { return nil }
        guard let socket else { return ev.resultTexture(for: node) }
        return ev.resultTexture(for: OutputRef(node: node, socket: socket))
    }

    /// Node layers are waiting to evaluate or for results (export may be out of date).
    /// Layers held back because they're hidden don't count.
    private var failedLayers = Set<UUID>()
    func failedExportLayer(in doc: PaintDocument) -> String? {
        for m in doc.materials {
            for id in failedLayers where m.layers.isEffectivelyVisible(id) {
                if let node = m.layers.find(id), node.hasGraph { return node.name }
            }
        }
        return nil
    }

    var hasPendingWork: Bool {
        if !busy.isEmpty { return true }
        guard let doc else { return false }
        for (i, m) in doc.materials.enumerated()
        where !schedule.runnable(material: i, in: m.layers, open: openLayer).isEmpty {
            return true
        }
        return false
    }

    var busyLayers: Set<UUID> { Set(busy.keys) }

    /// Marks a layer as awaiting readback; returns the token its readback must present.
    func beginEvaluation(_ id: UUID, material: Int) -> Int {
        nextToken += 1
        busy[id] = (nextToken, material)
        return nextToken
    }

    /// True if the readback is still current (and the layer is no longer busy).
    func finishEvaluation(_ id: UUID, token: Int) -> Bool {
        guard busy[id]?.token == token else { return false }
        busy[id] = nil
        return true
    }

    /// Forgets evaluators (and their GPU buffers) and per-layer state of deleted layers.
    func prune(keeping ids: Set<UUID>) {
        surfaces = surfaces.filter { ids.contains($0.key) }
        evaluators = evaluators.filter { ids.contains($0.key) }
        lastConnected = lastConnected.filter { ids.contains($0.key) }
        lastShape = lastShape.filter { ids.contains($0.key) }
        previewSockets = previewSockets.filter { ids.contains($0.key) }
        lastUsed = lastUsed.filter { ids.contains($0.key) }
        busy = busy.filter { ids.contains($0.key) }
        straight = straight.filter { ids.contains($0.key.layer) }
    }

    /// The layer's evaluator, made (or remade) at the material's size.
    func evaluator(for layer: UUID, material: Int, width: Int, height: Int) -> NodeEvaluator {
        if let e = evaluators[layer], e.material == material,
           e.evaluator.width == width, e.evaluator.height == height {
            return e.evaluator
        }
        let ev = NodeEvaluator(width: width, height: height)
        evaluators[layer] = (material, ev)
        lastUsed[layer] = ProcessInfo.processInfo.systemUptime
        return ev
    }

    /// Every layer id in a tree (collapsed groups included).
    static func allLayerIDs(_ tree: [LayerNode]) -> Set<UUID> {
        var out = Set<UUID>()
        for n in tree {
            out.insert(n.id)
            out.formUnion(allLayerIDs(n.children))
        }
        return out
    }

    private func material(of layer: UUID) -> Int? {
        doc?.materials.firstIndex { $0.layers.find(layer) != nil }
    }

    // MARK: - Frame

    /// Called from `prepareFrame`: notices changed sources, then evaluates pending node
    /// layers into `commands` (before the composite reads their images).
    func tick(_ doc: PaintDocument, commands: MTLCommandBuffer) {
        guard let gpu = NodeGPU.shared else { return }
        observe(doc)
        let now = ProcessInfo.processInfo.systemUptime
        dropIdleEvaluators(now: now)
        dropIdleAnchors()
        let sameDevice = (gpu.device as AnyObject) === (commands.device as AnyObject)
        if !sameDevice && !loggedForeignDevice {
            loggedForeignDevice = true
            print("NodeLayerManager: render and node devices differ; layer inputs are copied, groups read empty")
        }
        var own: MTLCommandBuffer?
        for (i, m) in doc.materials.enumerated() {
            if let e = maps[i], e.generation != m.modelMapGeneration || e.width != m.width || e.height != m.height {
                maps[i] = nil
                schedule.markAll(material: i, in: m.layers)
            }
            guard schedule.hasPending(material: i) else { continue }
            requestAnchors(material: i, in: m.layers)
            let ids = schedule.runnable(material: i, in: m.layers, open: openLayer)
            if ids.isEmpty { continue }
            let mapsState = mapState(doc,i,m)
            if sameDevice, let source = doc.generated?.vertices ?? doc.vertexBuffer {
                var kinds = Set<NodeKind>()
                for id in ids {
                    guard let graph = m.layers.find(id)?.nodeGraph else { continue }
                    for n in graph.flattenedNodes() where n.kind.requiresAnalysis && n.isSurfaceInput {
                        kinds.insert(n.kind)
                    }
                }
                if !kinds.isEmpty {
                    let ready = sceneAnalysis.request(doc.paintMesh,source:source,kinds:kinds) { [weak doc] in
                        doc?.requestRedraw()
                    }
                    guard ready else { continue }
                    if sceneAnalysis.failed, surfaceWarnings.insert("analysis").inserted {
                        doc.flash("Geometry cache unavailable. Using UV maps.")
                    }
                }
            }
            guard case .ready(let modelMaps) = mapsState else { continue }
            let batch = schedule.take(material: i, in: m.layers, now: now,
                                      strokeInProgress: doc.strokeInProgress, busy: busyLayers,
                                      open: openLayer)
            if batch.isEmpty { continue }
            var cb = commands
            if !sameDevice {
                if own == nil { own = gpu.queue.makeCommandBuffer() }
                guard let o = own else { return }
                cb = o
            }
            for item in batch {
                evaluate(item.layer, item.dirt, material: i, m, doc: doc, maps: modelMaps, gpu: gpu,
                         commands: cb, sameDevice: sameDevice)
            }
        }
        own?.commit()
    }

    /// Marks readers of layers that changed since the last frame, layers whose graph or
    /// reads changed, composite readers of layers shown or hidden, and Snap to palette nodes
    /// using the active palette when it changed.
    func observe(_ doc: PaintDocument) {
        let palette = doc.activePalette?.colors ?? []
        let paletteChanged = lastPalette != nil && lastPalette != palette
        lastPalette = palette
        var everyID = Set<UUID>()
        findAnchors(doc)
        for (i, m) in doc.materials.enumerated() {
            let tree = m.layers
            everyID.formUnion(Self.allLayerIDs(tree))
            let nodeLayers = NodeSchedule.nodeLayerIDs(tree).filter { id in
                guard id != openLayer, let graph = tree.find(id)?.nodeGraph else { return true }
                return evaluates(id, graph)
            }
            if nodeLayers.isEmpty {
                seen[i] = nil
                continue
            }
            seedConnected(tree)
            let stamps = NodeSchedule.stamps(tree)
            let visible = NodeSchedule.visibility(tree)
            var graphs: [UUID: NodeSchedule.GraphStamp] = [:]
            var reads: [UUID: Set<UUID>] = [:]
            for id in nodeLayers {
                guard let g = tree.find(id)?.nodeGraph else { continue }
                if let source = g.paintID, evaluates(id, g) || openLayer == id {
                    let previous = seen[i]?.stamps[id]
                    if previous == nil || previous?.raw != stamps[id]?.raw || previous?.rawMask != stamps[id]?.rawMask ||
                        previous?.correction != stamps[id]?.correction || previous?.inverted != stamps[id]?.inverted {
                        var dirty: Set<UUID> = [source]
                        if let mask = g.maskID { dirty.insert(mask) }
                        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: previous == nil, nodes: dirty))
                    }
                }
                graphs[id] = NodeSchedule.GraphStamp(g)
                if seen[i]?.graphs[id] != graphs[id] {
                    if g.flattenedNodes().contains(where: { $0.isSurfaceInput }) {
                        // The saved UV composite alone cannot restore per-fragment shading.
                        if seen[i]?.graphs[id] == nil { schedule.mark(material:i,layer:id,NodeSchedule.Dirt(full:true)) }
                    } else { surfaces[id] = nil }
                }
                reads[id] = NodeDependencies.directReads(of: id, in: tree)
            }
            if let old = seen[i] {
                if old.fill != m.fill {
                    for id in nodeLayers where tree.find(id)?.nodeGraph?.flattenedNodes().contains(where: { $0.kind == .everythingBelow }) == true {
                        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(inputs: true))
                    }
                }
                let changed = NodeSchedule.changedLayers(from: old.stamps, to: stamps)
                schedule.sourcesChanged(material: i, layers: changed, in: tree)
                var toggled = Set<UUID>()
                for (id, v) in visible where old.visible[id] != nil && old.visible[id] != v { toggled.insert(id) }
                schedule.visibilityChanged(material: i, layers: toggled, in: tree)
                for (id, g) in graphs {
                    if let og = old.graphs[id], og != g {
                        let full = og.images != g.images
                        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: full))
                    }
                    if let oldReads = old.reads[id], oldReads != reads[id] {
                        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
                    }
                    // An anchor was deleted, or is back.
                    if (old.anchors[id] ?? []) != (anchorReads[id] ?? []) {
                        schedule.mark(material: i, layer: id, NodeSchedule.Dirt(inputs: true))
                    }
                }
            }
            if paletteChanged {
                for id in graphs.keys {
                    guard let g = tree.find(id)?.nodeGraph else { continue }
                    let snaps = Self.activePaletteNodes(g)
                    if !snaps.isEmpty { schedule.markGraphChanged(material: i, layer: id, nodes: snaps) }
                }
            }
            seen[i] = Seen(fill: m.fill, stamps: stamps, graphs: graphs, reads: reads,
                           anchors: anchorReads.filter { reads[$0.key] != nil }, visible: visible)
        }
        for i in Array(seen.keys) where i >= doc.materials.count { seen[i] = nil }
        prune(keeping: everyID)
        surfaces = surfaces.filter { id,_ in
            doc.materials.contains { m in
                guard let graph = m.layers.find(id)?.nodeGraph else { return false }
                return id == openLayer || graph.paintID == nil || graph.needsProcessing
            }
        }
    }

    /// Snap to palette nodes set to the active palette (live).
    static func activePaletteNodes(_ graph: NodeGraph) -> Set<UUID> {
        var out = Set<UUID>()
        for n in graph.flattenedNodes() where n.kind == .snapToPalette {
            if case .palette(.none) = n.value("palette") { out.insert(n.id) }
        }
        return out
    }

    /// Model maps on the GPU for the material, baking them first if needed.
    private func mapState(_ doc: PaintDocument, _ i: Int, _ m: PaintMaterial) -> MapState {
        if let e = maps[i] { return .ready(e.gpu) }
        if !mapsRequested.contains(i) {
            mapsRequested.insert(i)
            let epoch = self.epoch
            doc.modelMaps(for: i) { [weak self, weak doc, weak m] data in
                guard let self, self.epoch == epoch else { return }
                self.mapsRequested.remove(i)
                guard let doc, let m, doc.materials[safe: i] === m,
                      data.width == m.width, data.height == m.height else { return }
                self.maps[i] = Maps(generation: m.modelMapGeneration, width: m.width, height: m.height,
                                    gpu: ModelMaps(data: data))
                doc.requestRedraw()
            }
        }
        // Cached maps answer synchronously.
        if let e = maps[i] { return .ready(e.gpu) }
        return .waiting
    }

    // MARK: - Evaluation

    private func evaluate(_ id: UUID, _ dirt: NodeSchedule.Dirt, material i: Int, _ m: PaintMaterial,
                          doc: PaintDocument, maps modelMaps: ModelMaps?, gpu: NodeGPU,
                          commands: MTLCommandBuffer, sameDevice: Bool) {
        guard let layer = m.layers.find(id), let graph = layer.nodeGraph else { return }
        if openLayer != id && !evaluates(id, graph) { return }
        let existing = evaluators[id]?.evaluator
        let ev = evaluator(for: id, material: i, width: m.width, height: m.height)
        let open = openLayer == id
        let anchors = (anchorsRead[id] ?? []).compactMap { graph.anchor($0) }
        ev.anchors = Set(anchors.map { $0.output })
        let shape = GraphShape(graph, open: open, anchors: ev.anchors)
        let needsBelow = Self.needsBelow(newEvaluator: existing !== ev, dirt: dirt, last: lastShape[id], now: shape)
        lastShape[id] = shape
        ev.wantsThumbnails = open
        ev.evaluatesAllNodes = open
        ev.previewSocket = open ? previewSockets[id] : nil

        var inputs = NodeInputs()
        inputs.smooth = m.smooth
        if sameDevice { inputs.analysis = sceneAnalysis.buffer }
        if let mm = modelMaps, mm.width == m.width, mm.height == m.height { inputs.maps = mm }
        inputs.part = { [weak self] node in self?.partTexture(PartMask(node), material: i, m, mesh: doc.paintMesh, gpu: gpu) }
        inputs.palette = Self.paletteColors(doc.activePalette?.colors ?? [])
        inputs.images = imageTextures(graph, gpu: gpu)
        if graph.flattenedNodes().contains(where: { $0.kind == .image }) {
            let box = doc.paintMesh.bounds()
            let center = (box.min + box.max) / 2
            let extent = box.max - box.min
            let unit = max(0.000001, doc.positionMap(for: i).texelWorldSize)
            inputs.projectionFrame = SIMD4(center / unit, max(0.000001, max(extent.x, extent.y, extent.z) / unit))
        }
        // Readers depend on committed images. Keep their source on the readback
        // path until all consumers can share the transient textures.
        let mapped = m.mappingPreview.flatMap { $0.layer == id && layer.hasPaintSource && !open && sameDevice ? $0 : nil }
        let live = mapped != nil || doc.strokeInProgress && layer.hasPaintSource && !open && sameDevice &&
            m.activeLayerID == id && NodeSchedule.readers(of: [id], in: m.layers).isEmpty
        var bounds: PixelBox?
        var changedPaint: Set<Channel>?
        if live, mapped == nil, !dirt.full, !dirt.inputs, graph.maskID == nil,
           let paint = graph.paintID, dirt.nodes == [paint] {
            if let prior = m.livePaint[id], let rect = prior.changedBounds(layer.images) {
                bounds = rect
                changedPaint = Set(layer.images.keys.filter { channel in
                    prior.sources[channel]?.revision != layer.images[channel]?.revision
                })
            }
        }
        if layer.hasPaintSource {
            func texture(_ image: PixelImage) -> MTLTexture? {
                if sameDevice { return image.gpuTexture() }
                return image.pixels.withUnsafeBytes {
                    gpu.makeTexture(width: image.width, height: image.height, format: .rgba8Unorm,
                                    bytes: $0, bytesPerRow: image.width * 4)
                }
            }
            inputs.paint = layer.images.compactMapValues { texture($0) }
            if let mapped {
                inputs.paint.merge(mapped.pictures(layer, width: m.width, height: m.height, gpu: gpu, commands: commands,
                                                   texture: texture)) { _, new in new }
            }
            inputs.paintMask = layer.mask.flatMap { texture($0) }
            inputs.corrections = layer.procedural.flatMap { texture($0.corrections) }
            inputs.maskInverted = layer.procedural?.inverted ?? false
        }
        if sameDevice, needsBelow, graph.flattenedNodes().contains(where: { $0.kind == .everythingBelow }) {
            inputs.below = belowTextures(id, m, gpu: gpu, commands: commands) { channel in
                Compositor.shared.composeBelow(id, in: m, channel: channel, commands: commands)
            }
        }
        inputs.layerMask = { lid in
            guard let target = m.layers.find(lid) else { return nil }
            guard let mask = target.resolvedMask else { return gpu.constant(SIMD4(repeating: 1)) }
            if sameDevice { return mask.gpuTexture() }
            return mask.pixels.withUnsafeBytes {
                gpu.makeTexture(width: mask.width, height: mask.height, format: .rgba8Unorm,
                                bytes: $0, bytesPerRow: mask.width * 4)
            }
        }
        inputs.processedLayer = { lid in
            self.layerTextures(lid, m, gpu: gpu, commands: commands, sameDevice: sameDevice, processed: true)
        }
        inputs.layer = { lid in
            self.layerTextures(lid, m, gpu: gpu, commands: commands, sameDevice: sameDevice)
        }
        inputs.anchor = { node in
            guard let ref = node.anchorRef else { return nil }
            return self.anchorResults[ref]?.output
        }

        let evaluation = layer.hasPaintSource ? graph.processingGraph : graph
        // At 4096 every step is 128 MB. What nobody looks at step by step makes do with a few.
        let sharing = existing !== ev && !open && !live && !doc.strokeInProgress && doc.exposedDrag?.layer != id
            && m.width * m.height > 2048 * 2048 && !graph.flattenedNodes().contains { $0.isSurfaceInput }
        let ran = ev.evaluate(graph: evaluation, inputs: inputs, dirty: dirt.dirtyNodes(in: graph), commands: commands,
                              live: live, bounds: bounds, changedPaint: changedPaint, sharing: sharing)
        keepAnchors(anchors, of: id, material: i, from: ev)
        guard ran else {
            // An unchanged graph needs no command buffer work and is safe to export.
            if !NodeGPU.isAvailable { failedLayers.insert(id) }
            return
        }
        surfaces[id] = sameDevice ? ev.surfaceGraph() : nil
        failedLayers.remove(id)
        lastUsed[id] = ProcessInfo.processInfo.systemUptime
        let token = beginEvaluation(id, material: i)
        let epoch = self.epoch
        if live, var preview = ev.preview {
            preview.sources = layer.images.mapValues { NodeSchedule.ImageStamp($0) }
            m.livePaint[id] = preview
            if let area = preview.area {
                if let affected = preview.affected { for channel in affected { m.painted(channel, area) } }
                else { m.painted(nil, area) }
            } else if let affected = preview.affected { m.dirtyChannels.formUnion(affected) }
            else if preview.mask != nil { m.compositeDirty = true }
            else { m.dirtyChannels.formUnion(preview.channels.keys) }
            previewSerial &+= 1
            commands.addCompletedHandler { [weak self, weak doc] cb in
                let failed = cb.status == .error
                DispatchQueue.main.async {
                    guard let self, self.epoch == epoch, self.finishEvaluation(id, token: token) else { return }
                    if failed { self.schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true)) }
                    if self.schedule.hasPending(material: i) { doc?.requestRedraw() }
                }
            }
            return
        }
        ev.outputBytes { [weak self, weak doc, weak m] channels, coverage in
            guard let self, self.epoch == epoch, self.finishEvaluation(id, token: token) else { return }
            guard let doc, let m else { return }
            if self.openLayer == id { doc.nodeThumbnailsChanged() }
            if layer.hasPaintSource {
                guard m.layers.find(id)?.nodeGraph == graph else {
                    if let now = m.layers.find(id)?.nodeGraph, self.evaluates(id, now) {
                        self.schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
                        doc.requestRedraw()
                    }
                    return
                }
                self.applyPaint(channels, coverage: coverage, layer: id, material: m, doc: doc)
            } else if layer.procedural != nil {
                guard m.layers.find(id)?.nodeGraph == graph else {
                    if m.layers.find(id)?.hasGraph == true {
                        self.schedule.mark(material: i, layer: id, NodeSchedule.Dirt(full: true))
                        doc.requestRedraw()
                    }
                    return
                }
                self.applyMask(coverage, layer: id, material: m, doc: doc)
            } else {
                self.apply(channels, layer: id, material: m, doc: doc)
            }
            self.lastUsed[id] = ProcessInfo.processInfo.systemUptime
        }
    }

    func applyPaint(_ channels: [Channel: [UInt8]], coverage: [UInt8], layer id: UUID,
                    material m: PaintMaterial, doc: PaintDocument) {
        guard let layer = m.layers.find(id), layer.hasPaintSource, let graph = layer.nodeGraph else { return }
        let count = m.width * m.height
        guard channels.values.allSatisfy({ $0.count == count * 4 }) else { return }
        var result: [Channel: PixelImage] = [:]
        for (channel, bytes) in channels {
            // Replaced rather than changed: earlier undo steps own the previous result. What's the same is shared.
            let prior = layer.processed[channel], image = prior?.copy() ?? PixelImage(width: m.width, height: m.height, gray: channel.isGray)
            let changed = bytes.withUnsafeBytes { raw in
                let from = raw.baseAddress!, w = m.width
                return image.update { x, y in from.load(fromByteOffset: (y * w + x) * 4, as: SIMD4<UInt8>.self) }
            }
            result[channel] = changed == nil ? prior ?? image : image
        }
        var mask: PixelImage?
        if graph.processingGraph.hasMaskOutput, coverage.count == count {
            mask = Self.maskImage(coverage, over: layer.processedMask, m)
        }
        m.layers.update(id) { n in n.processed = result; n.processedMask = mask }
        // What a mapping drag left up while this was worked out.
        if !doc.strokeInProgress, m.mappingPreview == nil, m.livePaint.removeValue(forKey: id) != nil { m.compositeDirty = true }
        if mask !== layer.processedMask { m.compositeDirty = true }
        else {
            for c in Channel.allCases where result[c] !== layer.processed[c] { m.dirtyChannels.insert(c) }
        }
        if doc.strokeInProgress { changedDuringStroke = true }
        else { doc.noteChange() }
        doc.requestRedraw()
    }

    func applyMask(_ coverage: [UInt8], layer id: UUID, material m: PaintMaterial, doc: PaintDocument) {
        guard let old = m.layers.find(id)?.procedural?.generated, coverage.count == m.width * m.height else { return }
        let image = Self.maskImage(coverage, over: old, m)
        if image === old { return }
        m.layers.update(id) { $0.procedural?.generated = image }
        m.compositeDirty = true
        doc.markEdited()
        if doc.strokeInProgress { changedDuringStroke = true }
        else { doc.noteChange() }
        doc.requestRedraw()
    }

    /// The mask a graph gave, or the one before if nothing about it is different.
    private static func maskImage(_ coverage: [UInt8], over prior: PixelImage?, _ m: PaintMaterial) -> PixelImage {
        let w = m.width
        let image = prior?.copy() ?? PixelImage(width: w, height: m.height, fill: SIMD4(repeating: 255), gray: true)
        let changed = coverage.withUnsafeBufferPointer { from in
            image.update { x, y in
                let v = from[y * w + x]
                return SIMD4(v, v, v, 255)
            }
        }
        return changed == nil ? prior ?? image : image
    }

    private static func paletteColors(_ colors: [RGB8]) -> [SIMD4<Float>] {
        colors.map { c -> SIMD4<Float> in
            let r = Float(c.r) / 255
            let g = Float(c.g) / 255
            let b = Float(c.b) / 255
            return SIMD4<Float>(r, g, b, 1)
        }
    }

    /// Writes a readback into the layer's images. Unwired channels are cleared; newly wired
    /// channels turn their chip on (chips the user turned off stay off).
    /// During a stroke SwiftUI isn't told (the panels would re-render at the evaluation
    /// rate); `strokeEnded` reports it once.
    func apply(_ channels: [Channel: [UInt8]], layer id: UUID, material m: PaintMaterial,
               doc: PaintDocument) {
        guard let layer = m.layers.find(id), layer.isNodeLayer else { return }
        let count = m.width * m.height * 4
        // Resized meanwhile: sizeChanged has queued it again.
        for bytes in channels.values where bytes.count != count { return }
        let connected = Set(channels.keys)
        let previous = lastConnected[id]
        var touched = Set<Channel>()
        var added: [Channel: PixelImage] = [:]
        for ch in Channel.allCases {
            if let bytes = channels[ch] {
                if let img = layer.images[ch], img.width == m.width, img.height == m.height {
                    let changed = bytes.withUnsafeBytes { raw in
                        let from = raw.baseAddress!, w = m.width
                        return img.update { x, y in from.load(fromByteOffset: (y * w + x) * 4, as: SIMD4<UInt8>.self) }
                    }
                    if changed != nil { touched.insert(ch) }
                } else {
                    let img = PixelImage(width: m.width, height: m.height, gray: ch.isGray)
                    img.replacePixels(bytes)
                    added[ch] = img
                    touched.insert(ch)
                }
            } else if let img = layer.images[ch], previous?.contains(ch) ?? true, img.update({ _, _ in .zero }) != nil {
                touched.insert(ch)
            }
        }
        let newlyWired = connected.subtracting(previous ?? connected)
        lastConnected[id] = connected
        let enabled = layer.enabledChannels.union(newlyWired)
        if !added.isEmpty || enabled != layer.enabledChannels {
            m.layers.update(id) { node in
                for (ch, img) in added { node.images[ch] = img }
                node.enabledChannels = enabled
            }
            touched.formUnion(newlyWired)
        }
        guard !touched.isEmpty else { return }
        m.dirtyChannels.formUnion(touched)
        doc.markEdited()
        if doc.strokeInProgress {
            changedDuringStroke = true
        } else {
            doc.noteChange()
        }
        doc.requestRedraw()
    }

    // MARK: - Inputs

    /// A layer's own pixels (a paint layer's images; a group's composited children).
    private func layerTextures(_ lid: UUID, _ m: PaintMaterial, gpu: NodeGPU, commands: MTLCommandBuffer,
                               sameDevice: Bool, processed: Bool = false) -> [Channel: MTLTexture]? {
        guard var node = m.layers.find(lid) else { return nil }
        var out: [Channel: MTLTexture] = [:]
        if node.isAdjustment || (processed && node.adjustsStack), let loc = m.layers.location(of: lid) {
            // Adjustments need the stack beneath them to have meaningful pixels.
            let below = m.layers.siblings(parent: loc.parent).dropFirst(loc.index + 1)
            node.visible = true
            node.children = [node] + Array(below)
            node.isGroup = true
        } else if processed {
            // Isolate the layer with its mask, enabled channels and opacity.
            node.visible = true
            node.channelBlend = node.channelBlend.mapValues { ChannelBlend(mode: .normal, opacity: $0.opacity) }
            node.children = [node]
            node.isGroup = true
        }
        if node.isGroup {
            guard sameDevice else { return out }
            for ch in Channel.allCases where node.children.usesChannel(ch) {
                let pre = Compositor.shared.composeLayer(node, channel: ch, width: m.width, height: m.height,
                                                         commands: commands)
                let key = StraightKey(layer: lid, channel: ch, below: false)
                if let t = straighten(pre, key: key, gpu: gpu, commands: commands) { out[ch] = t }
            }
            return out
        }
        for (ch, img) in node.images where img.width == m.width && img.height == m.height {
            if sameDevice {
                out[ch] = img.gpuTexture()
            } else {
                let w = img.width, h = img.height
                let copy = img.pixels.withUnsafeBytes {
                    gpu.makeTexture(width: w, height: h, format: .rgba8Unorm, bytes: $0, bytesPerRow: w * 4)
                }
                if let copy { out[ch] = copy }
            }
        }
        return out
    }

    /// The layers beneath the node layer within its parent, composited, per channel.
    func belowTextures(_ id: UUID, _ m: PaintMaterial, gpu: NodeGPU,
                       commands: MTLCommandBuffer, composite: (Channel) -> MTLTexture) -> [Channel: MTLTexture] {
        guard let loc = m.layers.location(of: id) else { return [:] }
        let below = Array(m.layers.siblings(parent: loc.parent).dropFirst(loc.index + 1))
        var out: [Channel: MTLTexture] = [:]
        for ch in Channel.allCases {
            // Match PaintMaterial.displayValue, including channels with no paint.
            var base = m.fillValue(ch)
            base.w = 1
            guard below.usesChannel(ch) else {
                out[ch] = gpu.constant(base)
                continue
            }
            let pre = composite(ch)
            let key = StraightKey(layer: id, channel: ch, below: true)
            if let t = straighten(pre, key: key, gpu: gpu, commands: commands, base: base) { out[ch] = t }
        }
        return out
    }

    /// Premultiplied composite -> straight alpha (what the layer kernels read).
    private func straighten(_ src: MTLTexture, key: StraightKey, gpu: NodeGPU,
                            commands: MTLCommandBuffer, base: SIMD4<Float>? = nil) -> MTLTexture? {
        guard let pipe = gpu.pipeline(named: "node_unpremultiply"), let zero = gpu.constant(.zero),
              let scalar = gpu.constant(NodeGPU.defaultScalar) else { return nil }
        if dummyOut == nil { dummyOut = gpu.makeTexture(width: 1, height: 1, format: .rgba16Float) }
        var dst = straight[key]
        if dst == nil || dst?.width != src.width || dst?.height != src.height {
            if straight.count >= Self.straightCacheLimit { straight.removeAll() }
            dst = gpu.makeTexture(width: src.width, height: src.height, format: .rgba16Float)
            straight[key] = dst
        }
        guard let dst, let dummy = dummyOut, let enc = commands.makeComputeCommandEncoder() else { return nil }
        var p = NodeParams()
        p.info = SIMD4<UInt32>(UInt32(src.width), UInt32(src.height), 1, base == nil ? 0 : 1)
        if let base { p.f[0] = base }
        let textures: [MTLTexture] = [src, zero, zero, zero, dst, dummy, zero, zero, scalar]
        enc.setComputePipelineState(pipe)
        for (k, t) in textures.enumerated() { enc.setTexture(t, index: k) }
        let bytes = p.bytes
        bytes.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var extra = SIMD4<Float>.zero
        enc.setBytes(&extra, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        let tw = max(1, pipe.threadExecutionWidth)
        let th = max(1, pipe.maxTotalThreadsPerThreadgroup / tw)
        let groups = MTLSize(width: (src.width + tw - 1) / tw, height: (src.height + th - 1) / th, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        enc.endEncoding()
        return dst
    }

    /// Image node pictures, decoded once per image id.
    private func imageTextures(_ graph: NodeGraph, gpu: NodeGPU) -> [UUID: MTLTexture] {
        var out: [UUID: MTLTexture] = [:]
        for (id, data) in graph.images {
            if let c = imageCache[id], c.count == data.count {
                out[id] = c.texture
                continue
            }
            guard let img = PixelImage.decodeRGBA(data) else { continue }
            let w = img.width, h = img.height
            let tex = img.bytes.withUnsafeBytes {
                gpu.makeTexture(width: w, height: h, format: .rgba8Unorm, bytes: $0, bytesPerRow: w * 4)
            }
            if let tex {
                imageCache[id] = (data.count, tex)
                out[id] = tex
            }
        }
        return out
    }
}
