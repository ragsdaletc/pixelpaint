import MetalKit
import QuartzCore
import UIKit
import simd

extension ViewportView {
    // MARK: Stencil projection

    /// World position to view point (points), or nil if behind the camera.
    func screenPoint(_ p: SIMD3<Float>, _ vp: simd_float4x4) -> CGPoint? { Self.screenPoint(p, vp, bounds.size) }

    /// The same away from the main thread.
    static func screenPoint(_ p: SIMD3<Float>, _ vp: simd_float4x4, _ size: CGSize) -> CGPoint? {
        let c = vp * SIMD4<Float>(p, 1)
        guard c.w > 1e-6 else { return nil }
        let nx = c.x / c.w, ny = c.y / c.w
        return CGPoint(x: CGFloat(nx * 0.5 + 0.5) * size.width, y: CGFloat(0.5 - ny * 0.5) * size.height)
    }

    func makeStencilProjector() -> ((SIMD3<Float>, Bool) -> SIMD4<UInt8>?)? {
        guard doc.stencilVisible, let s = doc.stencil else { return nil }
        let vp = viewProjection(), size = bounds.size
        return { p, smooth in Self.screenPoint(p, vp, size).flatMap { s.sample(at: $0, smooth: smooth) } }
    }

    func setStencilProjector() {
        doc.painter.stencilProject = makeStencilProjector()
        doc.painter.stencilWays = doc.stencilUse == .normals ? doc.stencil?.directions(basis) : nil
    }

    /// Stamps the whole stencil onto every visible, camera-facing texel under it.
    func projectWholeStencil() {
        guard let s = doc.stencil, doc.stencilVisible else { doc.flash("Add a stencil image first."); return }
        if doc.tool != .brush { doc.tool = .brush }
        if let reason = doc.paintBlockReason() { doc.flash(reason); return }
        ensurePickBuffers()
        guard pickValid, let posTex = pickPos else { return }
        let vp = viewProjection()
        let e = eye
        let scale = contentScaleFactor, size = bounds.size
        let w = posTex.width, h = posTex.height
        let seen = [SIMD4<Float>](unsafeUninitializedCapacity: w * h) { buffer, count in
            posTex.getBytes(buffer.baseAddress!, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            count = w * h
        }
        doc.painter.beginStroke()
        setStencilProjector()
        var count = 0
        for mi in doc.materials.indices {
            let pm = doc.paintMap(for: mi)
            let tolerance = pm.texelWorldSize * 3
            let texels: [(index: Int32, place: SIMD3<Float>)] = pm.collect { idx, p, n, _, out in
                if simd_length_squared(n) > 0 && simd_dot(n, e - p) <= 0 { return }
                guard let q = Self.screenPoint(p, vp, size), s.contains(q) else { return }
                // Hidden behind other geometry? Compare with what the pick buffer saw there.
                let x = Int(q.x * scale), y = Int(q.y * scale)
                guard x >= 0, y >= 0, x < w, y < h else { return }
                let wp = seen[y * w + x]
                guard wp.w > 0.5, simd_length(SIMD3(wp.x, wp.y, wp.z) - p) <= tolerance else { return }
                out.append((Int32(idx), p))
            }
            doc.painter.project(material: mi, texels)
            count += texels.count
        }
        doc.painter.endStroke()
        doc.requestRedraw()
        doc.flash(count == 0 ? "The stencil isn't over any visible part of the model." : "Stencil projected.")
    }

    // MARK: Picking

    func makeTarget(_ format: MTLPixelFormat, _ w: Int, _ h: Int, shared: Bool) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = shared ? .shared : .private
        return GPU.shared.device.makeTexture(descriptor: desc)
    }

    /// Whether what's under each pixel has to be drawn again.
    func pickIsStale() -> Bool {
        let current = result(picking: true)
        if pickGenerated != (current != nil) || pickedResult !== current {
            pickedResult = current
            pickGenerated = current != nil
            pickValid = false
        }
        let ortho = usesParallelProjection
        if pickOrtho != ortho { pickOrtho = ortho; pickValid = false }
        if pickVisibility != (doc.faceVisibility.revision) {
            pickVisibility = doc.faceVisibility.revision
            pickValid = false
        }
        if pickIsolation != doc.isolated {
            pickIsolation = doc.isolated
            pickValid = false
        }
        if geometryRevision != doc.geometryRevision {
            geometryRevision = doc.geometryRevision
            pickValid = false
        }
        // Time stands still during a stroke, and what's painted may only move the model when it ends.
        if !(strokeActive && pickValid) {
            let now = movement
            if now != pickMovement { pickMovement = now; pickValid = false }
        }
        return !pickValid
    }

    /// Finding what's under the Pencil needs a drawing of its own. It's made as soon as the camera
    /// has been still for a moment, so the first touch doesn't have to wait for it.
    func preparePicking() {
        pickWork?.cancel()
        pickWork = nil
        guard !isPreview || editor != nil, pickIsStale() else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.window != nil else { return }
            self.pickWork = nil
            if self.pickIsStale() { self.drawPickBuffers() }
        }
        pickWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func ensurePickBuffers() {
        if pickIsStale() { drawPickBuffers() }
        guard let commands = pickCommands else { return }
        if commands.status != .completed && commands.status != .error { commands.waitUntilCompleted() }
        pickCommands = nil
    }

    private func drawPickBuffers() {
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
        pickCommands = commands
        pickValid = true
    }

    func pick(at point: CGPoint) -> PickHit? {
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
        return PickHit(objectIndex: max(0, Int(wp.w)-1), material: Int(uvm.z.rounded()), uv: SIMD2(uvm.x, uvm.y), position: SIMD3(wp.x, wp.y, wp.z))
    }
}
