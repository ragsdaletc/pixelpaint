import Metal
import simd

/// Combines a material's layer tree into one premultiplied texture per channel on the GPU,
/// then builds the normal map from height and the painted normals. Groups are composited into a temporary texture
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
        white = GPU.solid([255, 255, 255, 255])
        transparent = GPU.transparent
        flatNormal = GPU.flatNormal
    }

    static func makeTarget(width: Int, height: Int, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        return tex
    }

    /// Re-composites the material's dirty channels (and the normal map if height or the painted normals changed).
    /// `surface`: where a smooth material is on the model.
    func encode(_ material: PaintMaterial, _ commands: MTLCommandBuffer, surface: FinishedMaps.Surface? = nil) {
        let dirty = material.dirtyChannels
        for channel in Channel.allCases where dirty.contains(channel) {
            if material.layers.usesChannel(channel) || material.livePaint.values.contains(where: { $0.channels[channel] != nil }) {
                let target = material.compositeTexture(for: channel)
                compose(material.layers, channel: channel, into: target, depth: 0, commands, preview: material.mappingPreview, strokes: material.livePaint)
            } else {
                material.dropComposite(channel)
            }
        }
        if material.smooth {
            material.finished.encode(material.composites, changed: dirty, surface: surface, width: material.width, height: material.height,
                                     heightFill: material.fillValue(.height).x, strength: material.normalStrength, commands)
            material.normalTexture = material.finished.normal
        } else if dirty.contains(.height) || dirty.contains(.normal) {
            encodeNormals(material, commands)
        }
        material.dirtyChannels = []
    }

    func encodeNormals(_ material: PaintMaterial, _ commands: MTLCommandBuffer) {
        let height = material.existingComposite(.height), painted = material.existingComposite(.normal)
        guard height != nil || painted != nil else {
            material.normalTexture = nil
            return
        }
        if material.normalTexture == nil || material.normalTexture?.width != material.width
            || material.normalTexture?.height != material.height {
            material.normalTexture = Self.makeTarget(width: material.width, height: material.height, format: .rgba8Unorm)
        }
        guard let target = material.normalTexture else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var params = SIMD4<Float>(material.fillValue(.height).x, material.normalStrength, 0, 0)
        enc.setRenderPipelineState(normalPipeline)
        enc.setFragmentTexture(height ?? transparent, index: 0)
        enc.setFragmentTexture(painted ?? transparent, index: 1)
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

    private struct BlendParams {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
        var rotation = SIMD4<Float>.zero
        var projection = ImageProjection(TextureMapping())
    }

    private func draw(_ enc: MTLRenderCommandEncoder?, layer: MTLTexture, mask: MTLTexture?, outerMask: MTLTexture?,
                      opacity: Float, blend: BlendMode, premultiplied: Bool, channel: Channel, adjustsStack: Bool = false, preview: MappingPreview? = nil,
                      width: Int = 1, height: Int = 1) {
        guard let enc = enc else { return }
        var p = BlendParams(a: SIMD4(opacity, Float(blend.rawValue), premultiplied ? 1 : 0, mask != nil ? 1 : 0),
                            b: SIMD4(channel == .normal ? 2 : channel.isColor ? 1 : 0, outerMask != nil ? 1 : 0, 0, 0))
        if let preview {
            p.b.z = preview.coordinates == nil ? 1 : 2
            p.projection = preview.projection(layer, width: width, height: height)
        }
        p.rotation.w = adjustsStack ? 1 : 0
        enc.setFragmentTexture(preview?.normals ?? white, index: 4)
        enc.setFragmentTexture(preview?.coordinates ?? white, index: 3)
        enc.setFragmentTexture(layer, index: 0)
        enc.setFragmentTexture(mask ?? white, index: 1)
        enc.setFragmentTexture(outerMask ?? white, index: 2)
        enc.setFragmentBytes(&p, length: MemoryLayout<BlendParams>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func compose(_ nodes: [LayerNode], channel: Channel, into target: MTLTexture,
                         depth: Int, _ commands: MTLCommandBuffer, preview: MappingPreview? = nil, strokes: [UUID: LivePaint] = [:]) {
        var enc = beginPass(target, clear: true, commands)
        if depth < 16 {
            composeInto(&enc, nodes, channel: channel, target: target, depth: depth, commands,
                        opacityMul: 1, outerMask: nil, preview: preview, strokes: strokes)
        }
        enc?.endEncoding()
    }

    /// Draws `nodes` into the open pass on `target`. Passthrough groups recurse here with their
    /// opacity and mask applied to each child; other groups are composited separately first.
    private func composeInto(_ enc: inout MTLRenderCommandEncoder?, _ nodes: [LayerNode], channel: Channel,
                             target: MTLTexture, depth: Int, _ commands: MTLCommandBuffer,
                             opacityMul: Float, outerMask: MTLTexture?, preview: MappingPreview? = nil, strokes: [UUID: LivePaint]) {
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            let cb = node.blend(for: channel)
            let opacity = node.opacity * cb.opacity * opacityMul
            guard opacity > 0 else { continue }
            if node.isGroup {
                guard node.enabledChannels.contains(channel), (node.children.usesChannel(channel) || !strokes.isEmpty), depth < 15 else { continue }
                if cb.mode == .passthrough {
                    // Innermost mask wins on the GPU when passthrough groups nest.
                    composeInto(&enc, node.children, channel: channel, target: target, depth: depth + 1, commands,
                                opacityMul: opacity, outerMask: node.resolvedMask?.gpuTexture() ?? outerMask, preview: preview, strokes: strokes)
                    continue
                }
                enc?.endEncoding()
                let groupTex = temp(depth: depth + 1, width: target.width, height: target.height)
                compose(node.children, channel: channel, into: groupTex, depth: depth + 1, commands, preview: preview, strokes: strokes)
                enc = beginPass(target, clear: false, commands)
                draw(enc, layer: groupTex, mask: node.resolvedMask?.gpuTexture(), outerMask: outerMask, opacity: opacity,
                     blend: cb.mode, premultiplied: true, channel: channel)
            } else if let adj = node.adjustment {
                guard node.enabledChannels.contains(channel), channel != .normal, let e = enc else { continue }
                struct AdjustParams { var a: SIMD4<Float>; var b: SIMD4<Float>; var c: SIMD4<Float> }
                var p = AdjustParams(
                    a: SIMD4(node.opacity * opacityMul, Float(adj.kind.rawValue), node.resolvedMask != nil ? 1 : 0, 0),
                    b: adj.kind == .hueSaturation ? SIMD4(adj.hue, adj.saturation, adj.lightness, 0)
                                                  : SIMD4(adj.inBlack, adj.inWhite, adj.gamma, 0),
                    c: SIMD4(adj.outBlack, adj.outWhite, 0, 0))
                e.setRenderPipelineState(adjustPipeline)
                e.setFragmentTexture(node.resolvedMask?.gpuTexture() ?? white, index: 1)
                e.setFragmentBytes(&p, length: MemoryLayout<AdjustParams>.stride, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.setRenderPipelineState(blendPipeline)
            } else if node.enabledChannels.contains(channel) {
                let stroke = strokes[node.id]
                let image = node.displayImage(channel)
                let mode: BlendMode = cb.mode == .passthrough ? .normal : cb.mode
                let applies = preview?.channel.map { $0 == channel } ?? (node.overrides[channel] == nil)
                let textured = node.sources.isEmpty || node.sources[channel] != nil
                // A channel the layer's graph changes comes from the graph, which gets the mapped picture.
                let own = image != nil && image === node.images[channel] && stroke?.channels[channel] == nil
                let live = preview?.layer == node.id && applies && textured && own ? preview : nil
                let input = live == nil ? image : (node.sources[channel] ?? node.mappingSource?[channel] ?? image)
                guard let texture = stroke?.channels[channel] ?? input?.gpuTexture() else { continue }
                draw(enc, layer: texture, mask: stroke?.mask ?? node.resolvedMask?.gpuTexture(), outerMask: outerMask,
                     opacity: opacity, blend: mode, premultiplied: false, channel: channel, adjustsStack: node.adjustsStack, preview: live,
                     width: target.width, height: target.height)
            }
        }
    }

    // MARK: - Node layer inputs

    private struct InputKey: Hashable {
        let layer: UUID
        let channel: Channel
        let below: Bool
    }

    /// One target per (layer, channel, kind), so several inputs encoded into one command
    /// buffer don't overwrite each other.
    private var inputTargets: [InputKey: MTLTexture] = [:]
    /// Most node-input targets kept (each can be 2048² half-float).
    static let inputTargetLimit = 16

    /// Memory warning: the targets are remade on next use.
    func releaseInputTargets() {
        inputTargets.removeAll()
    }

    private func inputTarget(_ key: InputKey, width: Int, height: Int) -> MTLTexture {
        if let t = inputTargets[key], t.width == width, t.height == height { return t }
        if inputTargets.count >= Self.inputTargetLimit { inputTargets.removeAll() }
        let t = Self.makeTarget(width: width, height: height)
        inputTargets[key] = t
        return t
    }

    /// A group's own combined result for one channel (its children composited, before the
    /// group's mask, opacity and blend), premultiplied rgba16Float, encoded into `commands`.
    func composeLayer(_ group: LayerNode, channel: Channel, width: Int, height: Int,
                      commands: MTLCommandBuffer) -> MTLTexture {
        let target = inputTarget(InputKey(layer: group.id, channel: channel, below: false),
                                 width: width, height: height)
        compose(group.children, channel: channel, into: target, depth: 0, commands)
        return target
    }

    /// The layers beneath `layerID` within its parent, composited the way the parent would
    /// (premultiplied rgba16Float), encoded into `commands`.
    func composeBelow(_ layerID: UUID, in material: PaintMaterial, channel: Channel,
                      commands: MTLCommandBuffer) -> MTLTexture {
        let target = inputTarget(InputKey(layer: layerID, channel: channel, below: true),
                                 width: material.width, height: material.height)
        var below: [LayerNode] = []
        if let loc = material.layers.location(of: layerID) {
            below = Array(material.layers.siblings(parent: loc.parent).dropFirst(loc.index + 1))
        }
        compose(below, channel: channel, into: target, depth: 0, commands)
        return target
    }

    // MARK: - CPU mirror (eyedropper)

    /// Premultiplied RGBA (0...1) of a channel's composite at one texel.
    static func cpuSample(_ nodes: [LayerNode], _ channel: Channel, _ x: Int, _ y: Int) -> SIMD4<Float> {
        var dst = SIMD4<Float>(repeating: 0)
        cpuComposite(nodes, channel, x, y, into: &dst, opacityMul: 1, depth: 0)
        return dst
    }

    private static func maskValue(_ node: LayerNode, _ x: Int, _ y: Int) -> Float {
        guard let mask = node.resolvedMask, mask.contains(x, y) else { return 1 }
        return Float(mask.get(x, y).x) / 255
    }

    private static func cpuComposite(_ nodes: [LayerNode], _ channel: Channel, _ x: Int, _ y: Int,
                                     into dst: inout SIMD4<Float>, opacityMul: Float, depth: Int) {
        guard depth < 16 else { return }
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            let cb = node.blend(for: channel)
            let m = maskValue(node, x, y)
            if let adj = node.adjustment {
                guard node.enabledChannels.contains(channel), channel != .normal, dst.w > 0 else { continue }
                let c = SIMD3<Float>(dst.x, dst.y, dst.z) / dst.w
                let r = adj.apply(c)
                let k: Float = node.opacity * m * opacityMul
                let mixed = c + (r - c) * k
                dst = SIMD4(mixed * dst.w, dst.w)
                continue
            }
            let opacity: Float = node.opacity * cb.opacity * opacityMul * m
            guard opacity > 0 else { continue }
            if node.isGroup {
                guard node.enabledChannels.contains(channel), node.children.usesChannel(channel) else { continue }
                if cb.mode == .passthrough {
                    cpuComposite(node.children, channel, x, y, into: &dst, opacityMul: opacity, depth: depth + 1)
                    continue
                }
                var inner = SIMD4<Float>(repeating: 0)
                cpuComposite(node.children, channel, x, y, into: &inner, opacityMul: 1, depth: depth + 1)
                dst = blendPixel(dst: dst, src: inner, srcPremultiplied: true, opacity: opacity, mode: cb.mode,
                                 isColor: channel.isColor, normals: channel == .normal)
            } else if node.enabledChannels.contains(channel), let image = node.displayImage(channel), image.contains(x, y) {
                let c = image.get(x, y)
                let src = SIMD4<Float>(Float(c.x), Float(c.y), Float(c.z), Float(c.w)) / 255
                let mode: BlendMode = cb.mode == .passthrough ? .normal : cb.mode
                dst = blendPixel(dst: dst, src: src, srcPremultiplied: false, opacity: opacity, mode: mode,
                                 isColor: channel.isColor, adjustsStack: node.adjustsStack, normals: channel == .normal)
            }
        }
    }

    static func blendPixel(dst: SIMD4<Float>, src: SIMD4<Float>, srcPremultiplied: Bool,
                           opacity k: Float, mode: BlendMode, isColor: Bool, adjustsStack: Bool = false,
                           normals: Bool = false) -> SIMD4<Float> {
        let sa = src.w
        var cs = SIMD3<Float>(src.x, src.y, src.z)
        if srcPremultiplied { cs = sa > 0 ? cs / sa : .zero }
        if mode == .replace && !adjustsStack {
            let cov: Float = (sa > 0 ? 1 : 0) * k
            let target = SIMD4<Float>(cs * sa, sa)
            return dst + (target - dst) * cov
        }
        let a = sa * k
        let ab = dst.w
        let dr = SIMD3<Float>(dst.x, dst.y, dst.z)
        if normals {
            return adjustsStack ? SIMD4<Float>(dr + (cs * ab - dr) * a, ab) : NormalMath.layered(dst, cs, a)
        }
        let cb = ab > 0 ? dr / ab : SIMD3<Float>.zero
        let b = BlendMath.blend(cb, cs, mode, isColor: isColor)
        if adjustsStack {
            let adjusted = mode == .replace ? cs : b
            return SIMD4<Float>(dr + (adjusted * ab - dr) * a, ab)
        }
        let t1: SIMD3<Float> = a * (1 - ab) * cs
        let t2: SIMD3<Float> = a * ab * b
        let t3: SIMD3<Float> = (1 - a) * dr
        return SIMD4<Float>(t1 + t2 + t3, a + ab * (1 - a))
    }
}
