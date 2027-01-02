import CoreGraphics
import Foundation
import SwiftUI

/// Canvas state that changes on every frame of a pan, pinch or drag, or with each
/// evaluation. Only the canvas observes it, so the settings card doesn't re-render then.
final class CanvasState: ObservableObject {
    @Published var transform = CanvasTransform()
    /// The wire being dragged: from this output or input to a point on the canvas (graph points).
    @Published var liveWire: (source: SocketRef, end: CGPoint)?
    /// The node being dragged and where it is now (the graph changes on drop).
    @Published var movingNode: (id: UUID, position: SIMD2<Float>)?
    /// The box-selected nodes being dragged and how far they have moved (graph points).
    @Published var movingSelection: (ids: Set<UUID>, delta: SIMD2<Float>)?
    /// The frame being resized and its size now.
    @Published var sizingFrame: (id: UUID, size: CGSize)?
    /// The Pencil selection box while it is being drawn (screen points).
    @Published var box: CGRect?
    @Published var thumbnails: [UUID: CGImage] = [:]
    /// The node or output pin whose result the preview shows (inspect a step; flat node id).
    @Published var inspected: NodeInspect?
}

/// The Split / Combine / Preview / Add anchor menu of a long-pressed pin; `point` is in canvas screen points.
struct PinMenu: Identifiable {
    let id = UUID()
    let node: UUID
    /// The whole pin (the parent of a component).
    let pin: String
    /// The pressed socket: `pin`, or a component ("Color.r").
    let socket: String
    let isInput: Bool
    /// Split or Combine is offered (vector and color pins and their components).
    let showsSplit: Bool
    /// Split (whole pin) rather than Combine (a component).
    let canSplit: Bool
    /// Preview is offered (outputs), and in a layer an anchor.
    let canPreview: Bool
    let point: CGPoint
}

/// State of one open node workspace: the graph being edited, its own undo history and the
/// selection. Edits go straight to the layer (`setNodeGraph(undoable: false)`) so the
/// result stays live; the painter gets one undo step when the workspace closes.
/// One level is shown at a time: the root graph, or the inner graph of the group at `path`.
final class NodeWorkspaceModel: ObservableObject {
    let target: NodeTarget
    /// The layer's id, the material's when this is its shader, or the post process's.
    var layerID: UUID { target.id }
    /// What the graph is for, which decides the nodes that work in it.
    let use: GraphUse
    let canvas = CanvasState()
    private weak var doc: PaintDocument?

    /// The whole graph, as the layer stores it.
    @Published private(set) var root: NodeGraph
    /// The groups opened to reach the level shown (outermost first); empty is the root.
    @Published private(set) var path: [UUID] = []
    /// The level shown and edited: always `root.subgraph(at: path)` (apart from a wire
    /// being detached, which only becomes part of `root` when it is dropped).
    @Published private(set) var graph: NodeGraph
    /// Snapshots of `root`.
    @Published private(set) var history = GraphHistory()
    @Published var selection: UUID? { didSet { if codeNode != nil, codeNode != selection { codeNode = nil } } }
    /// The HLSL node whose code is open.
    @Published var codeNode: UUID?
    /// Nodes picked with a Pencil box (the selection bar acts on them; the node card hides).
    @Published var boxSelection: Set<UUID> = []
    /// The node whose Duplicate / Delete menu is showing, and where (screen points).
    @Published var menu: (node: UUID, at: CGPoint)?
    /// The pin whose Split / Combine menu is showing.
    @Published var pinMenu: PinMenu?
    /// The add-node wheel, while open.
    let ringInput = RingInput()
    @Published var wheel: WheelState?

    private enum Drag {
        case node(UUID, grab: CGPoint)
        /// A box-selected node dragging the whole selection; `start` is where it was.
        case selection(UUID, grab: CGPoint, start: SIMD2<Float>)
        /// A frame dragging along what is inside it; `start` is where the frame was.
        case frame(Set<UUID>, grab: CGPoint, start: SIMD2<Float>)
        /// A frame's corner; `grab` is from the frame's bottom right corner.
        case resize(UUID, grab: CGPoint)
        /// A Pencil selection box from `start` (screen points).
        case box(start: CGPoint)
        case wire(SocketRef)
        case canvas(start: CGPoint)
    }
    private var drag: Drag?
    private var pinchBase: CanvasTransform?
    private var pendingCommit: DispatchWorkItem?
    private var fitted = false
    /// The canvas size last fitted to (opening a group fits its level).
    private var canvasSize: CGSize = .zero

    convenience init(doc: PaintDocument, layerID: UUID) { self.init(doc: doc, target: .layer(layerID)) }

    init(doc: PaintDocument, target: NodeTarget) {
        self.doc = doc
        self.target = target
        var g = NodeGraph.empty()
        switch target {
        case .layer(let id):
            use = .layer
            for m in doc.materials {
                if let found = m.layers.find(id)?.nodeGraph { g = found }
            }
        case .shader(let id):
            use = .material
            g = doc.materials.first { $0.id == id }?.shader?.graph ?? g
        case .post:
            use = .post
            g = doc.postProcess?.graph ?? g
        }
        root = g
        graph = g
        history.record(g)
    }

    var transform: CanvasTransform {
        get { canvas.transform }
        set { canvas.transform = newValue }
    }

    // MARK: Layer info

    private var material: PaintMaterial? {
        if use == .material { return doc?.materials.first { $0.id == layerID } }
        return doc?.materials.first { $0.layers.find(layerID) != nil }
    }

    /// The layers a layer's graph can read. A shader gets them all through its Layers node.
    var layers: [LayerNode] { use == .layer ? material?.layers ?? [] : [] }

    /// Puts the graph where it belongs.
    private func store(_ graph: NodeGraph, changed: Set<UUID>) {
        switch use {
        case .layer: doc?.setNodeGraph(graph, layer: layerID, changed: changed, undoable: false)
        case .material: if let material { doc?.setShaderGraph(graph, for: material) }
        case .post: doc?.setPostGraph(graph)
        }
    }

    var layerName: String {
        if use == .material { return (material?.name ?? "Material") + " \u{203A} Shader" }
        if use == .post { return "Post process" }
        guard let layer = material?.layers.find(layerID) else { return "Node layer" }
        let target = layer.procedural == nil || layer.hasPaintSource ? "Layer" : "Mask"
        return (material?.name ?? "Material") + " › " + layer.name + " · " + target
    }

    /// Layer inputs and images that point at nothing, or inputs that read this layer back
    /// (orange outline).
    var unresolved: Set<UUID> {
        guard use == .post || material != nil else { return [] }
        // Images live in the root graph, whatever level is shown.
        var level = graph
        level.images = root.images
        var ids = Set(NodeDependencies.unresolvedInputs(level, in: layers, layer: layerID))
        let wrong = Set(problems.compactMap(\.node))
        if !wrong.isEmpty { ids.formUnion(level.nodes.filter { holds(wrong, $0, path) }.map(\.id)) }
        for n in level.nodes where n.routeRole == .reference && level.link(into: n.id, socket: "In") == nil {
            ids.insert(n.id)
        }
        return ids
    }

    /// What's wrong with the shader's code.
    var problems: [ShaderCode.Problem] {
        switch use {
        case .layer: return []
        case .material: return doc?.shaders.problems[layerID] ?? []
        case .post: return doc?.shaders.post.problems ?? []
        }
    }

    /// Whether one of these nodes of the flattened graph is this one, or inside it.
    private func holds(_ flat: Set<UUID>, _ node: GraphNode, _ path: [UUID]) -> Bool {
        if flat.contains(NodeGraph.flatID(node.id, path: path)) { return true }
        return node.subgraph?.nodes.contains { holds(flat, $0, path + [node.id]) } ?? false
    }

    /// Node kinds that can't be added: Everything below when a layer below reads this one.
    var blockedKinds: Set<NodeKind> {
        guard use == .layer, let m = material, NodeDependencies.everythingBelowMakesLoop(for: layerID, in: m.layers) else { return [] }
        return [.everythingBelow]
    }

    /// Layers a Layer input may read (the rest are greyed out), and every layer to list.
    var layerChoices: (rows: [LayerRowItem], readable: Set<UUID>) {
        guard use == .layer, let m = material else { return ([], []) }
        return (Self.allRows(m.layers, depth: 0), NodeDependencies.readable(for: layerID, in: m.layers))
    }

    /// Every layer of a tree as rows (collapsed groups' children included).
    static func allRows(_ tree: [LayerNode], depth: Int) -> [LayerRowItem] {
        var out: [LayerRowItem] = []
        for n in tree {
            out.append(LayerRowItem(node: n, depth: depth))
            out += allRows(n.children, depth: depth + 1)
        }
        return out
    }

    var palettes: [Palette] { doc?.allPalettes ?? [] }
    var mesh: MeshData { doc?.paintMesh ?? MeshData() }
    var pencilPoint: CGPoint? { doc?.lastPencilPoint }
    var activePaletteID: UUID? { doc?.activePaletteID }

    /// Largest side an imported picture keeps: the material's texture size, at most 4096.
    var maxImageSide: Int {
        guard let m = material else { return 4096 }
        return min(4096, max(1, max(m.width, m.height)))
    }

    func flash(_ message: String) { doc?.flash(message) }

    // MARK: Editing

    /// Shows `level` as the graph at `path`, writes it into `root` and the layer, re-evaluates
    /// `changed` (ids at this level; plus whatever the evaluator finds changed), and, with
    /// `record`, makes it a workspace undo step.
    func apply(_ level: NodeGraph, changed: Set<UUID>, record: Bool = true) {
        applyRoot(root.updatingSubgraph(at: path) { $0 = level }, changed: changed, record: record)
    }

    /// Like `apply`, for an edit made on the whole root graph (group pins, images).
    private func applyRoot(_ newRoot: NodeGraph, changed: Set<UUID>, record: Bool = true) {
        let level = newRoot.subgraph(at: path) ?? newRoot
        var synced = level
        synced.syncRoutes()
        let newRoot = synced == level ? newRoot : newRoot.updatingSubgraph(at: path) { $0 = synced }
        root = newRoot
        graph = synced
        let flat = Set(changed.map { NodeGraph.flatID($0, path: path) })
        store(newRoot, changed: flat)
        if record { commit() }
    }

    /// Records the current graph as an undo step (end of a slider drag).
    func commit() {
        pendingCommit?.cancel()
        pendingCommit = nil
        history.record(root)
    }

    /// Records shortly after the last call (color wells change continuously, with no end).
    func commitSoon() {
        pendingCommit?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commit() }
        pendingCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func setParam(_ node: UUID, _ name: String, _ value: NodeValue, record: Bool) {
        apply(GraphEditing.setParam(graph, node: node, param: name, value), changed: [node], record: record)
    }

    /// Stores a picked image file (upright, at most `maxImageSide`) as PNG in the graph.
    func setImage(_ node: UUID, _ name: String, fileData: Data) {
        guard let png = NodeImageImport.png(from: fileData, maxSide: maxImageSide) else {
            flash("That image couldn't be read.")
            return
        }
        let id = UUID()
        // Images live in the root graph, whatever level the Image node is at.
        var r = root.updatingSubgraph(at: path) { $0 = GraphEditing.setParam($0, node: node, param: name, .image(id)) }
        r.images[id] = png
        applyRoot(GraphEditing.pruneImages(r), changed: [node])
    }

    /// Typed code. Everything typed without a longer pause is one undo step.
    func setCode(_ node: UUID, _ code: String) {
        guard let n = graph.node(node), n.kind == .hlsl, n.code != code else { return }
        setParam(node, "code", .option(code), record: false)
        commitSoon()
    }

    func removeCodeInput(_ node: UUID, _ name: String) {
        // Its picture lives in the root.
        applyRoot(GraphEditing.pruneImages(root.updatingSubgraph(at: path) {
            $0 = GraphEditing.removeCodeInput(graph, node: node, name: name)
        }), changed: [node])
    }

    func toggleExposed(_ node: UUID, _ name: String) {
        apply(GraphEditing.toggleExposed(graph, node: node, param: name), changed: [])
    }

    /// Adds a node with its top-left at `point` (graph points) and selects it.
    func add(_ kind: NodeKind, at point: CGPoint) {
        add(.kind(kind), at: point, wire: nil)
    }

    /// Adds a wheel item (a custom node as an independent copy). With a dropped wire, links it
    /// to the new node's first compatible socket in the same undo step.
    func add(_ item: WheelItem, at point: CGPoint, wire: WireDrop?) {
        if case .kind(let kind) = item, blockedKinds.contains(kind) {
            flash(GraphEditing.loopMessage)
            return
        }
        if case .anchor(let choice) = item, choice.loops {
            flash(GraphEditing.loopMessage)
            return
        }
        if let reason = item.unusable(in: use) { flash(reason); return }
        var g = graph
        let at = SIMD2<Float>(Float(point.x), Float(point.y))
        let id: UUID
        var customImages: [UUID: Data] = [:]
        switch item {
        case .kind(let kind):
            id = g.add(kind, at: at)
            g = g.adapted(to: use)
            if kind == .colorLerp, let type = wire?.type, let i = g.nodes.firstIndex(where: { $0.id == id }) {
                g.nodes[i].params["mixType"] = .option(type.rawValue)
            }
        case .anchor(let choice):
            let node = choice.node(at: at)
            g.nodes.append(node)
            id = node.id
        case .custom(let c):
            // Images live in the root graph only, so the level gets the node without them.
            var lvl = g
            lvl.images = [:]
            let r = lvl.inserting(c, at: at)
            g = r.graph.adapted(to: use)
            g.images = graph.images
            id = r.id
            customImages = c.images
        }
        if let wire, let node = g.node(id) {
            if wire.source.isInput {
                if let out = GraphEditing.firstCompatibleOutput(of: node, for: wire.type) {
                    var linked = g
                    if (try? linked.connect(NodeLink(from: id, fromSocket: out,
                                                     to: wire.source.node, toSocket: wire.source.socket))) != nil {
                        g = linked
                    }
                }
            } else if let input = GraphEditing.firstCompatibleInput(of: node, for: wire.type),
                      case .connected(let linked) = GraphEditing.connect(
                        from: wire.source, to: SocketRef(node: id, socket: input, isInput: true), in: g) {
                g = linked
            }
        }
        var newRoot = root.updatingSubgraph(at: path) { $0 = g }
        for (k, v) in customImages where newRoot.images[k] == nil { newRoot.images[k] = v }
        applyRoot(newRoot, changed: [id])
        NodeLibrary.record(item)
        selection = id
        if graph.node(id)?.kind == .hlsl { codeNode = id }
    }

    /// Opens the add-node wheel (`screen` in canvas points, `graph` where the node goes).
    func openWheel(screen: CGPoint, graph point: CGPoint, wire: WireDrop? = nil) {
        menu = nil
        pinMenu = nil
        boxSelection = []
        wheel = WheelState(screen: screen, graph: point, wire: wire)
    }

    /// Closes the wheel; a dropped wire stays removed (as a drop on nothing always did).
    func dismissWheel() {
        wheel = nil
        if graph != root.subgraph(at: path) { apply(graph, changed: []) }
    }

    /// Group inputs / Group outputs stand for the open group's pins: never copied or removed.
    private func isPinNode(_ id: UUID) -> Bool {
        let k = graph.node(id)?.kind
        return k == .groupInputs || k == .groupOutputs
    }

    func duplicate(_ id: UUID) {
        guard !isPinNode(id), let d = GraphEditing.duplicate(id, in: graph) else { return }
        apply(d.graph, changed: [d.id])
        selection = d.id
    }

    func delete(_ ids: Set<UUID>) {
        let g = GraphEditing.delete(ids.filter { !isPinNode($0) }, in: graph)
        guard g != graph else { return }
        // Images live in the root: drop the ones nothing uses any more.
        applyRoot(GraphEditing.pruneImages(root.updatingSubgraph(at: path) { $0 = g }), changed: [])
        if let s = selection, graph.node(s) == nil { selection = nil }
        pruneBoxSelection()
        syncInspect()
    }

    /// Drops box-selected ids that are no longer at this level.
    private func pruneBoxSelection() {
        let kept = boxSelection.filter { graph.node($0) != nil }
        if kept != boxSelection { boxSelection = kept }
    }

    private var focus: GraphFocus {
        GraphFocus(path: path, selection: selection, box: boxSelection)
    }

    func pick(_ body: () -> Void) {
        let previous = focus
        body()
        let next = focus
        history.recordSelection(root, before: previous, after: next)
    }

    var copyIDs: Set<UUID> {
        let ids = boxSelection.isEmpty ? Set([selection].compactMap { $0 }) : boxSelection
        return ids.filter { id in graph.node(id).map { !GraphEditing.isFixed($0.kind) } ?? false }
    }

    var canPaste: Bool { doc?.nodeClipboard != nil }

    func copyNodes(_ ids: Set<UUID>) {
        var level = graph
        level.images = root.images
        guard let clip = GraphEditing.clipboard(ids, in: level) else { return }
        doc?.nodeClipboard = clip
        objectWillChange.send()
    }

    func paste(at point: CGPoint) {
        guard let clip = doc?.nodeClipboard?.adapted(to: use) else { return }
        if let reason = clip.unusable(in: use) { flash(reason); return }
        let copy = GraphEditing.duplicateSelection(Set(clip.nodes.map(\.id)), in: clip)
        let nodes = copy.graph.nodes.filter { copy.ids.contains($0.id) }
        guard !nodes.isEmpty else { return }
        let bounds = nodes.reduce(CGRect.null) { $0.union(NodeGeometry.rect($1)) }
        var offset = SIMD2<Float>(Float(point.x - bounds.midX), Float(point.y - bounds.midY))
        let occupied = Set(graph.nodes.map(\.position))
        while nodes.contains(where: { occupied.contains($0.position + offset) }) {
            offset += SIMD2<Float>(24, 24)
        }
        var level = graph
        for var node in nodes {
            node.position += offset
            level.nodes.append(node)
        }
        level.links += copy.graph.links.filter { copy.ids.contains($0.from) && copy.ids.contains($0.to) }
        // A reference copied alone can reconnect by name in its new graph.
        for n in nodes where n.routeRole == .reference && level.link(into: n.id, socket: "In") == nil {
            if let source = graph.declarations.first(where: { $0.name == n.name }) {
                try? level.connect(NodeLink(from: source.id, fromSocket: "Out", to: n.id, toSocket: "In"))
            }
        }
        var result = root.updatingSubgraph(at: path) { $0 = level }
        for (key, data) in clip.images where result.images[key] == nil { result.images[key] = data }
        if use == .layer, let material {
            var layers = material.layers
            layers.update(layerID) { $0.nodeGraph = result }
            if NodeDependencies.introducesCycle(from: material.layers, to: layers) {
                flash(GraphEditing.loopMessage)
                return
            }
        }
        commit()
        history.setFocus(focus)
        applyRoot(result, changed: copy.ids)
        selection = copy.ids.count == 1 ? copy.ids.first : nil
        boxSelection = copy.ids.count > 1 ? copy.ids : []
        history.setFocus(focus)
    }

    // MARK: Selection bar

    /// Copies the box-selected nodes (one undo step) and selects the copies.
    func duplicateBoxSelection() {
        let ids = boxSelection.filter { !isPinNode($0) }
        let d = GraphEditing.duplicateSelection(ids, in: graph)
        guard !d.ids.isEmpty else { return }
        apply(d.graph, changed: d.ids)
        boxSelection = d.ids
    }

    /// Removes the box-selected nodes (one undo step) and clears the selection.
    func deleteBoxSelection() {
        let ids = boxSelection
        boxSelection = []
        delete(ids)
    }

    /// Groups the box-selected nodes (one undo step) and selects the new group.
    func groupBoxSelection() {
        guard group(boxSelection) != nil else { return }
        boxSelection = []
    }

    // MARK: Groups

    /// Groups the nodes of this level (one undo step) and selects the new group. Returns its id.
    @discardableResult
    func group(_ ids: Set<UUID>) -> UUID? {
        guard let r = GraphEditing.group(ids, in: graph) else { return nil }
        apply(r.graph, changed: [])
        selection = r.group
        syncInspect()
        return r.group
    }

    /// Puts a group's inner nodes back at this level (one undo step).
    func ungroup(_ id: UUID) {
        guard graph.node(id)?.kind == .group else { return }
        apply(GraphEditing.ungroup(id, in: graph), changed: [])
        selection = nil
        syncInspect()
    }

    /// Renames a group of this level (blank names are ignored).
    func renameGroup(_ id: UUID, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = graph.nodes.firstIndex(where: { $0.id == id }),
              graph.nodes[i].kind == .group, graph.nodes[i].name != trimmed else { return }
        var g = graph
        g.nodes[i].name = trimmed
        apply(g, changed: [])
    }

    /// Saves a group of this level as a custom node ("My nodes").
    func saveCustomNode(_ id: UUID, name: String) {
        guard let n = graph.node(id), n.kind == .group else { return }
        doc?.saveCustomNode(name: name, group: n, from: root)
    }

    /// Shows a group's inner graph.
    func open(_ group: UUID) {
        guard graph.node(group)?.kind == .group, graph.node(group)?.routeRole == nil, root.subgraph(at: path + [group]) != nil else { return }
        if pendingCommit != nil { commit() }
        setPath(path + [group])
    }

    /// Goes back out to the level `depth` groups deep (0: the root).
    func goUp(toDepth depth: Int) {
        guard depth >= 0, depth < path.count else { return }
        if pendingCommit != nil { commit() }
        setPath(Array(path.prefix(depth)))
    }

    var locations: [NodeLocation] {
        NodeLocation.index(root, layers: layers, reader: layerID)
    }

    func reveal(_ target: NodeLocation, in size: CGSize) {
        guard let node = root.subgraph(at: target.path)?.node(target.node) else { return }
        if pendingCommit != nil { commit() }
        setPath(target.path)
        selection = target.node
        // Leave room for the inspector on the trailing edge.
        let available = max(180, size.width - 344)
        let rect = NodeGeometry.rect(node)
        let zoom = min(1.25, max(0.25, min((available - 12) / rect.width, (size.height - 32) / rect.height)))
        transform = CanvasTransform(scale: zoom, offset: CGPoint(
            x: available / 2 - rect.midX * zoom, y: size.height / 2 - rect.midY * zoom))
    }

    private func setPath(_ p: [UUID]) {
        path = p
        graph = root.subgraph(at: p) ?? root
        selection = nil
        boxSelection = []
        menu = nil
        pinMenu = nil
        wheel = nil
        if canvasSize.width > 0, canvasSize.height > 0 { fit(in: canvasSize) }
        refreshThumbnails()
        syncInspect()
    }

    /// The layer name, then the name of each open group, with the depth `goUp` takes back to it.
    var breadcrumb: [(title: String, depth: Int)] {
        var out: [(title: String, depth: Int)] = [(layerName, 0)]
        var level = root
        for (i, id) in path.enumerated() {
            guard let n = level.node(id), let sub = n.subgraph else { break }
            out.append((n.spec.label, i + 1))
            level = sub
        }
        return out
    }

    // MARK: Group pins (of the open group)

    func addPin(isInput: Bool, name: String, type: SocketType) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !trimmed.isEmpty else { return }
        let r = GraphEditing.addGroupPin(at: path, isInput: isInput, name: trimmed, type: type, in: root)
        guard r != root else { return }
        applyRoot(r, changed: [])
    }

    func renamePin(isInput: Bool, from: String, to: String) {
        let trimmed = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !trimmed.isEmpty else { return }
        let r = GraphEditing.renameGroupPin(at: path, isInput: isInput, from: from, to: trimmed, in: root)
        guard r != root else { return }
        applyRoot(r, changed: [])
        syncInspect()
    }

    func removePin(isInput: Bool, name: String) {
        guard !path.isEmpty else { return }
        let r = GraphEditing.removeGroupPin(at: path, isInput: isInput, name: name, in: root)
        guard r != root else { return }
        applyRoot(r, changed: [])
        syncInspect()
    }

    /// Splits the menu's pin into components (one undo step).
    func splitPin(_ m: PinMenu) {
        pinMenu = nil
        var g = graph
        g.splitPin(m.node, m.pin, isInput: m.isInput)
        guard g != graph else { return }
        apply(g, changed: [m.node])
    }

    /// Joins the menu's pin again, dropping the component wires (one undo step).
    func combinePin(_ m: PinMenu) {
        pinMenu = nil
        var g = graph
        g.combinePin(m.node, m.pin, isInput: m.isInput)
        guard g != graph else { return }
        apply(g, changed: [m.node])
        // A previewed component goes away with its split.
        syncInspect()
    }

    func undo() {
        // A color or ramp change still waiting to be recorded becomes its own step first.
        if pendingCommit != nil { commit() }
        guard let g = history.undo() else { return }
        restore(g)
    }

    func redo() {
        if pendingCommit != nil { commit() }
        guard let g = history.redo() else { return }
        restore(g)
    }

    /// Shows a root graph from history. The open path is cut back to the deepest group that
    /// still exists in it.
    private func restore(_ g: NodeGraph) {
        let graphChanged = root != g
        menu = nil
        root = g
        let kept = Self.longestResolvingPrefix(path, in: g)
        let levelChanged = kept != path
        path = kept
        graph = g.subgraph(at: kept) ?? g
        if graphChanged { store(g, changed: []) }
        if levelChanged {
            menu = nil
            pinMenu = nil
            wheel = nil
            if canvasSize.width > 0, canvasSize.height > 0 { fit(in: canvasSize) }
            refreshThumbnails()
        }
        if let saved = history.focus, saved.path == path {
            selection = saved.selection
            boxSelection = saved.box
        }
        if let s = selection, graph.node(s) == nil { selection = nil }
        pruneBoxSelection()
        syncInspect()
    }

    /// The longest prefix of `path` that `subgraph(at:)` resolves in `g`.
    static func longestResolvingPrefix(_ path: [UUID], in g: NodeGraph) -> [UUID] {
        var level = g
        var out: [UUID] = []
        for id in path {
            guard let n = level.node(id), n.kind == .group, let sub = n.subgraph else { break }
            out.append(id)
            level = sub
        }
        return out
    }

    // MARK: Preview

    /// The id the evaluator (and the inspect) uses for node `id` of the level being edited.
    func flatID(_ id: UUID) -> UUID {
        NodeGraph.flatID(id, path: path)
    }

    /// Shows the menu's output pin (or component) in the preview, or the layer again.
    func preview(_ m: PinMenu) {
        pinMenu = nil
        doc?.toggleNodeInspect(layer: layerID, node: flatID(m.node), socket: m.socket)
        syncInspect()
    }

    /// Whether an inspect target (flat ids) still exists in `graph` (the layer's root graph).
    static func inspectTargetExists(_ i: NodeInspect, in graph: NodeGraph) -> Bool {
        if let s = i.socket {
            return graph.expandedForEvaluation().resolve(OutputRef(node: i.node, socket: s)) != nil
        }
        return graph.node(i.node) != nil || graph.flattenedNodes().contains { $0.id == i.node }
    }

    // MARK: Thumbnails

    /// Re-reads every node's thumbnail (after the open layer finished an evaluation), keyed by
    /// the id at this level. A group shows the thumbnail of the node feeding its first output.
    func refreshThumbnails() {
        guard let doc else { return }
        let pictures = use == .layer ? doc.nodes.thumbnail(node:) : doc.shaders.nodes.thumbnail(node:)
        var out: [UUID: CGImage] = [:]
        var expanded: EvaluationGraph?
        for n in graph.nodes where NodeGeometry.hasThumbnail(n.kind) {
            var source: UUID? = flatID(n.id)
            if n.kind == .group {
                if expanded == nil { expanded = root.expandedForEvaluation() }
                source = Self.groupSource(n, flat: flatID(n.id), in: expanded!)
            }
            if let source, let img = pictures(source) { out[n.id] = img }
        }
        canvas.thumbnails = out
    }

    /// The flattened node feeding a group's first output (nil: no outputs, or nothing feeds it).
    static func groupSource(_ group: GraphNode, flat: UUID, in expanded: EvaluationGraph) -> UUID? {
        guard let pin = group.spec.outputs.first?.name else { return nil }
        return expanded.resolve(OutputRef(node: flat, socket: pin))?.node
    }

    /// The first output pin of a group (what tapping its thumbnail inspects).
    private func firstOutput(of id: UUID) -> String? {
        guard let n = graph.node(id), n.kind == .group else { return nil }
        return n.spec.outputs.first?.name
    }

    // MARK: Canvas

    /// Carries the canvas to a fit. A touch on it stops it.
    private let glide = Glide()

    func fit(in size: CGSize, gliding: Bool = false) {
        canvasSize = size
        let goal = CanvasTransform.fit(NodeGeometry.bounds(graph), in: size)
        glide.stop()
        guard gliding else { transform = goal; return }
        let start = SheetPlace(origin: transform.offset, scale: transform.scale)
        glide.start { [weak self] t in
            let next = start.toward(SheetPlace(origin: goal.offset, scale: goal.scale), t)
            self?.transform = CanvasTransform(scale: next.scale, offset: next.origin)
        }
    }

    /// Fits once, when the canvas first knows its size.
    func fitIfNeeded(in size: CGSize) {
        guard !fitted, size.width > 0, size.height > 0 else { return }
        fitted = true
        fit(in: size)
    }

    /// Point where a node added "at the canvas center" goes (its card centered there).
    func centerPoint(in size: CGSize) -> CGPoint {
        let c = transform.toGraph(CGPoint(x: size.width / 2, y: size.height / 2))
        return CGPoint(x: c.x - NodeGeometry.width / 2, y: c.y - 40)
    }

    func tap(at p: CGPoint) {
        glide.stop()
        menu = nil
        pinMenu = nil
        let gp = transform.toGraph(p)
        let previous = focus
        defer { history.recordSelection(root, before: previous, after: focus) }
        selection = NodeGeometry.node(at: gp, in: graph)
        // Empty canvas, or a node outside the box selection, ends the box selection.
        if !(selection.map { boxSelection.contains($0) } ?? false) { boxSelection = [] }
        if let id = selection, graph.node(id)?.kind == .hlsl, NodeGeometry.thumbnail(at: gp, in: graph) == nil { codeNode = id }
        // A thumbnail also toggles showing that node's result in the preview (a group's:
        // its first output, which the evaluator resolves to the inner source).
        if let id = NodeGeometry.thumbnail(at: gp, in: graph) {
            if graph.node(id)?.kind == .group {
                guard let pin = firstOutput(of: id) else { return }
                doc?.toggleNodeInspect(layer: layerID, node: flatID(id), socket: pin)
            } else {
                doc?.toggleNodeInspect(layer: layerID, node: flatID(id))
            }
            syncInspect()
        }
    }

    /// Mirrors the document's inspect onto the canvas (dropped if its node or pin is gone).
    func syncInspect() {
        var current: NodeInspect?
        if let i = doc?.nodeInspect, i.layer == layerID { current = i }
        if let i = current, !Self.inspectTargetExists(i, in: root) {
            doc?.clearNodeInspect()
            current = nil
        }
        if canvas.inspected != current { canvas.inspected = current }
    }

    /// Double-tap on a group opens it; on empty space it fits the graph.
    func doubleTap(at p: CGPoint, size: CGSize) {
        let point = transform.toGraph(p)
        guard let id = NodeGeometry.node(at: point, in: graph) else {
            if let link = NodeGeometry.wire(at: point, in: graph, scale: transform.scale) {
                addRoute(.junction, at: point, source: SocketRef(node: link.from, socket: link.fromSocket, isInput: false), replacing: link)
                return
            }
            fit(in: size, gliding: true)
            return
        }
        if graph.node(id)?.kind == .group {
            canvasSize = size
            open(id)
        }
    }

    /// Long-press: a node's menu, or (empty space) the add-node point. Returns that point.
    func longPress(at p: CGPoint) -> CGPoint? {
        let gp = transform.toGraph(p)
        if let s = NodeGeometry.socket(at: gp, in: graph, scale: transform.scale),
           let m = pinMenu(for: s, at: p) {
            menu = nil
            pinMenu = m
            return nil
        }
        pinMenu = nil
        if let id = NodeGeometry.node(at: gp, in: graph) {
            pick { selection = id }
            menu = (id, p)
            return nil
        }
        menu = nil
        return gp
    }

    /// The menu for a vector or color pin (Split), a component of a split pin (Combine), and
    /// any output (Preview; not on Group inputs, which only stand for the group's inputs);
    /// nil for value input pins.
    private func pinMenu(for s: SocketRef, at p: CGPoint) -> PinMenu? {
        if graph.node(s.node)?.routeRole != nil { return nil }
        let canPreview = !s.isInput && graph.node(s.node)?.kind != .groupInputs
        if let parent = NodeSockets.parent(of: s.socket) {
            return PinMenu(node: s.node, pin: parent.pin, socket: s.socket, isInput: s.isInput, showsSplit: true,
                           canSplit: false, canPreview: canPreview, point: p)
        }
        guard let t = NodeGeometry.socketType(s, in: graph) else { return nil }
        let splittable = !NodeSockets.components(t).isEmpty
        guard splittable || canPreview else { return nil }
        return PinMenu(node: s.node, pin: s.socket, socket: s.socket, isInput: s.isInput, showsSplit: splittable,
                       canSplit: true, canPreview: canPreview, point: p)
    }

    /// Two-finger pan or pinch may start: nothing is dragged, or only the canvas (they take over).
    var mayZoom: Bool {
        guard let drag else { return true }
        if case .canvas = drag { return true }
        return false
    }

    /// A drag starts: a socket starts a wire, a node moves (with the whole box selection when it
    /// is part of it), and empty canvas pans, or with the Pencil draws a selection box.
    func dragBegan(at p: CGPoint, isPencil: Bool = false) {
        glide.stop()
        menu = nil
        pinMenu = nil
        let gp = transform.toGraph(p)
        if let s = NodeGeometry.socket(at: gp, in: graph, scale: transform.scale) {
            let w = GraphEditing.beginWire(at: s, in: graph)
            if w.graph != graph { graph = w.graph }
            boxSelection = []
            drag = .wire(w.source)
            canvas.liveWire = (w.source, gp)
        } else if let id = NodeGeometry.node(at: gp, in: graph), let n = graph.node(id) {
            let grab = CGPoint(x: gp.x - CGFloat(n.position.x), y: gp.y - CGFloat(n.position.y))
            if n.kind == .frame, NodeFrame.cornerRect(n).contains(gp) {
                let r = NodeGeometry.rect(n)
                boxSelection = []
                drag = .resize(id, grab: CGPoint(x: gp.x - r.maxX, y: gp.y - r.maxY))
                selection = id
            } else if boxSelection.contains(id) {
                drag = .selection(id, grab: grab, start: n.position)
            } else if n.kind == .frame {
                boxSelection = []
                drag = .frame(NodeFrame.members(n, in: graph).union([id]), grab: grab, start: n.position)
                selection = id
            } else {
                boxSelection = []
                drag = .node(id, grab: grab)
                selection = id
            }
        } else if isPencil {
            drag = .box(start: p)
            canvas.box = CGRect(origin: p, size: .zero)
        } else {
            drag = .canvas(start: transform.offset)
        }
    }

    func dragChanged(to p: CGPoint, translation: CGSize) {
        guard let drag else { return }
        let gp = transform.toGraph(p)
        switch drag {
        case .node(let id, let grab):
            canvas.movingNode = (id, SIMD2<Float>(Float(gp.x - grab.x), Float(gp.y - grab.y)))
        case .selection(_, let grab, let start):
            let at = SIMD2<Float>(Float(gp.x - grab.x), Float(gp.y - grab.y))
            canvas.movingSelection = (boxSelection, at - start)
        case .frame(let ids, let grab, let start):
            canvas.movingSelection = (ids, SIMD2<Float>(Float(gp.x - grab.x), Float(gp.y - grab.y)) - start)
        case .resize(let id, let grab):
            guard let n = graph.node(id) else { return }
            canvas.sizingFrame = (id, CGSize(width: gp.x - grab.x - CGFloat(n.position.x),
                                             height: gp.y - grab.y - CGFloat(n.position.y)))
        case .box(let start):
            canvas.box = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                                width: abs(p.x - start.x), height: abs(p.y - start.y))
        case .wire(let source):
            canvas.liveWire = (source, gp)
        case .canvas(let start):
            transform.offset = CGPoint(x: start.x + translation.width, y: start.y + translation.height)
        }
    }

    func dragEnded(at p: CGPoint) {
        let current = drag
        drag = nil
        canvas.liveWire = nil
        let moved = canvas.movingNode
        canvas.movingNode = nil
        let movedSelection = canvas.movingSelection
        canvas.movingSelection = nil
        canvas.box = nil
        let sized = canvas.sizingFrame
        canvas.sizingFrame = nil
        guard let current else { return }
        switch current {
        case .node(let id, _):
            guard let moved, moved.id == id else { return }
            apply(GraphEditing.move(graph, node: id, to: moved.position), changed: [])
        case .resize(let id, _):
            if let sized, sized.id == id { resizeFrame(id, to: sized.size) }
        case .selection, .frame:
            guard let m = movedSelection, m.delta != .zero else { return }
            apply(GraphEditing.move(graph, nodes: m.ids, by: m.delta), changed: [])
        case .box(let start):
            let a = transform.toGraph(start)
            let b = transform.toGraph(p)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            let previous = focus
            defer { history.recordSelection(root, before: previous, after: focus) }
            boxSelection = NodeGeometry.nodes(touching: r, in: graph)
            if !boxSelection.isEmpty {
                selection = nil
                menu = nil
            }
        case .wire(let source):
            let target = NodeGeometry.socket(at: transform.toGraph(p), in: graph, scale: transform.scale)
            if target == nil, graph == root.subgraph(at: path), NodeGeometry.node(at: transform.toGraph(p), in: graph) == nil,
               let type = NodeGeometry.socketType(source, in: graph) {
                openWheel(screen: p, graph: transform.toGraph(p), wire: WireDrop(source: source, type: type))
                return
            }
            switch GraphEditing.connect(from: source, to: target, in: graph) {
            case .connected(let g):
                apply(g, changed: Set([source.isInput ? source.node : target?.node].compactMap { $0 }))
            case .rejected(let message):
                if let message { flash(message) }
                // A detached wire dropped on nothing stays removed.
                if graph != root.subgraph(at: path) { apply(graph, changed: []) }
            }
        case .canvas:
            break
        }
    }

    func pinchBegan() {
        glide.stop()
        pinchBase = transform
    }

    func pinchChanged(scale: CGFloat, center: CGPoint) {
        guard let base = pinchBase else { return }
        transform = base.zoomed(by: scale, around: center)
    }

    func pinchEnded() { pinchBase = nil }

    func pan(by delta: CGSize) {
        glide.stop()
        transform.offset = CGPoint(x: transform.offset.x + delta.width, y: transform.offset.y + delta.height)
    }
}

/// A Transform node's handles in the preview window.
extension NodeWorkspaceModel: TransformHandles {
    var transformFrame: TransformFrame? {
        guard use == .layer, boxSelection.isEmpty, let id = selection, let node = graph.node(id), node.kind == .transform,
              let doc, let m = material, doc.materials[safe: doc.activeMaterial] === m else { return nil }
        let offset = NodeCard.vector(node.value("offset"))
        func number(_ name: String) -> Float { NodeCard.float(node.value(name)) }
        return TransformFrame(node: id, size: SIMD2(Float(m.width), Float(m.height)), offset: SIMD2(offset.x, offset.y),
                              rotation: number("rotation"), scale: SIMD2(number("scaleX"), number("scaleY")))
    }

    func moveTransform(to frame: TransformFrame) {
        guard let node = graph.node(frame.node) else { return }
        var offset = NodeCard.vector(node.value("offset"))
        offset.x = frame.offset.x
        offset.y = frame.offset.y
        var g = graph
        let values: [(String, NodeValue)] = [("offset", .vector(offset)), ("rotation", .float(frame.rotation)),
                                             ("scaleX", .float(frame.scale.x)), ("scaleY", .float(frame.scale.y))]
        for (name, value) in values where node.value(name) != value {
            g = GraphEditing.setParam(g, node: frame.node, param: name, value)
        }
        guard g != graph else { return }
        apply(g, changed: [frame.node], record: false)
    }

    func endTransform() { commit() }
}

/// The full-screen node workspace (layout A): top bar, graph canvas, settings card, and a
/// slot for the floating preview.
struct NodeWorkspace: View {
    @Bindable var doc: PaintDocument
    @StateObject private var model: NodeWorkspaceModel
    @AppStorage("nodes.previewVisible") private var previewVisible = true
    @State private var browser: BrowserMode?
    @State private var savingPreset = false
    @State private var sharing: SharedFile?
    @State private var presetName = ""
    @State private var canvasSize: CGSize = .zero

    init(doc: PaintDocument, target: NodeTarget) {
        self.doc = doc
        _model = StateObject(wrappedValue: NodeWorkspaceModel(doc: doc, target: target))
    }

    private var isShader: Bool { model.use != .layer }

    var body: some View {
        let _ = doc.changes
        VStack(spacing: 0) {
            topBar
            Divider()
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    GraphCanvas(model: model, onAddNode: { point in
                        model.openWheel(screen: model.transform.toScreen(point), graph: point)
                    })
                    codeEditor(in: geo.size)
                    if previewVisible { previewWindow(in: geo.size) }
                    if model.boxSelection.isEmpty, let id = model.selection, model.graph.node(id) != nil,
                       model.menu == nil, model.pinMenu == nil {
                        NodeCard(model: model, nodeID: id)
                            .frame(width: 320)
                            .frame(maxHeight: max(120, geo.size.height - 24))
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    if !model.boxSelection.isEmpty {
                        SelectionBar(model: model)
                            .padding(.top, 12)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    ZStack {
                        if let w = model.wheel {
                            NodeWheelView(
                                use: model.use, input:model.ringInput,state: w, size: geo.size,
                                // Inside a group there is no Output to add (the group's outputs take its place).
                                hasOutput: model.graph.outputNode != nil || !model.path.isEmpty,
                                blocked: model.blockedKinds, custom: doc.customNodes, anchors: model.anchorChoices,
                                routes: model.graph.declarations,
                                onRoute: { role, source in
                                    let from = w.wire?.source.isInput == true ? w.wire?.source : nil
                                    model.addRoute(role, at: w.graph, source: source?.isInput == true ? nil : source, into: from)
                                },
                                onPick: { item in
                                    // The wheel stays open, so there's something else to pick.
                                    if let reason = item.unusable(in: model.use) { model.flash(reason); return }
                                    model.wheel = nil
                                    model.add(item, at: w.graph, wire: w.wire)
                                },
                                onDismiss: { model.dismissWheel() },
                                onSearch: { browser = .add },
                                onRename: { c, name in doc.renameCustomNode(c.id, to: name) },
                                onDelete: { c in doc.deleteCustomNode(c.id) })
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                        }
                    }
                    .allowsHitTesting(model.wheel != nil)
                    .animation(.easeOut(duration: 0.12), value: model.wheel == nil)
                    if let pin = model.pinMenu {
                        PinMenuView(model: model, menu: pin)
                            .position(x: min(max(pin.point.x + 90, 100), geo.size.width - 100),
                                      y: min(max(pin.point.y, 76), geo.size.height - 76))
                    }
                    if let menu = model.menu, let node = model.graph.node(menu.node) {
                        NodeMenu(model: model, node: node)
                            .position(x: min(max(menu.at.x + 90, 100), geo.size.width - 100),
                                      y: min(max(menu.at.y, 76), geo.size.height - 76))
                    }
                }
                .onAppear { canvasSize = geo.size; model.fitIfNeeded(in: geo.size) }
                .onChange(of: geo.size) { _, s in canvasSize = s; model.fitIfNeeded(in: s) }
            }
            .clipped()
        }
        .background(Theme.canvas)
        .background(shortcuts)
        .sheet(item: $browser) { mode in
            NodeBrowser(mode: mode, model: model, custom: doc.customNodes, size: canvasSize)
        }
        .onAppear {
            model.refreshThumbnails()
            model.syncInspect()
        }
        .onChange(of: doc.nodeThumbnailRevision) { _, _ in model.refreshThumbnails() }
        .onChange(of: previewVisible) { _, visible in
            // Inspecting a step shows in the preview; hiding it goes back to the layer.
            if !visible {
                doc.clearNodeInspect()
                model.syncInspect()
            }
        }
        .sheet(item: $sharing) { ShareSheet(items: $0.urls) }
        .alert(isShader ? "Save to the Library" : "Save as node preset", isPresented: $savingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") { savePreset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.use == .post ? "It's kept on this iPad, under Shaders, and can be used in any project."
                 : isShader ? "It's kept on this iPad, under Shaders, and can be used for any material in any project."
                 : "Presets are kept on this iPad and can be added to any project.")
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { doc.closeNodeWorkspace() } label: {
                Label("Done", icon: "left").labelStyle(.titleAndIcon)
                    .frame(minHeight: 44)
            }
            breadcrumb
                .frame(maxWidth: .infinity)
            ToggleIcon(on: false, systemImage: "undo", label: "Undo") { model.undo() }
                .disabled(!model.history.canUndo)
            ToggleIcon(on: false, systemImage: "redo", label: "Redo") { model.redo() }
                .disabled(!model.history.canRedo)
            ToggleIcon(on: false, systemImage: "plus", label: "Add node") {
                model.openWheel(screen: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2),
                                graph: model.centerPoint(in: canvasSize))
            }
            Button {
                presetName = model.use == .material ? doc.activeMaterialObject.name : model.layerName
                savingPreset = true
            } label: {
                Text(isShader ? "Save to Library" : "Save preset").frame(minHeight: 44)
            }
            ToggleIcon(on: previewVisible, systemImage: "cube", label: "Preview window") { previewVisible.toggle() }
            Menu {
                Button("Copy", icon: "duplicate") { model.copyNodes(model.copyIDs) }
                    .keyboardShortcut("c", modifiers: .command)
                    .disabled(model.copyIDs.isEmpty)
                Button("Paste", icon: "paste") {
                    model.paste(at: model.centerPoint(in: canvasSize))
                }
                .keyboardShortcut("v", modifiers: .command)
                .disabled(!model.canPaste)
                Divider()
                Button("Find in graph", icon: "search") {
                    model.dismissWheel()
                    browser = .find
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("My nodes in the Library", icon: "library") {
                    model.dismissWheel()
                    doc.library = LibraryRequest(tab: .nodes) { node in
                        model.add(.custom(node), at: model.centerPoint(in: canvasSize), wire: nil)
                    }
                }
                if isShader {
                    Button("Share HLSL", icon: "export") { shareCode() }
                } else {
                    Button("Re-bake model maps", icon: "rotate") { rebake() }
                }
                Button("Arrange nodes", icon: "arrange") {
                    let arranged = GraphEditing.arranged(model.graph)
                    if arranged != model.graph { model.apply(arranged, changed: []) }
                    model.fit(in: canvasSize, gliding: true)
                }
                Button("Fit", icon: "expand") { model.fit(in: canvasSize, gliding: true) }
                Button("Delete selection", icon: "trash", role: .destructive) {
                    if let s = model.selection { model.delete([s]) }
                }
                .disabled(model.selection == nil || model.selection == model.graph.outputNode?.id || model.selection.flatMap { model.graph.node($0) }?.kind.isPaintSource == true)
            } label: {
                Icon("more").frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Theme.bar)
    }

    /// The layer name and each open group, joined by "›"; tapping one goes back to it.
    private var breadcrumb: some View {
        let parts = model.breadcrumb
        return HStack(spacing: 4) {
            ForEach(parts.indices, id: \.self) { i in
                let part = parts[i]
                if part.depth > 0 {
                    Text("\u{203A}").font(.panelTitle).foregroundStyle(Theme.dim)
                }
                if part.depth == parts.count - 1 {
                    Text(part.title).font(.panelTitle).lineLimit(1)
                } else {
                    Button { model.goUp(toDepth: part.depth) } label: {
                        Text(part.title).font(.panelTitle).lineLimit(1).frame(minHeight: 44)
                    }
                }
            }
        }
    }

    /// The code of the HLSL node that was tapped, beside its settings.
    @ViewBuilder
    private func codeEditor(in size: CGSize) -> some View {
        if let id = model.codeNode, model.boxSelection.isEmpty, let node = model.graph.node(id) {
            CodeEditor(model: model, node: node, problems: model.problems, isWorking: doc.shaders.nodes.isWorking)
                .frame(width: max(320, size.width - 356), height: max(200, size.height - 24))
                .padding(12)
        }
    }

    private func shareCode() {
        do {
            sharing = SharedFile(urls: try model.use == .post ? doc.postFiles() : doc.shaderFiles(doc.activeMaterialObject))
        } catch {
            doc.errorMessage = error.localizedDescription
        }
    }

    /// The floating live preview of the model (or UV layout).
    private func previewWindow(in size: CGSize) -> some View {
        NodePreviewWindow(doc: doc, container: size, handles: model, frame: model.transformFrame, hasUV: model.use != .post)
    }

    /// ⌘Z / ⇧⌘Z act on the workspace history (the painter's shortcuts are off meanwhile).
    private var shortcuts: some View {
        ZStack {
            Button("Undo") { model.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func rebake() {
        doc.rebakeModelMaps()
        doc.requestRedraw()
        doc.flash("Re-baking model maps.")
    }

    private func savePreset() {
        doc.saveNodePreset(named: presetName, graph: model.root, isShader ? .shader : .layer)
    }
}
