import Foundation

/// Which layers a node layer reads, which it may read, and which graph inputs are unresolved.
enum NodeDependencies {
    /// Layer ids the layer's Layer input nodes name, plus (with an Everything below node)
    /// every layer below it within its parent. Groups include their descendants.
    static func directReads(of layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        guard let layer = layers.find(layerID), let graph = layer.nodeGraph else { return [] }
        var out = Set<UUID>()
        for node in graph.nodes where node.kind == .layerInput {
            if case .layer(let id?) = node.value("layer"), let target = layers.find(id) {
                out.insert(target.id)
                out.formUnion(descendantIDs(of: target))
            }
        }
        if graph.nodes.contains(where: { $0.kind == .everythingBelow }),
           let loc = layers.location(of: layerID) {
            let sibs = layers.siblings(parent: loc.parent)
            for below in sibs.dropFirst(loc.index + 1) {
                out.insert(below.id)
                out.formUnion(descendantIDs(of: below))
            }
        }
        return out
    }

    /// All layers except: itself, its ancestor groups, and any layer whose transitive
    /// reads include it.
    static func readable(for layerID: UUID, in layers: [LayerNode]) -> Set<UUID> {
        var all = Set<UUID>()
        collectIDs(layers, into: &all)
        all.remove(layerID)
        all.subtract(ancestors(of: layerID, in: layers))
        for id in all where transitiveReads(of: id, in: layers).contains(layerID) {
            all.remove(id)
        }
        return all
    }

    /// Layer input nodes with a nil or missing layer, and Image nodes with nil or missing data.
    static func unresolvedInputs(_ graph: NodeGraph, in layers: [LayerNode]) -> [UUID] {
        var out: [UUID] = []
        for node in graph.nodes {
            switch node.kind {
            case .layerInput:
                if case .layer(let id?) = node.value("layer"), layers.find(id) != nil { continue }
                out.append(node.id)
            case .image:
                if case .image(let id?) = node.value("image"), graph.images[id] != nil { continue }
                out.append(node.id)
            default:
                break
            }
        }
        return out
    }

    // MARK: helpers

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
    var isNodeLayer: Bool { nodeGraph != nil }

    /// Output sockets, in the Output node's order, that map to a material channel.
    private static let socketChannels: [(String, Channel)] = [
        ("Color", .baseColor), ("Roughness", .roughness), ("Metal", .metallic),
        ("Opacity", .opacity), ("Height", .height), ("Emissive", .emissive), ("AO", .ao)
    ]

    /// A node layer: empty images for all channels, enabled for the channels wired to Output.
    static func nodeLayer(name: String, graph: NodeGraph, width: Int, height: Int) -> LayerNode {
        var n = LayerNode(id: UUID(), name: name, isGroup: false)
        n.nodeGraph = graph
        for ch in Channel.allCases {
            n.images[ch] = PixelImage(width: width, height: height)
        }
        var enabled = Set<Channel>()
        if let out = graph.outputNode {
            for (socket, channel) in socketChannels where graph.link(into: out.id, socket: socket) != nil {
                enabled.insert(channel)
            }
        }
        n.enabledChannels = enabled
        return n
    }
}

extension NodeGraph {
    /// Copy with fresh node ids, remapped in links and exposed-parameter keys.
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
