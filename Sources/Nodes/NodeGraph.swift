import Foundation
import simd

enum NodeGraphError: Error {
    case cycle, unknownSocket, sameNode
}

/// A user-defined socket of a group (a pin on its Group inputs / Group outputs node).
struct GroupPin: Codable, Equatable {
    var name: String
    var type: SocketType
    var defaultValue: SIMD4<Float>
    var editable: Bool

    var socket: SocketSpec { SocketSpec(name, type, default: defaultValue, editable: editable) }
}

struct GraphNode: Codable, Identifiable, Equatable {
    var id: UUID
    var kind: NodeKind
    var position: SIMD2<Float>
    var params: [String: NodeValue]
    var exposed: Set<String>
    /// Typed-in values of unconnected inputs, keyed by socket name (components as "Vector.x").
    var inputValues: [String: NodeValue] = [:]
    /// Split pins, keyed "in:<pin>" / "out:<pin>".
    var split: Set<String> = []
    /// A group's display name; nil shows "Group".
    var name: String? = nil
    /// Sockets of a `.groupInputs` / `.groupOutputs` node, and the inputs of an `.hlsl` node.
    var pins: [GroupPin] = []
    /// A group's inner graph (`.group` only).
    var subgraph: NodeGraph? = nil
    /// Paint node outputs whose channel is off on the layer. The layer keeps this up to date
    /// (`LayerNode.syncPaintOutputs`), so it isn't saved.
    var hiddenOutputs: Set<String> = []
    /// The same for the Output node's inputs.
    var hiddenInputs: Set<String> = []

    /// True for a hidden output, or a component of one ("Color.r").
    func hidesOutput(_ socket: String) -> Bool {
        !hiddenOutputs.isEmpty && hiddenOutputs.contains(NodeSockets.parent(of: socket)?.pin ?? socket)
    }

    func hidesInput(_ socket: String) -> Bool {
        !hiddenInputs.isEmpty && hiddenInputs.contains(NodeSockets.parent(of: socket)?.pin ?? socket)
    }

    /// Sockets and label of this node: the catalog for fixed kinds, the inner pins for groups.
    var mixType: SocketType {
        if case .option(let raw)? = params["mixType"] { return SocketType(rawValue:raw) ?? .color }
        return .color
    }

    var spec: NodeSpec {
        switch kind {
        case .curvature, .ambientOcclusion:
            let base = kind.spec
            if isSurfaceInput { return base }
            return NodeSpec(kind:kind,label:base.label,category:base.category,inputs:[],
                            outputs:Array(base.outputs.prefix(1)),params:[])
        case .uvMapping where params["_maskOnly"] == .bool(true):
            let base = kind.spec
            return NodeSpec(kind:kind,label:"Legacy crop mask",category:base.category,inputs:base.inputs,
                            outputs:[SocketSpec("Value",.value)],params:[])
        case .colorLerp:
            let base = kind.spec
            let type = mixType
            let label = type == .value ? "Float" : (type == .vector ? "Vector" : "Color")
            let inputs = [SocketSpec("A",type), SocketSpec("B",type,default:SIMD4<Float>(repeating:1)),base.inputs[2]]
            // Keep the serialized output name stable for old links and named reroutes.
            return NodeSpec(kind:kind,label:"Mix · " + label,category:.math,inputs:inputs,
                            outputs:[SocketSpec("Color",type,label:label)],params:base.params)
        case .anchorInput:
            let type = anchorType
            return NodeSpec(kind: kind, label: name ?? kind.spec.label, category: .inputs, inputs: [],
                            outputs: [SocketSpec("Out", type, label: type.rawValue.capitalized)], params: [], listed: false)
        case .frame:
            let base = kind.spec
            return NodeSpec(kind: kind, label: name ?? base.label, category: base.category, inputs: [], outputs: [], params: base.params)
        case .paint:
            let base = kind.spec
            return NodeSpec(kind: kind, label: name ?? base.label, category: base.category, inputs: [],
                            outputs: base.outputs, params: [], listed: false)
        case .group:
            let inner = subgraph?.nodes
            let ins = inner?.first { $0.kind == .groupInputs }?.pins ?? []
            let outs = inner?.first { $0.kind == .groupOutputs }?.pins ?? []
            return NodeSpec(kind: .group, label: name ?? "Group", category: .group,
                            inputs: ins.map(\.socket), outputs: outs.map(\.socket), params: [], listed: false)
        case .hlsl:
            return codeSpec
        case .groupInputs:
            return NodeSpec(kind: kind, label: "Group inputs", category: .group,
                            inputs: [], outputs: pins.map(\.socket), params: [], listed: false)
        case .groupOutputs:
            return NodeSpec(kind: kind, label: "Group outputs", category: .group,
                            inputs: pins.map(\.socket), outputs: [], params: [], listed: false)
        default:
            return kind.spec
        }
    }

    static func makeGroup(name: String, subgraph: NodeGraph, at: SIMD2<Float>) -> GraphNode {
        var n = GraphNode(id: UUID(), kind: .group, position: at, params: [:], exposed: [])
        n.name = name
        n.subgraph = subgraph
        return n
    }

    /// A param, or (name starting "in:") the typed-in input value, else the default.
    func value(_ name: String) -> NodeValue {
        if name.hasPrefix("in:") {
            let socket = String(name.dropFirst(3))
            if let v = inputValues[socket] { return v }
            let d = inputDefault(socket)
            switch spec.inputs.first(where: { $0.name == socket })?.type {
            case .color: return .color(d)
            case .vector: return .vector(SIMD3<Float>(d.x, d.y, d.z))
            default: return .float(d.x)
            }
        }
        // Disc was called Circle before build 111.
        if name == "shape", params[name] == .option("circle") { return .option("disc") }
        if let v = params[name] { return v }
        if kind == .image, name == "wrap", params["tile"] == .bool(false) { return .option("Clamp") }
        return kind.spec.params.first { $0.name == name }?.defaultValue ?? .float(0)
    }

    /// Sets a param, or (name starting "in:") a typed-in input value.
    mutating func set(_ name: String, _ v: NodeValue) {
        if name.hasPrefix("in:") {
            inputValues[String(name.dropFirst(3))] = v
        } else {
            params[name] = v
        }
    }

    /// The typed-in value as float4, else the socket default. Component sockets
    /// ("Vector.x") default to 0, with alpha (".a") 1.
    func inputDefault(_ socket: String) -> SIMD4<Float> {
        if let v = inputValues[socket] {
            switch v {
            case .float(let f): return SIMD4<Float>(f, f, f, 1)
            case .int(let i): return SIMD4<Float>(Float(i), Float(i), Float(i), 1)
            case .bool(let b): return SIMD4<Float>(repeating: b ? 1 : 0)
            case .vector(let x): return SIMD4<Float>(x.x, x.y, x.z, 1)
            case .color(let c): return c
            default: break
            }
        }
        let inputs = spec.inputs
        if let s = inputs.first(where: { $0.name == socket }) { return s.defaultValue }
        // A component of a split pin ("Direction.x") starts at that component of the pin's default.
        if let p = NodeSockets.parent(of: socket), let s = inputs.first(where: { $0.name == p.pin }),
           let k = NodeSockets.components(s.type).firstIndex(of: p.component) {
            let c = s.defaultValue[k]
            return SIMD4<Float>(c, c, c, 1)
        }
        if socket.hasSuffix(".a") { return SIMD4<Float>(1, 1, 1, 1) }
        return .zero
    }
}

extension GraphNode {
    private enum CodingKeys: String, CodingKey {
        case id, kind, position, params, exposed, inputValues, split, name, pins, subgraph
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(NodeKind.self, forKey: .kind)
        position = try c.decode(SIMD2<Float>.self, forKey: .position)
        params = try c.decode([String: NodeValue].self, forKey: .params)
        exposed = try c.decode(Set<String>.self, forKey: .exposed)
        inputValues = try c.decodeIfPresent([String: NodeValue].self, forKey: .inputValues) ?? [:]
        split = try c.decodeIfPresent(Set<String>.self, forKey: .split) ?? []
        name = try c.decodeIfPresent(String.self, forKey: .name)
        pins = try c.decodeIfPresent([GroupPin].self, forKey: .pins) ?? []
        subgraph = try c.decodeIfPresent(NodeGraph.self, forKey: .subgraph)
    }

    /// New fields are written only when non-default, so older readers and files stay unchanged.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(position, forKey: .position)
        try c.encode(params, forKey: .params)
        try c.encode(exposed, forKey: .exposed)
        try c.encode(inputValues, forKey: .inputValues)
        try c.encode(split, forKey: .split)
        try c.encodeIfPresent(name, forKey: .name)
        if !pins.isEmpty { try c.encode(pins, forKey: .pins) }
        try c.encodeIfPresent(subgraph, forKey: .subgraph)
    }
}

struct NodeLink: Codable, Equatable, Hashable {
    var from: UUID
    var fromSocket: String
    var to: UUID
    var toSocket: String
}

struct NodeGraph: Codable, Equatable {
    var nodes: [GraphNode]
    var links: [NodeLink]
    var images: [UUID: Data]

    /// Graphs saved by builds before 10 decode as empty.
    static let formatVersion = 4

    static func empty() -> NodeGraph {
        var g = NodeGraph(nodes: [], links: [], images: [:])
        _ = g.add(.output, at: .zero)
        return g
    }

    var outputNode: GraphNode? { nodes.first { $0.kind.isOutput } }

    func node(_ id: UUID) -> GraphNode? { nodes.first { $0.id == id } }

    @discardableResult
    mutating func add(_ kind: NodeKind, at position: SIMD2<Float>, legacy: Bool = false) -> UUID {
        if kind.isPaintSource, let existing = nodes.first(where: { $0.kind == kind }) { return existing.id }
        if kind.isOutput, let existing = outputNode { return existing.id }
        var n = GraphNode(id: UUID(), kind: kind, position: position, params: [:], exposed: [])
        // Unmarked nodes (including saved graphs and presets) keep their original units.
        if !legacy && (kind == .position || kind == .normal || kind.requiresAnalysis) { n.params["_surface"] = .bool(true) }
        nodes.append(n)
        return n.id
    }

    /// Socket names must be visible ones: a split pin connects only through its components.
    mutating func connect(_ link: NodeLink) throws {
        if link.from == link.to { throw NodeGraphError.sameNode }
        guard let src = node(link.from), let dst = node(link.to),
              NodeSockets.visibleOutputs(src).contains(where: { $0.name == link.fromSocket }),
              NodeSockets.visibleInputs(dst).contains(where: { $0.name == link.toSocket }) else {
            throw NodeGraphError.unknownSocket
        }
        var trial = self
        trial.disconnect(to: link.to, socket: link.toSocket)
        // A cycle forms if the source already sits downstream of the destination.
        if trial.downstream(of: link.to).contains(link.from) { throw NodeGraphError.cycle }
        links = trial.links
        links.append(link)
    }

    mutating func disconnect(to: UUID, socket: String) {
        links.removeAll { $0.to == to && $0.toSocket == socket }
    }

    mutating func remove(_ id: UUID) {
        nodes.removeAll { $0.id == id }
        links.removeAll { $0.from == id || $0.to == id }
    }

    /// The wire is kept but acts as if it weren't there: its channel is off on the layer.
    func hides(_ link: NodeLink) -> Bool {
        node(link.from)?.hidesOutput(link.fromSocket) == true || node(link.to)?.hidesInput(link.toSocket) == true
    }

    /// The wire feeding a socket, unless it's hidden.
    func link(into: UUID, socket: String) -> NodeLink? {
        links.first { $0.to == into && $0.toSocket == socket && !hides($0) }
    }

    /// Whether anything is wired into a pin, or into a part of it when it's split.
    func isWired(_ id: UUID, _ pin: String) -> Bool {
        links.contains { $0.to == id && (NodeSockets.parent(of: $0.toSocket)?.pin ?? $0.toSocket) == pin && !hides($0) }
    }

    /// True for an Image node that projects what's wired into it instead of its picture.
    func projectsWire(_ n: GraphNode) -> Bool { n.kind == .image && isWired(n.id, "Color") }

    /// Whether a single value pushes a Warp node's picture: a value wired into Direction, or the picture's own
    /// brightness when nothing is. A color or vector there says itself which way to push.
    func warpsByValue(_ n: GraphNode) -> Bool {
        if n.split.contains("in:Direction") { return false }
        guard let l = link(into: n.id, socket: "Direction"), let from = node(l.from) else { return true }
        return NodeSockets.visibleOutputs(from).first { $0.name == l.fromSocket }?.type == .value
    }

    /// Whether a pattern is read at a place on the model instead of on the texture, so there's no edge for it to meet at.
    /// For a graph that's ready for the evaluator.
    func followsModel(_ n: GraphNode) -> Bool {
        link(into: n.id, socket: "Coords") != nil
            && NodeEvaluator.coordsAreTexels(n, graph: self, texelNodes: NodeEvaluator.texelNodes(in: self, onModel: true))
    }

    /// True for a setting that does nothing because of what's wired into the node.
    func isIdle(_ param: String, of n: GraphNode) -> Bool {
        switch n.kind {
        case .image: return param == "image" && projectsWire(n)
        case .noise:
            guard param == "tile", isWired(n.id, "Coords") else { return false }
            let ready = expandedForEvaluation().graph
            return ready.node(n.id).map { ready.followsModel($0) } ?? false
        case .warp: return (param == "push" || param == "angle") && !warpsByValue(n)
        default: return false
        }
    }

    /// Every link into a node, whatever its socket: spec inputs first (in spec order),
    /// then component and hidden sockets in link order.
    func incomingLinks(_ id: UUID) -> [NodeLink] {
        guard let n = node(id) else { return [] }
        var result: [NodeLink] = []
        for input in n.spec.inputs {
            if let l = link(into: id, socket: input.name) { result.append(l) }
        }
        for l in links where l.to == id && !result.contains(l) && !hides(l) { result.append(l) }
        return result
    }

    /// Nodes that reach Output or one of `also`, dependencies first. Empty if there is neither.
    func evaluationOrder(also others: [UUID] = []) -> [UUID] {
        var order: [UUID] = []
        var seen = Set<UUID>()
        func visit(_ id: UUID) {
            if seen.contains(id) { return }
            seen.insert(id)
            guard let n = node(id) else { return }
            for l in incomingLinks(id) { visit(l.from) }
            order.append(id)
        }
        if let out = outputNode { visit(out.id) }
        for id in others { visit(id) }
        return order
    }

    /// The node and everything that reads from it, directly or not.
    func downstream(of id: UUID) -> Set<UUID> {
        var result: Set<UUID> = [id]
        var stack = [id]
        while let cur = stack.popLast() {
            for l in links where l.from == cur && !result.contains(l.to) {
                result.insert(l.to)
                stack.append(l.to)
            }
        }
        return result
    }
}

// MARK: - Coding

/// Decodes one node, or nil if its kind is unknown (a newer app version).
private struct FailableNode: Decodable {
    let node: GraphNode?
    init(from decoder: Decoder) throws {
        node = try? GraphNode(from: decoder)
    }
}

extension NodeGraph {
    private enum CodingKeys: String, CodingKey {
        case nodes, links, images, format
    }

    /// Unknown node kinds are dropped together with every link that touches them.
    /// `images` is stored as an object keyed by UUID string (values are base64 Data).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard (try c.decodeIfPresent(Int.self, forKey: .format) ?? 0) >= NodeGraph.formatVersion else {
            self = NodeGraph.empty()
            return
        }
        let all = try c.decode([FailableNode].self, forKey: .nodes)
        let kept = all.compactMap { $0.node }
        let sources = kept.filter { $0.kind.isPaintSource }
        guard Set(sources.map { $0.kind }).count == sources.count,
              !kept.contains(where: { $0.subgraph?.flattenedNodes().contains(where: { $0.kind.isPaintSource }) == true }) else {
            throw DecodingError.dataCorruptedError(forKey: .nodes, in: c,
                debugDescription: "Paint sources must be unique and belong to the root graph.")
        }
        let ids = Set(kept.map { $0.id })
        let allLinks = try c.decode([NodeLink].self, forKey: .links)
        var keptLinks = allLinks.filter { ids.contains($0.from) && ids.contains($0.to) }
        var imgs: [UUID: Data] = [:]
        let raw = try c.decodeIfPresent([String: Data].self, forKey: .images) ?? [:]
        for (k, v) in raw {
            if let id = UUID(uuidString: k) { imgs[id] = v }
        }
        // Preserve the old mask only for projects that actually use the wire.
        let legacy = Set(keptLinks.filter { $0.fromSocket == "Cropped" }.map { $0.from })
        var restored = kept
        for i in restored.indices where restored[i].kind == .uvMapping {
            restored[i].params["_legacyCrop"] = nil
            let id = restored[i].id
            guard legacy.contains(id) else { continue }
            var mask = restored[i]
            mask.id = UUID()
            mask.position.y += 240
            mask.params["_maskOnly"] = .bool(true)
            mask.split = []
            mask.exposed = []
            restored.append(mask)
            for k in keptLinks.indices where keptLinks[k].from == id && keptLinks[k].fromSocket == "Cropped" {
                keptLinks[k].from = mask.id
                keptLinks[k].fromSocket = "Value"
            }
            keptLinks += keptLinks.filter { $0.to == id && $0.toSocket.hasPrefix("Coords") }.map {
                var link = $0
                link.to = mask.id
                return link
            }
        }
        self.init(nodes: restored, links: keptLinks, images: imgs)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(NodeGraph.formatVersion, forKey: .format)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(links, forKey: .links)
        var raw: [String: Data] = [:]
        for (k, v) in images { raw[k.uuidString] = v }
        try c.encode(raw, forKey: .images)
    }
}

extension NodeGraph {
    /// Shared downstream branches only enter the work list once per edit.
    func affectedNodes(_ changed: Set<UUID>) -> Set<UUID> {
        guard !changed.isEmpty else { return [] }
        var result = changed.intersection(nodes.map { $0.id })
        var stack = Array(result)
        let outgoing = Dictionary(grouping: links, by: { $0.from })
        while let id = stack.popLast() {
            for link in outgoing[id] ?? [] where result.insert(link.to).inserted {
                stack.append(link.to)
            }
        }
        return result
    }
}
