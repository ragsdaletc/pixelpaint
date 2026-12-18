import Metal
import simd

/// Transient compositor input. Never stored in project or undo snapshots.
struct MappingPreview {
    let layer: UUID
    var settings: TextureMapping
    let coordinates: MTLTexture?
}

extension PaintDocument {
    func previewMapping(_ settings: TextureMapping, layer id: UUID) {
        guard activeLayerIDForEdit == id, let node = activeMaterialObject.activeLayer,
              node.canMapTexture, !activeMaterialObject.layers.isLocked(id) else { return }
        let m = activeMaterialObject
        if m.mappingPreview?.layer == id && m.mappingPreview?.settings.projection == settings.projection {
            m.mappingPreview?.settings = settings
        } else {
            // UV uses the fragment position. For planar/box, upload the projection once per drag.
            var coordinates: MTLTexture?
            if settings.projection != .uv {
                let pm = positionMap(for: activeMaterial)
                let b = mesh.bounds()
                let center = (b.min + b.max) / 2
                let size = b.max - b.min
                let extent = max(size.x, size.y, size.z, 0.000001)
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float,
                    width: m.width, height: m.height, mipmapped: false)
                desc.storageMode = .shared
                desc.usage = .shaderRead
                guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { return }
                var points = [SIMD2<Float>](repeating: SIMD2(3, 3), count: m.width * m.height)
                for i in points.indices where pm.covered[i] {
                    points[i] = settings.projected((pm.positions[i] - center) / extent, normal: pm.normals[i])
                }
                points.withUnsafeBytes { bytes in
                    tex.replace(region: MTLRegionMake2D(0, 0, m.width, m.height), mipmapLevel: 0,
                                withBytes: bytes.baseAddress!, bytesPerRow: m.width * MemoryLayout<SIMD2<Float>>.stride)
                }
                coordinates = tex
            }
            m.mappingPreview = MappingPreview(layer: id, settings: settings, coordinates: coordinates)
        }
        m.dirtyChannels.formUnion(node.images.keys)
        requestRedraw()
    }

    func endMappingPreview(layer id: UUID, commit: Bool) {
        for m in materials {
            guard let preview = m.mappingPreview, preview.layer == id else { continue }
            m.mappingPreview = nil
            m.compositeDirty = true
            if commit && m === activeMaterialObject { setMapping(preview.settings, layer: id) }
            requestRedraw()
        }
    }
}
