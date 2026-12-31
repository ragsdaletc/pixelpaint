import Foundation
import simd

/// An anchor as another layer names it.
struct AnchorRef: Hashable {
    let layer: UUID
    let anchor: String
}

/// An anchor of a graph, and the groups it's in (outermost first).
struct Anchor {
    let id: String
    let path: [UUID]
    let node: GraphNode

    var name: String { node.name ?? "Anchor" }
    var type: SocketType { node.spec.outputs.first?.type ?? .value }
    /// What it passes on, in the flattened graph.
    var output: OutputRef { OutputRef(node: NodeGraph.flatID(node.id, path: path), socket: "Out") }
}

extension GraphNode {
    /// What other layers know an anchor by. It's kept when the layer is copied and its nodes get new ids.
    var anchorID: String? {
        guard routeRole == .anchor, case .option(let id) = value("anchor") else { return nil }
        return id
    }

    /// The anchor that a node reading another layer's reads, or nil when none is chosen.
    var anchorRef: AnchorRef? {
        guard kind == .anchorInput, case .layer(let layer?) = value("layer"),
              case .option(let id) = value("anchor") else { return nil }
        return AnchorRef(layer: layer, anchor: id)
    }

    /// The type of the anchor it reads.
    var anchorType: SocketType {
        guard case .option(let type) = value("type") else { return .color }
        return SocketType(rawValue: type) ?? .color
    }

    mutating func read(_ ref: AnchorRef, name: String, type: SocketType) {
        self.name = name
        params["layer"] = .layer(ref.layer)
        params["anchor"] = .option(ref.anchor)
        params["type"] = .option(type.rawValue)
    }

    /// A copied anchor is one of its own: what reads the first doesn't read the copy.
    mutating func renewAnchors() {
        if routeRole == .anchor { params["anchor"] = .option(UUID().uuidString) }
        guard var sub = subgraph else { return }
        for i in sub.nodes.indices { sub.nodes[i].renewAnchors() }
        subgraph = sub
    }
}

extension NodeGraph {
    /// The anchors, those inside groups too.
    var anchors: [Anchor] { collectAnchors([]) }

    private func collectAnchors(_ path: [UUID]) -> [Anchor] {
        nodes.flatMap { n -> [Anchor] in
            if let id = n.anchorID { return [Anchor(id: id, path: path, node: n)] }
            return n.subgraph?.collectAnchors(path + [n.id]) ?? []
        }
    }

    func anchor(_ id: String) -> Anchor? { anchors.first { $0.id == id } }

    /// The nodes that read an anchor of `layer` take its name and type.
    func following(_ anchors: [Anchor], of layer: UUID) -> NodeGraph {
        var g = self
        for i in g.nodes.indices {
            if let ref = g.nodes[i].anchorRef {
                if ref.layer == layer, let a = anchors.first(where: { $0.id == ref.anchor }) {
                    g.nodes[i].read(ref, name: a.name, type: a.type)
                }
            } else if let sub = g.nodes[i].subgraph {
                g.nodes[i].subgraph = sub.following(anchors, of: layer)
            }
        }
        if g != self { g.syncRoutes() }
        return g
    }
}

extension Array where Element == LayerNode {
    /// After a change to `layer`: the layers that read its anchors show their names and types as they are now.
    mutating func followAnchors(of layer: UUID) {
        guard let anchors = find(layer)?.nodeGraph?.anchors, !anchors.isEmpty else { return }
        for id in NodeSchedule.nodeLayerIDs(self) where id != layer {
            guard let old = find(id)?.nodeGraph,
                  old.flattenedNodes().contains(where: { $0.anchorRef?.layer == layer }) else { continue }
            let new = old.following(anchors, of: layer)
            if new != old { update(id) { $0.nodeGraph = new } }
        }
    }
}

extension NodeDependencies {
    /// The anchors each layer reads, without those that are gone or that read the layer back.
    static func anchorReads(in layers: [LayerNode]) -> [UUID: Set<AnchorRef>] {
        var named: [UUID: Set<AnchorRef>] = [:]
        for id in NodeSchedule.nodeLayerIDs(layers) {
            let refs = layers.find(id)?.nodeGraph?.flattenedNodes().compactMap { $0.anchorRef } ?? []
            if !refs.isEmpty { named[id] = Set(refs) }
        }
        guard !named.isEmpty else { return [:] }
        let loops = loopPeers(in: layers)
        var out: [UUID: Set<AnchorRef>] = [:]
        for (id, refs) in named {
            let peers = loops[id] ?? []
            let found = refs.filter { ref in
                ref.layer != id && !peers.contains(ref.layer) && layers.find(ref.layer)?.nodeGraph?.anchor(ref.anchor) != nil
            }
            if !found.isEmpty { out[id] = found }
        }
        return out
    }
}

/// An anchor to choose from, in the graph of another layer.
struct AnchorChoice: Equatable {
    let ref: AnchorRef
    let name: String
    let type: SocketType
    let layerName: String
    /// Its layer already reads the one it would be used in.
    let loops: Bool

    /// Every anchor of the other layers, top layer first.
    static func all(for layer: UUID, in layers: [LayerNode]) -> [AnchorChoice] {
        NodeSchedule.nodeLayerIDs(layers).filter { $0 != layer }.flatMap { id -> [AnchorChoice] in
            guard let source = layers.find(id), let anchors = source.nodeGraph?.anchors, !anchors.isEmpty else { return [] }
            let loops = NodeDependencies.transitiveReads(of: id, in: layers).contains(layer)
            return anchors.map {
                AnchorChoice(ref: AnchorRef(layer: id, anchor: $0.id), name: $0.name, type: $0.type,
                             layerName: source.name, loops: loops)
            }
        }
    }

    /// The node that reads it.
    func node(at position: SIMD2<Float>) -> GraphNode {
        var n = GraphNode(id: UUID(), kind: .anchorInput, position: position, params: [:], exposed: [])
        n.read(ref, name: name, type: type)
        return n
    }
}
