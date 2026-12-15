import Metal
import simd

/// Combines a material's layer tree into one premultiplied texture per channel on the GPU,
/// then builds the normal map from height. Groups are composited into a temporary texture
/// first, then blended as one layer. `cpuSample` mirrors the shader math for the eyedropper.
final class Compositor {
    static let shared = Compositor()

    private let blendPipeline: MTLRenderPipelineState
    private let normalPipeline: MTLRenderPipelineState
    private let adjustPipeline: MTLRenderPipelineState
    private var temps: [Int: MTLTexture] = [:]

    /// 1x1 helpers: white (no mask), transparent (channel unused), flat normal.
    let white: MTLTexture
    let transparent: MTLTexture
    let flatNormal: MTLTexture

    private init() {
        blendPipeline = GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "layer_blend_fragment",
                                                colorFormats: [.rgba16Float])
        adjustPipeline = GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "layer_adjust_fragment",
                                                 colorFormats: [.rgba16Float])
        normalPipeline = GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "height_to_normal_fragment",
                                                 colorFormats: [.rgba8Unorm])
        white = Self.solid([255, 255, 255, 255])
        transparent = Self.solid([0, 0, 0, 0])
        flatNormal = Self.solid([128, 128, 255, 255])
    }

    private static func solid(_ bytes: [UInt8]) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        bytes.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 4)
        }
        return tex
    }

    static func makeTarget(width: Int, height: Int, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        return tex
    }

    /// Re-composites the material's dirty channels (and the normal map if height changed).
    func encode(_ material: PaintMaterial, _ commands: MTLCommandBuffer) {
        let dirty = material.dirtyChannels
        for channel in Channel.allCases where dirty.contains(channel) {
            if material.layers.usesChannel(channel) {
                let target = material.compositeTexture(for: channel)
                compose(material.layers, channel: channel, into: target, depth: 0, commands)
            } else {
                material.dropComposite(channel)
            }
        }
        if dirty.contains(.height) {
            encodeNormals(material, commands)
        }
        material.dirtyChannels = []
    }

    func encodeNormals(_ material: PaintMaterial, _ commands: MTLCommandBuffer) {
        guard let height = material.existingComposite(.height) else {
            material.normalTexture = nil
            return
        }
        if material.normalTexture == nil || material.normalTexture?.width != height.width
            || material.normalTexture?.height != height.height {
            material.normalTexture = Self.makeTarget(width: height.width, height: height.height, format: .rgba8Unorm)
        }
        guard let target = material.normalTexture else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var params = SIMD4<Float>(material.fillValue(.height).x, material.normalStrength, 0, 0)
        enc.setRenderPipelineState(normalPipeline)
        enc.setFragmentTexture(height, index: 0)
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    private func temp(depth: Int, width: Int, height: Int) -> MTLTexture {
        if let t = temps[depth], t.width == width, t.height == height { return t }
        let t = Self.makeTarget(width: width, height: height)
        temps[depth] = t
        return t
    }

    private func beginPass(_ target: MTLTexture, clear: Bool, _ commands: MTLCommandBuffer) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let enc = commands.makeRenderCommandEncoder(descriptor: pass)
        enc?.setRenderPipelineState(blendPipeline)
        return enc
    }

    private func draw(_ enc: MTLRenderCommandEncoder?, layer: MTLTexture, mask: MTLTexture?,
                      opacity: Float, blend: BlendMode, premultiplied: Bool) {
        guard let enc = enc else { return }
        var params = SIMD4<Float>(opacity, Float(blend.rawValue), premultiplied ? 1 : 0, mask != nil ? 1 : 0)
        enc.setFragmentTexture(layer, index: 0)
        enc.setFragmentTexture(mask ?? white, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func compose(_ nodes: [LayerNode], channel: Channel, into target: MTLTexture,
                         depth: Int, _ commands: MTLCommandBuffer) {
        var enc = beginPass(target, clear: true, commands)
        guard depth < 16 else { enc?.endEncoding(); return }
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            if node.isGroup {
                guard node.children.usesChannel(channel) else { continue }
                enc?.endEncoding()
                let groupTex = temp(depth: depth + 1, width: target.width, height: target.height)
                compose(node.children, channel: channel, into: groupTex, depth: depth + 1, commands)
                enc = beginPass(target, clear: false, commands)
                draw(enc, layer: groupTex, mask: node.mask?.gpuTexture(), opacity: node.opacity,
                     blend: node.blend, premultiplied: true)
            } else if let adj = node.adjustment {
                guard node.enabledChannels.contains(channel), let enc = enc else { continue }
                struct AdjustParams { var a: SIMD4<Float>; var b: SIMD4<Float>; var c: SIMD4<Float> }
                var p = AdjustParams(
                    a: SIMD4(node.opacity, Float(adj.kind.rawValue), node.mask != nil ? 1 : 0, 0),
                    b: adj.kind == .hueSaturation ? SIMD4(adj.hue, adj.saturation, adj.lightness, 0)
                                                  : SIMD4(adj.inBlack, adj.inWhite, adj.gamma, 0),
                    c: SIMD4(adj.outBlack, adj.outWhite, 0, 0))
                enc.setRenderPipelineState(adjustPipeline)
                enc.setFragmentTexture(node.mask?.gpuTexture() ?? white, index: 1)
                enc.setFragmentBytes(&p, length: MemoryLayout<AdjustParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.setRenderPipelineState(blendPipeline)
            } else if node.enabledChannels.contains(channel), let image = node.images[channel] {
                draw(enc, layer: image.gpuTexture(), mask: node.mask?.gpuTexture(), opacity: node.opacity,
                     blend: node.blend, premultiplied: false)
            }
        }
        enc?.endEncoding()
    }

    // MARK: - CPU mirror (eyedropper)

    /// Premultiplied RGBA (0...1) of a channel's composite at one texel.
    static func cpuSample(_ nodes: [LayerNode], _ channel: Channel, _ x: Int, _ y: Int) -> SIMD4<Float> {
        var dst = SIMD4<Float>(repeating: 0)
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            let src: SIMD4<Float>
            let premul: Bool
            if let adj = node.adjustment {
                guard node.enabledChannels.contains(channel), dst.w > 0 else { continue }
                var m: Float = 1
                if let mask = node.mask, mask.contains(x, y) { m = Float(mask.get(x, y).x) / 255 }
                let c = SIMD3<Float>(dst.x, dst.y, dst.z) / dst.w
                let r = adj.apply(c)
                let mixed = c + (r - c) * (node.opacity * m)
                dst = SIMD4(mixed * dst.w, dst.w)
                continue
            }
            if node.isGroup {
                src = cpuSample(node.children, channel, x, y)
                premul = true
            } else if node.enabledChannels.contains(channel), let image = node.images[channel], image.contains(x, y) {
                let c = image.get(x, y)
                src = SIMD4<Float>(Float(c.x), Float(c.y), Float(c.z), Float(c.w)) / 255
                premul = false
            } else {
                continue
            }
            var m: Float = 1
            if let mask = node.mask, mask.contains(x, y) { m = Float(mask.get(x, y).x) / 255 }
            dst = blendPixel(dst: dst, src: src, srcPremultiplied: premul, opacity: node.opacity * m, mode: node.blend)
        }
        return dst
    }

    static func blendPixel(dst: SIMD4<Float>, src: SIMD4<Float>, srcPremultiplied: Bool,
                           opacity k: Float, mode: BlendMode) -> SIMD4<Float> {
        let sa = src.w
        var cs = SIMD3<Float>(src.x, src.y, src.z)
        if srcPremultiplied { cs = sa > 0 ? cs / sa : .zero }
        if mode == .replace {
            let cov: Float = (sa > 0 ? 1 : 0) * k
            let target = SIMD4<Float>(cs * sa, sa)
            return dst + (target - dst) * cov
        }
        let a = sa * k
        let ab = dst.w
        let dr = SIMD3<Float>(dst.x, dst.y, dst.z)
        let cb = ab > 0 ? dr / ab : SIMD3<Float>.zero
        let b: SIMD3<Float>
        switch mode {
        case .multiply: b = cs * cb
        case .add: b = simd_min(cs + cb, SIMD3<Float>(repeating: 1))
        case .overlay:
            func ov(_ base: Float, _ s: Float) -> Float { base <= 0.5 ? 2 * s * base : 1 - 2 * (1 - s) * (1 - base) }
            b = SIMD3<Float>(ov(cb.x, cs.x), ov(cb.y, cs.y), ov(cb.z, cs.z))
        default: b = cs
        }
        let co = a * (1 - ab) * cs + a * ab * b + (1 - a) * dr
        return SIMD4<Float>(co, a + ab * (1 - a))
    }
}
