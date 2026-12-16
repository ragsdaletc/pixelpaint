import Foundation
import simd

enum NodeGraphError: Error {
    case cycle, unknownSocket, sameNode
}

struct GraphNode: Codable, Identifiable, Equatable {
    var id: UUID
    var kind: NodeKind
    var position: SIMD2<Float>
    var params: [String: NodeValue]
    var exposed: Set<String>

    /// The stored parameter, or the spec default.
    func value(_ name: String) -> NodeValue {
        if let v = params[name] { return v }
        return kind.spec.params.first { $0.name == name }?.defaultValue ?? .float(0)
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

    static func empty() -> NodeGraph {
        var g = NodeGraph(nodes: [], links: [], images: [:])
        _ = g.add(.output, at: .zero)
        return g
    }

    var outputNode: GraphNode? { nodes.first { $0.kind == .output } }

    func node(_ id: UUID) -> GraphNode? { nodes.first { $0.id == id } }

    @discardableResult
    mutating func add(_ kind: NodeKind, at position: SIMD2<Float>) -> UUID {
        if kind == .output, let existing = outputNode { return existing.id }
        let n = GraphNode(id: UUID(), kind: kind, position: position, params: [:], exposed: [])
        nodes.append(n)
        return n.id
    }

    mutating func connect(_ link: NodeLink) throws {
        if link.from == link.to { throw NodeGraphError.sameNode }
        guard let src = node(link.from), let dst = node(link.to),
              src.kind.spec.outputs.contains(where: { $0.name == link.fromSocket }),
              dst.kind.spec.inputs.contains(where: { $0.name == link.toSocket }) else {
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

    func link(into: UUID, socket: String) -> NodeLink? {
        links.first { $0.to == into && $0.toSocket == socket }
    }

    /// Nodes that reach Output, dependencies first. Empty if there is no Output.
    func evaluationOrder() -> [UUID] {
        guard let out = outputNode else { return [] }
        var order: [UUID] = []
        var seen = Set<UUID>()
        func visit(_ id: UUID) {
            if seen.contains(id) { return }
            seen.insert(id)
            guard let n = node(id) else { return }
            for input in n.kind.spec.inputs {
                if let l = link(into: id, socket: input.name) { visit(l.from) }
            }
            order.append(id)
        }
        visit(out.id)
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
        case nodes, links, images
    }

    /// Unknown node kinds are dropped together with every link that touches them.
    /// `images` is stored as an object keyed by UUID string (values are base64 Data).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let all = try c.decode([FailableNode].self, forKey: .nodes)
        let kept = all.compactMap { $0.node }
        let ids = Set(kept.map { $0.id })
        let allLinks = try c.decode([NodeLink].self, forKey: .links)
        let keptLinks = allLinks.filter { ids.contains($0.from) && ids.contains($0.to) }
        var imgs: [UUID: Data] = [:]
        let raw = try c.decodeIfPresent([String: Data].self, forKey: .images) ?? [:]
        for (k, v) in raw {
            if let id = UUID(uuidString: k) { imgs[id] = v }
        }
        self.init(nodes: kept, links: keptLinks, images: imgs)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(links, forKey: .links)
        var raw: [String: Data] = [:]
        for (k, v) in images { raw[k.uuidString] = v }
        try c.encode(raw, forKey: .images)
    }
}
