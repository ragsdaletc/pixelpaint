import Foundation

/// The graph writes coverage only. An existing pixel mask clips it, and Pencil
/// corrections override that result. Alpha zero in corrections follows the graph.
struct ProceduralMask {
    var generated: PixelImage
    var corrections: PixelImage
    var inverted = false
    private let cache = MaskCache()

    init(generated: PixelImage, corrections: PixelImage, inverted: Bool = false) {
        self.generated = generated
        self.corrections = corrections
        self.inverted = inverted
    }

    func resolve(base: PixelImage) -> PixelImage {
        cache.resolve(base: base, data: self)
    }

    func resized(_ w: Int, _ h: Int, smooth: Bool) -> ProceduralMask {
        ProceduralMask(generated: generated.resized(width: w, height: h, smooth: smooth),
                       corrections: corrections.resized(width: w, height: h, smooth: smooth), inverted: inverted)
    }
}

/// A single derived image shared by the compositor, thumbnail, eyedropper and
/// layer-input sockets. Only the dirty rectangle is rebuilt during a stroke.
final class MaskCache {
    private var image: PixelImage?
    private var stamps: [NodeSchedule.ImageStamp] = []
    private var inverted = false
    private var dirty: (Int, Int, Int, Int)?

    func invalidate(_ x: Int, _ y: Int, _ x1: Int, _ y1: Int) {
        if let d = dirty { dirty = (min(x,d.0), min(y,d.1), max(x1,d.2), max(y1,d.3)) }
        else { dirty = (x,y,x1,y1) }
    }

    func resolve(base: PixelImage, data: ProceduralMask) -> PixelImage {
        let g = data.generated, c = data.corrections
        let key = [base, g, c].map { NodeSchedule.ImageStamp($0) }
        if let image, key == stamps && inverted == data.inverted { return image }
        let partial = c.maskCache === self && stamps.count == 3 && stamps[0] == key[0]
            && stamps[1] == key[1] && stamps[2].id == key[2].id && inverted == data.inverted
        let w = base.width, h = base.height
        let bounds = (partial ? dirty : nil) ?? (0, 0, w - 1, h - 1)
        let inverts = data.inverted
        func mixed(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
            let over = c.get(x, y), alpha = Int(over.w)
            let start = (Int(base.get(x, y).x) * Int(g.get(x, y).x) + 127) / 255
            let value = (start * (255 - alpha) + Int(over.x) * alpha + 127) / 255
            let v = UInt8(inverts ? 255 - value : value)
            return SIMD4(v, v, v, 255)
        }
        let result: PixelImage
        if let image, partial {
            result = image
            for y in max(0, bounds.1)...min(h - 1, bounds.3) {
                for x in max(0, bounds.0)...min(w - 1, bounds.2) { result.set(x, y, mixed(x, y)) }
            }
            result.markDirtyRect(bounds.0, bounds.1, bounds.2, bounds.3)
        } else if let image {
            result = image
            _ = result.update(mixed)
        } else {
            result = PixelImage.make(width: w, height: h, gray: true, blank: SIMD4(255, 255, 255, 255), mixed)
        }
        c.maskCache = self
        dirty = nil
        stamps = key
        inverted = data.inverted
        image = result
        return result
    }
}

extension LayerNode {
    var resolvedMask: PixelImage? {
        if hasPaintSource, let graph = nodeGraph {
            guard graph.hasMaskOutput else { return nil }
            return graph.directPaintMask ? mask : processedMask
        }
        guard let procedural, let mask else { return mask }
        return procedural.resolve(base: mask)
    }
    var hasGraph: Bool { nodeGraph != nil }
}

extension PaintDocument {
    func attachMaskGraph(_ graph: NodeGraph, to id: UUID) {
        guard !materials.isEmpty, !refusedByLock(id), let node = activeMaterialObject.layers.find(id),
              !node.isGroup, !node.isNodeLayer else { return }
        let m = activeMaterialObject
        let white = PixelImage(width: m.width, height: m.height, fill: SIMD4(repeating: 255), gray: true)
        var candidate = m.layers
        candidate.update(id) { n in
            if n.procedural == nil {
                // A fresh brush fill starts fully hidden. Give its generator a visible base.
                if n.mask == nil || (n.isFill && n.mask?.isBlack == true) { n.mask = white }
                n.procedural = ProceduralMask(generated: white.copy(),
                    corrections: PixelImage(width: m.width, height: m.height, gray: true))
            }
            n.nodeGraph = graph
        }
        guard !NodeDependencies.introducesCycle(from: m.layers, to: candidate) else {
            flash(NodeDependencies.selfReadMessage)
            return
        }
        editLayers { mat in
            mat.layers = candidate
            mat.activeLayerID = id
            mat.editingMask = true
            mat.maskView = false
        }
        nodes.markGraphChanged(layer: id, nodes: Set(graph.nodes.map { $0.id }))
    }

    func clearMaskCorrections(_ id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id), activeMaterialObject.activeLayer?.procedural != nil else { return }
        editLayers { m in
            let clear = PixelImage(width: m.width, height: m.height, gray: true)
            m.layers.update(id) { $0.procedural?.corrections = clear }
        }
    }

    func flattenMask(_ id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id), let layer = activeMaterialObject.activeLayer,
              layer.procedural != nil, let pixels = layer.resolvedMask?.copy() else { return }
        guard !nodes.hasPendingWork else { flash("Wait for nodes to finish before flattening."); return }
        guard !nodes.pending(material: activeMaterial).contains(id) else { flash("Show the layer first, so its nodes can finish."); return }
        editLayers { m in
            m.layers.update(id) { n in
                n.mask = pixels
                n.procedural = nil
                if n.hasPaintSource, var graph = n.nodeGraph, let output = graph.outputNode {
                    graph.disconnect(to: output.id, socket: "Mask")
                    if let mid = graph.maskID { graph.remove(mid) }
                    graph.attachPaintMask()
                    n.nodeGraph = graph
                    n.processedMask = nil
                } else { n.nodeGraph = nil }
            }
        }
    }
}

extension NodeGraph {
    var hasMaskOutput: Bool {
        guard let id = outputNode?.id else { return false }
        return link(into: id, socket: "Mask") != nil
    }
}

extension NodePreset {
    func maskGraph() -> NodeGraph {
        var g = graphForNewLayer()
        guard let id = g.outputNode?.id else { return g }
        g.links.removeAll { $0.to == id && $0.toSocket != "Mask" }
        if builtIn {
            let needed = Set(g.evaluationOrder())
            g.links.removeAll { !needed.contains($0.from) || !needed.contains($0.to) }
            g.nodes.removeAll { !needed.contains($0.id) }
        }
        return g
    }
}
