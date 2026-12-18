import Foundation
import simd

struct TextureMapping: Codable, Equatable {
    enum Projection: String, Codable, CaseIterable {
        case uv = "UV", front = "Planar XY", side = "Planar ZY", top = "Planar XZ", box = "Box", triplanar = "Triplanar"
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

    // Box projection uses the dominant normal axis to preserve hard pixel edges.
    func projected(_ p: SIMD3<Float>, normal n: SIMD3<Float>) -> SIMD2<Float> {
        var plane = projection
        if plane == .box {
            let a = SIMD3(abs(n.x), abs(n.y), abs(n.z))
            plane = a.z >= max(a.x, a.y) ? .front : (a.x >= a.y ? .side : .top)
        }
        switch plane {
        case .side: return SIMD2(p.z, -p.y)
        case .top: return SIMD2(p.x, p.z)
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
                    let p = (map.positions[i] - center) / max(extent, 0.000001)
                    let n = map.normals[i]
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

extension PaintDocument {
    static let mappedMessage = "Flatten mapping before editing pixels, or paint a mask."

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
        let reset = settings == TextureMapping()
        guard flatten || settings != layer.mapping else { return }
        var result = flatten ? layer.images : source
        if !reset && !flatten {
            let m = activeMaterialObject
            let map = settings.projection == .uv ? nil : positionMap(for: activeMaterial)
            if let map, !map.covered.contains(true) {
                flash("Model projection requires UV coverage.")
                return
            }
            let b = mesh.bounds()
            let size = b.max - b.min
            result = settings.render(source, width: m.width, height: m.height, map: map,
                                     center: (b.min + b.max) / 2, extent: max(size.x, size.y, size.z))
        }
        editLayers { m in
            m.layers.update(id) { node in
                node.mappingSource = reset || flatten ? nil : source
                node.mapping = reset || flatten ? TextureMapping() : settings
                node.images = result
            }
        }
    }
}
