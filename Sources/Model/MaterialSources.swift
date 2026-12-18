import Foundation
import simd

extension PaintDocument {
    static func sourceImage(_ decoded: (width: Int, height: Int, bytes: [UInt8]), channel: Channel) -> PixelImage {
        let result = PixelImage(width: decoded.width, height: decoded.height)
        var bytes = decoded.bytes
        if !channel.isColor {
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

    func refreshSources(_ layer: inout LayerNode, channel: Channel? = nil, all: Bool = false) -> Bool {
        let m = activeMaterialObject
        let b = mesh.bounds()
        let size = b.max - b.min
        for (ch, source) in layer.sources {
            if !all && (channel != nil ? channel != ch : layer.overrides[ch] != nil) { continue }
            let settings = layer.overrides[ch] ?? layer.mapping
            let pm = settings.projection == .uv ? nil : positionMap(for: activeMaterial)
            if let pm, !pm.covered.contains(true) {
                flash("Model projection requires UV coverage.")
                return false
            }
            layer.images[ch] = settings.render([ch: source], width: m.width, height: m.height, map: pm,
                                               center: (b.min + b.max) / 2, extent: max(size.x, size.y, size.z))[ch]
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
                ? PixelImage(width: m.width, height: m.height, fill: fill.sourceColor(channel)) : nil
        } else { return }
        editLayers { m in m.layers.update(id) { $0 = node } }
    }

    func linkSource(_ channel: Channel, layer id: UUID) {
        guard activeLayerIDForEdit == id, !refusedByLock(id), var node = activeMaterialObject.activeLayer,
              node.overrides[channel] != nil else { return }
        node.overrides[channel] = nil
        guard refreshSources(&node, channel: channel) else { return }
        editLayers { m in m.layers.update(id) { $0 = node } }
    }
}
