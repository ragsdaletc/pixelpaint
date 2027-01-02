import Foundation

/// Which layers a node layer reads, which it may read, and which graph inputs are unresolved.
enum NodeDependencies {
    /// Layer ids the layer's Layer input and Anchor nodes name, plus (with an Everything below node)
    /// every layer below it within its parent. Groups include their descendants.
    static func directReads(of layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        guard let layer = layers.find(layerID), let graph = layer.nodeGraph else { return [] }
        var out = Set<UUID>()
        let all = graph.flattenedNodes()
        for node in all where node.kind == .layerInput {
            if case .layer(let id?) = node.value("layer"), let target = layers.find(id) {
                if target.isAdjustment || (target.adjustsStack && node.value("source") == .option("Processed")) { out.formUnion(belowIDs(of: id, in: layers)) }
                out.insert(target.id)
                out.formUnion(descendantIDs(of: target))
            }
        }
        for node in all {
            if let ref = node.anchorRef, layers.find(ref.layer) != nil { out.insert(ref.layer) }
        }
        if all.contains(where: { $0.kind == .everythingBelow }) {
            out.formUnion(belowIDs(of: layerID, in: layers))
        }
        return out
    }

    /// Layers the layer sees through a composite: what Everything below covers, and the
    /// children of groups its Layer inputs name. Hiding one of these changes what it reads
    /// (hiding a directly named layer doesn't).
    static func compositeReads(of layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        guard let layer = layers.find(layerID), let graph = layer.nodeGraph else { return [] }
        var out = Set<UUID>()
        let all = graph.flattenedNodes()
        for node in all where node.kind == .layerInput {
            if case .layer(let id?) = node.value("layer"), let target = layers.find(id) {
                if target.isAdjustment || (target.adjustsStack && node.value("source") == .option("Processed")) { out.formUnion(belowIDs(of: id, in: layers)) }
                out.formUnion(descendantIDs(of: target))
            }
        }
        if all.contains(where: { $0.kind == .everythingBelow }) {
            out.formUnion(belowIDs(of: layerID, in: layers))
        }
        return out
    }

    /// All layers except: itself, its ancestor groups, and any layer whose transitive reads include it.
    static func readable(for layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        var all = Set<UUID>()
        collectIDs(layers, into: &all)
        all.remove(layerID)
        all.subtract(ancestors(of: layerID, in: layers))
        for id in all {
            if let target = layers.find(id), target.isAdjustment || target.adjustsStack {
                let below = belowIDs(of: id, in: layers)
                if below.contains(layerID) || below.contains(where: { transitiveReads(of: $0, in: layers).contains(layerID) }) {
                    all.remove(id)
                    continue
                }
            }
            if transitiveReads(of: id, in: layers).contains(layerID) {
                all.remove(id)
            }
        }
        return all
    }

    /// Message shown when a layer edit would make a node layer read its own result.
    static let selfReadMessage = "A node layer would read itself."

    /// Node layers whose reads lead back to themselves (a loop).
    static func formsCycle(_ layers: [LayerNode]) -> Set<UUID> {
        var out = Set<UUID>()
        for id in NodeSchedule.nodeLayerIDs(layers) where transitiveReads(of: id, in: layers).contains(id) {
            out.insert(id)
        }
        return out
    }

    /// True if `after` has a node layer reading itself that `before` didn't.
    static func introducesCycle(from before: [LayerNode], to after: [LayerNode]) -> Bool {
        !formsCycle(after).isSubset(of: formsCycle(before))
    }

    /// For each node layer on a loop: the layers on that loop with it (itself included),
    /// that is, layers it reads that also read it. Empty when there are no loops.
    static func loopPeers(in layers: [LayerNode]) -> [UUID: Set<UUID>] {
        var out: [UUID: Set<UUID>] = [:]
        for id in formsCycle(layers) {
            var peers: Set<UUID> = [id]
            for r in transitiveReads(of: id, in: layers) where transitiveReads(of: r, in: layers).contains(id) {
                peers.insert(r)
            }
            out[id] = peers
        }
        return out
    }

    /// Adding an Everything below node to the layer would make a loop: a layer below it
    /// (within its parent) reads it, directly or through other layers.
    static func everythingBelowMakesLoop(for layerID: UUID, in layers: [LayerNode]) -> Bool {
        for below in belowIDs(of: layerID, in: layers) where transitiveReads(of: below, in: layers).contains(layerID) {
            return true
        }
        return false
    }

    /// Layer input nodes with a nil or missing layer, the same for anchors, and Image nodes with nil or missing data.
    /// With the graph's own `layer`, also Layer input and Everything below nodes that read
    /// back the layer itself (a loop). Ids are at this level: a group node stands for any
    /// unresolved node inside it (images are looked up in this, the root, graph).
    static func unresolvedInputs(_ graph: NodeGraph, in layers: [LayerNode], layer: UUID? = nil) -> [UUID] {
        unresolved(graph, images: graph.images, in: layers, layer: layer)
    }

    private static func unresolved(_ graph: NodeGraph, images: [UUID: Data], in layers: [LayerNode],
                                   layer: UUID?) -> [UUID] {
        var out: [UUID] = []
        for node in graph.nodes {
            switch node.kind {
            case .layerInput:
                if case .layer(let id?) = node.value("layer"), layers.find(id) != nil {
                    if let layer, id == layer || transitiveReads(of: id, in: layers).contains(layer) {
                        out.append(node.id)
                    }
                    continue
                }
                out.append(node.id)
            case .everythingBelow:
                if let layer, everythingBelowMakesLoop(for: layer, in: layers) { out.append(node.id) }
            case .anchorInput:
                guard let ref = node.anchorRef, layers.find(ref.layer)?.nodeGraph?.anchor(ref.anchor) != nil else {
                    out.append(node.id)
                    continue
                }
                if let layer, ref.layer == layer || transitiveReads(of: ref.layer, in: layers).contains(layer) {
                    out.append(node.id)
                }
            case .image where graph.projectsWire(node):
                break
            case .image:
                if case .image(let id?) = node.value("image"), images[id] != nil { continue }
                out.append(node.id)
            case .partMask:
                if PartMask(node).part.isEmpty { out.append(node.id) }
            case .group:
                if let sub = node.subgraph, !unresolved(sub, images: images, in: layers, layer: layer).isEmpty {
                    out.append(node.id)
                }
            default:
                break
            }
        }
        return out
    }

    // MARK: helpers

    /// The layers below `layerID` within its parent, and their descendants.
    private static func belowIDs(of layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        guard let loc = layers.location(of: layerID) else { return [] }
        var out = Set<UUID>()
        for below in layers.siblings(parent: loc.parent).dropFirst(loc.index + 1) {
            out.insert(below.id)
            out.formUnion(descendantIDs(of: below))
        }
        return out
    }

    private static func descendantIDs(of node: LayerNode) -> Set<UUID> {
        var out = Set<UUID>()
        collectIDs(node.children, into: &out)
        return out
    }

    private static func collectIDs(_ nodes: [LayerNode], into out: inout Set<UUID>) {
        for n in nodes {
            out.insert(n.id)
            collectIDs(n.children, into: &out)
        }
    }

    private static func ancestors(of id: UUID, in layers: [LayerNode]) -> Set<UUID> {
        var out = Set<UUID>()
        var current = layers.location(of: id)?.parent
        while let p = current {
            out.insert(p)
            current = layers.location(of: p)?.parent
        }
        return out
    }

    /// Direct reads of the layer, and for a group also what its children read.
    private static func reads(of id: UUID, in layers: [LayerNode]) -> Set<UUID> {
        var out = directReads(of: id, in: layers)
        if let node = layers.find(id), node.isGroup {
            for child in descendantIDs(of: node) {
                out.insert(child)
                out.formUnion(directReads(of: child, in: layers))
            }
        }
        return out
    }

    /// Everything the layer reads, directly or through other node layers and groups.
    static func transitiveReads(of id: UUID, in layers: [LayerNode]) -> Set<UUID> {
        var seen = Set<UUID>()
        var stack = Array(reads(of: id, in: layers))
        while let next = stack.popLast() {
            if !seen.insert(next).inserted { continue }
            stack.append(contentsOf: reads(of: next, in: layers))
        }
        return seen
    }
}

extension LayerNode {
    var isNodeLayer: Bool { nodeGraph != nil && procedural == nil && !hasPaintSource }

    /// Output sockets, in the Output node's order, that map to a material channel.
    static let socketChannels: [(String, Channel)] = [
        ("Color", .baseColor), ("Roughness", .roughness), ("Metal", .metallic),
        ("Opacity", .opacity), ("Height", .height), ("Emissive", .emissive), ("AO", .ao),
        ("Normal", .normal)
    ]

    /// A node layer: empty images for all channels, enabled for the channels wired to Output.
    static func nodeLayer(name: String, graph: NodeGraph, width: Int, height: Int) -> LayerNode {
        var n = LayerNode(id: UUID(), name: name, isGroup: false)
        n.nodeGraph = graph
        if graph.paintID != nil {
            n.images = [.baseColor: PixelImage(width: width, height: height)]
            if graph.maskID != nil { n.mask = PixelImage(width: width, height: height, fill: SIMD4(repeating: 255), gray: true) }
            return n
        }
        for ch in Channel.allCases {
            n.images[ch] = PixelImage(width: width, height: height, gray: ch.isGray)
        }
        n.enabledChannels = wiredChannels(graph)
        return n
    }

    /// Material channels whose Output socket is wired.
    static func wiredChannels(_ graph: NodeGraph) -> Set<Channel> {
        var out = Set<Channel>()
        guard let node = graph.outputNode else { return out }
        for (socket, channel) in socketChannels where graph.link(into: node.id, socket: socket) != nil {
            out.insert(channel)
        }
        return out
    }
}

extension NodeGraph {
    /// Copy with fresh node ids at every depth, remapped in links and exposed-parameter keys
    /// (within each level).
    func withFreshIDs() -> NodeGraph {
        var map: [UUID: UUID] = [:]
        for n in nodes { map[n.id] = UUID() }
        var copy = self
        for i in copy.nodes.indices {
            let old = copy.nodes[i]
            copy.nodes[i].id = map[old.id] ?? old.id
            var exposed = Set<String>()
            for key in old.exposed {
                exposed.insert(NodeGraph.remapExposedKey(key, map))
            }
            copy.nodes[i].exposed = exposed
            copy.nodes[i].subgraph = old.subgraph?.withFreshIDs()
        }
        for i in copy.links.indices {
            let l = copy.links[i]
            copy.links[i].from = map[l.from] ?? l.from
            copy.links[i].to = map[l.to] ?? l.to
        }
        return copy
    }

    private static func remapExposedKey(_ key: String, _ map: [UUID: UUID]) -> String {
        guard let slash = key.firstIndex(of: "/"),
              let old = UUID(uuidString: String(key[key.startIndex..<slash])),
              let new = map[old] else { return key }
        return new.uuidString + String(key[slash...])
    }
}
