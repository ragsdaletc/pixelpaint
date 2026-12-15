import Metal
import simd

/// Combines a material's layer tree into one premultiplied texture on the GPU.
/// Groups are composited into a temporary texture first, then blended as one layer.
/// `cpuSample` mirrors the shader math for the eyedropper.
final class Compositor {
    static let shared = Compositor()

    private let pipeline: MTLRenderPipelineState
    private let white: MTLTexture
    private var temps: [Int: MTLTexture] = [:]

    private init() {
        pipeline = GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "layer_blend_fragment",
                                           colorFormats: [.rgba16Float])
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        let bytes: [UInt8] = [255, 255, 255, 255]
        bytes.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 4)
        }
        white = tex
    }

    static func makeTarget(width: Int, height: Int) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        return tex
    }

    func encode(_ material: PaintMaterial, _ commands: MTLCommandBuffer) {
        compose(material.layers, into: material.compositeTexture, depth: 0, commands)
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
        enc?.setRenderPipelineState(pipeline)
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

    private func compose(_ nodes: [LayerNode], into target: MTLTexture, depth: Int, _ commands: MTLCommandBuffer) {
        var enc = beginPass(target, clear: true, commands)
        guard depth < 16 else { enc?.endEncoding(); return }
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            if node.isGroup {
                enc?.endEncoding()
                let groupTex = temp(depth: depth + 1, width: target.width, height: target.height)
                compose(node.children, into: groupTex, depth: depth + 1, commands)
                enc = beginPass(target, clear: false, commands)
                draw(enc, layer: groupTex, mask: node.mask?.gpuTexture(), opacity: node.opacity,
                     blend: node.blend, premultiplied: true)
            } else if node.enabledChannels.contains(.baseColor), let image = node.images[.baseColor] {
                draw(enc, layer: image.gpuTexture(), mask: node.mask?.gpuTexture(), opacity: node.opacity,
                     blend: node.blend, premultiplied: false)
            }
        }
        enc?.endEncoding()
    }

    // MARK: - CPU mirror (eyedropper)

    /// Premultiplied RGBA (0...1) of the composite at one texel.
    static func cpuSample(_ nodes: [LayerNode], _ x: Int, _ y: Int) -> SIMD4<Float> {
        var dst = SIMD4<Float>(repeating: 0)
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            let src: SIMD4<Float>
            let premul: Bool
            if node.isGroup {
                src = cpuSample(node.children, x, y)
                premul = true
            } else if node.enabledChannels.contains(.baseColor), let image = node.images[.baseColor], image.contains(x, y) {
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
