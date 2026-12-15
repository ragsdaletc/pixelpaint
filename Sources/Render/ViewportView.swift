import MetalKit
import UIKit
import simd

struct FrameUniforms {
    var viewProj: simd_float4x4
    var cameraPos: SIMD4<Float>
    var lightDir: SIMD4<Float>
    var params: SIMD4<Float>
}

struct MaterialUniforms {
    var baseFill: SIMD4<Float>
    var emissiveFill: SIMD4<Float>
    var scalars: SIMD4<Float> // roughness, metallic, opacity, ao fills
    var params: SIMD4<Float>  // height fill, normal strength, emissive strength, material index
    var view: SIMD4<Float>    // view mode, alpha cutoff, -, -

    init(material m: PaintMaterial, index: Int, viewMode: ViewMode) {
        baseFill = m.fillValue(.baseColor)
        emissiveFill = m.fillValue(.emissive)
        scalars = SIMD4(m.fillValue(.roughness).x, m.fillValue(.metallic).x,
                        m.fillValue(.opacity).x, m.fillValue(.ao).x)
        params = SIMD4(m.fillValue(.height).x, m.normalStrength, m.emissiveStrength, Float(index))
        view = SIMD4(Float(viewMode.rawValue), 0.5, 0, 0)
    }
}

/// 3D view: PBR preview, finger camera (orbit / pan / pinch), Apple Pencil painting.
final class ViewportView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    private let doc: PaintDocument
    private let mainPipeline: MTLRenderPipelineState
    private let pickPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    // Orbit camera
    private var target = SIMD3<Float>(repeating: 0)
    private var distance: Float = 3
    private var yaw: Float = 0.7
    private var pitch: Float = 0.45
    private let fovY: Float = 45 * .pi / 180

    // Picking buffers, re-rendered when the camera or mesh changes.
    private var pickUV: MTLTexture?
    private var pickPos: MTLTexture?
    private var pickDepth: MTLTexture?
    private var pickValid = false

    private var seenMeshRevision = -1
    private var seenFrameRequest = -1
    private var strokeActive = false
    private var lastPoint: CGPoint?

    init(doc: PaintDocument) {
        self.doc = doc
        let gpu = GPU.shared
        mainPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_fragment",
                                        colorFormats: [.bgra8Unorm], depth: .depth32Float)
        pickPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "pick_fragment",
                                        colorFormats: [.rgba32Float, .rgba32Float], depth: .depth32Float)
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less
        dd.isDepthWriteEnabled = true
        guard let ds = gpu.device.makeDepthStencilState(descriptor: dd) else {
            fatalError("Depth state creation failed")
        }
        depthState = ds
        super.init(frame: .zero, device: gpu.device)

        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        clearColor = MTLClearColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1)
        isMultipleTouchEnabled = true
        enableSetNeedsDisplay = true
        isPaused = true
        delegate = self
        doc.register(self)

        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let orbit = UIPanGestureRecognizer(target: self, action: #selector(handleOrbit(_:)))
        orbit.maximumNumberOfTouches = 1
        orbit.allowedTouchTypes = fingers
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.allowedTouchTypes = fingers
        pan.delegate = self
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = fingers
        pinch.delegate = self
        addGestureRecognizer(orbit)
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)

        let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = fingers
        undoTap.delegate = self
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = fingers
        redoTap.delegate = self
        addGestureRecognizer(undoTap)
        addGestureRecognizer(redoTap)
    }

    @objc private func handleUndoTap() { doc.performUndo() }
    @objc private func handleRedoTap() { doc.performRedo() }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Camera

    private var eye: SIMD3<Float> {
        target + distance * SIMD3<Float>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
    }

    private var basis: CameraBasis {
        let e = eye
        let f = simd_normalize(target - e)
        let r = simd_normalize(simd_cross(f, SIMD3<Float>(0, 1, 0)))
        let u = simd_cross(r, f)
        return CameraBasis(eye: e, right: r, up: u, forward: f)
    }

    private func viewProjection() -> simd_float4x4 {
        let w = Float(max(drawableSize.width, 1)), h = Float(max(drawableSize.height, 1))
        let proj = perspective(fovY: fovY, aspect: w / h, near: distance * 0.01, far: distance * 100)
        return proj * lookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
    }

    private func frameModel() {
        let b = doc.mesh.bounds()
        target = (b.min + b.max) * 0.5
        let radius = max(simd_length(b.max - b.min) * 0.5, 1e-3)
        distance = radius / sin(fovY * 0.5) * 1.1
        cameraChanged()
    }

    private func cameraChanged() {
        pickValid = false
        setNeedsDisplay()
    }

    @objc private func handleOrbit(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        yaw -= Float(t.x) * 0.008
        pitch = min(1.5, max(-1.5, pitch + Float(t.y) * 0.008))
        g.setTranslation(.zero, in: self)
        cameraChanged()
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        let worldPerPoint = 2 * distance * tan(fovY * 0.5) / Float(max(bounds.height, 1))
        let b = basis
        target -= b.right * Float(t.x) * worldPerPoint
        target += b.up * Float(t.y) * worldPerPoint
        g.setTranslation(.zero, in: self)
        cameraChanged()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        distance = max(1e-3, distance / Float(max(g.scale, 0.01)))
        g.scale = 1
        cameraChanged()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: Rendering

    private func encodeMesh(_ enc: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState) {
        guard let vb = doc.vertexBuffer, let ib = doc.indexBuffer else { return }
        let light = simd_normalize(SIMD3<Float>(0.45, 0.8, 0.4))
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: SIMD4(light, 0), params: .zero)
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        for sub in doc.mesh.submeshes where sub.indexCount > 0 && sub.materialIndex < doc.materials.count {
            let m = doc.materials[sub.materialIndex]
            var mu = MaterialUniforms(material: m, index: sub.materialIndex, viewMode: doc.viewMode)
            enc.setFragmentBytes(&mu, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
            let comp = Compositor.shared
            let order: [Channel] = [.baseColor, .roughness, .metallic, .opacity]
            for (i, ch) in order.enumerated() {
                enc.setFragmentTexture(m.existingComposite(ch) ?? comp.transparent, index: i)
            }
            enc.setFragmentTexture(m.normalTexture ?? comp.flatNormal, index: 4)
            enc.setFragmentTexture(m.existingComposite(.emissive) ?? comp.transparent, index: 5)
            enc.setFragmentTexture(m.existingComposite(.ao) ?? comp.transparent, index: 6)
            enc.setFragmentTexture(m.existingComposite(.height) ?? comp.transparent, index: 7)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sub.indexCount, indexType: .uint32,
                                      indexBuffer: ib, indexBufferOffset: sub.indexStart * 4)
        }
    }

    func draw(in view: MTKView) {
        if doc.meshRevision != seenMeshRevision || doc.frameRequest != seenFrameRequest {
            seenMeshRevision = doc.meshRevision
            seenFrameRequest = doc.frameRequest
            frameModel()
        }
        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        doc.prepareFrame(commands)
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encodeMesh(enc, pipeline: mainPipeline)
        enc.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        pickValid = false
        setNeedsDisplay()
    }

    // MARK: Picking

    private func makeTarget(_ format: MTLPixelFormat, _ w: Int, _ h: Int, shared: Bool) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = shared ? .shared : .private
        return GPU.shared.device.makeTexture(descriptor: desc)
    }

    private func ensurePickBuffers() {
        if pickValid { return }
        let w = Int(drawableSize.width), h = Int(drawableSize.height)
        guard w > 0, h > 0 else { return }
        if pickUV?.width != w || pickUV?.height != h {
            pickUV = makeTarget(.rgba32Float, w, h, shared: true)
            pickPos = makeTarget(.rgba32Float, w, h, shared: true)
            pickDepth = makeTarget(.depth32Float, w, h, shared: false)
        }
        guard let a = pickUV, let b = pickPos, let depth = pickDepth,
              let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        for (i, tex) in [a, b].enumerated() {
            pass.colorAttachments[i].texture = tex
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[i].storeAction = .store
        }
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encodeMesh(enc, pipeline: pickPipeline)
        enc.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        pickValid = true
    }

    private func pick(at point: CGPoint) -> PickHit? {
        ensurePickBuffers()
        guard pickValid, let a = pickUV, let b = pickPos else { return nil }
        let s = contentScaleFactor
        let x = Int(point.x * s), y = Int(point.y * s)
        guard x >= 0, y >= 0, x < a.width, y < a.height else { return nil }
        var uvm = SIMD4<Float>(repeating: 0)
        var wp = SIMD4<Float>(repeating: 0)
        let region = MTLRegionMake2D(x, y, 1, 1)
        a.getBytes(&uvm, bytesPerRow: 16, from: region, mipmapLevel: 0)
        guard uvm.w > 0.5 else { return nil }
        b.getBytes(&wp, bytesPerRow: 16, from: region, mipmapLevel: 0)
        return PickHit(material: Int(uvm.z.rounded()), uv: SIMD2(uvm.x, uvm.y), position: SIMD3(wp.x, wp.y, wp.z))
    }

    // MARK: Apple Pencil

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where touch.type == .pencil {
            if doc.tool != .eyedropper, let reason = doc.paintBlockReason() {
                doc.flash(reason)
                return
            }
            strokeActive = true
            lastPoint = nil
            if doc.tool != .eyedropper { doc.painter.beginStroke() }
            process(touch, event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where touch.type == .pencil && strokeActive {
            process(touch, event)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishStroke(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishStroke(touches)
    }

    private func finishStroke(_ touches: Set<UITouch>) {
        guard strokeActive, touches.contains(where: { $0.type == .pencil }) else { return }
        strokeActive = false
        lastPoint = nil
        if doc.tool == .eyedropper {
            doc.tool = .brush
        } else {
            doc.painter.endStroke()
        }
    }

    private func process(_ touch: UITouch, _ event: UIEvent?) {
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        let cam = basis
        for sample in samples {
            let p = sample.location(in: self)
            let pressure: Float = sample.maximumPossibleForce > 0
                ? Float(sample.force / sample.maximumPossibleForce) : 1
            if doc.tool == .eyedropper {
                if let hit = pick(at: p), hit.material < doc.materials.count {
                    let m = doc.materials[hit.material]
                    doc.sampleColor(material: hit.material,
                                    x: Int((hit.uv.x * Float(m.width)).rounded(.down)),
                                    y: Int((hit.uv.y * Float(m.height)).rounded(.down)))
                }
                continue
            }
            // Fill in between samples, one screen pixel at a time, so fast strokes have no gaps.
            let from = lastPoint ?? p
            let dist = hypot(p.x - from.x, p.y - from.y) * contentScaleFactor
            let steps = max(1, Int(dist.rounded(.up)))
            for k in 1...steps {
                let f = CGFloat(k) / CGFloat(steps)
                let q = CGPoint(x: from.x + (p.x - from.x) * f, y: from.y + (p.y - from.y) * f)
                if let hit = pick(at: q) {
                    doc.painter.stampWorld(hit: hit, pressure: pressure, camera: cam)
                }
            }
            lastPoint = p
        }
        doc.requestRedraw()
    }
}
