import CoreGraphics
import Foundation
import simd

/// Undo and redo for one node workspace session: snapshots of the whole graph. Lives only
/// while the workspace is open (closing turns the session into one painter undo step).
struct GraphHistory {
    static let cap = 100

    private var states: [NodeGraph] = []
    private var index = -1

    /// Records the graph after an edit. The first call records the starting graph.
    /// Recording the current graph again does nothing.
    mutating func record(_ g: NodeGraph) {
        if index >= 0, states[index] == g { return }
        if index + 1 < states.count { states.removeSubrange((index + 1)...) }
        states.append(g)
        let limit = Self.cap + 1
        if states.count > limit { states.removeFirst(states.count - limit) }
        index = states.count - 1
    }

    /// The graph at the current point in history.
    var current: NodeGraph? { index >= 0 ? states[index] : nil }

    var canUndo: Bool { index > 0 }
    var canRedo: Bool { index >= 0 && index + 1 < states.count }

    mutating func undo() -> NodeGraph? {
        guard canUndo else { return nil }
        index -= 1
        return states[index]
    }

    mutating func redo() -> NodeGraph? {
        guard canRedo else { return nil }
        index += 1
        return states[index]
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

    static func hasThumbnail(_ kind: NodeKind) -> Bool { kind != .output && kind != .groupInputs && kind != .groupOutputs }

    /// The sockets a node shows, split pins included.
    static func visibleSockets(_ node: GraphNode, isInput: Bool) -> [SocketSpec] {
        isInput ? NodeSockets.visibleInputs(node) : NodeSockets.visibleOutputs(node)
    }

    static func rows(_ node: GraphNode) -> Int {
        max(NodeSockets.visibleInputs(node).count, NodeSockets.visibleOutputs(node).count)
    }

    static func size(_ node: GraphNode) -> CGSize {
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
        let d = dx * dx + dy * dy
        if d < bestD {
            bestD = d
            best = SocketRef(node: n.id, socket: name, isInput: isInput)
        }
    }

    /// The topmost node under `p` (later nodes draw on top).
    static func node(at p: CGPoint, in graph: NodeGraph) -> UUID? {
        graph.nodes.last { rect($0).contains(p) }?.id
    }

    /// The 48 pt thumbnail square, centered in its block under the header (nil for Output).
    static func thumbnailRect(_ node: GraphNode) -> CGRect? {
        guard hasThumbnail(node.kind) else { return nil }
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

    /// What a drag starting on a socket carries. From an output: a new wire. From a connected
    /// input: that wire, detached (the returned graph lacks it). An unconnected input: nil.
    static func beginWire(at s: SocketRef, in graph: NodeGraph) -> (source: SocketRef, graph: NodeGraph)? {
        if !s.isInput { return (s, graph) }
        guard let l = graph.link(into: s.node, socket: s.socket) else { return nil }
        var g = graph
        g.disconnect(to: s.node, socket: s.socket)
        return (SocketRef(node: l.from, socket: l.fromSocket, isInput: false), g)
    }

    /// Connects an output to an input. Every socket type converts to every other (values
    /// broadcast, colors and vectors average), so types never block a wire; loops do.
    static func connect(from source: SocketRef, to target: SocketRef?, in graph: NodeGraph) -> ConnectResult {
        guard let target, target.isInput, !source.isInput else { return .rejected(nil) }
        var g = graph
        do {
            try g.connect(NodeLink(from: source.node, fromSocket: source.socket,
                                   to: target.node, toSocket: target.socket))
            return .connected(g)
        } catch NodeGraphError.cycle, NodeGraphError.sameNode {
            return .rejected(loopMessage)
        } catch {
            return .rejected(nil)
        }
    }

    /// A copy of the node (not Output), offset down-right, with no wires and nothing exposed.
    static func duplicate(_ id: UUID, in graph: NodeGraph) -> (graph: NodeGraph, id: UUID)? {
        guard let n = graph.node(id), n.kind != .output else { return nil }
        var copy = n
        copy.id = UUID()
        copy.position = n.position + SIMD2<Float>(24, 24)
        copy.exposed = []
        var g = graph
        g.nodes.append(copy)
        return (g, copy.id)
    }

    /// Removes the nodes (never Output) with their wires, and images nothing uses any more.
    static func delete(_ ids: Set<UUID>, in graph: NodeGraph) -> NodeGraph {
        var g = graph
        for id in ids where g.node(id)?.kind != .output { g.remove(id) }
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

    /// Every socket with a wire on it.
    static func connectedSockets(_ graph: NodeGraph) -> Set<SocketRef> {
        var out = Set<SocketRef>()
        for l in graph.links {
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
