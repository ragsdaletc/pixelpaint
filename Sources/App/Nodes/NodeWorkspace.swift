import CoreGraphics
import Foundation
import SwiftUI

/// Canvas state that changes on every frame of a pan, pinch or drag, or with each
/// evaluation. Only the canvas observes it, so the settings card doesn't re-render then.
final class CanvasState: ObservableObject {
    @Published var transform = CanvasTransform()
    /// The wire being dragged: from this output to a point on the canvas (graph points).
    @Published var liveWire: (source: SocketRef, end: CGPoint)?
    /// The node being dragged and where it is now (the graph changes on drop).
    @Published var movingNode: (id: UUID, position: SIMD2<Float>)?
    @Published var thumbnails: [UUID: CGImage] = [:]
    /// The node or output pin whose result the preview shows (inspect a step; flat node id).
    @Published var inspected: NodeInspect?
}

/// The Split / Combine / Preview menu of a long-pressed pin; `point` is in canvas screen points.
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
    /// Preview is offered (outputs).
    let canPreview: Bool
    let point: CGPoint
}

/// State of one open node workspace: the graph being edited, its own undo history and the
/// selection. Edits go straight to the layer (`setNodeGraph(undoable: false)`) so the
/// result stays live; the painter gets one undo step when the workspace closes.
final class NodeWorkspaceModel: ObservableObject {
    let layerID: UUID
    let canvas = CanvasState()
    private weak var doc: PaintDocument?

    @Published private(set) var graph: NodeGraph
    @Published private(set) var history = GraphHistory()
    @Published var selection: UUID?
    /// The node whose Duplicate / Delete menu is showing, and where (screen points).
    @Published var menu: (node: UUID, at: CGPoint)?
    /// The pin whose Split / Combine menu is showing.
    @Published var pinMenu: PinMenu?

    private enum Drag {
        case node(UUID, grab: CGPoint)
        case wire(SocketRef)
        case canvas(start: CGPoint)
    }
    private var drag: Drag?
    private var pinchBase: CanvasTransform?
    private var pendingCommit: DispatchWorkItem?
    private var fitted = false

    init(doc: PaintDocument, layerID: UUID) {
        self.doc = doc
        self.layerID = layerID
        var g = NodeGraph.empty()
        for m in doc.materials {
            if let found = m.layers.find(layerID)?.nodeGraph { g = found }
        }
        graph = g
        history.record(g)
    }

    var transform: CanvasTransform {
        get { canvas.transform }
        set { canvas.transform = newValue }
    }

    // MARK: Layer info

    private var material: PaintMaterial? {
        doc?.materials.first { $0.layers.find(layerID) != nil }
    }

    var layerName: String { material?.layers.find(layerID)?.name ?? "Node layer" }

    /// Layer inputs and images that point at nothing, or inputs that read this layer back
    /// (orange outline).
    var unresolved: Set<UUID> {
        guard let m = material else { return [] }
        return Set(NodeDependencies.unresolvedInputs(graph, in: m.layers, layer: layerID))
    }

    /// Node kinds that can't be added: Everything below when a layer below reads this one.
    var blockedKinds: Set<NodeKind> {
        guard let m = material, NodeDependencies.everythingBelowMakesLoop(for: layerID, in: m.layers) else { return [] }
        return [.everythingBelow]
    }

    /// Layers a Layer input may read (the rest are greyed out), and every layer to list.
    var layerChoices: (rows: [LayerRowItem], readable: Set<UUID>) {
        guard let m = material else { return ([], []) }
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
    var activePaletteID: UUID? { doc?.activePaletteID }

    /// Largest side an imported picture keeps: the material's texture size, at most 2048.
    var maxImageSide: Int {
        guard let m = material else { return 2048 }
        return min(2048, max(1, max(m.width, m.height)))
    }

    func flash(_ message: String) { doc?.flash(message) }

    // MARK: Editing

    /// Shows the graph, re-evaluates `changed` (plus whatever the evaluator finds changed),
    /// and, with `record`, makes it a workspace undo step.
    func apply(_ g: NodeGraph, changed: Set<UUID>, record: Bool = true) {
        graph = g
        doc?.setNodeGraph(g, layer: layerID, changed: changed, undoable: false)
        if record { commit() }
    }

    /// Records the current graph as an undo step (end of a slider drag).
    func commit() {
        pendingCommit?.cancel()
        pendingCommit = nil
        history.record(graph)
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
        var g = graph
        g.images[id] = png
        g = GraphEditing.setParam(g, node: node, param: name, .image(id))
        apply(GraphEditing.pruneImages(g), changed: [node])
    }

    func toggleExposed(_ node: UUID, _ name: String) {
        apply(GraphEditing.toggleExposed(graph, node: node, param: name), changed: [])
    }

    /// Adds a node with its top-left at `point` (graph points) and selects it.
    func add(_ kind: NodeKind, at point: CGPoint) {
        if blockedKinds.contains(kind) {
            flash(GraphEditing.loopMessage)
            return
        }
        var g = graph
        let id = g.add(kind, at: SIMD2<Float>(Float(point.x), Float(point.y)))
        apply(g, changed: [id])
        selection = id
    }

    func duplicate(_ id: UUID) {
        guard let d = GraphEditing.duplicate(id, in: graph) else { return }
        apply(d.graph, changed: [d.id])
        selection = d.id
    }

    func delete(_ ids: Set<UUID>) {
        let g = GraphEditing.delete(ids, in: graph)
        guard g != graph else { return }
        apply(g, changed: [])
        if let s = selection, g.node(s) == nil { selection = nil }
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

    private func restore(_ g: NodeGraph) {
        graph = g
        doc?.setNodeGraph(g, layer: layerID, changed: [], undoable: false)
        if let s = selection, g.node(s) == nil { selection = nil }
        syncInspect()
    }

    // MARK: Preview

    /// The group path of the level being edited (outermost first); the root for now.
    var path: [UUID] { [] }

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

    /// Whether an inspect target still exists in `graph` (the layer's root graph).
    static func inspectTargetExists(_ i: NodeInspect, in graph: NodeGraph) -> Bool {
        if let s = i.socket {
            return graph.expandedForEvaluation().resolve(OutputRef(node: i.node, socket: s)) != nil
        }
        return graph.node(i.node) != nil || graph.flattenedNodes().contains { $0.id == i.node }
    }

    // MARK: Thumbnails

    /// Re-reads every node's thumbnail (after the open layer finished an evaluation).
    func refreshThumbnails() {
        guard let doc else { return }
        var out: [UUID: CGImage] = [:]
        for n in graph.nodes where NodeGeometry.hasThumbnail(n.kind) {
            if let img = doc.nodes.thumbnail(node: n.id) { out[n.id] = img }
        }
        canvas.thumbnails = out
    }

    // MARK: Canvas

    func fit(in size: CGSize) {
        transform = CanvasTransform.fit(NodeGeometry.bounds(graph), in: size)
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
        menu = nil
        pinMenu = nil
        let gp = transform.toGraph(p)
        selection = NodeGeometry.node(at: gp, in: graph)
        // A thumbnail also toggles showing that node's result in the preview.
        if let id = NodeGeometry.thumbnail(at: gp, in: graph) {
            doc?.toggleNodeInspect(layer: layerID, node: flatID(id))
            syncInspect()
        }
    }

    /// Mirrors the document's inspect onto the canvas (dropped if its node or pin is gone).
    func syncInspect() {
        var current: NodeInspect?
        if let i = doc?.nodeInspect, i.layer == layerID { current = i }
        if let i = current, !Self.inspectTargetExists(i, in: graph) {
            doc?.clearNodeInspect()
            current = nil
        }
        if canvas.inspected != current { canvas.inspected = current }
    }

    /// Double-tap on empty space fits the graph.
    func doubleTap(at p: CGPoint, size: CGSize) {
        if NodeGeometry.node(at: transform.toGraph(p), in: graph) == nil { fit(in: size) }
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
            selection = id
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

    func dragBegan(at p: CGPoint) {
        menu = nil
        pinMenu = nil
        let gp = transform.toGraph(p)
        if let s = NodeGeometry.socket(at: gp, in: graph, scale: transform.scale),
           let w = GraphEditing.beginWire(at: s, in: graph) {
            if w.graph != graph { graph = w.graph }
            drag = .wire(w.source)
            canvas.liveWire = (w.source, gp)
        } else if let id = NodeGeometry.node(at: gp, in: graph), let n = graph.node(id) {
            let grab = CGPoint(x: gp.x - CGFloat(n.position.x), y: gp.y - CGFloat(n.position.y))
            drag = .node(id, grab: grab)
            selection = id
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
        guard let current else { return }
        switch current {
        case .node(let id, _):
            guard let moved, moved.id == id else { return }
            apply(GraphEditing.move(graph, node: id, to: moved.position), changed: [])
        case .wire(let source):
            let target = NodeGeometry.socket(at: transform.toGraph(p), in: graph, scale: transform.scale)
            switch GraphEditing.connect(from: source, to: target, in: graph) {
            case .connected(let g):
                apply(g, changed: Set([target?.node].compactMap { $0 }))
            case .rejected(let message):
                if let message { flash(message) }
                // A detached wire dropped on nothing stays removed.
                if graph != history.current { apply(graph, changed: []) }
            }
        case .canvas:
            break
        }
    }

    func pinchBegan() { pinchBase = transform }

    func pinchChanged(scale: CGFloat, center: CGPoint) {
        guard let base = pinchBase else { return }
        transform = base.zoomed(by: scale, around: center)
    }

    func pinchEnded() { pinchBase = nil }

    func pan(by delta: CGSize) {
        transform.offset = CGPoint(x: transform.offset.x + delta.width, y: transform.offset.y + delta.height)
    }
}

/// The full-screen node workspace (layout A): top bar, graph canvas, settings card, and a
/// slot for the floating preview.
struct NodeWorkspace: View {
    @ObservedObject var doc: PaintDocument
    @StateObject private var model: NodeWorkspaceModel
    @AppStorage("nodes.previewVisible") private var previewVisible = true
    @State private var libraryPoint: CGPoint?
    @State private var showLibrary = false
    @State private var savingPreset = false
    @State private var presetName = ""
    @State private var canvasSize: CGSize = .zero

    init(doc: PaintDocument, layerID: UUID) {
        self.doc = doc
        _model = StateObject(wrappedValue: NodeWorkspaceModel(doc: doc, layerID: layerID))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    GraphCanvas(model: model, onAddNode: { point in
                        libraryPoint = point
                        showLibrary = true
                    })
                    if previewVisible { previewWindow(in: geo.size) }
                    if let id = model.selection, model.graph.node(id) != nil, model.menu == nil, model.pinMenu == nil {
                        NodeCard(model: model, nodeID: id)
                            .frame(width: 320)
                            .frame(maxHeight: max(120, geo.size.height - 24))
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    if let pin = model.pinMenu {
                        PinMenuView(model: model, menu: pin)
                            .position(x: min(max(pin.point.x + 90, 100), geo.size.width - 100),
                                      y: min(max(pin.point.y, 60), geo.size.height - 60))
                    }
                    if let menu = model.menu, let node = model.graph.node(menu.node) {
                        NodeMenu(model: model, node: node)
                            .position(x: min(max(menu.at.x + 90, 100), geo.size.width - 100),
                                      y: min(max(menu.at.y, 60), geo.size.height - 60))
                    }
                }
                .onAppear { canvasSize = geo.size; model.fitIfNeeded(in: geo.size) }
                .onChange(of: geo.size) { _, s in canvasSize = s; model.fitIfNeeded(in: s) }
            }
            .clipped()
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { toast }
        .background(shortcuts)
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
        .sheet(isPresented: $showLibrary) {
            NodeLibrary(hasOutput: model.graph.outputNode != nil, blocked: model.blockedKinds) { kind in
                let point = libraryPoint ?? model.centerPoint(in: canvasSize)
                model.add(kind, at: point)
            }
        }
        .alert("Save as node preset", isPresented: $savingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") { savePreset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Presets are kept on this iPad and can be added to any project.")
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { doc.closeNodeWorkspace() } label: {
                Label("Done", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                    .frame(minHeight: 44)
            }
            Text(model.layerName)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Button { model.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
            }
            .disabled(!model.history.canUndo)
            .accessibilityLabel("Undo")
            Button { model.redo() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44)
            }
            .disabled(!model.history.canRedo)
            .accessibilityLabel("Redo")
            Button {
                libraryPoint = nil
                showLibrary = true
            } label: {
                Label("Node", systemImage: "plus").frame(minHeight: 44)
            }
            Button {
                presetName = model.layerName
                savingPreset = true
            } label: {
                Text("Save preset").frame(minHeight: 44)
            }
            Toggle(isOn: $previewVisible) {
                Label("Preview", systemImage: "cube")
            }
            .toggleStyle(.button)
            Menu {
                Button("Re-bake model maps", systemImage: "arrow.clockwise") { rebake() }
                Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") { model.fit(in: canvasSize) }
                Button("Delete selection", systemImage: "trash", role: .destructive) {
                    if let s = model.selection { model.delete([s]) }
                }
                .disabled(model.selection == nil || model.selection == model.graph.outputNode?.id)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)
    }

    /// The floating live preview of the model (or UV layout).
    private func previewWindow(in size: CGSize) -> some View {
        NodePreviewWindow(doc: doc, container: size)
    }

    private var toast: some View {
        Group {
            if let message = doc.toast {
                Text(message)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 64)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: doc.toast)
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
        doc.saveNodePreset(named: presetName, graph: model.graph)
    }
}
