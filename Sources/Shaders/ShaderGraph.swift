import Foundation
import simd

/// A material's own shader, or the post process: a node graph that starts from the painted layers and ends at the
/// material's pins, or one that starts from the finished picture and ends at another one.
struct ShaderGraph: Codable, Equatable {
    var graph: NodeGraph
    /// Off shows what the graph starts from as it is, and keeps the graph.
    var on = true

    /// What a graph starts from, and the pins of it that go straight through at first.
    private static func start(_ use: GraphUse) -> (kind: NodeKind, pins: [String]) {
        if use == .post { return (.sceneRead, ["Color"]) }
        return (.shaderLayers, NodeCatalog.layerPins.filter { NodeCatalog.materialPins.contains($0) })
    }

    /// What it looks like without a shader: everything wired straight through.
    static func starter(for use: GraphUse = .material) -> ShaderGraph {
        let start = Self.start(use)
        var g = NodeGraph(nodes: [], links: [], images: [:])
        let from = g.add(start.kind, at: SIMD2(0, 0))
        let out = g.add(use.output, at: SIMD2(620, 0))
        g.links = start.pins.map { NodeLink(from: from, fromSocket: $0, to: out, toSocket: $0) }
        return ShaderGraph(graph: g)
    }

    /// Nothing but what it starts from going straight through, so drawing without it gives the same picture.
    var isPlain: Bool {
        guard let out = graph.outputNode, out.inputValues.isEmpty else { return false }
        let start = Self.start(graph.isPost ? .post : .material)
        let used = graph.links.filter { $0.to == out.id }
        guard used.count == start.pins.count else { return false }
        return start.pins.allSatisfy { pin in
            used.contains { link in
                link.toSocket == pin && link.fromSocket == pin && graph.node(link.from)?.kind == start.kind
                    && !graph.links.contains { $0.to == link.from }
            }
        }
    }
}
