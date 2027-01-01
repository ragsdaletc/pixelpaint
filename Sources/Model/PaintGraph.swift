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

    mutating func attachPaintMask(corrections: Bool = false) {
        guard let output = outputNode, maskID == nil else { return }
        let id = add(.paintMask, at: output.position + SIMD2(-400, 360))
        if let prior = link(into: output.id, socket: "Mask") {
            disconnect(to: output.id, socket: "Mask")
            links.append(NodeLink(from: prior.from, fromSocket: prior.fromSocket, to: id, toSocket: "Base"))
        }
        if corrections, let i = nodes.firstIndex(where: { $0.id == id }) {
            nodes[i].params["corrections"] = .bool(true)
        }
        links.append(NodeLink(from: id, fromSocket: "Value", to: output.id, toSocket: "Mask"))
    }

    var directPaintMask: Bool {
        guard let mask = maskID, let output = outputNode,
              link(into: output.id, socket: "Mask")?.from == mask else { return false }
        return link(into: mask, socket: "Base") == nil && node(mask)?.params["corrections"] != .bool(true)
    }

    /// Bypass passthrough wires, and those of channels that are off, in the evaluator only.
    /// The editor retains every wire.
    var processingGraph: NodeGraph {
        var g = self
        if nodes.contains(where: { !$0.hiddenOutputs.isEmpty || !$0.hiddenInputs.isEmpty }) { g.links.removeAll { hides($0) } }
        guard let output = outputNode?.id, let paint = paintID else { return g }
        let mask = maskID
        let directMask = directPaintMask
        g.links.removeAll { link in
            guard link.to == output else { return false }
            if link.from == paint && link.fromSocket == link.toSocket { return true }
            return directMask && link.from == mask && link.toSocket == "Mask"
        }
        return g
    }

    var needsProcessing: Bool {
        guard let output = outputNode?.id else { return false }
        return processingGraph.links.contains { $0.to == output }
    }
}

extension LayerNode {
    var adjustsStack: Bool { nodeGraph?.outputNode?.params["preserveAlpha"] == .bool(true) }
    var hasPaintSource: Bool { nodeGraph?.paintID != nil }

    /// Hides the Paint node's outputs and the Output node's inputs for channels that are off here, with their wires.
    mutating func syncPaintOutputs() {
        guard let i = nodeGraph?.nodes.firstIndex(where: { $0.kind == .paint }) else { return }
        let off = Set(Self.socketChannels.filter { !enabledChannels.contains($0.1) }.map { $0.0 })
        if nodeGraph?.nodes[i].hiddenOutputs != off { nodeGraph?.nodes[i].hiddenOutputs = off }
        guard let o = nodeGraph?.nodes.firstIndex(where: { $0.kind == .output }) else { return }
        if nodeGraph?.nodes[o].hiddenInputs != off { nodeGraph?.nodes[o].hiddenInputs = off }
    }

    /// For layers from before there was a Normal channel.
    mutating func addNormalChannel() {
        if !isNodeLayer, !isAdjustment, Set(Channel.allCases).subtracting(enabledChannels) == [.normal] { enabledChannels.insert(.normal) }
        guard let paint = nodeGraph?.paintID, let output = nodeGraph?.outputNode?.id,
              nodeGraph?.link(into: output, socket: "Normal") == nil else { return }
        nodeGraph?.links.append(NodeLink(from: paint, fromSocket: "Normal", to: output, toSocket: "Normal"))
    }

    func displayImage(_ channel: Channel) -> PixelImage? {
        guard let graph = nodeGraph, let paint = graph.paintID else { return images[channel] }
        guard let output = graph.outputNode?.id,
              let name = Self.socketChannels.first(where: { $0.1 == channel })?.0 else { return nil }
        if let wire = graph.link(into: output, socket: name) {
            return wire.from == paint && wire.fromSocket == name ? images[channel] : processed[channel]
        }
        return graph.links.contains { $0.to == output && $0.toSocket.hasPrefix(name + ".") && !graph.hides($0) } ? processed[channel] : nil
    }

    var displayImages: [Channel: PixelImage] {
        guard hasPaintSource, let g = nodeGraph, let paint = g.paintID else { return images }
        guard let output = g.outputNode?.id else { return [:] }
        var result: [Channel: PixelImage] = [:]
        for (name, ch) in Self.socketChannels {
            if let wire = g.link(into: output, socket: name), wire.from == paint, wire.fromSocket == name {
                result[ch] = images[ch]
            } else if g.links.contains(where: { $0.to == output && ($0.toSocket == name || $0.toSocket.hasPrefix(name + ".")) && !g.hides($0) }) {
                result[ch] = processed[ch]
            }
        }
        return result
    }

    /// Initial paint layers use an implicit identity graph until the editor needs node IDs.
    mutating func materializePaintGraph() {
        if procedural != nil, !isAdjustment, !hasPaintSource, var graph = nodeGraph, let output = graph.outputNode {
            // Retain existing node IDs, exposures and source images. The previous workspace
            // used only Mask, so its dormant material wires must not replace painted data.
            let base = graph.link(into: output.id, socket: "Mask")
            processedMask = resolvedMask?.copy()
            graph.links.removeAll { $0.to == output.id }
            let paint = graph.add(.paint, at: output.position + SIMD2(-390, -360))
            for (name, _) in Self.socketChannels {
                graph.links.append(NodeLink(from: paint, fromSocket: name, to: output.id, toSocket: name))
            }
            let mask = graph.add(.paintMask, at: output.position + SIMD2(-220, 340))
            if let i = graph.nodes.firstIndex(where: { $0.id == mask }) { graph.nodes[i].params["corrections"] = .bool(true) }
            if let base { graph.links.append(NodeLink(from: base.from, fromSocket: base.fromSocket, to: mask, toSocket: "Base")) }
            graph.links.append(NodeLink(from: mask, fromSocket: "Value", to: output.id, toSocket: "Mask"))
            nodeGraph = graph
            return
        }
        guard isPaintLayer || isFill, nodeGraph == nil else { return }
        nodeGraph = .painting(mask: mask != nil)
        if isFill, let index = nodeGraph?.nodes.firstIndex(where: { $0.kind == .paint }) {
            nodeGraph?.nodes[index].name = "Fill source"
        }
    }
}

extension NodeGraph {
    /// Keep authored outputs, including split sockets. Only unclaimed channels get default wires.
    mutating func installPaintSource() {
        guard paintID == nil, let output = outputNode else { return }
        let x = nodes.map { $0.position.x }.min() ?? output.position.x
        let paint = add(.paint, at: SIMD2(x - 360, output.position.y))
        let used = LayerNode.wiredChannels(self)
        for (name, channel) in LayerNode.socketChannels where !used.contains(channel) && !output.split.contains(name) {
            links.append(NodeLink(from: paint, fromSocket: name, to: output.id, toSocket: name))
        }
    }
}

extension LayerNode {
    /// Legacy Raw inputs read generated pixels. Do not silently replace them with blank paint.
    static func rawGraphInputs(in tree: [LayerNode]) -> Set<UUID> {
        var ids = Set<UUID>()
        for layer in tree {
            for input in layer.nodeGraph?.flattenedNodes() ?? [] where input.kind == .layerInput {
                if input.value("source") != .option("Processed"), case .layer(let id?) = input.value("layer") {
                    ids.insert(id)
                }
            }
            ids.formUnion(rawGraphInputs(in: layer.children))
        }
        return ids
    }

    mutating func upgradeGraphs(width: Int, height: Int, preserving rawInputs: Set<UUID>) {
        for i in children.indices {
            children[i].upgradeGraphs(width: width, height: height, preserving: rawInputs)
        }
        guard !isGroup, !isAdjustment, !hasPaintSource else { return }
        guard isNodeLayer, var graph = nodeGraph else {
            materializePaintGraph()
            return
        }
        // Older generators baked Mask into each output's alpha. Preserve their original
        // packing and any separate painted mask until the two can be migrated losslessly.
        guard !graph.hasMaskOutput, !rawInputs.contains(id), graph.outputNode != nil else { return }
        let wired = Self.wiredChannels(graph)
        graph.installPaintSource()
        if mask != nil { graph.attachPaintMask() }
        processed = images.filter { wired.contains($0.key) }
        images = [.baseColor: PixelImage(width: width, height: height)]
        enabledChannels.formUnion(Set(Channel.allCases).subtracting(wired))
        nodeGraph = graph
    }
}
