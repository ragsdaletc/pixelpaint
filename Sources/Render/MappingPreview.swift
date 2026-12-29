import Metal
import simd

/// Transient compositor input. Never stored in project or undo snapshots.
struct MappingPreview {
    let layer: UUID
    var settings: TextureMapping
    let coordinates: MTLTexture?
    let normals: MTLTexture?
    let channel: Channel?
}

extension PaintDocument {
    func previewMapping(_ settings: TextureMapping, layer id: UUID, channel: Channel? = nil) {
        guard activeLayerIDForEdit == id, let node = activeMaterialObject.activeLayer,
              node.canMapTexture, !activeMaterialObject.layers.isLocked(id) else { return }
        let m = activeMaterialObject
        if let now = m.mappingPreview, now.layer == id, now.channel == channel, settings.projection == .uv || now.coordinates != nil {
            m.mappingPreview?.settings = settings
        } else {
            // The model's points and normals, uploaded once per drag. The shader does the rest.
            var coordinates: MTLTexture?
            var normals: MTLTexture?
            if settings.projection != .uv {
                guard let device = NodeGPU.shared?.device else { return }
                let pm = positionMap(for: activeMaterial), box = projectionBox
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: m.width,
                                                                    height: m.height, mipmapped: false)
                desc.storageMode = .shared
                desc.usage = .shaderRead
                func upload<T>(_ values: [T]) -> MTLTexture? {
                    guard let tex = device.makeTexture(descriptor: desc) else { return nil }
                    values.withUnsafeBytes {
                        tex.replace(region: MTLRegionMake2D(0, 0, m.width, m.height), mipmapLevel: 0,
                                    withBytes: $0.baseAddress!, bytesPerRow: 16 * m.width)
                    }
                    return tex
                }
                var points = [SIMD4<Float>](repeating: .zero, count: m.width * m.height)
                for i in points.indices where pm.covered[i] {
                    points[i] = SIMD4((pm.positions[i] - box.center) / box.extent, 1)
                }
                coordinates = upload(points)
                normals = upload(pm.normals)
                guard coordinates != nil, normals != nil else { return }
            }
            m.mappingPreview = MappingPreview(layer: id, settings: settings, coordinates: coordinates, normals: normals, channel: channel)
        }
        if let graph = node.nodeGraph, let paint = graph.paintID, graph.needsProcessing {
            nodes.markGraphChanged(layer: id, nodes: [paint])
        }
        m.dirtyChannels.formUnion(node.images.keys)
        requestRedraw()
    }

    func endMappingPreview(layer id: UUID, commit: Bool) {
        for m in materials {
            guard let preview = m.mappingPreview, preview.layer == id else { continue }
            m.mappingPreview = nil
            m.compositeDirty = true
            if commit && m === activeMaterialObject { setMapping(preview.settings, layer: id, channel: preview.channel) }
            // The graph ran on the preview. Its result stays up until it has run on the real picture.
            if let node = m.layers.find(id), let graph = node.nodeGraph, let paint = graph.paintID, graph.needsProcessing {
                nodes.markGraphChanged(layer: id, nodes: [paint])
            }
            requestRedraw()
        }
    }
}

extension MappingPreview {
    /// The layer's pictures as mapped so far, for its graph. Channels it doesn't change are left out.
    func pictures(_ node: LayerNode, width: Int, height: Int, gpu: NodeGPU, commands: MTLCommandBuffer,
                  texture: (PixelImage) -> MTLTexture?) -> [Channel: MTLTexture] {
        var out: [Channel: MTLTexture] = [:]
        for (ch, image) in node.images {
            guard channel.map({ $0 == ch }) ?? (node.overrides[ch] == nil), node.sources.isEmpty || node.sources[ch] != nil,
                  let source = texture(node.sources[ch] ?? node.mappingSource?[ch] ?? image),
                  let target = gpu.makeTexture(width: width, height: height, format: .rgba8Unorm),
                  let pipe = gpu.pipeline(named: "map_picture"), let empty = gpu.constant(.zero),
                  let enc = commands.makeComputeCommandEncoder() else { continue }
            var u = ImageProjection(settings)
            enc.setComputePipelineState(pipe)
            enc.setTexture(source, index: 0)
            enc.setTexture(target, index: 1)
            enc.setTexture(coordinates ?? empty, index: 2)
            enc.setTexture(normals ?? empty, index: 3)
            enc.setBytes(&u, length: MemoryLayout<ImageProjection>.stride, index: 0)
            enc.dispatchThreadgroups(MTLSize(width: (width + 7) / 8, height: (height + 7) / 8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
            out[ch] = target
        }
        return out
    }
}
