import Foundation
import simd

extension PaintDocument {
    /// A texture-first fill starts visible, with no solid channels contributing.
    func addTextureFill() {
        editLayers { m in
            var fill = BrushMaterial(name: "Texture")
            fill.channels = []
            var node = LayerNode.fill(name: "Texture fill", material: fill, width: m.width, height: m.height)
            node.mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(repeating: 255), gray: true)
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = true
        }
    }

    /// `greenUp`: how a normal map was made. The app's own have green down. The bytes can have 8 or 16 bits for each number.
    static func sourceImage(_ decoded: (width: Int, height: Int, bytes: [UInt8]), channel: Channel, greenUp: Bool = false) -> PixelImage {
        if decoded.bytes.count == decoded.width * decoded.height * 8 { return deepSource(decoded, channel: channel, greenUp: greenUp) }
        let result = PixelImage(width: decoded.width, height: decoded.height, gray: channel.isGray)
        var bytes = decoded.bytes
        if channel == .normal, greenUp {
            for i in stride(from: 1, to: bytes.count, by: 4) { bytes[i] = NormalMath.flippedGreen(bytes[i]) }
        }
        if channel.isGray {
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let v = Painter.maskGray(SIMD4(bytes[i], bytes[i + 1], bytes[i + 2], 255))
                bytes[i] = v
                bytes[i + 1] = v
                bytes[i + 2] = v
            }
        }
        result.replacePixels(bytes)
        return result
    }

    private static func deepSource(_ decoded: (width: Int, height: Int, bytes: [UInt8]), channel: Channel, greenUp: Bool) -> PixelImage {
        let w = decoded.width
        return decoded.bytes.withUnsafeBytes { raw in
            PixelImage.make(width: w, height: decoded.height, gray: channel.isGray, deep: true, blank: nil) { x, y -> SIMD4<UInt16> in
                var c = raw.loadUnaligned(fromByteOffset: (y * w + x) * 8, as: SIMD4<UInt16>.self)
                if channel == .normal {
                    c.x = NormalMath.fromFile(c.x)
                    c.y = NormalMath.fromFile(c.y)
                    if greenUp { c.y = NormalMath.flippedGreen(c.y) }
                } else if channel.isGray {
                    if c.x != c.y || c.x != c.z {
                        c.x = UInt16.near(0.2126 * Float(c.x) + 0.7152 * Float(c.y) + 0.0722 * Float(c.z))
                    }
                    c = SIMD4(c.x, c.x, c.x, c.w)
                }
                return c
            }
        }
    }

    func refreshSources(_ layer: inout LayerNode, channel: Channel? = nil, all: Bool = false, material: Int? = nil) -> Bool {
        let index = material ?? activeMaterial
        let m = materials[index]
        let box = projectionBox
        for (ch, source) in layer.sources {
            if !all && (channel != nil ? channel != ch : layer.overrides[ch] != nil) { continue }
            let settings = layer.overrides[ch] ?? layer.mapping
            let pm = settings.projection == .uv ? nil : positionMap(for: index)
            if let pm, pm.isEmpty {
                flash("Model projection requires UV coverage.")
                return false
            }
            layer.images[ch] = settings.render([ch: source], width: m.width, height: m.height, map: pm,
                                               center: box.center, extent: box.extent, smooth: m.smooth, deep: m.deep)[ch]
        }
        return true
    }

    func assignSource(_ image: PixelImage?, channel: Channel, layer id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id), var node = activeMaterialObject.activeLayer,
              node.isFill || node.sources[channel] != nil else { return }
        if let image {
            node.sources[channel] = image
            node.enabledChannels.insert(channel)
            guard refreshSources(&node, channel: channel) else { return }
        } else if let fill = node.fillMaterial {
            node.sources[channel] = nil
            node.overrides[channel] = nil
            let m = activeMaterialObject
            node.images[channel] = fill.channels.contains(channel)
                ? PixelImage(width: m.width, height: m.height, fill: fill.sourceColor(channel), gray: channel.isGray) : nil
        } else { return }
        editLayers { m in m.layers.update(id) { $0 = node } }
    }

    /// For a normal map that was made the other way around.
    func flipNormalSource(layer id: UUID) {
        guard let image = activeMaterialObject.activeLayer?.sources[.normal] else { return }
        let turned = PixelImage.make(width: image.width, height: image.height, gray: false, deep: image.deep, blank: nil) { x, y -> SIMD4<UInt16> in
            let c = image.getDeep(x, y)
            return SIMD4(c.x, NormalMath.flippedGreen(c.y), c.z, c.w)
        }
        assignSource(turned, channel: .normal, layer: id)
    }

    func linkSource(_ channel: Channel, layer id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id), var node = activeMaterialObject.activeLayer,
              node.overrides[channel] != nil else { return }
        node.overrides[channel] = nil
        guard refreshSources(&node, channel: channel) else { return }
        editLayers { m in m.layers.update(id) { $0 = node } }
    }
}

extension PaintDocument {
    func setFillConstant(_ value: SIMD4<Float>?, channel: Channel, layer id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id),
              var fill = activeMaterialObject.activeLayer?.fillMaterial else { return }
        if let value {
            fill.channels.insert(channel)
            fill.setValue(channel, value)
        } else {
            fill.channels.remove(channel)
        }
        editLayers { m in
            m.layers.update(id) { node in
                node.fillMaterial = fill
                node.sources[channel] = nil
                node.overrides[channel] = nil
                if value != nil { node.enabledChannels.insert(channel) }
                node.images[channel] = value == nil ? nil :
                    PixelImage(width: m.width, height: m.height, fill: fill.sourceColor(channel), gray: channel.isGray)
            }
        }
    }
}
