import Foundation

extension NodeKind {
    var isPaintSource: Bool { self == .paint || self == .paintMask }
}

extension NodeGraph {
    var paintID: UUID? { nodes.first { $0.kind == .paint }?.id }
    var maskID: UUID? { nodes.first { $0.kind == .paintMask }?.id }

    static func painting(mask: Bool = false) -> NodeGraph {
        var g = NodeGraph.empty()
        let source = g.add(.paint, at: SIMD2(-400, 0))
        guard let output = g.outputNode?.id else { return g }
        for (name, _) in LayerNode.socketChannels {
            g.links.append(NodeLink(from: source, fromSocket: name, to: output, toSocket: name))
        }
        if mask { g.attachPaintMask() }
        return g
    }

    mutating func attachPaintMask() {
        guard let output = outputNode, maskID == nil else { return }
        let id = add(.paintMask, at: output.position + SIMD2(-400, 360))
        var source = id
        if let prior = link(into: output.id, socket: "Mask") {
            disconnect(to: output.id, socket: "Mask")
            source = add(.math, at: output.position + SIMD2(-200, 360))
            if let i = nodes.firstIndex(where: { $0.id == source }) { nodes[i].params["op"] = .option("multiply") }
            links.append(NodeLink(from: prior.from, fromSocket: prior.fromSocket, to: source, toSocket: "A"))
            links.append(NodeLink(from: id, fromSocket: "Value", to: source, toSocket: "B"))
        }
        links.append(NodeLink(from: source, fromSocket: "Value", to: output.id, toSocket: "Mask"))
    }

    /// Bypass passthrough wires in the evaluator only. The editor retains every wire.
    var processingGraph: NodeGraph {
        var g = self
        guard let output = outputNode?.id, let paint = paintID else { return g }
        let mask = maskID
        g.links.removeAll { link in
            guard link.to == output else { return false }
            if link.from == paint && link.fromSocket == link.toSocket { return true }
            return link.from == mask && link.toSocket == "Mask"
        }
        return g
    }

    var needsProcessing: Bool {
        guard let output = outputNode?.id else { return false }
        return processingGraph.links.contains { $0.to == output }
    }
}

extension LayerNode {
    var hasPaintSource: Bool { nodeGraph?.paintID != nil && procedural == nil }
    var displayImages: [Channel: PixelImage] {
        guard hasPaintSource, let g = nodeGraph, let paint = g.paintID else { return images }
        guard let output = g.outputNode?.id else { return [:] }
        var result: [Channel: PixelImage] = [:]
        for (name, ch) in Self.socketChannels {
            if let wire = g.link(into: output, socket: name), wire.from == paint, wire.fromSocket == name {
                result[ch] = images[ch]
            } else if g.links.contains(where: { $0.to == output && ($0.toSocket == name || $0.toSocket.hasPrefix(name + ".")) }) {
                result[ch] = processed[ch]
            }
        }
        return result
    }

    /// Initial paint layers use an implicit identity graph until the editor needs node IDs.
    mutating func materializePaintGraph() {
        guard isPaintLayer || isFill, nodeGraph == nil else { return }
        nodeGraph = .painting(mask: mask != nil)
        if isFill, let index = nodeGraph?.nodes.firstIndex(where: { $0.kind == .paint }) {
            nodeGraph?.nodes[index].name = "Fill source"
        }
    }
}
