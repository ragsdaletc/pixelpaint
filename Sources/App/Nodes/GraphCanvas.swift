import SwiftUI
import UIKit

/// The graph canvas: dotted background, wires, node cards, and one UIKit gesture layer on
/// top. One finger or Pencil drags nodes and wires; on empty space a finger drags the canvas
/// and the Pencil draws a selection box (dragging a selected node moves them all); two
/// fingers pan and pinch; a two-finger tap undoes; double-tap on a group opens it, on empty space fits;
/// long-press opens a node's menu or (empty space) the node library.
struct GraphCanvas: View {
    @ObservedObject var model: NodeWorkspaceModel
    @ObservedObject var canvas: CanvasState
    /// Asks for the node library; the node goes at this graph point.
    let onAddNode: (CGPoint) -> Void

    init(model: NodeWorkspaceModel, onAddNode: @escaping (CGPoint) -> Void) {
        self.model = model
        _canvas = ObservedObject(wrappedValue: model.canvas)
        self.onAddNode = onAddNode
    }

    /// The graph as drawn: a node (or box selection) being dragged sits where the finger is.
    private var shownGraph: NodeGraph {
        if let s = canvas.sizingFrame {
            var g = model.graph
            for i in g.nodes.indices where g.nodes[i].id == s.id { NodeFrame.setSize(s.size, on: &g.nodes[i]) }
            return g
        }
        if let s = canvas.movingSelection {
            return GraphEditing.move(model.graph, nodes: s.ids, by: s.delta)
        }
        guard let m = canvas.movingNode else { return model.graph }
        return GraphEditing.move(model.graph, node: m.id, to: m.position)
    }

    var body: some View {
        GeometryReader { geo in
            let t = canvas.transform
            let graph = shownGraph
            let unresolved = model.unresolved
            let connected = GraphEditing.connectedSockets(graph)
            let inspect = canvas.inspected
            let boxed = model.boxSelection
            ZStack(alignment: .topLeading) {
                DotGrid(transform: t)
                ForEach(graph.nodes.filter { $0.kind == .frame }) { node in
                    NodeFrameView(node: node, selected: boxed.isEmpty ? model.selection == node.id : boxed.contains(node.id))
                        .scaleEffect(t.scale, anchor: .topLeading)
                        .offset(x: CGFloat(node.position.x) * t.scale + t.offset.x,
                                y: CGFloat(node.position.y) * t.scale + t.offset.y)
                }
                .allowsHitTesting(false)
                WireLayer(graph: graph, transform: t, live: canvas.liveWire)
                ForEach(graph.nodes.filter { $0.kind != .frame }) { node in
                    let target = inspect?.node == model.flatID(node.id) ? inspect : nil
                    NodeView(node: node, connected: Self.connectedNames(node.id, connected),
                             thumbnail: canvas.thumbnails[node.id],
                             selected: boxed.isEmpty ? model.selection == node.id : boxed.contains(node.id),
                             unresolved: unresolved.contains(node.id),
                             inspected: target != nil && target?.socket == nil,
                             previewedSocket: target?.socket)
                        .scaleEffect(t.scale, anchor: .topLeading)
                        .offset(x: CGFloat(node.position.x) * t.scale + t.offset.x,
                                y: CGFloat(node.position.y) * t.scale + t.offset.y)
                }
                .allowsHitTesting(false)
                if let box = canvas.box {
                    Rectangle()
                        .fill(Theme.accent.opacity(0.08))
                        .overlay(Rectangle().stroke(Theme.accent,
                                                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                        .frame(width: box.width, height: box.height)
                        .offset(x: box.minX, y: box.minY)
                        .allowsHitTesting(false)
                }
                GraphGestureView(handlers: handlers(size: geo.size))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .background(Theme.canvas)
        }
    }

    private static func connectedNames(_ id: UUID, _ all: Set<SocketRef>) -> (inputs: Set<String>, outputs: Set<String>) {
        var ins = Set<String>()
        var outs = Set<String>()
        for s in all where s.node == id {
            if s.isInput { ins.insert(s.socket) } else { outs.insert(s.socket) }
        }
        return (ins, outs)
    }

    private func handlers(size: CGSize) -> GraphGestureView.Handlers {
        GraphGestureView.Handlers(
            tap: { model.tap(at: $0) },
            doubleTap: { model.doubleTap(at: $0, size: size) },
            twoFingerTap: { model.undo() },
            input: model.ringInput,
            pencil: { model.pencilPoint },
            wheelOpen: { model.wheel != nil },
            dismissWheel: { model.dismissWheel() },
            squeeze: { p in model.openWheel(screen:p,graph:model.transform.toGraph(p)) },
            longPress: { p in
                if let gp = model.longPress(at: p) { onAddNode(gp) }
            },
            dragBegan: { model.dragBegan(at: $0, isPencil: $1) },
            dragChanged: { model.dragChanged(to: $0, translation: $1) },
            dragEnded: { model.dragEnded(at: $0) },
            pan: { model.pan(by: $0) },
            pinchBegan: { model.pinchBegan() },
            pinchChanged: { model.pinchChanged(scale: $0, center: $1) },
            pinchEnded: { model.pinchEnded() },
            mayZoom: { model.mayZoom }
        )
    }
}

// MARK: - Background and wires

private struct DotGrid: View {
    let transform: CanvasTransform

    var body: some View {
        Canvas { ctx, size in
            var spacing = 24 * transform.scale
            while spacing < 10 { spacing *= 2 }
            let r: CGFloat = 1.2
            let x0 = transform.offset.x.truncatingRemainder(dividingBy: spacing)
            let y0 = transform.offset.y.truncatingRemainder(dividingBy: spacing)
            var path = Path()
            var y = y0 < 0 ? y0 + spacing : y0
            while y < size.height {
                var x = x0 < 0 ? x0 + spacing : x0
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                    x += spacing
                }
                y += spacing
            }
            ctx.fill(path, with: .color(Theme.grid))
        }
    }
}

private struct WireLayer: View {
    let graph: NodeGraph
    let transform: CanvasTransform
    let live: (source: SocketRef, end: CGPoint)?

    var body: some View {
        Canvas { ctx, _ in
            for l in graph.links {
                guard let a = graph.node(l.from), let b = graph.node(l.to),
                      let p0 = NodeGeometry.socketCenter(a, socket: l.fromSocket, isInput: false),
                      let p1 = NodeGeometry.socketCenter(b, socket: l.toSocket, isInput: true) else { continue }
                let type = NodeGeometry.socketType(SocketRef(node: l.from, socket: l.fromSocket, isInput: false), in: graph)
                draw(&ctx, from: transform.toScreen(p0), to: transform.toScreen(p1), color: SocketStyle.color(type))
            }
            if let live, let a = graph.node(live.source.node),
               let p0 = NodeGeometry.socketCenter(a, socket: live.source.socket, isInput: live.source.isInput) {
                let type = NodeGeometry.socketType(live.source, in: graph)
                let socket = transform.toScreen(p0), end = transform.toScreen(live.end)
                draw(&ctx, from: live.source.isInput ? end : socket, to: live.source.isInput ? socket : end,
                     color: SocketStyle.color(type).opacity(0.8))
            }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color) {
        let path = NodeGeometry.wirePath(transform.toGraph(a), transform.toGraph(b))
            .applying(CGAffineTransform(a: transform.scale, b: 0, c: 0, d: transform.scale,
                                        tx: transform.offset.x, ty: transform.offset.y))
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: max(1.5, 2.5 * transform.scale), lineCap: .round))
    }
}

enum SocketStyle {
    static func color(_ type: SocketType?) -> Color {
        guard let type else { return .gray }
        switch type {
        case .value: return Color(white: 0.6)
        case .vector: return Theme.color(0x8f8cff)
        case .color: return Theme.color(0xffd84a)
        }
    }

    static func header(_ category: NodeCategory) -> Color {
        switch category {
        case .inputs: return Theme.color(0x3f5fa8)
        case .generators: return Theme.color(0x2f7d5b)
        case .math: return Theme.color(0x7447a8)
        case .adjust: return Theme.color(0xa8487a)
        case .shader: return Theme.color(0x1f6f8f)
        case .output: return Theme.color(0x655a76)
        case .group: return Theme.color(0x2f7484)
        }
    }
}

// MARK: - Node card on the canvas

/// One node drawn at scale 1 (the canvas scales it); layout matches `NodeGeometry`.
private struct NodeView: View {
    let node: GraphNode
    /// Socket names with a wire on them.
    let connected: (inputs: Set<String>, outputs: Set<String>)
    let thumbnail: CGImage?
    let selected: Bool
    let unresolved: Bool
    /// The preview shows this node's result.
    let inspected: Bool
    /// The preview shows this output pin (or component) of the node.
    let previewedSocket: String?

    var body: some View {
        if let role = node.routeRole {
            let color = SocketStyle.color(node.spec.outputs.first?.type)
            HStack(spacing: 6) {
                if role != .reference { Circle().fill(color).frame(width: 14, height: 14) }
                if role == .junction {
                    Icon("splitout").foregroundStyle(color)
                        .frame(maxWidth: .infinity)
                } else {
                    Icon(role == .anchor ? "anchor" : role == .declaration ? "up" : "down")
                        .foregroundStyle(color)
                    Text(node.name ?? "Signal").lineLimit(1).font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Circle().fill(color).frame(width: 14, height: 14)
            }
            .frame(width: NodeGeometry.size(node).width, height: 42)
            .background(Theme.panel, in: Stepped(.medium))
            .overlay(Stepped(.medium).stroke(outline, lineWidth: selected || unresolved ? 3 : 1))
        } else {
            regularCard
        }
    }

    private var regularCard: some View {
        let spec = node.spec
        let size = NodeGeometry.size(node)
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                Text(spec.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: NodeGeometry.header, maxHeight: NodeGeometry.header,
                           alignment: .leading)
                    .background(SocketStyle.header(spec.category))
                if NodeGeometry.hasThumbnail(node.kind) {
                    thumb
                        .frame(height: NodeGeometry.thumbBlock)
                }
                Spacer(minLength: 0)
            }
            ForEach(NodeSockets.visibleInputs(node), id: \.name) { s in
                socketRow(s, isInput: true)
            }
            ForEach(NodeSockets.visibleOutputs(node), id: \.name) { s in
                socketRow(s, isInput: false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Theme.panel, in: Stepped(.medium))
        .clipShape(Stepped(.medium))
        .overlay(Stepped(.medium).stroke(outline, lineWidth: unresolved || selected ? 3 : 1))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    private var outline: Color {
        if unresolved { return Theme.warning }
        if selected { return Theme.accent }
        return Theme.line
    }

    private var thumb: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .interpolation(.none)
            } else {
                Theme.line
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(Stepped(.small))
        .overlay(Stepped(.small).stroke(Theme.accent, lineWidth: inspected ? 3 : 0))
        .overlay(alignment: .topTrailing) {
            if inspected {
                Icon("eye", size: 16)
                    .foregroundStyle(Theme.onAccent)
                    .padding(2)
                    .background(Theme.accent, in: Stepped(.small))
                    .offset(x: 6, y: -6)
            }
        }
    }

    /// "Vector X" for a component socket, the plain name otherwise.
    private func label(_ s: SocketSpec) -> String {
        guard let p = NodeSockets.parent(of: s.name) else { return s.label }
        return p.pin + " " + p.component.capitalized
    }

    private func socketRow(_ s: SocketSpec, isInput: Bool) -> some View {
        let c = NodeGeometry.socketOffset(node, socket: s.name, isInput: isInput) ?? .zero
        let wired = isInput ? connected.inputs.contains(s.name) : connected.outputs.contains(s.name)
        let labelWidth = NodeGeometry.width / 2 - 14
        let isComponent = NodeSockets.parent(of: s.name) != nil
        let dot: CGFloat = isComponent ? 8 : 12
        return ZStack {
            Circle()
                .fill(wired ? SocketStyle.color(s.type) : Theme.panel)
                .overlay(Circle().stroke(SocketStyle.color(s.type), lineWidth: isComponent ? 1.5 : 2))
                .frame(width: dot, height: dot)
                .overlay(Circle().stroke(Theme.accent, lineWidth: 2.5).padding(-4)
                    .opacity(!isInput && s.name == previewedSocket ? 1 : 0))
                .position(x: c.x, y: c.y)
            Text(label(s))
                .font(.system(size: isComponent ? 10 : 11))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .frame(width: labelWidth, alignment: isInput ? .leading : .trailing)
                .position(x: isInput ? 12 + labelWidth / 2 : NodeGeometry.width - 12 - labelWidth / 2, y: c.y)
        }
    }
}

/// Split / Combine for a long-pressed vector or color pin (or one of its components), and
/// Preview and Add anchor for an output.
struct PinMenuView: View {
    @ObservedObject var model: NodeWorkspaceModel
    let menu: PinMenu

    var body: some View {
        VStack(spacing: 0) {
            if menu.showsSplit {
                Button {
                    if menu.canSplit { model.splitPin(menu) } else { model.combinePin(menu) }
                } label: {
                    Label(menu.canSplit ? "Split" : "Combine",
                          icon: menu.canSplit ? "splitout" : "combinein")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            if menu.showsSplit && menu.canPreview { Divider() }
            if menu.canPreview {
                Button {
                    model.preview(menu)
                } label: {
                    Label("Preview", icon: "eye")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            if menu.canPreview && model.use == .layer {
                Divider()
                Button {
                    model.addAnchor(menu)
                } label: {
                    Label("Add anchor", icon: "anchor")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 200)
        .panelStyle()
        .shadow(radius: 10)
    }
}

/// Duplicate / Delete for a long-pressed node (Output can't be deleted or duplicated).
struct NodeMenu: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode

    var body: some View {
        VStack(spacing: 0) {
            if !node.kind.isOutput && !node.kind.isPaintSource {
                Button {
                    model.menu = nil
                    model.copyNodes([node.id])
                } label: {
                    Label("Copy", icon: "duplicate")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.disabled(GraphEditing.isFixed(node.kind))
                Divider()
                Button {
                    model.menu = nil
                    model.duplicate(node.id)
                } label: {
                    Label("Duplicate", icon: "duplicate")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Divider()
                Button(role: .destructive) {
                    model.menu = nil
                    model.delete([node.id])
                } label: {
                    Label("Delete", icon: "trash")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            } else {
                Text(node.kind.isPaintSource ? "This source belongs to the layer." : "The Output node cannot be removed.")
                    .font(.item)
                    .foregroundStyle(Theme.dim)
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 200)
        .panelStyle()
        .shadow(radius: 10)
    }
}

/// Floating bar for a Pencil box selection: Duplicate, Delete, Group and Frame.
struct SelectionBar: View {
    @ObservedObject var model: NodeWorkspaceModel

    var body: some View {
        HStack(spacing: 4) {
            Button { model.copyNodes(model.copyIDs) } label: {
                Label("Copy", icon: "duplicate")
                    .padding(.horizontal, 10).frame(minHeight: 44)
            }.disabled(model.copyIDs.isEmpty)
            Divider().frame(height: 24)
            Button { model.duplicateBoxSelection() } label: {
                Label("Duplicate", icon: "duplicate")
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
            }
            Divider().frame(height: 24)
            Button(role: .destructive) { model.deleteBoxSelection() } label: {
                Label("Delete", icon: "trash")
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
            }
            Divider().frame(height: 24)
            Button { model.groupBoxSelection() } label: {
                Label("Group", icon: "join")
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
            }
            Divider().frame(height: 24)
            Button { model.frameBoxSelection() } label: {
                Label("Frame", icon: "frame")
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
            }
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 8)
        .panelStyle()
        .shadow(radius: 8)
    }
}

// MARK: - Gestures

/// Touch and Pencil gestures for the canvas, in its own coordinates.
struct GraphGestureView: UIViewRepresentable {
    struct Handlers {
        var tap: (CGPoint) -> Void
        var doubleTap: (CGPoint) -> Void
        var twoFingerTap: () -> Void
        let input: RingInput
        /// Where the Pencil is, or was last, in overlay space.
        let pencil: () -> CGPoint?
        let wheelOpen: () -> Bool
        let dismissWheel: () -> Void
        let squeeze: (CGPoint) -> Void
        var longPress: (CGPoint) -> Void
        /// Where a one-touch drag began, and whether it is the Pencil.
        var dragBegan: (CGPoint, Bool) -> Void
        var dragChanged: (CGPoint, CGSize) -> Void
        var dragEnded: (CGPoint) -> Void
        var pan: (CGSize) -> Void
        var pinchBegan: () -> Void
        var pinchChanged: (CGFloat, CGPoint) -> Void
        var pinchEnded: () -> Void
        /// Two-finger pan and pinch may start (nothing but the canvas is being dragged).
        var mayZoom: () -> Bool
    }

    let handlers: Handlers

    func makeCoordinator() -> Coordinator { Coordinator(handlers) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = true
        let c = context.coordinator

        let drag = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag(_:)))
        drag.maximumNumberOfTouches = 1
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let doubleTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let twoTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.twoFingerTap(_:)))
        twoTap.numberOfTouchesRequired = 2
        twoTap.require(toFail: pinch)
        twoTap.require(toFail: pan)
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.longPress(_:)))
        long.minimumPressDuration = 0.5
        let pencil = UIPencilInteraction()
        pencil.delegate = c
        v.addInteraction(pencil)

        for g in [drag, pan, pinch, tap, doubleTap, twoTap, long] as [UIGestureRecognizer] {
            g.delegate = c
            v.addGestureRecognizer(g)
        }
        c.drag = drag
        c.pan = pan
        c.pinch = pinch
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.handlers = handlers
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
        var handlers: Handlers
        weak var drag: UIPanGestureRecognizer?
        weak var pan: UIPanGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        private var lastPan: CGPoint = .zero
        /// The one-touch drag's touch is the Pencil (recorded as the touch arrives).
        private var dragIsPencil = false
        /// When a touch arrived that ended typing.
        private var endedTyping: TimeInterval?

        init(_ handlers: Handlers) { self.handlers = handlers }

        @objc func drag(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            let p = g.location(in: v)
            let t = g.translation(in: v)
            switch g.state {
            case .began:
                handlers.dragBegan(CGPoint(x: p.x - t.x, y: p.y - t.y), dragIsPencil)
                handlers.dragChanged(p, CGSize(width: t.x, height: t.y))
            case .changed:
                handlers.dragChanged(p, CGSize(width: t.x, height: t.y))
            case .ended, .cancelled, .failed:
                handlers.dragEnded(p)
            default:
                break
            }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            let t = g.translation(in: v)
            switch g.state {
            case .began:
                cancelOneFingerDrag()
                lastPan = t
            case .changed:
                handlers.pan(CGSize(width: t.x - lastPan.x, height: t.y - lastPan.y))
                lastPan = t
            default:
                break
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard let v = g.view else { return }
            switch g.state {
            case .began:
                cancelOneFingerDrag()
                handlers.pinchBegan()
            case .changed:
                handlers.pinchChanged(g.scale, g.location(in: v))
            default:
                handlers.pinchEnded()
            }
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            handlers.tap(g.location(in: v))
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            handlers.doubleTap(g.location(in: v))
        }

        @objc func twoFingerTap(_ g: UITapGestureRecognizer) {
            handlers.twoFingerTap()
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard let v = g.view else { return }
            let point = g.location(in:v)
            handlers.input.hold(g.state) { handlers.longPress(point) }
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction:UIPencilInteraction,didReceiveSqueeze squeeze:UIPencilInteraction.Squeeze) {
            guard let v = interaction.view, handlers.mayZoom() else { return }
            let point = handlers.pencil().map { v.localPoint(overlay:$0) } ?? squeeze.hoverPose?.location
                ?? CGPoint(x:v.bounds.midX,y:v.bounds.midY)
            handlers.input.squeeze(squeeze,isOpen:handlers.wheelOpen(),dismiss:handlers.dismissWheel) { handlers.squeeze(point) }
        }

        /// A second finger turns a one-finger canvas drag into pan/pinch.
        private func cancelOneFingerDrag() {
            guard let d = drag, d.state == .began || d.state == .changed else { return }
            d.isEnabled = false
            d.isEnabled = true
        }

        private func isZoom(_ g: UIGestureRecognizer) -> Bool {
            g === pan || g === pinch
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // The touch that ends typing does nothing else, so the card stays and keeps what was typed.
            if EndEditingOnTap.dismissIfEditing(in: g.view?.window) { endedTyping = touch.timestamp }
            if endedTyping == touch.timestamp { return false }
            // Only the touch that can start the drag (a later touch doesn't change its type).
            if g === drag, g.state == .possible { dragIsPencil = touch.type == .pencil }
            return true
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            isZoom(g) ? handlers.mayZoom() : true
        }

        /// Two-finger pan and pinch run together, and may start during a one-finger drag
        /// (they then cancel it).
        func gestureRecognizer(_ a: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            if isZoom(a) && isZoom(b) { return true }
            return (a === drag && isZoom(b)) || (b === drag && isZoom(a))
        }
    }
}
