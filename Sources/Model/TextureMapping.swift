import Foundation
import simd

struct TextureMapping: Codable, Equatable {
    enum Projection: String, Codable, CaseIterable {
        case uv = "UV", front = "Planar XY", side = "Planar ZY", top = "Planar XZ", box = "Box"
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
        // Compute the nearest-neighbor lookup once across all PBR channels.
        var indices = [Int32](repeating: -1, count: w * h)
        for i in indices.indices {
            let pos: SIMD2<Float>
            if let map {
                guard map.covered[i] else { continue }
                let p = (map.positions[i] - center) / max(extent, 0.000001)
                pos = projected(p, normal: map.normals[i])
            } else {
                pos = SIMD2((Float(i % w) + 0.5) / Float(w), (Float(i / w) + 0.5) / Float(h)) - 0.5
            }
            let v = pos - offset
            let uv = SIMD2(c * v.x + s * v.y, c * v.y - s * v.x) * tiles + 0.5
            guard let u = wrapped(uv.x), let t = wrapped(uv.y) else { continue }
            let x = min(w - 1, Int(u * Float(w))), y = min(h - 1, Int(t * Float(h)))
            indices[i] = Int32(y * w + x)
        }
        return source.mapValues { image in
            let output = PixelImage(width: w, height: h)
            for i in indices.indices where indices[i] >= 0 {
                let j = Int(indices[i])
                output.set(i % w, i / w, image.get(j % w, j / w))
            }
            return output
        }
    }
}

extension PaintDocument {
    static let mappedMessage = "Flatten mapping before editing pixels, or paint a mask."

    func setMapping(_ settings: TextureMapping, layer id: UUID, flatten: Bool = false) {
        guard activeLayerIDForEdit == id, !refusedByLock(id),
              let layer = activeMaterialObject.activeLayer, layer.canMapTexture else { return }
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
