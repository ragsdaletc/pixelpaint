import MetalKit
import simd

/// The post process. The model is drawn to a picture first, and the graph's code turns that into what's on screen.
/// What the app draws over the model comes after it, so it stays as it is.
extension ViewportView {
    /// What to draw the picture with: the whole graph, or one of its nodes in the workspace's preview.
    struct Effect {
        let shader: ReadyShader
        let pipeline: MTLRenderPipelineState
        var pick: SIMD4<Int32>?
    }

    /// The workspace's preview, while it's the post process that's open.
    private var previewsPost: Bool { isPreview && editor == nil && doc.editingPost }

    /// The post process, where this view shows it. Views that show one step of the work leave it out.
    func postEffect(override: MTLTexture?) -> Effect? {
        guard doc.display3D == .material, doc.viewMode == .lit, override == nil, editor?.uvEditor?.inspection != .checker,
              !isPreview || editor != nil || doc.editingPost else { return nil }
        let own = doc.shaders.post.update()
        if previewsPost, let inspect = doc.nodeInspect, let node = doc.shaders.nodes.shownPost(inspect),
           let pipeline = node.shader.build[.postNode] {
            return Effect(shader: node.shader, pipeline: pipeline, pick: node.pick)
        }
        guard let own, let pipeline = own.build[.post] else { return nil }
        return Effect(shader: own, pipeline: pipeline)
    }

    /// Draws the picture a post process starts from. The workspace's nodes show it too, also when nothing is connected.
    func encodeScene(_ commands: MTLCommandBuffer, _ target: MTLTexture, for effect: Effect?) -> ScenePicture? {
        guard effect != nil || previewsPost && doc.display3D == .material && doc.viewMode == .lit else {
            scenePicture = nil
            return nil
        }
        let normals = doc.shaders.keepsNormals
        if scenePicture?.fits(width: target.width, height: target.height, normals: normals, samples: sampleCount) != true {
            scenePicture = ScenePicture(width: target.width, height: target.height, normals: normals, samples: sampleCount)
        }
        scenePicture?.lens = ScenePicture.lens(projection())
        guard let picture = scenePicture else { return nil }
        let pass = Self.pass(picture.samples?.color ?? picture.color, picture.samples?.depth ?? picture.depth, clearColor)
        if picture.samples != nil {
            pass.colorAttachments[0].resolveTexture = picture.color
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.resolveTexture = picture.depth
            pass.depthAttachment.storeAction = .multisampleResolve
            pass.depthAttachment.depthResolveFilter = .sample0
        }
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if !isPreview || editor != nil { encodeBackdrop(enc) }
        encodeMesh(enc, pipeline: mainPipeline)
        encodeMesh(enc, pipeline: xrayPipeline, blended: true)
        enc.endEncoding()
        if let normal = picture.normal, let depth = picture.normalDepth,
           let enc = commands.makeRenderCommandEncoder(descriptor: Self.pass(normal, depth, MTLClearColorMake(0, 0, 0, 0))) {
            encodeMesh(enc, pipeline: normalPipeline)
            enc.endEncoding()
        }
        if previewsPost { doc.shaders.nodes.saw(picture) }
        return picture
    }

    private static func pass(_ color: MTLTexture, _ depth: MTLTexture, _ clear: MTLClearColor) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        return pass
    }

    /// Covers the view with the changed picture, and with the model's depth, so the grid still goes behind the model.
    func encodePost(_ enc: MTLRenderCommandEncoder, _ effect: Effect, _ picture: ScenePicture) {
        enc.setRenderPipelineState(effect.pipeline)
        enc.setDepthStencilState(coverDepth)
        picture.draw(enc, effect.shader, time: doc.shaders.clock.time, pick: effect.pick)
        if effect.shader.code.usesTime { showsMovement = true }
    }
}
