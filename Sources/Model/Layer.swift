import Foundation
import simd

/// Texture channels a layer can hold. Color channels store RGB; scalar channels store
/// their value in R=G=B, and normals are stored as NormalMath says. Alpha is always coverage.
enum Channel: String, CaseIterable, Identifiable, Hashable, Codable {
    /// The Output node and the shaders count on this order.
    case baseColor, roughness, metallic, opacity, height, emissive, ao, normal
    var id: Self { self }

    var label: String {
        switch self {
        case .baseColor: return "Base color"
        case .roughness: return "Roughness"
        case .metallic: return "Metallic"
        case .opacity: return "Opacity"
        case .height: return "Height"
        case .emissive: return "Emissive"
        case .ao: return "AO"
        case .normal: return "Normal"
        }
    }

    var isColor: Bool { self == .baseColor || self == .emissive }
    /// The ones that can have 16 bits: light shows every step of them.
    var canBeDeep: Bool { self == .height || self == .normal }
    /// One number for each pixel.
    var isGray: Bool { !isColor && self != .normal }

    /// Short label on the layers panel's channel chips.
    var chipLabel: String {
        switch self {
        case .baseColor: return "Color"
        case .roughness: return "Rough"
        case .metallic: return "Metal"
        case .opacity: return "Opac"
        case .height: return "Height"
        case .emissive: return "Emis"
        case .ao: return "AO"
        case .normal: return "Norm"
        }
    }

    /// Value of a material where nothing is painted.
    var defaultFill: SIMD4<Float> {
        switch self {
        case .baseColor: return SIMD4(0.55, 0.55, 0.55, 1)
        case .roughness: return SIMD4(repeating: 0.8)
        case .metallic: return SIMD4(repeating: 0)
        case .opacity: return SIMD4(repeating: 1)
        case .height: return SIMD4(repeating: 0.5)
        case .emissive: return SIMD4(0, 0, 0, 1)
        case .ao: return SIMD4(repeating: 1)
        case .normal: return SIMD4(NormalMath.flatColor, 1)
        }
    }
}

/// Settings of an adjustment layer. It changes the layers below it (inside its group).
struct Adjustment: Codable, Equatable {
    enum Kind: Int, Codable { case hueSaturation = 0, levels = 1 }
    var kind: Kind
    // Hue/saturation
    var hue: Float = 0          // degrees, -180...180
    var saturation: Float = 0   // -1...1
    var lightness: Float = 0    // -1...1
    // Levels
    var inBlack: Float = 0
    var inWhite: Float = 1
    var gamma: Float = 1
    var outBlack: Float = 0
    var outWhite: Float = 1

    /// Applies the adjustment to a straight color (0...1). Mirrors `adjust_fragment`.
    func apply(_ c: SIMD3<Float>) -> SIMD3<Float> {
        switch kind {
        case .hueSaturation:
            var hsv = Adjustment.rgbToHsv(c)
            hsv.x = (hsv.x + hue / 360).truncatingRemainder(dividingBy: 1)
            if hsv.x < 0 { hsv.x += 1 }
            hsv.y = min(max(hsv.y * (1 + saturation), 0), 1)
            var rgb = Adjustment.hsvToRgb(hsv)
            rgb = lightness >= 0 ? rgb + (SIMD3(repeating: 1) - rgb) * lightness : rgb * (1 + lightness)
            return simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
        case .levels:
            let range = max(inWhite - inBlack, 1e-4)
            var t = simd_clamp((c - SIMD3(repeating: inBlack)) / range, SIMD3(repeating: 0), SIMD3(repeating: 1))
            let g = 1 / max(gamma, 0.01)
            t = SIMD3(pow(t.x, g), pow(t.y, g), pow(t.z, g))
            return SIMD3(repeating: outBlack) + t * (outWhite - outBlack)
        }
    }

    static func rgbToHsv(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let mx = max(c.x, c.y, c.z), mn = min(c.x, c.y, c.z), d = mx - mn
        var h: Float = 0
        if d > 1e-6 {
            if mx == c.x { h = (c.y - c.z) / d } else if mx == c.y { h = (c.z - c.x) / d + 2 } else { h = (c.x - c.y) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return SIMD3(h, mx > 0 ? d / mx : 0, mx)
    }

    static func hsvToRgb(_ hsv: SIMD3<Float>) -> SIMD3<Float> {
        let h = hsv.x * 6, s = hsv.y, v = hsv.z
        let i = Int(h.rounded(.down)) % 6
        let f = h - h.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return SIMD3(v, t, p)
        case 1: return SIMD3(q, v, p)
        case 2: return SIMD3(p, v, t)
        case 3: return SIMD3(p, q, v)
        case 4: return SIMD3(t, p, v)
        default: return SIMD3(v, p, q)
        }
    }
}

/// A paint layer or a group. Value type, so the whole tree can be snapshotted for undo;
/// the pixel images inside are shared references.
struct LayerNode: Identifiable {
    var id: UUID
    var name: String
    var isGroup: Bool
    var children: [LayerNode] = []
    var images: [Channel: PixelImage] = [:]
    var mask: PixelImage?
    var procedural: ProceduralMask?
    var visible = true
    var opacity: Float = 1
    /// Per-channel blend mode and opacity; a missing entry is Normal at 100%.
    var channelBlend: [Channel: ChannelBlend] = [:]
    var lockAlpha = false
    /// Full lock (see LayerLock.swift). Duplicates start unlocked.
    var locked = false
    var enabledChannels: Set<Channel> = Set(Channel.allCases) { didSet { syncPaintOutputs() } }
    var isExpanded = true
    /// Set for a fill layer: this material everywhere, shown where its mask is painted.
    var fillMaterial: BrushMaterial?
    /// Set for an adjustment layer.
    var adjustment: Adjustment?
    /// Set for a node layer: its pixels come from this graph. Keep last (memberwise init).
    var processed: [Channel: PixelImage] = [:]
    var processedMask: PixelImage?
    var nodeGraph: NodeGraph? { didSet { syncPaintOutputs() } }

    // Native-resolution sources are immutable. images holds the material-sized result.
    var sources: [Channel: PixelImage] = [:]
    var overrides: [Channel: TextureMapping] = [:]
    var mapping = TextureMapping()
    /// Set for the group that holds baked maps, and for each layer in it that baking made.
    var bake: BakeRecord?
    var bakedMap: BakedMap?
    var mappingSource: [Channel: PixelImage]?
    var requiresFlatten: Bool { mappingSource != nil || (isPaintLayer && !sources.isEmpty) }
    var isPaintLayer: Bool { !isGroup && !isFill && !isAdjustment && !isNodeLayer }
    var canMapTexture: Bool { (isPaintLayer && !images.isEmpty) || (isFill && !sources.isEmpty) }

    func blend(for ch: Channel) -> ChannelBlend { channelBlend[ch] ?? .normal }

    var isFill: Bool { fillMaterial != nil }
    var isAdjustment: Bool { adjustment != nil }

    /// A fill layer: solid images for the material's channels and a black mask
    /// (nothing shows until you paint the mask).
    static func fill(name: String, material: BrushMaterial, width: Int, height: Int, deep: Bool = false) -> LayerNode {
        var n = LayerNode(id: UUID(), name: name, isGroup: false)
        n.fillMaterial = material
        n.images = fillImages(material, width: width, height: height, deep: deep)
        n.mask = PixelImage(width: width, height: height, fill: SIMD4(0, 0, 0, 255), gray: true)
        return n
    }

    static func fillImages(_ material: BrushMaterial, width: Int, height: Int, deep: Bool = false) -> [Channel: PixelImage] {
        var out: [Channel: PixelImage] = [:]
        for ch in material.channels {
            out[ch] = fillImage(ch, material, width: width, height: height, deep: deep)
        }
        return out
    }

    static func fillImage(_ ch: Channel, _ material: BrushMaterial, width: Int, height: Int, deep: Bool) -> PixelImage {
        let deep = deep && ch.canBeDeep
        return PixelImage(width: width, height: height, deepFill: deep ? material.deepColor(ch) : deepened(material.sourceColor(ch)),
                          gray: ch.isGray, deep: deep)
    }

    /// Whether its Height and Normal, and those of the layers in it, have 16 bits, or 8.
    func fits(deep: Bool) -> Bool {
        for channel in [Channel.height, .normal] {
            if (images[channel].map { $0.deep != deep } ?? false) || (processed[channel].map { $0.deep != deep } ?? false)
                || (mappingSource?[channel].map { $0.deep != deep } ?? false) { return false }
        }
        return children.allSatisfy { $0.fits(deep: deep) }
    }

    /// The layer with its Height and Normal in 16 bits, or in 8. Pictures it's mapped from stay as they came.
    func with(deep: Bool) -> LayerNode {
        func fitted(_ images: [Channel: PixelImage]) -> [Channel: PixelImage] {
            Dictionary(uniqueKeysWithValues: images.map { ($0.key, $0.key.canBeDeep ? $0.value.with(deep: deep) : $0.value) })
        }
        var c = self
        c.children = children.map { $0.with(deep: deep) }
        c.images = fitted(images)
        c.processed = fitted(processed)
        c.mappingSource = mappingSource.map(fitted)
        // A fill's height is known better than its picture was.
        if let fill = fillMaterial, sources[.height] == nil, let old = images[.height], old.deep != deep {
            c.images[.height] = Self.fillImage(.height, fill, width: old.width, height: old.height, deep: deep)
        }
        return c
    }

    /// An adjustment layer with a white mask (applies everywhere until you paint it out).
    static func adjustment(_ adj: Adjustment, name: String, width: Int, height: Int) -> LayerNode {
        var n = LayerNode(id: UUID(), name: name, isGroup: false)
        n.adjustment = adj
        n.enabledChannels = [.baseColor]
        n.mask = PixelImage(width: width, height: height, fill: SIMD4(255, 255, 255, 255), gray: true)
        return n
    }

    static func paint(name: String, width: Int, height: Int) -> LayerNode {
        LayerNode(id: UUID(), name: name, isGroup: false,
                  images: [.baseColor: PixelImage(width: width, height: height)])
    }

    static func group(name: String, children: [LayerNode]) -> LayerNode {
        LayerNode(id: UUID(), name: name, isGroup: true, children: children)
    }

    /// Deep copy with new ids and copied pixels.
    func duplicated(nameSuffix: String = " copy") -> LayerNode {
        var c = LayerNode(id: UUID(), name: name + nameSuffix, isGroup: isGroup)
        c.children = children.map { $0.duplicated(nameSuffix: "") }
        c.images = images.mapValues { $0.copy() }
        c.processed = processed.mapValues { $0.copy() }
        c.processedMask = processedMask?.copy()
        c.sources = sources
        c.overrides = overrides
        c.mapping = mapping
        c.mappingSource = mappingSource?.mapValues { $0.copy() }
        c.mask = mask?.copy()
        if let p = procedural {
            c.procedural = ProceduralMask(generated: p.generated.copy(), corrections: p.corrections.copy(),
                                          inverted: p.inverted)
        }
        c.visible = visible
        c.opacity = opacity
        c.channelBlend = channelBlend
        c.lockAlpha = lockAlpha
        c.enabledChannels = enabledChannels
        c.isExpanded = isExpanded
        c.fillMaterial = fillMaterial
        c.adjustment = adjustment
        c.nodeGraph = nodeGraph?.withFreshIDs()
        c.bake = bake
        c.bakedMap = bakedMap
        return c
    }

    func resized(width: Int, height: Int, smooth: Bool) -> LayerNode {
        var c = self
        func fitted(_ image: PixelImage) -> PixelImage { image.resized(width: width, height: height, smooth: smooth) }
        c.children = children.map { $0.resized(width: width, height: height, smooth: smooth) }
        c.images = images.mapValues(fitted)
        c.processed = processed.mapValues(fitted)
        c.processedMask = processedMask.map(fitted)
        c.mappingSource = mappingSource?.mapValues(fitted)
        c.procedural = procedural?.resized(width, height, smooth: smooth)
        c.mask = mask.map(fitted)
        return c
    }
}

struct LayerRowItem: Identifiable {
    let node: LayerNode
    let depth: Int
    var id: UUID { node.id }
}

/// Tree helpers. Index 0 is the TOP of the stack.
extension Array where Element == LayerNode {
    func find(_ id: UUID) -> LayerNode? {
        for n in self {
            if n.id == id { return n }
            if let f = n.children.find(id) { return f }
        }
        return nil
    }

    @discardableResult
    mutating func update(_ id: UUID, _ body: (inout LayerNode) -> Void) -> Bool {
        for i in indices {
            if self[i].id == id {
                body(&self[i])
                return true
            }
            if self[i].children.update(id, body) { return true }
        }
        return false
    }

    @discardableResult
    mutating func removeNode(_ id: UUID) -> LayerNode? {
        if let i = firstIndex(where: { $0.id == id }) {
            return remove(at: i)
        }
        for i in indices {
            if let r = self[i].children.removeNode(id) { return r }
        }
        return nil
    }

    func location(of id: UUID, parent: UUID? = nil) -> (parent: UUID?, index: Int)? {
        for (i, n) in enumerated() {
            if n.id == id { return (parent, i) }
            if let l = n.children.location(of: id, parent: n.id) { return l }
        }
        return nil
    }

    func siblings(parent: UUID?) -> [LayerNode] {
        guard let p = parent else { return self }
        return find(p)?.children ?? []
    }

    mutating func insertNode(_ node: LayerNode, parent: UUID?, at index: Int) {
        if let p = parent {
            update(p) { g in
                g.children.insert(node, at: Swift.min(Swift.max(index, 0), g.children.count))
            }
        } else {
            insert(node, at: Swift.min(Swift.max(index, 0), count))
        }
    }

    /// Moves a node up one step. Entering an expanded group above puts it at the group's
    /// bottom; moving past the top of its group takes it out, just above the group.
    mutating func moveUp(_ id: UUID) {
        guard let loc = location(of: id) else { return }
        let sibs = siblings(parent: loc.parent)
        if loc.index > 0 {
            let above = sibs[loc.index - 1]
            guard let node = removeNode(id) else { return }
            if above.isGroup && above.isExpanded {
                update(above.id) { g in g.children.append(node) }
            } else {
                insertNode(node, parent: loc.parent, at: loc.index - 1)
            }
        } else if let p = loc.parent {
            guard let node = removeNode(id), let ploc = location(of: p) else { return }
            insertNode(node, parent: ploc.parent, at: ploc.index)
        }
    }

    mutating func moveDown(_ id: UUID) {
        guard let loc = location(of: id) else { return }
        let sibs = siblings(parent: loc.parent)
        if loc.index < sibs.count - 1 {
            let below = sibs[loc.index + 1]
            guard let node = removeNode(id) else { return }
            if below.isGroup && below.isExpanded {
                update(below.id) { g in g.children.insert(node, at: 0) }
            } else {
                insertNode(node, parent: loc.parent, at: loc.index + 1)
            }
        } else if let p = loc.parent {
            guard let node = removeNode(id), let ploc = location(of: p) else { return }
            insertNode(node, parent: ploc.parent, at: ploc.index + 1)
        }
    }

    /// True if the node and all of its parent groups are visible.
    func isEffectivelyVisible(_ id: UUID) -> Bool {
        for n in self {
            if n.id == id { return n.visible }
            if n.children.find(id) != nil {
                return n.visible && n.children.isEffectivelyVisible(id)
            }
        }
        return false
    }

    func flattened(depth: Int = 0) -> [LayerRowItem] {
        var out: [LayerRowItem] = []
        for n in self {
            out.append(LayerRowItem(node: n, depth: depth))
            if n.isGroup && n.isExpanded {
                out += n.children.flattened(depth: depth + 1)
            }
        }
        return out
    }

    func resized(width: Int, height: Int, smooth: Bool) -> [LayerNode] {
        map { $0.resized(width: width, height: height, smooth: smooth) }
    }

    /// True if any layer in the tree has pixels for this channel.
    func usesChannel(_ channel: Channel) -> Bool {
        contains { $0.displayImage(channel) != nil || $0.children.usesChannel(channel) }
    }
}
