import Metal
import simd

/// Combines a material's layer tree into one premultiplied texture per channel on the GPU,
/// then builds the normal map from height and the painted normals. Groups are composited into a temporary texture
/// first, then blended as one layer. `cpuSample` mirrors the shader math for the eyedropper.
final class Compositor {
    static let shared = Compositor()

    /// What draws into one kind of target.
    private struct Stages {
        let blend, adjust, clear: MTLRenderPipelineState
    }

    /// A texture to mix layers into, and the same one for reading it.
    struct Target {
        let render: MTLTexture
        let read: MTLTexture
        var isGray: Bool { [.rg16Float, .rg16Unorm].contains(render.pixelFormat) }

        init(_ texture: MTLTexture, read: MTLTexture? = nil) {
            render = texture
            self.read = read ?? texture
        }

        /// A gray one only holds one value and its alpha, and reads as if it had all four.
        /// `deep`: even steps of 16 bits. Half floats only have about 11 of them close to 1. What's mixed of normals goes
        /// below 0 where they're half clear, so those have a sign.
        static func make(width: Int, height: Int, gray: Bool, deep: Bool = false) -> Target {
            make(width: width, height: height, format: gray ? (deep ? .rg16Unorm : .rg16Float) : (deep ? .rgba16Snorm : .rgba16Float))
        }

        static func make(width: Int, height: Int, format: MTLPixelFormat) -> Target {
            let gray = format == .rg16Float || format == .rg16Unorm
            if gray {
                let two = Compositor.makeTarget(width: width, height: height, format: format)
                let swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .green)
                if let all = two.makeTextureView(pixelFormat: format, textureType: .type2D, levels: 0..<1, slices: 0..<1,
                                                 swizzle: swizzle) {
                    return Target(two, read: all)
                }
            }
            return Target(Compositor.makeTarget(width: width, height: height, format: format))
        }
    }

    /// One for each kind of target. The ones for 16 bits are made when something needs them.
    private var stages: [MTLPixelFormat: Stages] = [:]
    private var normalPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var copyPipeline: MTLComputePipelineState?
    private var temps: [Int: Target] = [:]
    /// Bound where a shader has no image to read.
    private let nothing: MTLBuffer

    /// 1x1 helpers: white (no mask), transparent (channel unused), flat normal.
    let white: MTLTexture
    let transparent: MTLTexture
    let flatNormal: MTLTexture

    private init() {
        guard let nothing = GPU.shared.device.makeBuffer(length: 256, options: .storageModeShared) else { fatalError("Out of memory") }
        self.nothing = nothing
        white = GPU.solid([255, 255, 255, 255])
        transparent = GPU.transparent
        flatNormal = GPU.flatNormal
        for format in [MTLPixelFormat.rgba16Float, .rg16Float] { _ = pipelines(format) }
        _ = normalPipeline(.rgba8Unorm)
    }

    private func pipelines(_ format: MTLPixelFormat) -> Stages {
        if let made = stages[format] { return made }
        let name = format == .rg16Float || format == .rg16Unorm ? "_gray" : ""
        func stage(_ what: String) -> MTLRenderPipelineState {
            GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "layer_\(what)\(name)_fragment", colorFormats: [format])
        }
        let made = Stages(blend: stage("blend"), adjust: stage("adjust"), clear: stage("clear"))
        stages[format] = made
        return made
    }

    private func normalPipeline(_ format: MTLPixelFormat) -> MTLRenderPipelineState {
        if let made = normalPipelines[format] { return made }
        let made = GPU.shared.makePipeline(vertex: "fullscreen_vertex", fragment: "height_to_normal_fragment", colorFormats: [format])
        normalPipelines[format] = made
        return made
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
    /// `painting`: a stroke is under way, so what a smooth material needs beside it can wait.
    func encode(_ material: PaintMaterial, _ commands: MTLCommandBuffer, surface: FinishedMaps.Surface? = nil, painting: Bool = false) {
        var dirty = material.dirtyChannels
        // Where only a part changed, only that is mixed again.
        var areas = material.paintedAreas.filter { !dirty.contains($0.key) }
        if material.mappingPreview != nil {
            dirty.formUnion(areas.keys)
            areas = [:]
        }
        for channel in Channel.allCases where dirty.contains(channel) || areas[channel] != nil {
            if material.layers.usesChannel(channel) || material.livePaint.values.contains(where: { $0.channels[channel] != nil }) {
                if material.existingComposite(channel) == nil {
                    dirty.insert(channel)
                    areas[channel] = nil
                }
                let target = material.compositeTarget(for: channel)
                compose(material.layers, channel: channel, into: target, box: areas[channel], depth: 0, commands,
                        preview: material.mappingPreview, strokes: material.livePaint)
            } else {
                material.dropComposite(channel)
                dirty.insert(channel)
                areas[channel] = nil
            }
        }
        if material.smooth {
            material.finished.encode(material.composites, changed: dirty, areas: areas, painting: painting, surface: surface,
                                     width: material.width, height: material.height,
                                     heightFill: material.fillValue(.height).x, strength: material.normalStrength, deep: material.deep, commands)
            material.normalTexture = material.finished.normal
        } else if dirty.contains(.height) || dirty.contains(.normal) {
            encodeNormals(material, commands)
        } else if let box = areas[.height]?.union(areas[.normal]) ?? areas[.normal] {
            encodeNormals(material, commands, box: box.grown(1, material.width, material.height))
        }
        material.dirtyChannels = []
        material.paintedAreas = [:]
    }

    func encodeNormals(_ material: PaintMaterial, _ commands: MTLCommandBuffer, box: PixelBox? = nil) {
        let height = material.existingComposite(.height), painted = material.existingComposite(.normal)
        guard height != nil || painted != nil else {
            material.normalTexture = nil
            return
        }
        var box = box
        let format: MTLPixelFormat = material.deep ? .rgba16Unorm : .rgba8Unorm
        if material.normalTexture?.pixelFormat != format || material.normalTexture?.width != material.width
            || material.normalTexture?.height != material.height {
            box = nil
            material.normalTexture = Self.makeTarget(width: material.width, height: material.height, format: format)
        }
        guard let target = material.normalTexture else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = box == nil ? .dontCare : .load
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let box { enc.setScissorRect(box.scissor) }
        var params = SIMD4<Float>(material.fillValue(.height).x, material.normalStrength, 0, 0)
        enc.setRenderPipelineState(normalPipeline(format))
        enc.setFragmentTexture(height ?? transparent, index: 0)
        enc.setFragmentTexture(painted ?? transparent, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    private func temp(depth: Int, like target: Target) -> Target {
        let format = target.render.pixelFormat, key = depth * 1000 + Int(format.rawValue), width = target.render.width, height = target.render.height
        if let t = temps[key], t.render.width == width, t.render.height == height { return t }
        let t = Target.make(width: width, height: height, format: format)
        temps[key] = t
        return t
    }

    /// `box`: the only part that's drawn to. What's beside it stays.
    private func beginPass(_ target: Target, clear: Bool, box: PixelBox?, _ commands: MTLCommandBuffer) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor(), stages = pipelines(target.render.pixelFormat)
        pass.colorAttachments[0].texture = target.render
        pass.colorAttachments[0].loadAction = clear && box == nil ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if let box {
            enc.setScissorRect(box.scissor)
            if clear {
                enc.setRenderPipelineState(stages.clear)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        enc.setRenderPipelineState(stages.blend)
        return enc
    }

    /// Something to draw: an image as it's painted on, or a texture that was made from several.
    private enum Source {
        case image(PixelImage)
        case texture(MTLTexture)

        /// How the shader tells them apart.
        var kind: Float { if case .image = self { return 2 } else { return 1 } }
    }

    /// `slot`: 0 for the layer, 1 for its mask and 2 for the mask of the group around it.
    private func bind(_ enc: MTLRenderCommandEncoder, _ source: Source?, slot: Int, _ info: inout [BlockStore.Layout]) {
        if case .image(let image)? = source {
            let store = image.store
            info[slot] = image.layout
            enc.setFragmentTexture(white, index: slot)
            enc.setFragmentBuffer(store.buffer, offset: 0, index: 2 + slot * 2)
            // An image with no blocks at all only has a table.
            enc.setFragmentBuffer(store.buffer, offset: store.filled == 0 ? 0 : store.tableBytes, index: 3 + slot * 2)
            return
        }
        if case .texture(let texture)? = source { enc.setFragmentTexture(texture, index: slot) }
        else { enc.setFragmentTexture(white, index: slot) }
        enc.setFragmentBuffer(nothing, offset: 0, index: 2 + slot * 2)
        enc.setFragmentBuffer(nothing, offset: 0, index: 3 + slot * 2)
    }

    /// A copy with all four values, for what can't read a target that only has two.
    func plain(_ texture: MTLTexture, _ commands: MTLCommandBuffer) -> MTLTexture? {
        if copyPipeline == nil {
            copyPipeline = GPU.shared.library.makeFunction(name: "plain_copy")
                .flatMap { try? GPU.shared.device.makeComputePipelineState(function: $0) }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat == .rg16Unorm ? .rgba16Unorm : .rgba16Float,
                                                            width: texture.width, height: texture.height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let pipe = copyPipeline, let out = GPU.shared.device.makeTexture(descriptor: desc),
              let enc = commands.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(pipe)
        enc.setTexture(texture, index: 0)
        enc.setTexture(out, index: 1)
        enc.dispatchThreadgroups(MTLSize(width: (out.width + 7) / 8, height: (out.height + 7) / 8, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
        return out
    }

    private struct BlendParams {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
        var rotation = SIMD4<Float>.zero
        var projection = ImageProjection(TextureMapping())
    }

    private func draw(_ enc: MTLRenderCommandEncoder?, layer: Source, mask: Source?, outerMask: Source?,
                      opacity: Float, blend: BlendMode, premultiplied: Bool, channel: Channel, adjustsStack: Bool = false, preview: MappingPreview? = nil,
                      width: Int = 1, height: Int = 1) {
        guard let enc = enc else { return }
        var p = BlendParams(a: SIMD4(opacity, Float(blend.rawValue), premultiplied ? 1 : 0, mask?.kind ?? 0),
                            b: SIMD4(channel == .normal ? 2 : channel.isColor ? 1 : 0, outerMask?.kind ?? 0, 0, layer.kind))
        if let preview, case .texture(let texture) = layer {
            p.b.z = preview.coordinates == nil ? 1 : 2
            p.projection = preview.projection(texture, width: width, height: height)
        }
        p.rotation.w = adjustsStack ? 1 : 0
        enc.setFragmentTexture(preview?.normals ?? white, index: 4)
        enc.setFragmentTexture(preview?.coordinates ?? white, index: 3)
        var info = [BlockStore.Layout](repeating: .none, count: 3)
        bind(enc, layer, slot: 0, &info)
        bind(enc, mask, slot: 1, &info)
        bind(enc, outerMask, slot: 2, &info)
        enc.setFragmentBytes(&info, length: MemoryLayout<BlockStore.Layout>.stride * 3, index: 1)
        enc.setFragmentBytes(&p, length: MemoryLayout<BlendParams>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func compose(_ nodes: [LayerNode], channel: Channel, into target: Target, box: PixelBox? = nil,
                         depth: Int, _ commands: MTLCommandBuffer, preview: MappingPreview? = nil, strokes: [UUID: LivePaint] = [:]) {
        var enc = beginPass(target, clear: true, box: box, commands)
        if depth < 16 {
            composeInto(&enc, nodes, channel: channel, target: target, box: box, depth: depth, commands,
                        opacityMul: 1, outerMask: nil, preview: preview, strokes: strokes)
        }
        enc?.endEncoding()
    }

    /// Draws `nodes` into the open pass on `target`. Passthrough groups recurse here with their
    /// opacity and mask applied to each child; other groups are composited separately first.
    private func composeInto(_ enc: inout MTLRenderCommandEncoder?, _ nodes: [LayerNode], channel: Channel,
                             target: Target, box: PixelBox?, depth: Int, _ commands: MTLCommandBuffer,
                             opacityMul: Float, outerMask: Source?, preview: MappingPreview? = nil, strokes: [UUID: LivePaint]) {
        for node in nodes.reversed() where node.visible && node.opacity > 0 {
            let cb = node.blend(for: channel)
            let opacity = node.opacity * cb.opacity * opacityMul
            guard opacity > 0 else { continue }
            if node.isGroup {
                guard node.enabledChannels.contains(channel), (node.children.usesChannel(channel) || !strokes.isEmpty), depth < 15 else { continue }
                if cb.mode == .passthrough {
                    // Innermost mask wins on the GPU when passthrough groups nest.
                    composeInto(&enc, node.children, channel: channel, target: target, box: box, depth: depth + 1, commands,
                                opacityMul: opacity, outerMask: node.resolvedMask.map { .image($0) } ?? outerMask, preview: preview, strokes: strokes)
                    continue
                }
                enc?.endEncoding()
                let group = temp(depth: depth + 1, like: target)
                compose(node.children, channel: channel, into: group, box: box, depth: depth + 1, commands, preview: preview, strokes: strokes)
                enc = beginPass(target, clear: false, box: box, commands)
                draw(enc, layer: .texture(group.read), mask: node.resolvedMask.map { .image($0) }, outerMask: outerMask, opacity: opacity,
                     blend: cb.mode, premultiplied: true, channel: channel)
            } else if let adj = node.adjustment {
                guard node.enabledChannels.contains(channel), channel != .normal, let e = enc else { continue }
                struct AdjustParams { var a: SIMD4<Float>; var b: SIMD4<Float>; var c: SIMD4<Float> }
                var p = AdjustParams(
                    a: SIMD4(node.opacity * opacityMul, Float(adj.kind.rawValue), node.resolvedMask != nil ? 2 : 0, 0),
                    b: adj.kind == .hueSaturation ? SIMD4(adj.hue, adj.saturation, adj.lightness, 0)
                                                  : SIMD4(adj.inBlack, adj.inWhite, adj.gamma, 0),
                    c: SIMD4(adj.outBlack, adj.outWhite, 0, 0))
                let stages = pipelines(target.render.pixelFormat)
                e.setRenderPipelineState(stages.adjust)
                var info = [BlockStore.Layout](repeating: .none, count: 3)
                bind(e, node.resolvedMask.map { .image($0) }, slot: 1, &info)
                e.setFragmentBytes(&info[1], length: MemoryLayout<BlockStore.Layout>.stride, index: 1)
                e.setFragmentBytes(&p, length: MemoryLayout<AdjustParams>.stride, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.setRenderPipelineState(stages.blend)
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
                let source: Source
                if let texture = stroke?.channels[channel] { source = .texture(texture) }
                else if let input { source = live == nil ? .image(input) : .texture(input.gpuTexture()) }
                else { continue }
                let mask: Source? = stroke?.mask.map { .texture($0) } ?? node.resolvedMask.map { .image($0) }
                draw(enc, layer: source, mask: mask, outerMask: outerMask,
                     opacity: opacity, blend: mode, premultiplied: false, channel: channel, adjustsStack: node.adjustsStack, preview: live,
                     width: target.render.width, height: target.render.height)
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
    /// Most node-input targets kept (each can be 4096² half-float).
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
        compose(group.children, channel: channel, into: Target(target), depth: 0, commands)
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
        compose(below, channel: channel, into: Target(target), depth: 0, commands)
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
                let src = image.value(x, y)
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
