import Foundation
import simd

struct TextureMapping: Codable, Equatable {
    enum Projection: String, Codable, CaseIterable {
        case uv = "UV", front = "Planar XY", side = "Planar ZY", top = "Planar XZ", box = "Box", triplanar = "Triplanar"
        case cylinder = "Cylinder", sphere = "Sphere"
        /// Matches projectionPlane in Projection.h.
        var index: Int { Self.allCases.firstIndex(of: self)! }
        var isPlanar: Bool { self == .front || self == .side || self == .top }
    }
    enum Wrap: String, Codable, CaseIterable {
        case tile = "Repeat", mirror = "Mirror", clamp = "Clamp", clip = "Clip"
    }

    var projection = Projection.uv
    var wrap = Wrap.tile
    var tileU: Float = 1
    var tileV: Float = 1
    var angle: Float = 0
    var offsetU: Float = 0
    var offsetV: Float = 0
    var sharpness: Float? = nil
    var linked: Bool? = nil

    /// Where a 3D projection sits, by the axes the handles show (Z is up). Position is measured from the
    /// model's center and size against its largest dimension; the angles are degrees, X turned first.
    var position: SIMD3<Float>? = nil
    var turn: SIMD3<Float>? = nil
    var size: SIMD3<Float>? = nil

    /// Leaves the picture exactly as it was painted.
    var isPlain: Bool {
        var t = self
        t.linked = nil
        t.sharpness = nil
        if t.projection == .uv { t.position = nil; t.turn = nil; t.size = nil }
        return t == TextureMapping()
    }

    static let axisNames = ["X", "Y", "Z"]

    /// The model's own axes from the ones the handles show.
    private static func inner(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.z, -v.y) }
    private static func shown(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.z, v.y) }

    var place: SIMD3<Float> { Self.inner(position ?? .zero) }
    var stretch: SIMD3<Float> {
        let s = size ?? SIMD3(repeating: 1)
        return simd_max(SIMD3(s.x, s.z, s.y), SIMD3(repeating: 0.0001))
    }
    var rotation: simd_quatf {
        guard let turn else { return simd_quatf(real: 1, imag: .zero) }
        func about(_ axis: Int) -> simd_quatf {
            simd_quatf(angle: turn[axis] * .pi / 180, axis: TransformGizmo.axes[axis])
        }
        return (about(2) * about(1) * about(0)).normalized
    }

    /// The angles that give a rotation.
    static func turn(_ q: simd_quatf) -> SIMD3<Float> {
        func m(_ row: Int, _ column: Int) -> Float {
            simd_dot(TransformGizmo.axes[row], q.act(TransformGizmo.axes[column]))
        }
        let up = max(-1, min(1, -m(2, 0)))
        // Straight up or down, X and Z turn the same way.
        let flat = abs(up) > 0.99999
        let a = SIMD3(flat ? 0 : atan2(m(2, 1), m(2, 2)), asin(up), flat ? atan2(-m(0, 1), m(1, 1)) : atan2(m(1, 0), m(0, 0)))
        return a * 180 / .pi
    }

    // MARK: Handles

    /// Turns a flat shape, which looks along its own Z, to face the way the plane does.
    private var facing: simd_quatf {
        switch projection {
        case .side: return UVProjectionShape.facing(SIMD3(-1, 0, 0))
        case .top: return UVProjectionShape.facing(SIMD3(0, 1, 0))
        default: return simd_quatf(real: 1, imag: .zero)
        }
    }

    /// The shape to show around the model, or nil for UV.
    func shape(center: SIMD3<Float>, extent: Float) -> UVProjectionShape? {
        let method: UVProjection
        switch projection {
        case .uv: return nil
        case .front, .side, .top: method = .flat
        case .box, .triplanar: method = .cube
        case .cylinder: method = .cylinder
        case .sphere: method = .sphere
        }
        let own = simd_float3x3(facing)
        let across = SIMD3(simd_dot(simd_abs(own.columns.0), stretch), simd_dot(simd_abs(own.columns.1), stretch),
                           simd_dot(simd_abs(own.columns.2), stretch))
        return UVProjectionShape(method: method, center: center + place * extent,
                                 rotation: (rotation * facing).normalized, size: across * extent)
    }

    /// Moves the projection to where its shape was dragged.
    mutating func take(_ shape: UVProjectionShape, center: SIMD3<Float>, extent: Float) {
        position = Self.shown((shape.center - center) / extent)
        turn = Self.turn(shape.rotation * facing.inverse)
        let own = simd_float3x3(facing), s = shape.size / extent
        let inner = simd_abs(own.columns.0) * s.x + simd_abs(own.columns.1) * s.y + simd_abs(own.columns.2) * s.z
        size = SIMD3(inner.x, inner.z, inner.y)
    }

    // Box projection uses the dominant normal axis to preserve hard pixel edges.
    private func plane(_ n: SIMD3<Float>) -> Projection {
        var plane = projection
        if plane == .box {
            let a = SIMD3(abs(n.x), abs(n.y), abs(n.z))
            plane = a.z >= max(a.x, a.y) ? .front : (a.x >= a.y ? .side : .top)
        }
        // The ends of a cylinder are flat.
        if plane == .cylinder, abs(n.y) > 0.85 { plane = .top }
        return plane
    }

    /// The ways the picture's right and down point at a place, before its own angle.
    private func axes(_ plane: Projection, _ p: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let around = SIMD3<Float>(p.z, 0, -p.x), flat: Float = p.x * p.x + p.z * p.z
        switch plane {
        case .side: return (SIMD3(0, 0, 1), SIMD3(0, -1, 0))
        case .top: return (SIMD3(1, 0, 0), SIMD3(0, 0, 1))
        case .cylinder: return (around, SIMD3(0, -1, 0))
        case .sphere: return (around, SIMD3<Float>(p.x * p.y, -flat, p.z * p.y))
        default: return (SIMD3(1, 0, 0), SIMD3(0, -1, 0))
        }
    }

    func projected(_ p: SIMD3<Float>, normal n: SIMD3<Float>) -> SIMD2<Float> {
        let plane = self.plane(n)
        switch plane {
        case .side: return SIMD2(p.z, -p.y)
        case .top: return SIMD2(p.x, p.z)
        case .cylinder, .sphere:
            let u = abs(p.x) + abs(p.z) < 1e-6 ? 0 : atan2(p.x, p.z) / (2 * .pi)
            if plane == .cylinder { return SIMD2(u, -p.y) }
            let length = simd_length(p)
            return SIMD2(u, length < 1e-6 ? 0 : acos(min(1, max(-1, p.y / length))) / .pi - 0.5)
        default: return SIMD2(p.x, -p.y)
        }
    }

    func wrapped(_ x: Float) -> Float? {
        guard x.isFinite else { return nil }
        switch wrap {
        case .tile: return x - floor(x)
        case .mirror: return 1 - abs(x - 2 * floor(x / 2) - 1)
        case .clamp: return min(1, max(0, x))
        case .clip: return x >= 0 && x <= 1 ? x : nil
        }
    }

    /// About how many of a picture's pixels lie behind one of the texture's. `unit`: a texture pixel on the model,
    /// against its largest dimension.
    func density(_ picture: SIMD2<Int>, texture: SIMD2<Int>, unit: Float) -> Float {
        let side = SIMD2<Float>(picture) * simd_abs(SIMD2(tileU, tileV))
        if projection == .uv { return max(side.x / Float(texture.x), side.y / Float(texture.y)) }
        // Around a cylinder the picture is as wide as the way around it.
        let round: Float = projection == .cylinder || projection == .sphere ? 1 / .pi : 1
        return max(side.x * round, side.y) * unit / simd_reduce_min(stretch)
    }

    /// `smooth`: blends between the picture's pixels, and averages the ones that become one.
    /// `deep`: Height and Normal come out with 16 bits.
    func render(_ source: [Channel: PixelImage], width w: Int, height h: Int,
                map: PositionMap?, center: SIMD3<Float>, extent: Float, smooth: Bool = false, deep: Bool = false) -> [Channel: PixelImage] {
        let radians = angle * .pi / 180
        let c = cos(radians), s = sin(radians)
        let tiles = SIMD2(tileU, tileV), offset = SIMD2(offsetU, offsetV)
        let placed = position != nil || turn != nil || size != nil
        let back = rotation.inverse, place = place, stretch = stretch
        func drawn<N: PixelNumber>(_ channel: Channel, _ picture: PixelImage, _: N.Type) -> PixelImage {
            var image = picture
            if smooth {
                let many = density(SIMD2(picture.width, picture.height), texture: SIMD2(w, h),
                                   unit: map.map { $0.texelWorldSize / max(extent, 0.000001) } ?? 0)
                if many > 1 {
                    image = (N.isDeep ? picture.with(deep: true) : picture).resizedSmooth(width: max(1, Int((Float(picture.width) / many).rounded())),
                                                                                           height: max(1, Int((Float(picture.height) / many).rounded())))
                }
            }
            func sample(_ pos: SIMD2<Float>) -> SIMD4<N> {
                let v = pos - offset
                let uv = SIMD2(c * v.x + s * v.y, c * v.y - s * v.x) * tiles + 0.5
                if smooth { return image.blended(uv, wrap: wrap) }
                guard let u = wrapped(uv.x), let t = wrapped(uv.y) else { return .zero }
                let x = min(image.width - 1, Int(u * Float(image.width)))
                let y = min(image.height - 1, Int(t * Float(image.height)))
                return image.pixel(x, y, N.self)
            }
            /// A normal map's pixel as the texture has it. `p` and `n` are the projection's.
            func normal(_ pos: SIMD2<Float>, _ plane: Projection, _ p: SIMD3<Float>, _ frame: TexelFrame) -> SIMD4<Float> {
                let pixel = sample(pos)
                guard pixel.w > 0 else { return .zero }
                let (x, y) = axes(plane, p)
                func world(_ v: SIMD3<Float>) -> SIMD3<Float> { back.inverse.act(v * stretch) }
                let n = frame.laid(N.vector(pixel), right: world(x * c + y * s), down: world(y * c - x * s))
                return SIMD4(n, pixel.w.float)
            }
            return PixelImage.make(width: w, height: h, gray: picture.gray, deep: N.isDeep, blank: SIMD4<N>.zero) { x, y -> SIMD4<N> in
                let i = y * w + x
                let pixel: SIMD4<N>
                if let map {
                    guard let here = map.spot(i) else { return .zero }
                    var p = (here.position - center) / max(extent, 0.000001)
                    var n = here.normal
                    if placed {
                        p = back.act(p - place) / stretch
                        n = back.act(n)
                    }
                    let k = sharpness ?? 4
                    let weights = SIMD3(pow(abs(n.x), k), pow(abs(n.y), k), pow(abs(n.z), k))
                    if channel == .normal, let frame = map.frame(i) {
                        var mix = SIMD4<Float>.zero
                        if projection == .triplanar {
                            mix += normal(SIMD2(p.z, -p.y), .side, p, frame) * weights.x
                            mix += normal(SIMD2(p.x, p.z), .top, p, frame) * weights.y
                            mix += normal(SIMD2(p.x, -p.y), .front, p, frame) * weights.z
                            mix /= max(1e-10, weights.x + weights.y + weights.z)
                        } else {
                            mix = normal(projected(p, normal: n), plane(n), p, frame)
                        }
                        pixel = mix.w > 0 ? N.normal(NormalMath.unit(SIMD3(mix.x, mix.y, mix.z)), alpha: N.near(mix.w)) : .zero
                    } else if projection == .triplanar {
                        let a = SIMD4<Float>(sample(SIMD2(p.z, -p.y))) * weights.x
                        let b = SIMD4<Float>(sample(SIMD2(p.x, p.z))) * weights.y
                        let d = SIMD4<Float>(sample(SIMD2(p.x, -p.y))) * weights.z
                        let mix = (a + b + d) / max(1e-10, weights.x + weights.y + weights.z)
                        pixel = SIMD4(N.near(mix.x), N.near(mix.y), N.near(mix.z), N.near(mix.w))
                    } else {
                        pixel = sample(projected(p, normal: n))
                    }
                } else {
                    let uv = SIMD2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h))
                    let p = sample(uv - 0.5)
                    pixel = channel == .normal ? NormalMath.turned(p, c, s) : p
                }
                return pixel
            }
        }
        return Dictionary(uniqueKeysWithValues: source.map { channel, picture in
            (channel, deep && channel.canBeDeep ? drawn(channel, picture, UInt16.self) : drawn(channel, picture, UInt8.self))
        })
    }
}

extension PixelImage {
    /// The color at a place from 0 to 1, blended from the four pixels around it. Clear ones don't darken the others.
    func blended<N: PixelNumber>(_ uv: SIMD2<Float>, wrap: TextureMapping.Wrap) -> SIMD4<N> {
        guard abs(uv.x) < 1e5, abs(uv.y) < 1e5 else { return .zero }
        func place(_ i: Int, _ n: Int) -> Int? {
            if i >= 0 && i < n { return i }
            switch wrap {
            case .tile: return ((i % n) + n) % n
            case .mirror:
                let k = ((i % (2 * n)) + 2 * n) % (2 * n)
                return min(k, 2 * n - 1 - k)
            case .clamp: return min(n - 1, max(0, i))
            case .clip: return nil
            }
        }
        let at = uv * SIMD2(Float(width), Float(height)) - 0.5
        let low = at.rounded(.down), part = at - low
        let x = Int(low.x), y = Int(low.y)
        var sum = SIMD4<Float>.zero
        for i in 0..<4 {
            let right = i & 1, under = i >> 1
            let weight = (right == 1 ? part.x : 1 - part.x) * (under == 1 ? part.y : 1 - part.y)
            guard weight > 0, let px = place(x + right, width), let py = place(y + under, height) else { continue }
            let c = pixel(px, py, N.self), k = c.w.float * weight, p = SIMD3(c.x.float, c.y.float, c.z.float)
            sum += SIMD4(p.x * k, p.y * k, p.z * k, k)
        }
        guard sum.w > 0.001 else { return .zero }
        return SIMD4(N.near(sum.x / sum.w), N.near(sum.y / sum.w), N.near(sum.z / sum.w), N.near(sum.w))
    }
}

/// Must match the struct in Projection.h.
struct ImageProjection {
    var tile: SIMD4<Float>
    var spin: SIMD4<Float>
    var place: SIMD4<Float>
    var size: SIMD4<Float>
    var turn: SIMD4<Float>

    /// `density`: 0 reads the nearest pixel. Otherwise pixels blend, this many of the picture's behind one of the texture's.
    init(_ t: TextureMapping, density: Float = 0) {
        let r = t.angle * .pi / 180
        tile = SIMD4(t.tileU, t.tileV, t.offsetU, t.offsetV)
        spin = SIMD4(cos(r), sin(r), t.sharpness ?? 4, Float(TextureMapping.Wrap.allCases.firstIndex(of: t.wrap) ?? 0))
        place = SIMD4(t.place, Float(t.projection.index))
        size = SIMD4(t.stretch, density)
        turn = t.rotation.inverse.vector
    }
}

extension PaintDocument {
    /// The model's center and largest dimension, which 3D projections are measured against.
    var projectionBox: (center: SIMD3<Float>, extent: Float) {
        let b = paintMesh.bounds()
        return ((b.min + b.max) / 2, max(simd_reduce_max(b.max - b.min), 0.000001))
    }

    static let mappedMessage = "Flatten the projection before editing pixels, or paint a mask."

    func setMapping(_ settings: TextureMapping, layer id: UUID, flatten: Bool = false, channel: Channel? = nil) {
        guard activeLayerIDForEdit == id, !refusedByLock(id),
              let layer = activeMaterialObject.activeLayer, layer.canMapTexture else { return }
        if !layer.sources.isEmpty {
            var next = layer
            if flatten {
                guard !layer.isFill else { return }
                next.sources = [:]
                next.overrides = [:]
                next.mapping = TextureMapping()
            } else {
                if let channel {
                    guard next.sources[channel] != nil, next.overrides[channel] != settings else { return }
                    next.overrides[channel] = settings
                } else {
                    guard settings != next.mapping else { return }
                    next.mapping = settings
                }
                guard refreshSources(&next, channel: channel) else { return }
            }
            if !flatten { undo.pushMapping(material: activeMaterial, layer: layer, channel: channel) }
            editLayers(undoable: flatten) { m in m.layers.update(id) { $0 = next } }
            return
        }
        let source = layer.mappingSource ?? layer.images
        let reset = settings.isPlain
        guard flatten || settings != layer.mapping else { return }
        var result = flatten ? layer.images : source
        if !reset && !flatten {
            let m = activeMaterialObject
            let map = settings.projection == .uv ? nil : positionMap(for: activeMaterial)
            if let map, map.isEmpty {
                flash("Model projection requires UV coverage.")
                return
            }
            let box = projectionBox
            result = settings.render(source, width: m.width, height: m.height, map: map,
                                     center: box.center, extent: box.extent, smooth: m.smooth, deep: m.deep)
        }
        editLayers { m in
            m.layers.update(id) { node in
                node.mappingSource = reset || flatten ? nil : source
                node.mapping = flatten ? TextureMapping() : settings
                node.images = result
            }
        }
    }
}
