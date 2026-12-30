import Foundation
import simd

/// A material's own shader: a node graph that starts from the painted layers and ends at the material's pins.
struct ShaderGraph: Codable, Equatable {
    var graph: NodeGraph
    /// Off shows the painted layers as they are, and keeps the graph.
    var on = true

    /// What a material looks like without a shader: every layer channel wired straight through.
    static func starter() -> ShaderGraph {
        var g = NodeGraph(nodes: [], links: [], images: [:])
        let layers = g.add(.shaderLayers, at: SIMD2(0, 0))
        let out = g.add(.materialOutput, at: SIMD2(620, 0))
        g.links = NodeCatalog.layerPins.filter { NodeCatalog.materialPins.contains($0) }.map {
            NodeLink(from: layers, fromSocket: $0, to: out, toSocket: $0)
        }
        return ShaderGraph(graph: g)
    }

    /// Nothing but the layers going straight through, so drawing without it gives the same picture.
    var isPlain: Bool {
        guard let out = graph.outputNode else { return false }
        let passed = NodeCatalog.layerPins.filter { NodeCatalog.materialPins.contains($0) }
        let used = graph.links.filter { $0.to == out.id }
        guard used.count == passed.count else { return false }
        return out.inputValues.isEmpty && passed.allSatisfy { pin in
            used.contains { $0.toSocket == pin && $0.fromSocket == pin && graph.node($0.from)?.kind == .shaderLayers }
        }
    }
}
