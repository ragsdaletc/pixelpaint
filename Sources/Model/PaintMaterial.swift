import Metal
import simd

/// Where a brush stroke writes: one channel image of a layer, or the layer's mask.
struct PaintTarget {
    let image: PixelImage
    let isMask: Bool
    let lockAlpha: Bool
    let channel: Channel?
    let color: SIMD4<UInt8>
    var correction = false
    var inverted = false
    /// The color with 16 bits, when that says more than `color`.
    var deepColor: SIMD4<UInt16>? = nil
}

/// Transient textures encoded before the composite on the same Metal queue.
/// Never enter project files or undo snapshots.
struct LivePaint {
    let channels: [Channel: MTLTexture]
    let mask: MTLTexture?
    var sources: [Channel: NodeSchedule.ImageStamp] = [:]
    var affected: Set<Channel>?
    /// Where it's different from the one before, if that's known.
    var area: PixelBox?

    func changedBounds(_ images: [Channel: PixelImage]) -> PixelBox? {
        guard images.count == sources.count else { return nil }
        var rect = CGRect.null
        for (channel, image) in images {
            guard let prior = sources[channel], prior.id == image.id else { return nil }
            if prior.revision == image.revision { continue }
            guard let bounds = image.pendingBounds(since: prior.revision) else { return nil }
            rect = rect.union(bounds)
        }
        if rect.isEmpty { return nil }
        return PixelBox(x0: Int(rect.minX), y0: Int(rect.minY), x1: Int(rect.maxX) - 1, y1: Int(rect.maxY) - 1)
    }
}

/// One material of the model: its layer stack, per-channel GPU composites, and the
/// values shown where nothing is painted.
final class PaintMaterial {
    /// For this run of the app only.
    let id = UUID()
    var name: String
    private(set) var width: Int
    private(set) var height: Int

    var layers: [LayerNode]
    /// Choosing any layer (new, duplicated, selected, undone to) leaves the Base row.
    var activeLayerID: UUID? {
        didSet {
            baseSelected = false
            if oldValue != activeLayerID {
                maskView = false
                let layer = activeLayer
                editingMask = layer?.isFill == true || layer?.isAdjustment == true
            }
        }
    }
    var livePaint: [UUID: LivePaint] = [:]
    var mappingPreview: MappingPreview?
    var maskView = false
    var editingMask = false { didSet { if !editingMask { maskView = false } } }

    /// Unpainted value per channel (sRGB for colors, 0...1 for scalars).
    var fill: [Channel: SIMD4<Float>] = Dictionary(uniqueKeysWithValues: Channel.allCases.map { ($0, $0.defaultFill) })
    var normalStrength: Float = 2
    var emissiveStrength: Float = 1
    /// Smooth textures blend from pixel to pixel, Pixel ones have hard edges. What's painted is the same.
    var smooth = false {
        didSet {
            guard smooth != oldValue else { return }
            finished.clear()
            normalTexture = nil
            compositeDirty = true
        }
    }
    /// Height and Normal have 16 bits instead of 8. The other channels never do.
    var deep = false {
        didSet {
            guard deep != oldValue else { return }
            for channel in Channel.allCases where channel.canBeDeep { dropComposite(channel) }
            finished.clear()
            normalTexture = nil
            compositeDirty = true
        }
    }
    func isDeep(_ channel: Channel) -> Bool { deep && channel.canBeDeep }

    /// Gives the layers the bits the material has. The ones that have them keep their images.
    func fitBits() {
        if layers.contains(where: { !$0.fits(deep: deep) }) { layers = layers.map { $0.with(deep: deep) } }
    }

    /// How the painted layers are turned into a surface. Without one they're shown as they are.
    var shader: ShaderGraph? { didSet { shaderRevision += 1 } }
    private(set) var shaderRevision = 0

    /// Premultiplied composite per channel. Missing = no layer uses that channel.
    private(set) var composites: [Channel: MTLTexture] = [:]
    private var targets: [Channel: Compositor.Target] = [:]
    /// What a smooth material shows on the model, made from `composites`.
    let finished = FinishedMaps()
    /// Tangent-space normal map: the normals from Height, with the painted ones laid over them.
    var normalTexture: MTLTexture?
    var dirtyChannels: Set<Channel> = Set(Channel.allCases)
    /// Channels where something was painted, and where. `dirtyChannels` are the ones that changed altogether.
    var paintedAreas: [Channel: PixelBox] = [:]
    /// The layers panel's Base row is selected (base values, not a layer).
    var baseSelected = false

    var compositeDirty: Bool {
        get { !dirtyChannels.isEmpty || !paintedAreas.isEmpty }
        set {
            dirtyChannels = newValue ? Set(Channel.allCases) : []
            paintedAreas = [:]
        }
    }

    /// Something was painted there. Without a channel it was a mask, which affects all of them.
    func painted(_ channel: Channel?, _ box: PixelBox) {
        for ch in channel.map({ [$0] }) ?? Channel.allCases { paintedAreas[ch] = box.union(paintedAreas[ch]) }
    }

    var positionMap: PositionMap? { didSet { visibleMap = nil } }
    /// The same map without hidden objects and faces, for brushes.
    var visibleMap: PositionMap?
    /// Bookkeeping for the model maps of node inputs (main thread only).
    var modelMapWaiters: [(ModelMapData) -> Void] = []
    var modelMapBaking = false
    var modelMapGeneration = 0
    var wireframe: (buffer: MTLBuffer?, count: Int)?

    var layerCounter = 1
    var groupCounter = 0

    init(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
        let first = LayerNode.paint(name: "Layer 1", width: width, height: height)
        layers = [first]
        activeLayerID = first.id
    }

    func fillValue(_ channel: Channel) -> SIMD4<Float> {
        fill[channel] ?? channel.defaultFill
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

    /// The layer's image for a channel, created empty the first time it's painted.
    func ensureImage(layerID: UUID, channel: Channel) -> PixelImage? {
        guard let layer = layers.find(layerID), !layer.isGroup else { return nil }
        if let existing = layer.images[channel] { return existing }
        let image = PixelImage(width: width, height: height, gray: channel.isGray, deep: isDeep(channel))
        layers.update(layerID) { n in n.images[channel] = image }
        return image
    }

    func insertAboveActive(_ node: LayerNode) {
        insert(node, above: activeLayerID)
    }

    /// Inserts `node` just above `id` (nil or missing: at the top). Never inside a locked
    /// group: it goes above the locked group instead.
    func insert(_ node: LayerNode, above id: UUID?) {
        guard var anchor = id, layers.find(anchor) != nil else {
            layers.insert(node, at: 0)
            return
        }
        while let p = layers.location(of: anchor)?.parent, layers.isLocked(p) { anchor = p }
        if let loc = layers.location(of: anchor) {
            layers.insertNode(node, parent: loc.parent, at: loc.index)
        } else {
            layers.insert(node, at: 0)
        }
    }

    // MARK: Composites

    func compositeTarget(for channel: Channel) -> Compositor.Target {
        if let t = targets[channel], t.render.width == width, t.render.height == height { return t }
        let t = Compositor.Target.make(width: width, height: height, gray: channel.isGray, deep: isDeep(channel))
        targets[channel] = t
        composites[channel] = t.read
        return t
    }

    func dropComposite(_ channel: Channel) {
        composites[channel] = nil
        targets[channel] = nil
    }

    func existingComposite(_ channel: Channel) -> MTLTexture? {
        composites[channel]
    }

    /// The value you see at a texel for a channel: layers over the fill. Straight, 0...1.
    func displayValue(_ channel: Channel, _ x: Int, _ y: Int) -> SIMD4<Float> {
        let c = Compositor.cpuSample(layers, channel, x, y)
        let f = fillValue(channel)
        return SIMD4(f.x * (1 - c.w) + c.x, f.y * (1 - c.w) + c.y, f.z * (1 - c.w) + c.z, 1)
    }

    func resize(width newW: Int, height newH: Int) {
        guard newW != width || newH != height else { return }
        layers = layers.resized(width: newW, height: newH, smooth: smooth)
        width = newW
        height = newH
        composites.removeAll()
        targets.removeAll()
        finished.clear()
        normalTexture = nil
        compositeDirty = true
        positionMap = nil
        invalidateModelMaps()
    }

    func invalidateModelMaps() {
        modelMapGeneration += 1
    }
}
