import Metal
import simd

/// Where a brush stroke writes: a layer's channel image or its mask.
struct PaintTarget {
    let image: PixelImage
    let isMask: Bool
    let lockAlpha: Bool
}

/// One material of the model: its layer stack, the GPU composite, and PBR preview values.
final class PaintMaterial {
    var name: String
    private(set) var width: Int
    private(set) var height: Int

    var layers: [LayerNode]
    var activeLayerID: UUID?
    var editingMask = false

    /// Color shown where nothing is painted. sRGB, 0...1.
    var fillColor = SIMD4<Float>(0.55, 0.55, 0.55, 1)
    var roughness: Float = 0.8
    var metallic: Float = 0

    /// Premultiplied composite of all visible layers (base color for now).
    private(set) var compositeTexture: MTLTexture
    var compositeDirty = true

    var positionMap: PositionMap?
    var wireframe: (buffer: MTLBuffer?, count: Int)?

    private var layerCounter = 1
    private var groupCounter = 0

    init(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
        let first = LayerNode.paint(name: "Layer 1", width: width, height: height)
        layers = [first]
        activeLayerID = first.id
        compositeTexture = Compositor.makeTarget(width: width, height: height)
    }

    func nextLayerName() -> String {
        layerCounter += 1
        return "Layer \(layerCounter)"
    }

    func nextGroupName() -> String {
        groupCounter += 1
        return "Group \(groupCounter)"
    }

    var activeLayer: LayerNode? {
        guard let id = activeLayerID else { return nil }
        return layers.find(id)
    }

    func paintTarget() -> PaintTarget? {
        guard let layer = activeLayer, !layer.isGroup else { return nil }
        if editingMask, let mask = layer.mask {
            return PaintTarget(image: mask, isMask: true, lockAlpha: false)
        }
        guard let image = layer.images[.baseColor] else { return nil }
        return PaintTarget(image: image, isMask: false, lockAlpha: layer.lockAlpha)
    }

    func insertAboveActive(_ node: LayerNode) {
        if let id = activeLayerID, let loc = layers.location(of: id) {
            layers.insertNode(node, parent: loc.parent, at: loc.index)
        } else {
            layers.insert(node, at: 0)
        }
    }

    /// The color you see at a texel: all layers composited over the fill color.
    func displayColor(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let c = Compositor.cpuSample(layers, x, y)
        func byte(_ layer: Float, _ fill: Float) -> UInt8 {
            UInt8(max(0, min(255, ((fill * (1 - c.w) + layer) * 255).rounded())))
        }
        return SIMD4(byte(c.x, fillColor.x), byte(c.y, fillColor.y), byte(c.z, fillColor.z), 255)
    }

    func resize(width newW: Int, height newH: Int) {
        guard newW != width || newH != height else { return }
        layers = layers.resized(width: newW, height: newH)
        width = newW
        height = newH
        compositeTexture = Compositor.makeTarget(width: newW, height: newH)
        compositeDirty = true
        positionMap = nil
    }
}
