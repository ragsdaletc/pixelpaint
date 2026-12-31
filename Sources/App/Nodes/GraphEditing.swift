import CoreGraphics
import Foundation
import simd

struct GraphFocus: Equatable {
    let path: [UUID]
    let selection: UUID?
    let box: Set<UUID>
}

/// Undo and redo for one node workspace session: snapshots of the whole graph. Lives only
/// while the workspace is open (closing turns the session into one painter undo step).
struct GraphHistory {
    static let cap = 100

    private var states: [(graph: NodeGraph, focus: GraphFocus?)] = []
    var focus: GraphFocus? { index >= 0 ? states[index].focus : nil }
    private var index = -1

    /// Records the graph after an edit. The first call records the starting graph.
    /// Recording the current graph again does nothing.
    mutating func record(_ g: NodeGraph) {
        if current == g { return }
        append(g, focus: nil)
    }

    mutating func recordSelection(_ g: NodeGraph, before: GraphFocus, after: GraphFocus) {
        guard before != after else { return }
        record(g)
        states[index].focus = before
        append(g, focus: after)
    }

    mutating func setFocus(_ focus: GraphFocus) {
        if index >= 0 { states[index].focus = focus }
    }

    private mutating func append(_ g: NodeGraph, focus: GraphFocus?) {
        if index + 1 < states.count { states.removeSubrange((index + 1)...) }
        states.append((g, focus))
        let limit = Self.cap + 1
        if states.count > limit { states.removeFirst(states.count - limit) }
        index = states.count - 1
    }

    /// The graph at the current point in history.
    var current: NodeGraph? { index >= 0 ? states[index].graph : nil }

    var canUndo: Bool { index > 0 }
    var canRedo: Bool { index >= 0 && index + 1 < states.count }

    mutating func undo() -> NodeGraph? {
        guard canUndo else { return nil }
        index -= 1
        return states[index].graph
    }

    mutating func redo() -> NodeGraph? {
        guard canRedo else { return nil }
        index += 1
        return states[index].graph
    }
}

/// One socket of one node.
struct SocketRef: Hashable {
    let node: UUID
    let socket: String
    let isInput: Bool
}

/// Where things sit on a node card, in graph points. A node's `position` is its top-left.
enum NodeGeometry {
    static let width: CGFloat = 168
    static let header: CGFloat = 30
    /// The 48 pt thumbnail and its padding.
    static let thumbBlock: CGFloat = 64
    static let row: CGFloat = 26
    static let footer: CGFloat = 8
    /// Socket touch radius in screen points (44 pt targets).
    static let socketHitRadius: CGFloat = 22

    static func hasThumbnail(_ kind: NodeKind) -> Bool { !kind.isOutput && kind != .groupInputs && kind != .groupOutputs && kind != .frame }

    /// The sockets a node shows, split pins included.
    static func visibleSockets(_ node: GraphNode, isInput: Bool) -> [SocketSpec] {
        isInput ? NodeSockets.visibleInputs(node) : NodeSockets.visibleOutputs(node)
    }

    static func rows(_ node: GraphNode) -> Int {
        max(NodeSockets.visibleInputs(node).count, NodeSockets.visibleOutputs(node).count)
    }

    static func size(_ node: GraphNode) -> CGSize {
        if let role = node.routeRole {
            return CGSize(width: role == .junction ? 76 : 168, height: 42)
        }
        if node.kind == .frame { return NodeFrame.size(node) }
        let thumb: CGFloat = hasThumbnail(node.kind) ? thumbBlock : 0
        let body = CGFloat(rows(node)) * row
        return CGSize(width: width, height: header + thumb + body + footer)
    }

    static func rect(_ node: GraphNode) -> CGRect {
        let origin = CGPoint(x: CGFloat(node.position.x), y: CGFloat(node.position.y))
        return CGRect(origin: origin, size: size(node))
    }

    /// Center of a visible socket, relative to the node's top-left (nil for an unknown socket).
    static func socketOffset(_ node: GraphNode, socket: String, isInput: Bool) -> CGPoint? {
        if let role = node.routeRole {
            guard !(isInput && role == .reference), socket == (isInput ? "In" : "Out") else { return nil }
            return CGPoint(x: isInput ? 0 : size(node).width, y: 21)
        }
        guard let i = visibleSockets(node, isInput: isInput).firstIndex(where: { $0.name == socket }) else { return nil }
        let thumb: CGFloat = hasThumbnail(node.kind) ? thumbBlock : 0
        let y = header + thumb + (CGFloat(i) + 0.5) * row
        return CGPoint(x: isInput ? 0 : width, y: y)
    }

    static func socketCenter(_ node: GraphNode, socket: String, isInput: Bool) -> CGPoint? {
        guard let o = socketOffset(node, socket: socket, isInput: isInput) else { return nil }
        return CGPoint(x: CGFloat(node.position.x) + o.x, y: CGFloat(node.position.y) + o.y)
    }

    /// The type of a socket as drawn: component sockets of a split pin are values.
    static func socketType(_ ref: SocketRef, in graph: NodeGraph) -> SocketType? {
        guard let n = graph.node(ref.node) else { return nil }
        return visibleSockets(n, isInput: ref.isInput).first { $0.name == ref.socket }?.type
    }

    /// How far from a socket's center a touch still hits it, in graph points, at canvas
    /// `scale`: 22 screen points (44 pt targets), but never more than a quarter of the card
    /// across (so at low zoom the node's middle stays draggable) nor much more than half a
    /// row along (the nearest socket wins between rows).
    static func socketReach(scale: CGFloat) -> (across: CGFloat, along: CGFloat) {
        let r = socketHitRadius / max(scale, 0.01)
        return (min(r, width / 4), min(r, row / 2 + 9))
    }

    /// The nearest socket in reach of `p` (graph points) at canvas `scale`.
    static func socket(at p: CGPoint, in graph: NodeGraph, scale: CGFloat) -> SocketRef? {
        let reach = socketReach(scale: scale)
        var best: SocketRef?
        var bestD = CGFloat.greatestFiniteMagnitude
        for n in graph.nodes {
            for s in NodeSockets.visibleInputs(n) {
                consider(n, s.name, true, p, reach, &best, &bestD)
            }
            for s in NodeSockets.visibleOutputs(n) {
                consider(n, s.name, false, p, reach, &best, &bestD)
            }
        }
        return best
    }

    private static func consider(_ n: GraphNode, _ name: String, _ isInput: Bool, _ p: CGPoint,
                                 _ reach: (across: CGFloat, along: CGFloat),
                                 _ best: inout SocketRef?, _ bestD: inout CGFloat) {
        guard let c = socketCenter(n, socket: name, isInput: isInput) else { return }
        let dx = abs(c.x - p.x)
        let dy = abs(c.y - p.y)
        guard dx <= reach.across, dy <= reach.along else { return }
        if n.routeRole != nil && dx > size(n).width / 3 { return }
        let d = dx * dx + dy * dy
        if d < bestD {
            bestD = d
            best = SocketRef(node: n.id, socket: name, isInput: isInput)
        }
    }

    /// The topmost node under `p` (later nodes draw on top).
    static func node(at p: CGPoint, in graph: NodeGraph) -> UUID? {
        if let hit = graph.nodes.last(where: { $0.kind != .frame && rect($0).contains(p) }) { return hit.id }
        // Only a frame's title and corner can be touched, so the canvas inside it still pans and selects.
        return graph.nodes.last { $0.kind == .frame && NodeFrame.grips($0, at: p) }?.id
    }

    /// The nodes whose card intersects `rect` (graph points), leaving out Output (box select).
    static func nodes(touching rect: CGRect, in graph: NodeGraph) -> Set<UUID> {
        // `rect` here is the parameter; the node frame is `NodeGeometry.rect(_:)`.
        let box = rect.standardized
        return Set(graph.nodes.filter { n in
            if n.kind == .frame { return box.contains(NodeGeometry.rect(n)) }
            return !n.kind.isOutput && NodeGeometry.rect(n).intersects(box)
        }.map { $0.id })
    }

    /// The 48 pt thumbnail square, centered in its block under the header (nil for Output).
    static func thumbnailRect(_ node: GraphNode) -> CGRect? {
        guard node.routeRole == nil, hasThumbnail(node.kind) else { return nil }
        let side: CGFloat = 48
        let x = CGFloat(node.position.x) + (width - side) / 2
        let y = CGFloat(node.position.y) + header + (thumbBlock - side) / 2
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// The node whose thumbnail is under `p`, if that node is the topmost there.
    static func thumbnail(at p: CGPoint, in graph: NodeGraph) -> UUID? {
        guard let id = node(at: p, in: graph), let n = graph.node(id),
              let r = thumbnailRect(n), r.contains(p) else { return nil }
        return id
    }

    /// Bounds of every node, or nil for an empty graph.
    static func bounds(_ graph: NodeGraph) -> CGRect? {
        var r: CGRect?
        for n in graph.nodes {
            let nr = rect(n)
            r = r.map { $0.union(nr) } ?? nr
        }
        return r
    }
}

/// Graph-to-screen mapping of the canvas: screen = graph * scale + offset.
struct CanvasTransform: Equatable {
    static let scaleRange: ClosedRange<CGFloat> = 0.25...3

    var scale: CGFloat = 1
    var offset: CGPoint = .zero

    func toScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    func toGraph(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    /// Zoomed by `factor` (clamped to the scale range) keeping `anchor` (screen) still.
    func zoomed(by factor: CGFloat, around anchor: CGPoint) -> CanvasTransform {
        let s = min(max(scale * factor, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        let g = toGraph(anchor)
        return CanvasTransform(scale: s, offset: CGPoint(x: anchor.x - g.x * s, y: anchor.y - g.y * s))
    }

    /// Shows `bounds` centered in a view of `size` (scale clamped; nil bounds = identity at center).
    static func fit(_ bounds: CGRect?, in size: CGSize, margin: CGFloat = 60) -> CanvasTransform {
        guard let b = bounds, b.width > 0, b.height > 0, size.width > 0, size.height > 0 else {
            return CanvasTransform(scale: 1, offset: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        let availW = max(1, size.width - 2 * margin)
        let availH = max(1, size.height - 2 * margin)
        let raw = min(availW / b.width, availH / b.height)
        let s = min(max(raw, scaleRange.lowerBound), scaleRange.upperBound)
        let ox = size.width / 2 - b.midX * s
        let oy = size.height / 2 - b.midY * s
        return CanvasTransform(scale: s, offset: CGPoint(x: ox, y: oy))
    }
}

/// Editing rules the workspace applies to a graph. Pure, so they're unit-tested.
enum GraphEditing {
    static let loopMessage = "That would make a loop."

    enum ConnectResult: Equatable {
        case connected(NodeGraph)
        /// Not connected; a message to show, if any.
        case rejected(String?)
    }

    /// What a drag starting on a socket carries. From an output or an empty input: a new wire. From a
    /// connected input: that wire, detached (the returned graph lacks it).
    static func beginWire(at s: SocketRef, in graph: NodeGraph) -> (source: SocketRef, graph: NodeGraph) {
        guard s.isInput, let l = graph.link(into: s.node, socket: s.socket) else { return (s, graph) }
        var g = graph
        g.disconnect(to: s.node, socket: s.socket)
        return (SocketRef(node: l.from, socket: l.fromSocket, isInput: false), g)
    }

    /// Connects an output to an input, whichever the wire was drawn from. Every socket type converts to every other (values
    /// broadcast, colors and vectors average), so types never block a wire; loops do.
    static func connect(from source: SocketRef, to target: SocketRef?, in graph: NodeGraph) -> ConnectResult {
        guard let target, target.isInput != source.isInput else { return .rejected(nil) }
        let (output, input) = source.isInput ? (target, source) : (source, target)
        var g = graph
        do {
            try g.connect(NodeLink(from: output.node, fromSocket: output.socket,
                                   to: input.node, toSocket: input.socket))
            return .connected(g)
        } catch NodeGraphError.cycle, NodeGraphError.sameNode {
            return .rejected(loopMessage)
        } catch {
            return .rejected(nil)
        }
    }

    /// A copy of the node (not Output), offset down-right, with no wires and nothing exposed.
    static func duplicate(_ id: UUID, in graph: NodeGraph) -> (graph: NodeGraph, id: UUID)? {
        guard let n = graph.node(id), !n.kind.isOutput, !n.kind.isPaintSource else { return nil }
        var copy = n
        copy.id = UUID()
        copy.position = n.position + SIMD2<Float>(24, 24)
        copy.exposed = []
        copy.renewAnchors()
        var g = graph
        g.nodes.append(copy)
        if n.routeRole == .reference, var feed = graph.link(into: n.id, socket: "In") {
            feed.to = copy.id
            g.links.append(feed)
        }
        return (g, copy.id)
    }

    /// Removes the nodes (never Output) with their wires, and images nothing uses any more.
    static func delete(_ ids: Set<UUID>, in graph: NodeGraph) -> NodeGraph {
        var g = graph
        for id in ids where g.node(id)?.kind.isOutput != true && g.node(id)?.kind.isPaintSource != true { g.remove(id) }
        return pruneImages(g)
    }

    /// Drops embedded images no Image node (at any depth) points at.
    static func pruneImages(_ graph: NodeGraph) -> NodeGraph {
        var used = Set<UUID>()
        for n in graph.flattenedNodes() {
            for v in n.params.values {
                if case .image(let id?) = v { used.insert(id) }
            }
        }
        var g = graph
        g.images = g.images.filter { used.contains($0.key) }
        return g
    }

    /// Every socket with a wire showing on it.
    static func connectedSockets(_ graph: NodeGraph) -> Set<SocketRef> {
        var out = Set<SocketRef>()
        for l in graph.links where !graph.hides(l) {
            out.insert(SocketRef(node: l.from, socket: l.fromSocket, isInput: false))
            out.insert(SocketRef(node: l.to, socket: l.toSocket, isInput: true))
        }
        return out
    }

    static func exposedKey(node: UUID, param: String) -> String {
        node.uuidString + "/" + param
    }

    static func isExposed(_ graph: NodeGraph, node: UUID, param: String) -> Bool {
        graph.node(node)?.exposed.contains(exposedKey(node: node, param: param)) ?? false
    }

    static func toggleExposed(_ graph: NodeGraph, node: UUID, param: String) -> NodeGraph {
        guard let i = graph.nodes.firstIndex(where: { $0.id == node }) else { return graph }
        var g = graph
        let key = exposedKey(node: node, param: param)
        if g.nodes[i].exposed.contains(key) {
            g.nodes[i].exposed.remove(key)
        } else {
            g.nodes[i].exposed.insert(key)
        }
        return g
    }

    static func setParam(_ graph: NodeGraph, node: UUID, param: String, _ value: NodeValue) -> NodeGraph {
        guard let i = graph.nodes.firstIndex(where: { $0.id == node }) else { return graph }
        var g = graph
        g.nodes[i].set(param, value)
        return g
    }

    static func move(_ graph: NodeGraph, node: UUID, to position: SIMD2<Float>) -> NodeGraph {
        guard let i = graph.nodes.firstIndex(where: { $0.id == node }) else { return graph }
        var g = graph
        g.nodes[i].position = position
        return g
    }
}

// MARK: - Groups, selections and group pins

extension GraphEditing {
    static let defaultGroupName = "Group"
    /// How far left / right of the selection's bounding box the Group inputs / outputs cards sit
    /// (from the box edge to the far side of the card).
    static let groupPinGap: Float = 220

    /// Kinds a selection edit never takes: Output, and the pin nodes of the level being edited.
    static func isFixed(_ kind: NodeKind) -> Bool {
        kind.isPaintSource || kind.isOutput || kind == .groupInputs || kind == .groupOutputs
    }

    /// `base`, or "base 2", "base 3"… — the first not in `existing`.
    static func uniquePinName(_ base: String, existing: [String]) -> String {
        guard existing.contains(base) else { return base }
        var k = 2
        while existing.contains("\(base) \(k)") { k += 1 }
        return "\(base) \(k)"
    }

    /// The input a link end names: a visible socket, else a spec socket hidden by `visibleWhen`.
    private static func inputSocket(_ n: GraphNode, _ name: String) -> SocketSpec? {
        NodeSockets.visibleInputs(n).first { $0.name == name } ?? n.spec.inputs.first { $0.name == name }
    }

    private static func outputSocket(_ n: GraphNode, _ name: String) -> SocketSpec? {
        NodeSockets.visibleOutputs(n).first { $0.name == name } ?? n.spec.outputs.first { $0.name == name }
    }

    /// Sort key of a socket on a node: visible order first, then hidden spec sockets.
    private static func socketOrder(_ n: GraphNode, _ name: String, isInput: Bool) -> Int {
        let visible = (isInput ? NodeSockets.visibleInputs(n) : NodeSockets.visibleOutputs(n)).map(\.name)
        if let i = visible.firstIndex(of: name) { return i }
        let spec = isInput ? n.spec.inputs : n.spec.outputs
        if let i = spec.firstIndex(where: { $0.name == name }) { return visible.count + i }
        return Int.max
    }

    private static func bounds(_ nodes: [GraphNode]) -> CGRect? {
        var r: CGRect?
        for n in nodes {
            let nr = NodeGeometry.rect(n)
            r = r.map { $0.union(nr) } ?? nr
        }
        return r
    }

    /// Puts the selected nodes (not Output) into a new group node named "Group" at their
    /// bounding-box origin. Inner nodes keep their ids. Each distinct outside source feeding the
    /// selection becomes one input pin; each distinct inner source read from outside becomes one
    /// output pin. Nil when nothing groupable is selected.
    static func group(_ ids: Set<UUID>, in graph: NodeGraph) -> (graph: NodeGraph, group: UUID)? {
        let sel = graph.nodes.filter { ids.contains($0.id) && !isFixed($0.kind) }
        guard let box = bounds(sel) else { return nil }
        let selIDs = Set(sel.map(\.id))
        let nodeOrder = Dictionary(uniqueKeysWithValues: sel.enumerated().map { ($1.id, $0) })
        var group = GraphNode.makeGroup(name: defaultGroupName, subgraph: NodeGraph(nodes: [], links: [], images: [:]),
                                        at: SIMD2<Float>(Float(box.minX), Float(box.minY)))
        let w = Float(NodeGeometry.width)
        var gi = GraphNode(id: UUID(), kind: .groupInputs,
                           position: SIMD2<Float>(Float(box.minX) - groupPinGap, Float(box.minY)), params: [:], exposed: [])
        var go = GraphNode(id: UUID(), kind: .groupOutputs,
                           position: SIMD2<Float>(Float(box.maxX) + groupPinGap - w, Float(box.minY)),
                           params: [:], exposed: [])

        var innerLinks = graph.links.filter { selIDs.contains($0.from) && selIDs.contains($0.to) }
        var outerLinks = graph.links.filter { !selIDs.contains($0.from) && !selIDs.contains($0.to) }

        func ordered(_ links: [NodeLink], byInput: Bool) -> [NodeLink] {
            links.enumerated().sorted { a, b in
                let na = byInput ? a.element.to : a.element.from, nb = byInput ? b.element.to : b.element.from
                if nodeOrder[na]! != nodeOrder[nb]! { return nodeOrder[na]! < nodeOrder[nb]! }
                let sa = socketOrder(graph.node(na)!, byInput ? a.element.toSocket : a.element.fromSocket, isInput: byInput)
                let sb = socketOrder(graph.node(nb)!, byInput ? b.element.toSocket : b.element.fromSocket, isInput: byInput)
                return sa != sb ? sa < sb : a.offset < b.offset
            }.map(\.element)
        }

        // Inputs: one pin per outside source, shaped like the first inner socket it feeds.
        var inPin: [OutputRef: String] = [:]
        let incoming = graph.links.filter { selIDs.contains($0.to) && !selIDs.contains($0.from) }
        for l in ordered(incoming, byInput: true) {
            let src = OutputRef(node: l.from, socket: l.fromSocket)
            let pin: String
            if let p = inPin[src] {
                pin = p
            } else {
                let s = graph.node(l.to).flatMap { inputSocket($0, l.toSocket) }
                pin = uniquePinName(s?.name ?? l.toSocket, existing: gi.pins.map(\.name))
                gi.pins.append(GroupPin(name: pin, type: s?.type ?? .value, defaultValue: s?.defaultValue ?? .zero,
                                        editable: s?.editable ?? true))
                inPin[src] = pin
                outerLinks.append(NodeLink(from: l.from, fromSocket: l.fromSocket, to: group.id, toSocket: pin))
            }
            innerLinks.append(NodeLink(from: gi.id, fromSocket: pin, to: l.to, toSocket: l.toSocket))
        }

        // Outputs: one pin per inner source read from outside.
        var outPin: [OutputRef: String] = [:]
        let outgoing = graph.links.filter { selIDs.contains($0.from) && !selIDs.contains($0.to) }
        for l in ordered(outgoing, byInput: false) {
            let src = OutputRef(node: l.from, socket: l.fromSocket)
            let pin: String
            if let p = outPin[src] {
                pin = p
            } else {
                let s = graph.node(l.from).flatMap { outputSocket($0, l.fromSocket) }
                let type = s?.type ?? .value
                pin = uniquePinName(s?.name ?? l.fromSocket, existing: go.pins.map(\.name))
                go.pins.append(GroupPin(name: pin, type: type,
                                        defaultValue: SocketSpec(pin, type).defaultValue, editable: false))
                outPin[src] = pin
                innerLinks.append(NodeLink(from: l.from, fromSocket: l.fromSocket, to: go.id, toSocket: pin))
            }
            outerLinks.append(NodeLink(from: group.id, fromSocket: pin, to: l.to, toSocket: l.toSocket))
        }

        group.subgraph = NodeGraph(nodes: [gi] + sel + [go], links: innerLinks, images: [:])
        var g = graph
        let at = g.nodes.firstIndex { selIDs.contains($0.id) } ?? g.nodes.count
        g.nodes.removeAll { selIDs.contains($0.id) }
        g.nodes.insert(group, at: min(at, g.nodes.count))
        g.links = outerLinks
        return (g, group.id)
    }

    /// Replaces a group node with its inner nodes (ids kept, shifted so their bounding box starts
    /// at the group's position) and restores the wiring through its pins. A pin fed by a typed-in
    /// value instead of a wire writes that value into each target (as a constant node where the
    /// target takes no typed-in value); split group pins become explicit Split / Combine nodes —
    /// what evaluation inserts anyway, so the flattened result is the same. Non-groups: unchanged.
    static func ungroup(_ id: UUID, in graph: NodeGraph) -> NodeGraph {
        guard let gIndex = graph.nodes.firstIndex(where: { $0.id == id }), graph.nodes[gIndex].kind == .group else {
            return graph
        }
        let G = graph.nodes[gIndex]
        let sub = G.subgraph ?? NodeGraph(nodes: [], links: [], images: [:])
        let gi = sub.nodes.first { $0.kind == .groupInputs }
        let go = sub.nodes.first { $0.kind == .groupOutputs }
        let boundary = Set(sub.nodes.filter { $0.kind == .groupInputs || $0.kind == .groupOutputs }.map(\.id))
        var inner = sub.nodes.filter { !boundary.contains($0.id) }
        if let box = bounds(inner) {
            let d = G.position - SIMD2<Float>(Float(box.minX), Float(box.minY))
            for i in inner.indices { inner[i].position += d }
        }
        let outer = graph.links.filter { $0.from == id || $0.to == id }
        var g = graph
        g.links.removeAll { $0.from == id || $0.to == id }
        g.nodes.remove(at: gIndex)
        g.nodes.insert(contentsOf: inner, at: gIndex)
        g.links += sub.links.filter { !boundary.contains($0.from) && !boundary.contains($0.to) }
        for (k, v) in sub.images where g.images[k] == nil { g.images[k] = v }

        enum Feed {
            case wire(OutputRef)
            case typed(GroupPin)
        }
        var made: [UUID: OutputRef] = [:]

        func pin(_ name: String, input: Bool) -> GroupPin? {
            (input ? gi : go)?.pins.first { $0.name == name }
        }
        func splitPin(_ p: GroupPin, input: Bool) -> [String]? {
            let comps = NodeSockets.components(p.type)
            return !comps.isEmpty && G.split.contains((input ? "in:" : "out:") + p.name) ? comps : nil
        }
        /// What feeds group input `name` from outside.
        func inputFeed(_ name: String) -> Feed? {
            guard let p = pin(name, input: true) else { return nil }
            if let comps = splitPin(p, input: true) {
                let cid = UUID.derived(from: id, salt: "in:" + name)
                let kind: NodeKind = p.type == .vector ? .combineVector : .combineColor
                let hspec = kind.spec
                if let r = made[cid] { return .wire(r) }
                var c = GraphNode(id: cid, kind: kind, position: G.position, params: [:], exposed: [])
                for (ci, comp) in comps.enumerated() {
                    let socket = NodeSockets.componentSocket(name, comp)
                    if let v = G.inputValues[socket] {
                        c.inputValues[hspec.inputs[ci].name] = v
                    } else if !NodeSockets.fallsBackToUV(p.socket) {
                        c.inputValues[hspec.inputs[ci].name] = .float(G.inputDefault(socket).x)
                    }
                }
                g.nodes.append(c)
                for l in outer where l.to == id {
                    guard let par = NodeSockets.parent(of: l.toSocket), par.pin == name,
                          let ci = comps.firstIndex(of: par.component) else { continue }
                    g.links.append(NodeLink(from: l.from, fromSocket: l.fromSocket, to: cid, toSocket: hspec.inputs[ci].name))
                }
                if NodeSockets.fallsBackToUV(p.socket) {
                    let unwired = hspec.inputs.indices.filter { ci in
                        !g.links.contains { $0.to == cid && $0.toSocket == hspec.inputs[ci].name }
                    }
                    if !unwired.isEmpty {
                        let uvID = UUID.derived(from: id, salt: "uv:in:" + name)
                        let uvSplitID = UUID.derived(from: id, salt: "uvsplit:in:" + name)
                        let sspec = NodeKind.splitVector.spec
                        g.nodes.append(GraphNode(id: uvID, kind: .uv, position: G.position, params: [:], exposed: []))
                        g.nodes.append(GraphNode(id: uvSplitID, kind: .splitVector, position: G.position,
                                                 params: [:], exposed: []))
                        g.links.append(NodeLink(from: uvID, fromSocket: "Vector", to: uvSplitID, toSocket: sspec.inputs[0].name))
                        for ci in unwired where ci < sspec.outputs.count {
                            g.links.append(NodeLink(from: uvSplitID, fromSocket: sspec.outputs[ci].name,
                                                    to: cid, toSocket: hspec.inputs[ci].name))
                        }
                    }
                }
                let r = OutputRef(node: cid, socket: hspec.outputs[0].name)
                made[cid] = r
                return .wire(r)
            }
            if let l = outer.first(where: { $0.to == id && $0.toSocket == name }) {
                return .wire(OutputRef(node: l.from, socket: l.fromSocket))
            }
            return G.inputValues[name] != nil ? .typed(p) : nil
        }
        /// What group output `name` carries.
        func outputFeed(_ name: String) -> Feed? {
            guard let go, let l = sub.links.first(where: { $0.to == go.id && $0.toSocket == name }) else { return nil }
            if l.from == gi?.id { return inputFeed(l.fromSocket) }
            if boundary.contains(l.from) { return nil }
            return .wire(OutputRef(node: l.from, socket: l.fromSocket))
        }
        /// Connects a feed to an input: a wire, the typed-in value, or a constant node holding it.
        func attach(_ feed: Feed, to node: UUID, socket: String) {
            switch feed {
            case .wire(let r):
                g.links.append(NodeLink(from: r.node, fromSocket: r.socket, to: node, toSocket: socket))
            case .typed(let p):
                guard let ti = g.nodes.firstIndex(where: { $0.id == node }) else { return }
                let target = inputSocket(g.nodes[ti], socket)
                if let target, target.editable {
                    let c = SocketConvert.convert(G.inputDefault(p.name), from: p.type, to: target.type)
                    switch target.type {
                    case .value: g.nodes[ti].inputValues[socket] = .float(c.x)
                    case .vector: g.nodes[ti].inputValues[socket] = .vector(SIMD3<Float>(c.x, c.y, c.z))
                    case .color: g.nodes[ti].inputValues[socket] = .color(c)
                    }
                    if G.exposed.contains(exposedKey(node: id, param: "in:" + p.name)) {
                        g.nodes[ti].exposed.insert(exposedKey(node: node, param: "in:" + socket))
                    }
                } else {
                    let (c, r) = NodeGraph.groupInputConstant(group: G, pin: p)
                    if made[c.id] == nil {
                        g.nodes.append(c)
                        made[c.id] = r
                    }
                    g.links.append(NodeLink(from: r.node, fromSocket: r.socket, to: node, toSocket: socket))
                }
            }
        }

        if let gi {
            for l in sub.links where l.from == gi.id && !boundary.contains(l.to) {
                if let f = inputFeed(l.fromSocket) { attach(f, to: l.to, socket: l.toSocket) }
            }
        }
        for l in outer where l.from == id {
            if let par = NodeSockets.parent(of: l.fromSocket), let p = pin(par.pin, input: false),
               let comps = splitPin(p, input: false), let ci = comps.firstIndex(of: par.component) {
                let sid = UUID.derived(from: id, salt: "out:" + p.name)
                let kind: NodeKind = p.type == .vector ? .splitVector : .splitColor
                if made[sid] == nil {
                    g.nodes.append(GraphNode(id: sid, kind: kind, position: G.position, params: [:], exposed: []))
                    made[sid] = OutputRef(node: sid, socket: "")
                    if let f = outputFeed(p.name) { attach(f, to: sid, socket: kind.spec.inputs[0].name) }
                }
                g.links.append(NodeLink(from: sid, fromSocket: kind.spec.outputs[ci].name, to: l.to, toSocket: l.toSocket))
            } else if let p = pin(l.fromSocket, input: false), splitPin(p, input: false) == nil,
                      let f = outputFeed(l.fromSocket) {
                attach(f, to: l.to, socket: l.toSocket)
            }
        }
        return g
    }

    /// Copies the selected nodes (not Output), offset by (24, 24), with the wires between the
    /// copies and nothing exposed. Group copies get fresh inner ids.
    static func clipboard(_ ids: Set<UUID>, in graph: NodeGraph) -> NodeGraph? {
        let nodes = graph.nodes.filter { ids.contains($0.id) && !isFixed($0.kind) }
        guard !nodes.isEmpty else { return nil }
        let kept = Set(nodes.map(\.id))
        let links = graph.links.filter { kept.contains($0.from) && kept.contains($0.to) }
        return pruneImages(NodeGraph(nodes: nodes, links: links, images: graph.images))
    }

    static func duplicateSelection(_ ids: Set<UUID>, in graph: NodeGraph) -> (graph: NodeGraph, ids: Set<UUID>) {
        var map: [UUID: UUID] = [:]
        var g = graph
        for n in graph.nodes where ids.contains(n.id) && !isFixed(n.kind) {
            var copy = n
            copy.id = UUID()
            copy.position = n.position + SIMD2<Float>(24, 24)
            copy.exposed = []
            copy.subgraph = n.subgraph.map { unexposed($0.withFreshIDs()) }
            copy.renewAnchors()
            map[n.id] = copy.id
            g.nodes.append(copy)
        }
        for l in graph.links {
            guard let from = map[l.from], let to = map[l.to] else { continue }
            g.links.append(NodeLink(from: from, fromSocket: l.fromSocket, to: to, toSocket: l.toSocket))
        }
        for (id, newID) in map where graph.node(id)?.routeRole == .reference {
            if var feed = graph.link(into: id, socket: "In"), map[feed.from] == nil {
                feed.to = newID
                g.links.append(feed)
            }
        }
        return (g, Set(map.values))
    }

    /// The graph with no exposed param at any depth.
    private static func unexposed(_ graph: NodeGraph) -> NodeGraph {
        var g = graph
        for i in g.nodes.indices {
            g.nodes[i].exposed = []
            g.nodes[i].subgraph = g.nodes[i].subgraph.map(unexposed)
        }
        return g
    }

    static func move(_ graph: NodeGraph, nodes: Set<UUID>, by delta: SIMD2<Float>) -> NodeGraph {
        var g = graph
        for i in g.nodes.indices where nodes.contains(g.nodes[i].id) { g.nodes[i].position += delta }
        return g
    }

    // MARK: Group pins

    private static func pinNodeIndex(_ sub: NodeGraph, isInput: Bool) -> Int? {
        sub.nodes.firstIndex { $0.kind == (isInput ? .groupInputs : .groupOutputs) }
    }

    /// Adds a pin to the Group inputs (isInput) or Group outputs node of the graph at `path`.
    static func addGroupPin(at path: [UUID], isInput: Bool, name: String, type: SocketType,
                            in root: NodeGraph) -> NodeGraph {
        root.updatingSubgraph(at: path) { sub in
            guard let i = pinNodeIndex(sub, isInput: isInput) else { return }
            let unique = uniquePinName(name, existing: sub.nodes[i].pins.map(\.name))
            let d = SIMD4<Float>(0, 0, 0, type == .color ? 1 : 0)
            sub.nodes[i].pins.append(GroupPin(name: unique, type: type, defaultValue: d, editable: true))
        }
    }

    /// True for `socket` itself, or one of its components when that pin is split on `n`.
    private static func names(_ socket: String, pin: String, on n: GraphNode?, isInput: Bool) -> Bool {
        if socket == pin { return true }
        guard let p = NodeSockets.parent(of: socket), p.pin == pin else { return false }
        return n?.split.contains((isInput ? "in:" : "out:") + pin) ?? false
    }

    /// `socket` with pin `from` renamed to `to` (components keep their suffix).
    private static func renamed(_ socket: String, from: String, to: String) -> String {
        socket == from ? to : to + String(socket.dropFirst(from.count))
    }

    /// Renames one socket of `node` (and its components, if split): links, typed-in values,
    /// split key and exposed keys.
    private static func renameSocket(_ g: inout NodeGraph, node: UUID, isInput: Bool, from: String, to: String) {
        guard let i = g.nodes.firstIndex(where: { $0.id == node }) else { return }
        let n = g.nodes[i]
        for li in g.links.indices {
            if isInput, g.links[li].to == node, names(g.links[li].toSocket, pin: from, on: n, isInput: true) {
                g.links[li].toSocket = renamed(g.links[li].toSocket, from: from, to: to)
            } else if !isInput, g.links[li].from == node, names(g.links[li].fromSocket, pin: from, on: n, isInput: false) {
                g.links[li].fromSocket = renamed(g.links[li].fromSocket, from: from, to: to)
            }
        }
        guard isInput else {
            if g.nodes[i].split.remove("out:" + from) != nil { g.nodes[i].split.insert("out:" + to) }
            return
        }
        var values: [String: NodeValue] = [:]
        for (k, v) in n.inputValues {
            values[names(k, pin: from, on: n, isInput: true) ? renamed(k, from: from, to: to) : k] = v
        }
        g.nodes[i].inputValues = values
        if g.nodes[i].split.remove("in:" + from) != nil { g.nodes[i].split.insert("in:" + to) }
        let prefix = node.uuidString + "/in:"
        g.nodes[i].exposed = Set(n.exposed.map { key in
            guard key.hasPrefix(prefix) else { return key }
            let socket = String(key.dropFirst(prefix.count))
            return names(socket, pin: from, on: n, isInput: true) ? prefix + renamed(socket, from: from, to: to) : key
        })
    }

    /// Removes one socket of `node` (and its components): links, typed-in values, split key, exposed keys.
    private static func removeSocket(_ g: inout NodeGraph, node: UUID, isInput: Bool, name: String) {
        guard let i = g.nodes.firstIndex(where: { $0.id == node }) else { return }
        let n = g.nodes[i]
        g.links.removeAll { l in
            isInput ? l.to == node && names(l.toSocket, pin: name, on: n, isInput: true)
                : l.from == node && names(l.fromSocket, pin: name, on: n, isInput: false)
        }
        guard isInput else {
            g.nodes[i].split.remove("out:" + name)
            return
        }
        g.nodes[i].inputValues = n.inputValues.filter { !names($0.key, pin: name, on: n, isInput: true) }
        g.nodes[i].split.remove("in:" + name)
        let prefix = node.uuidString + "/in:"
        g.nodes[i].exposed = n.exposed.filter { key in
            !(key.hasPrefix(prefix) && names(String(key.dropFirst(prefix.count)), pin: name, on: n, isInput: true))
        }
    }

    /// Renames a pin of the group at `path` (made unique among its side's pins), following its
    /// links inside (pin node) and outside (the group node one level up).
    static func renameGroupPin(at path: [UUID], isInput: Bool, from: String, to: String,
                               in root: NodeGraph) -> NodeGraph {
        guard let sub = root.subgraph(at: path), let pi = pinNodeIndex(sub, isInput: isInput),
              sub.nodes[pi].pins.contains(where: { $0.name == from }), from != to else { return root }
        let others = sub.nodes[pi].pins.map(\.name).filter { $0 != from }
        let name = uniquePinName(to, existing: others)
        guard name != from else { return root }
        let pinNode = sub.nodes[pi].id
        var result = root.updatingSubgraph(at: path) { sub in
            guard let k = sub.nodes[pi].pins.firstIndex(where: { $0.name == from }) else { return }
            sub.nodes[pi].pins[k].name = name
            // Group inputs pins are that node's outputs; Group outputs pins its inputs.
            renameSocket(&sub, node: pinNode, isInput: !isInput, from: from, to: name)
        }
        if let gid = path.last {
            result = result.updatingSubgraph(at: Array(path.dropLast())) { outer in
                renameSocket(&outer, node: gid, isInput: isInput, from: from, to: name)
            }
        }
        return result
    }

    /// Removes a pin of the group at `path` with its links inside and outside, and the group
    /// node's typed-in value for it.
    static func removeGroupPin(at path: [UUID], isInput: Bool, name: String, in root: NodeGraph) -> NodeGraph {
        guard let sub = root.subgraph(at: path), let pi = pinNodeIndex(sub, isInput: isInput),
              sub.nodes[pi].pins.contains(where: { $0.name == name }) else { return root }
        let pinNode = sub.nodes[pi].id
        var result = root.updatingSubgraph(at: path) { sub in
            removeSocket(&sub, node: pinNode, isInput: !isInput, name: name)
            sub.nodes[pi].pins.removeAll { $0.name == name }
        }
        if let gid = path.last {
            result = result.updatingSubgraph(at: Array(path.dropLast())) { outer in
                removeSocket(&outer, node: gid, isInput: isInput, name: name)
            }
        }
        return result
    }

    // MARK: Inputs of an HLSL node

    private static func editCode(_ graph: NodeGraph, _ node: UUID, _ change: (inout NodeGraph, Int) -> Void) -> NodeGraph {
        guard let i = graph.nodes.firstIndex(where: { $0.id == node && $0.kind == .hlsl }) else { return graph }
        var g = graph
        change(&g, i)
        return g
    }

    private static func socketType(_ kind: GraphNode.CodeInput.Kind) -> SocketType {
        kind == .color ? .color : kind == .vector ? .vector : .value
    }

    private static func codePin(_ name: String, _ kind: GraphNode.CodeInput.Kind) -> GroupPin {
        GroupPin(name: name, type: socketType(kind), defaultValue: SIMD4(0, 0, 0, kind == .color ? 1 : 0), editable: true)
    }

    static func addCodeInput(_ graph: NodeGraph, node: UUID, kind: GraphNode.CodeInput.Kind) -> NodeGraph {
        editCode(graph, node) { g, i in
            var used = Set(g.nodes[i].codeInputs.map(\.name))
            let first: String
            switch kind {
            case .value: first = "Amount"
            case .vector: first = "Direction"
            case .color: first = "Tint"
            case .texture: first = "Tex"
            }
            let name = ShaderText.unique(first, in: &used)
            if kind == .texture { g.nodes[i].textureNames.append(name) } else { g.nodes[i].pins.append(codePin(name, kind)) }
        }
    }

    /// Its wire, its value and the code follow.
    static func renameCodeInput(_ graph: NodeGraph, node: UUID, from: String, to: String) -> NodeGraph {
        editCode(graph, node) { g, i in
            var used = Set(g.nodes[i].codeInputs.map(\.name).filter { $0 != from })
            let name = ShaderText.unique(ShaderText.corrected(to), in: &used)
            guard name != from else { return }
            if let k = g.nodes[i].pins.firstIndex(where: { $0.name == from }) {
                renameSocket(&g, node: node, isInput: true, from: from, to: name)
                g.nodes[i].pins[k].name = name
            } else if let k = g.nodes[i].textureNames.firstIndex(of: from) {
                g.nodes[i].textureNames[k] = name
                g.nodes[i].params[GraphNode.textureKey(name)] = g.nodes[i].params.removeValue(forKey: GraphNode.textureKey(from))
            } else { return }
            g.nodes[i].code = ShaderText.renaming(from, to: name, in: g.nodes[i].code)
        }
    }

    static func removeCodeInput(_ graph: NodeGraph, node: UUID, name: String) -> NodeGraph {
        editCode(graph, node) { g, i in
            if g.nodes[i].pins.contains(where: { $0.name == name }) {
                removeSocket(&g, node: node, isInput: true, name: name)
                g.nodes[i].pins.removeAll { $0.name == name }
            }
            g.nodes[i].textureNames.removeAll { $0 == name }
            g.nodes[i].params[GraphNode.textureKey(name)] = nil
        }
    }

    static func setCodeInput(_ graph: NodeGraph, node: UUID, name: String, kind: GraphNode.CodeInput.Kind) -> NodeGraph {
        guard let old = graph.node(node)?.codeInputs.first(where: { $0.name == name }), old.kind != kind else { return graph }
        if old.kind == .texture || kind == .texture {
            return editCode(removeCodeInput(graph, node: node, name: name), node) { g, i in
                if kind == .texture { g.nodes[i].textureNames.append(name) } else { g.nodes[i].pins.append(codePin(name, kind)) }
            }
        }
        return editCode(graph, node) { g, i in
            g.combinePin(node, name, isInput: true)
            guard let k = g.nodes[i].pins.firstIndex(where: { $0.name == name }) else { return }
            g.nodes[i].pins[k] = codePin(name, kind)
            g.nodes[i].inputValues[name] = nil
        }
    }

    static func setCodeResult(_ graph: NodeGraph, node: UUID, _ type: SocketType) -> NodeGraph {
        editCode(graph, node) { g, i in
            g.combinePin(node, "Result", isInput: false)
            g.nodes[i].codeResult = type
        }
    }

    // MARK: Wire-drop socket choice

    private static func firstCompatible(_ sockets: [SocketSpec], for type: SocketType) -> String? {
        sockets.first { $0.type == type }?.name
            ?? sockets.first { $0.editable && $0.name != "Coords" }?.name
            ?? sockets.first?.name
    }

    /// The input a wire of `type` dropped on `node` goes to: the first visible input of that type,
    /// else the first editable one that isn't Coords, else the first. Every type converts.
    static func firstCompatibleInput(of node: GraphNode, for type: SocketType) -> String? {
        firstCompatible(NodeSockets.visibleInputs(node), for: type)
    }

    static func firstCompatibleOutput(of node: GraphNode, for type: SocketType) -> String? {
        firstCompatible(NodeSockets.visibleOutputs(node), for: type)
    }
}

/// Color ramp stop editing (tap to add, drag, long-press to delete).
enum RampEditing {
    static func sorted(_ stops: [RampStop]) -> [RampStop] {
        stops.sorted { $0.position < $1.position }
    }

    /// The ramp's color at `t`, as the Color ramp kernel computes it (linear between stops).
    static func color(at t: Float, in stops: [RampStop]) -> SIMD4<Float> {
        let s = sorted(stops)
        guard let first = s.first, let last = s.last else { return SIMD4<Float>(t, t, t, 1) }
        if t <= first.position { return first.color }
        if t >= last.position { return last.color }
        for k in 0..<(s.count - 1) {
            let a = s[k], b = s[k + 1]
            if t <= b.position {
                let span = b.position - a.position
                let f: Float = span > 1e-6 ? (t - a.position) / span : 1
                return a.color + (b.color - a.color) * f
            }
        }
        return last.color
    }

    /// Adds a stop at `t` with the ramp's color there; returns the stops and the new stop's
    /// index, or nil when the ramp already has the most stops the GPU takes.
    static func insert(at t: Float, into stops: [RampStop]) -> (stops: [RampStop], index: Int)? {
        guard stops.count < NodeParams.maxRampStops else { return nil }
        let p = min(max(t, 0), 1)
        var out = stops
        out.append(RampStop(position: p, color: color(at: p, in: stops)))
        return (out, out.count - 1)
    }

    static func move(_ index: Int, to t: Float, in stops: [RampStop]) -> [RampStop] {
        guard stops.indices.contains(index) else { return stops }
        var out = stops
        out[index].position = min(max(t, 0), 1)
        return out
    }

    /// Removes a stop; the last one stays.
    static func remove(_ index: Int, from stops: [RampStop]) -> [RampStop] {
        guard stops.count > 1, stops.indices.contains(index) else { return stops }
        var out = stops
        out.remove(at: index)
        return out
    }
}

extension GraphEditing {
    /// Longest upstream path determines the column. Preserve vertical ordering
    /// within each column and include disconnected work in the current scope.
    static func arranged(_ source: NodeGraph) -> NodeGraph {
        var result = source
        let incoming = Dictionary(grouping: source.links, by: { $0.to })
        var columns: [UUID: Int] = [:]
        for id in source.fullEvaluationOrder() {
            columns[id] = (incoming[id] ?? []).compactMap { columns[$0.from].map { $0 + 1 } }.max() ?? 0
        }
        let rows = source.nodes.indices.sorted { a, b in
            let y = source.nodes[a].position.y, other = source.nodes[b].position.y
            return y == other ? a < b : y < other
        }
        var bottom: [Int: CGFloat] = [:]
        for index in rows where source.nodes[index].kind != .frame {
            let node = source.nodes[index]
            let col = columns[node.id] ?? 0
            let y = bottom[col] ?? 0
            let x = CGFloat(col) * (NodeGeometry.width + 84)
            result.nodes[index].position = SIMD2(Float(x), Float(y))
            bottom[col] = y + NodeGeometry.size(node).height + 36
        }
        // Frames follow the nodes they held, the inner ones first.
        let frames = source.nodes.indices.filter { source.nodes[$0].kind == .frame }.sorted {
            let a = NodeGeometry.size(source.nodes[$0]), b = NodeGeometry.size(source.nodes[$1])
            return a.width * a.height < b.width * b.height
        }
        for index in frames {
            let inside = NodeFrame.members(source.nodes[index], in: source)
            NodeFrame.wrap(&result.nodes[index], around: result.nodes.filter { inside.contains($0.id) })
        }
        return result
    }
}
