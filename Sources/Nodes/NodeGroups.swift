import Foundation
import simd

/// One output socket of one node.
struct OutputRef: Hashable {
    let node: UUID
    let socket: String
}

extension UUID {
    /// The id a node inside group `group` gets in the flattened graph.
    static func flat(_ inner: UUID, group: UUID) -> UUID {
        UUID.derived(from: inner, salt: "group:" + group.uuidString)
    }
}

extension NodeGraph {
    /// The flattened id of node `id` reached through the groups in `path` (outermost first).
    static func flatID(_ id: UUID, path: [UUID]) -> UUID {
        var out = id
        for g in path.reversed() { out = UUID.flat(out, group: g) }
        return out
    }

    /// The graph at `path`: empty is `self`; each step must name a `.group` node at that level.
    func subgraph(at path: [UUID]) -> NodeGraph? {
        var g = self
        for step in path {
            guard let n = g.node(step), n.kind == .group, let sub = n.subgraph else { return nil }
            g = sub
        }
        return g
    }

    /// A copy with the graph at `path` changed by `body`; unchanged if the path doesn't resolve.
    func updatingSubgraph(at path: [UUID], _ body: (inout NodeGraph) -> Void) -> NodeGraph {
        guard let first = path.first else {
            var g = self
            body(&g)
            return g
        }
        guard let i = nodes.firstIndex(where: { $0.id == first }), nodes[i].kind == .group,
              let sub = nodes[i].subgraph, sub.subgraph(at: Array(path.dropFirst())) != nil else { return self }
        var g = self
        g.nodes[i].subgraph = sub.updatingSubgraph(at: Array(path.dropFirst()), body)
        return g
    }

    /// Every non-group node at any depth, with flattened ids. Groups and their
    /// Group inputs / Group outputs nodes are left out.
    func flattenedNodes() -> [GraphNode] {
        var out: [GraphNode] = []
        for n in nodes {
            switch n.kind {
            case .group:
                for var inner in n.subgraph?.flattenedNodes() ?? [] {
                    inner.id = UUID.flat(inner.id, group: n.id)
                    out.append(inner)
                }
            case .groupInputs, .groupOutputs:
                continue
            default:
                out.append(n)
            }
        }
        return out
    }

    /// The node standing for group input `pin`'s typed-in value when nothing outside feeds it:
    /// a Value, Color or Combine vector node (id derived from the group with salt "gin:<pin>").
    static func groupInputConstant(group G: GraphNode, pin: GroupPin) -> (node: GraphNode, output: OutputRef) {
        let d = G.inputDefault(pin.name)
        let cid = UUID.derived(from: G.id, salt: "gin:" + pin.name)
        var c: GraphNode
        switch pin.type {
        case .value:
            c = GraphNode(id: cid, kind: .value, position: G.position, params: [:], exposed: [])
            c.params["value"] = .float(d.x)
            return (c, OutputRef(node: cid, socket: "Value"))
        case .color:
            c = GraphNode(id: cid, kind: .color, position: G.position, params: [:], exposed: [])
            c.params["color"] = .color(d)
            return (c, OutputRef(node: cid, socket: "Color"))
        case .vector:
            c = GraphNode(id: cid, kind: .combineVector, position: G.position, params: [:], exposed: [])
            c.inputValues = ["X": .float(d.x), "Y": .float(d.y), "Z": .float(d.z)]
            return (c, OutputRef(node: cid, socket: "Vector"))
        }
    }

    /// Stage 2 of `expandedForEvaluation`: replaces each `.group` node in `g` with its
    /// (recursively expanded) inner nodes under flattened ids, rewiring its pins.
    static func spliceGroups(_ g: inout NodeGraph, owner: inout [UUID: UUID],
                             alias: inout [OutputRef: OutputRef], splits: inout [OutputRef: UUID]) {
        let groups = g.nodes.filter { $0.kind == .group }
        for G in groups {
            let inner = G.subgraph?.expandedForEvaluation()
                ?? EvaluationGraph(graph: NodeGraph(nodes: [], links: [], images: [:]), owner: [:])
            let ig = inner.graph
            let gi = ig.nodes.first { $0.kind == .groupInputs }
            let go = ig.nodes.first { $0.kind == .groupOutputs }
            let boundary = Set([gi?.id, go?.id].compactMap { $0 })
            func f(_ id: UUID) -> UUID { UUID.flat(id, group: G.id) }

            g.nodes.removeAll { $0.id == G.id }
            let outer = g.links.filter { $0.from == G.id || $0.to == G.id }
            g.links.removeAll { $0.from == G.id || $0.to == G.id }

            for n in ig.nodes where !boundary.contains(n.id) {
                var copy = n
                copy.id = f(n.id)
                g.nodes.append(copy)
            }
            for l in ig.links where !boundary.contains(l.from) && !boundary.contains(l.to) {
                g.links.append(NodeLink(from: f(l.from), fromSocket: l.fromSocket, to: f(l.to), toSocket: l.toSocket))
            }
            for (hidden, o) in inner.owner { owner[f(hidden)] = f(o) }
            for (k, hidden) in inner.splitOutputs { splits[OutputRef(node: f(k.node), socket: k.socket)] = f(hidden) }

            // What feeds group input P from outside: the outer wire, a constant holding the
            // typed-in value, or nothing.
            var constants: [String: OutputRef] = [:]
            func inputSource(_ p: String) -> OutputRef? {
                if let l = outer.first(where: { $0.to == G.id && $0.toSocket == p }) {
                    return OutputRef(node: l.from, socket: l.fromSocket)
                }
                if let c = constants[p] { return c }
                guard G.inputValues[p] != nil, let pin = gi?.pins.first(where: { $0.name == p }) else { return nil }
                let (c, ref) = groupInputConstant(group: G, pin: pin)
                g.nodes.append(c)
                owner[c.id] = G.id
                constants[p] = ref
                return ref
            }
            // What group output Q carries: the flattened inner source (or, for a pin wired
            // straight from Group inputs, what feeds that input).
            func outputSource(_ q: String) -> OutputRef? {
                guard let go, let l = ig.links.first(where: { $0.to == go.id && $0.toSocket == q }) else { return nil }
                if l.from == gi?.id { return inputSource(l.fromSocket) }
                return OutputRef(node: f(l.from), socket: l.fromSocket)
            }

            // Inner aliases. One naming Group inputs (an inner group passing a pin straight
            // through) takes what feeds that input here, or is dropped.
            for (k, v) in inner.outputAlias {
                let target = v.node == gi?.id ? inputSource(v.socket) : OutputRef(node: f(v.node), socket: v.socket)
                if let target { alias[OutputRef(node: f(k.node), socket: k.socket)] = target }
            }
            if let gi {
                for l in ig.links where l.from == gi.id && l.to != go?.id {
                    guard let s = inputSource(l.fromSocket) else { continue }
                    g.links.append(NodeLink(from: s.node, fromSocket: s.socket, to: f(l.to), toSocket: l.toSocket))
                }
            }
            for l in outer where l.from == G.id {
                guard let s = outputSource(l.fromSocket) else { continue }
                g.links.append(NodeLink(from: s.node, fromSocket: s.socket, to: l.to, toSocket: l.toSocket))
            }
            for pin in go?.pins ?? [] {
                if let s = outputSource(pin.name) { alias[OutputRef(node: G.id, socket: pin.name)] = s }
            }
        }
        // A group output fed by another group's output at this level: follow to the source.
        for (k, v) in alias {
            var cur = v
            var hops = 0
            while let next = alias[cur], hops < alias.count {
                cur = next
                hops += 1
            }
            alias[k] = cur
        }
        // An alias left naming a node that isn't here (a group whose output nothing feeds) is dropped.
        let ids = Set(g.nodes.map(\.id))
        alias = alias.filter { ids.contains($0.value.node) }
    }
}

extension EvaluationGraph {
    /// The node and output index the evaluator holds `ref` in: group output pins follow
    /// `outputAlias`; a component socket ("Color.r") of a split output is the hidden split
    /// node's output (`splitOutputs`); otherwise the socket's index in the node's outputs.
    /// Nil if it doesn't exist.
    func resolve(_ ref: OutputRef) -> (node: UUID, index: Int)? {
        let r = outputAlias[ref] ?? ref
        if let p = NodeSockets.parent(of: r.socket) {
            guard let hid = splitOutputs[OutputRef(node: r.node, socket: p.pin)], let h = graph.node(hid) else { return nil }
            let type: SocketType
            switch h.kind {
            case .splitColor: type = .color
            case .splitVector: type = .vector
            default: return nil
            }
            guard let i = NodeSockets.components(type).firstIndex(of: p.component),
                  i < h.spec.outputs.count else { return nil }
            return (hid, i)
        }
        guard let n = graph.node(r.node), let i = n.spec.outputs.firstIndex(where: { $0.name == r.socket }) else {
            return nil
        }
        return (n.id, i)
    }
}
