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
    func projected(_ p: SIMD3<Float>, normal n: SIMD3<Float>) -> SIMD2<Float> {
        var plane = projection
        if plane == .box {
            let a = SIMD3(abs(n.x), abs(n.y), abs(n.z))
            plane = a.z >= max(a.x, a.y) ? .front : (a.x >= a.y ? .side : .top)
        }
        // The ends of a cylinder are flat.
        if plane == .cylinder, abs(n.y) > 0.85 { plane = .top }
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

    func render(_ source: [Channel: PixelImage], width w: Int, height h: Int,
                map: PositionMap?, center: SIMD3<Float>, extent: Float) -> [Channel: PixelImage] {
        let radians = angle * .pi / 180
        let c = cos(radians), s = sin(radians)
        let tiles = SIMD2(tileU, tileV), offset = SIMD2(offsetU, offsetV)
        let placed = position != nil || turn != nil || size != nil
        let back = rotation.inverse, place = place, stretch = stretch
        return source.mapValues { image in
            func sample(_ pos: SIMD2<Float>) -> SIMD4<UInt8> {
                let v = pos - offset
                let uv = SIMD2(c * v.x + s * v.y, c * v.y - s * v.x) * tiles + 0.5
                guard let u = wrapped(uv.x), let t = wrapped(uv.y) else { return .zero }
                let x = min(image.width - 1, Int(u * Float(image.width)))
                let y = min(image.height - 1, Int(t * Float(image.height)))
                return image.get(x, y)
            }
            let output = PixelImage(width: w, height: h)
            for i in 0..<(w * h) {
                let x = i % w, y = i / w
                let pixel: SIMD4<UInt8>
                if let map {
                    guard map.covered[i] else { continue }
                    var p = (map.positions[i] - center) / max(extent, 0.000001)
                    var n = map.normals[i]
                    if placed {
                        p = back.act(p - place) / stretch
                        n = back.act(n)
                    }
                    if projection == .triplanar {
                        let k = sharpness ?? 4
                        let weights = SIMD3(pow(abs(n.x), k), pow(abs(n.y), k), pow(abs(n.z), k))
                        let a = SIMD4<Float>(sample(SIMD2(p.z, -p.y))) * weights.x
                        let b = SIMD4<Float>(sample(SIMD2(p.x, p.z))) * weights.y
                        let d = SIMD4<Float>(sample(SIMD2(p.x, -p.y))) * weights.z
                        let mix = (a + b + d) / max(1e-10, weights.x + weights.y + weights.z)
                        pixel = SIMD4<UInt8>(mix.rounded(.toNearestOrAwayFromZero))
                    } else {
                        pixel = sample(projected(p, normal: n))
                    }
                } else {
                    let uv = SIMD2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h))
                    pixel = sample(uv - 0.5)
                }
                output.set(x, y, pixel)
            }
            return output
        }
    }
}

/// Must match the struct in Projection.h.
struct ImageProjection {
    var tile: SIMD4<Float>
    var spin: SIMD4<Float>
    var place: SIMD4<Float>
    var size: SIMD4<Float>
    var turn: SIMD4<Float>

    init(_ t: TextureMapping) {
        let r = t.angle * .pi / 180
        tile = SIMD4(t.tileU, t.tileV, t.offsetU, t.offsetV)
        spin = SIMD4(cos(r), sin(r), t.sharpness ?? 4, Float(TextureMapping.Wrap.allCases.firstIndex(of: t.wrap) ?? 0))
        place = SIMD4(t.place, Float(t.projection.index))
        size = SIMD4(t.stretch, 0)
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
            if let map, !map.covered.contains(true) {
                flash("Model projection requires UV coverage.")
                return
            }
            let box = projectionBox
            result = settings.render(source, width: m.width, height: m.height, map: map,
                                     center: box.center, extent: box.extent)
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
