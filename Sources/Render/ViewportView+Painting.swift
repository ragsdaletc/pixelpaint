import MetalKit
import QuartzCore
import UIKit
import simd

extension ViewportView {
    // MARK: Apple Pencil

    func pencilBegan(_ touches: Set<UITouch>, _ event: UIEvent?) {
        if isPreview { return }
        if EndEditingOnTap.dismissIfEditing(in: window) { return }
        noteFingerDown(touches, event)
        for touch in touches where touch.type == .pencil {
            pencilSample = touch.timestamp
            presentedPreview = doc.nodes.previewSerial
            doc.lastPencilPoint = touch.overlayLocation(from: self)
            clearHover()
            if grab(touch.location(in: self)) { return }
            if doc.tool.paints, pick(at:touch.location(in:self))?.material == Submesh.unassigned {
                doc.flash("Assign a material in Model before painting this object.")
                return
            }
            if doc.tool.paints, let reason = doc.paintBlockReason() {
                doc.flash(reason)
                return
            }
            if doc.needsCloneSource {
                guard let hit = pick(at: touch.location(in: self)), let m = doc.materials[safe: hit.material] else {
                    doc.flash("Touch the place to copy from.")
                    return
                }
                let size = SIMD2(Float(m.width), Float(m.height)), t = hit.uv * size
                doc.setCloneSource(material: hit.material,
                                   texel: SIMD2(min(m.width - 1, max(0, Int(t.x.rounded(.down)))), min(m.height - 1, max(0, Int(t.y.rounded(.down))))),
                                   position: hit.position)
                return
            }
            if doc.tool == .select {
                selectColor(at: touch.location(in: self))
                return
            }
            if doc.tool == .gradient {
                beginGradient(at: touch.location(in: self))
                return
            }
            if doc.tool == .fill || doc.tool == .islandFill {
                fillTap(at: touch.location(in: self))
                return
            }
            if let kind = ShapeKind(rawValue: doc.tool.rawValue) {
                beginShape(kind, at: touch.location(in: self))
                return
            }
            if doc.tool == .triangleFill {
                strokeActive = true
                lastPoint = nil
                trianglesFilled.removeAll(keepingCapacity: true)
                triangleFillAny = false
                lastFillSample = nil
                lastFillTriangle = nil
                doc.painter.beginStroke()
                fillTriangle(at: touch.location(in: self))
                lastPoint = touch.location(in: self)
                doc.requestRedraw()
                return
            }
            strokeActive = true
            lastPoint = nil
            if doc.tool != .eyedropper {
                doc.painter.beginStroke()
                if doc.tool == .brush || doc.tool == .shade || doc.tool.retouches { doc.painter.stencilProject = makeStencilProjector() }
            }
            process(touch, event)
        }
    }

    /// A pixel and its neighbors: points on an edge can round to the wrong side of it.
    static let nearbyPixels: [SIMD2<Int>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)]

    func beginShape(_ kind: ShapeKind, at p: CGPoint) {
        guard let hit = pick(at: p) else { doc.flash("Start the shape on the model."); return }
        guard let seen = pickPos else { return }
        // One copy of what the camera sees is much quicker than asking the GPU texel by texel.
        let w = seen.width, h = seen.height
        let surface = [SIMD4<Float>](unsafeUninitializedCapacity: w * h) { buffer, count in
            seen.getBytes(buffer.baseAddress!, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            count = w * h
        }
        let vp = viewProjection(), scale = contentScaleFactor, camera = basis, flat = usesParallelProjection
        let pixel = 2 * tan(fovY * 0.5) / Float(h)
        let started = doc.painter.beginShape(on: hit, view: ShapeCamera(camera: camera, parallel: flat)) { point, slack in
            guard let q = screenPoint(point, vp) else { return false }
            let x = Int(q.x * scale), y = Int(q.y * scale)
            let depth = flat ? distance : simd_dot(point - camera.eye, camera.forward)
            let limit = max(slack, 3 * pixel * depth)
            for d in Self.nearbyPixels {
                let i = x + d.x, j = y + d.y
                guard i >= 0, j >= 0, i < w, j < h else { continue }
                let s = surface[j * w + i]
                if s.w > 0.5, simd_length(SIMD3(s.x, s.y, s.z) - point) <= limit { return true }
            }
            return false
        }
        guard started else { doc.flash("Nothing to paint there."); return }
        strokeActive = true
        shape = kind
        moveShape(to: p)
    }

    func moveShape(to p: CGPoint) {
        guard let shape else { return }
        let camera = basis, flat = usesParallelProjection, vp = viewProjection()
        let tall = tan(fovY * 0.5), wide = tall * Float(max(bounds.width, 1) / max(bounds.height, 1))
        let x = Float(p.x / max(bounds.width, 1)) * 2 - 1, y = 1 - Float(p.y / max(bounds.height, 1)) * 2
        let aside = camera.right * (x * wide) + camera.up * (y * tall)
        doc.painter.updateShape(kind: shape, origin: flat ? camera.eye + aside * distance : camera.eye,
                                ray: flat ? camera.forward : camera.forward + aside, filled: doc.shapeFilled) { point in
            screenPoint(point, vp).flatMap { bounds.contains($0) ? pick(at: $0) : nil }
        }
        // A tap when a line comes to one of the 45° directions.
        let heading = doc.painter.heading
        if let heading, heading != lineHeading { PencilFeel.tap(.snapped, in: self, at: p) }
        lineHeading = heading
        doc.requestRedraw()
    }

    /// Boxes and lassos are drawn on the texture; a color can be picked here too.
    func selectColor(at p: CGPoint) {
        guard doc.selectMethod == .color else {
            doc.flash("Draw the selection on the texture. Same color also works here.")
            return
        }
        guard let hit = pick(at: p), let m = doc.materials[safe: hit.material] else { return }
        doc.activeMaterial = hit.material
        doc.selectColor(material: hit.material, x: min(m.width - 1, Int((hit.uv.x * Float(m.width)).rounded(.down))),
                        y: min(m.height - 1, Int((hit.uv.y * Float(m.height)).rounded(.down))))
    }

    /// Shows where the clone brush copies from.
    func refreshCloneMark() {
        guard gradientDrag == nil else { return }
        let source = doc.tool == .clone && editor == nil && !isPreview ? doc.painter.cloneNow ?? doc.cloneSource : nil
        let place = source.flatMap { s -> SIMD3<Float>? in
            if let p = s.position { return p }
            guard doc.materials.indices.contains(s.material) else { return nil }
            let pm = doc.positionMap(for: s.material)
            guard s.texel.x >= 0, s.texel.y >= 0, s.texel.x < pm.width, s.texel.y < pm.height else { return nil }
            let i = s.texel.y * pm.width + s.texel.x
            return pm.covered[i] ? pm.positions[i] : nil
        }
        dragLine.show(place.flatMap { screenPoint($0, viewProjection()) }.map(DragLine.target), in: self)
    }

    // MARK: Gradient

    /// Where a point on the model is across the screen, in the model's own units.
    private static func across(_ p: SIMD3<Float>, _ camera: CameraBasis) -> SIMD2<Float> {
        SIMD2(simd_dot(p, camera.right), -simd_dot(p, camera.up))
    }

    func beginGradient(at p: CGPoint) {
        guard let hit = pick(at: p) else { doc.flash("Start the gradient on the model."); return }
        let camera = basis
        guard doc.painter.beginGradient(on: hit, plane: { Self.across($0, camera) }) else {
            doc.flash("Nothing to fill there.")
            return
        }
        strokeActive = true
        gradientDrag = (p, p, hit.position, camera)
        doc.requestRedraw()
    }

    func moveGradient(to p: CGPoint) {
        guard var drag = gradientDrag else { return }
        drag.end = p
        gradientDrag = drag
        dragLine.show(DragLine.path(from: drag.start, to: p), in: self)
        // The Pencil's place on a sheet that faces the camera and goes through the start.
        let tall = tan(fovY * 0.5), wide = tall * Float(max(bounds.width, 1) / max(bounds.height, 1))
        let camera = drag.camera
        let depth = usesParallelProjection ? distance : simd_dot(drag.position - camera.eye, camera.forward)
        let right = Float((p.x - drag.start.x) / max(bounds.width, 1)) * 2 * wide * depth
        let down = Float((p.y - drag.start.y) / max(bounds.height, 1)) * 2 * tall * depth
        let from = Self.across(drag.position, camera)
        doc.painter.updateGradient(from: from, to: from + SIMD2(right, down))
        doc.requestRedraw()
    }

    func fillTap(at p: CGPoint) {
        guard let hit = pick(at: p), hit.material < doc.materials.count else { return }
        let m = doc.materials[hit.material]
        let x = min(m.width - 1, Int((hit.uv.x * Float(m.width)).rounded(.down)))
        let y = min(m.height - 1, Int((hit.uv.y * Float(m.height)).rounded(.down)))
        doc.painter.beginStroke()
        let ok = doc.tool == .islandFill
            ? doc.painter.fillIsland(material: hit.material, x: x, y: y, hit: hit)
            : doc.painter.fill(material: hit.material, x: x, y: y, hit: hit)
        doc.painter.endStroke()
        if !ok { doc.flash("Nothing to fill there.") }
        doc.requestRedraw()
    }

    func pencilMoved(_ touches: Set<UITouch>, _ event: UIEvent?) {
        if holding != nil {
            if let pencil = touches.first(where: { $0.type == .pencil }) { dragHeld(to: pencil.location(in: self)) }
            return
        }
        for touch in touches where touch.type == .pencil && strokeActive {
            pencilSample = touch.timestamp
            if gradientDrag != nil {
                moveGradient(to: touch.location(in: self))
                continue
            }
            if shape != nil {
                moveShape(to: touch.location(in: self))
                continue
            }
            if doc.tool == .triangleFill {
                let samples = event?.coalescedTouches(for: touch) ?? [touch]
                for sample in samples { fillTriangleSegment(to: sample.location(in: self)) }
                doc.requestRedraw()
                continue
            }
            process(touch, event)
        }
    }

    /// Fills the triangle under a point unless this stroke already filled it.
    func fillTriangle(at p: CGPoint) {
        guard let hit = pick(at: p), hit.material < doc.materials.count else { return }
        if let last = lastFillSample, last.material == hit.material, last.uv == hit.uv { return }
        lastFillSample = (hit.material, hit.uv)
        let preferred = lastFillTriangle.flatMap { $0.material == hit.material ? $0.triangle : nil }
        guard let t = TriangleFill.triangle(in: doc.paintMesh, material: hit.material, uv: hit.uv,
                                            position: hit.position, preferring: preferred) else { return }
        lastFillTriangle = (hit.material, t)
        guard trianglesFilled[hit.material, default: []].insert(t).inserted else { return }
        if doc.painter.fillTriangles(material: hit.material, [t]) { triangleFillAny = true }
    }

    /// Samples every screen pixel from the last point to `p`, so fast strokes skip no triangles.
    func fillTriangleSegment(to p: CGPoint) {
        let from = lastPoint ?? p
        let dist = hypot(p.x - from.x, p.y - from.y) * contentScaleFactor
        let steps = max(1, Int(dist.rounded(.up)))
        for k in 1...steps {
            let f = CGFloat(k) / CGFloat(steps)
            fillTriangle(at: CGPoint(x: from.x + (p.x - from.x) * f, y: from.y + (p.y - from.y) * f))
        }
        lastPoint = p
    }

    /// Remembers where a lone finger went down; a second finger means no hold point.
    func noteFingerDown(_ touches: Set<UITouch>, _ event: UIEvent?) {
        guard let finger = touches.first(where: { $0.type == .direct }) else { return }
        let down = event?.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? 1
        fingerDown = down == 1 ? finger.overlayLocation(from: self) : nil
    }

    func pencilEnded(_ touches: Set<UITouch>, _ event: UIEvent?) {
        if holding != nil {
            if touches.contains(where: { $0.type == .pencil }) { releaseHeld(cancelled: false) }
            return
        }
        if strokeActive, doc.dynamics.stabilization > 0, doc.tool == .brush || doc.tool == .eraser,
           let pencil = touches.first(where: { $0.type == .pencil }) {
            process(pencil, nil, ending: true)
        }
        finishStroke(touches)
    }

    func pencilCancelled(_ touches: Set<UITouch>) {
        if holding != nil {
            if touches.contains(where: { $0.type == .pencil }) { releaseHeld(cancelled: true) }
            return
        }
        finishStroke(touches)
    }

    func finishStroke(_ touches: Set<UITouch>) {
        guard strokeActive, touches.contains(where: { $0.type == .pencil }) else { return }
        strokeActive = false
        lastPoint = nil
        if let drag = gradientDrag {
            gradientDrag = nil
            dragLine.show(nil, in: self)
            doc.painter.endGradient(keep: hypot(drag.end.x - drag.start.x, drag.end.y - drag.start.y) > 6)
            doc.requestRedraw()
            return
        }
        if shape != nil {
            shape = nil
            doc.painter.endStroke()
            doc.requestRedraw()
            return
        }
        if doc.tool == .triangleFill {
            doc.painter.endStroke()
            if !triangleFillAny { doc.flash("Nothing to fill there.") }
            doc.requestRedraw()
            return
        }
        if doc.tool == .eyedropper {
            doc.noteRecentColor()
            doc.tool = .brush
        } else {
            doc.painter.endStroke()
        }
    }

    func process(_ touch: UITouch, _ event: UIEvent?, ending: Bool = false) {
        let started = CACurrentMediaTime()
        defer { Timing.add("Brush", CACurrentMediaTime() - started) }
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        let cam = basis
        func stamp(_ hit: PickHit, _ pressure: Float) {
            doc.painter.stampWorld(hit: hit, pressure: pressure, camera: cam) { position in
                guard let projected = self.screenPoint(position, self.viewProjection()),
                      self.bounds.contains(projected) else { return nil }
                return self.pick(at: projected)
            }
        }
        var last: (hit: PickHit, pressure: Float)?
        for sample in samples {
            let location = sample.location(in: self)
            let active = doc.tool == .brush || doc.tool == .eraser
            let point = doc.painter.sampler.smooth(SIMD2(Float(location.x), Float(location.y)),
                amount: active ? doc.dynamics.stabilization : 0, ending: ending)
            let p = active && doc.dynamics.stabilization > 0 ? CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)) : location
            if #available(iOS 17.5, *), doc.barrelRoll, doc.brushShape == .square {
                doc.painter.brushRotation = Float(sample.rollAngle)
            } else {
                doc.painter.brushRotation = 0
            }
            let force: Float = sample.maximumPossibleForce > 0
                ? Float(sample.force / sample.maximumPossibleForce) : 1
            let pressure = ending ? doc.painter.sampler.pressure : force
            doc.painter.sampler.pressure = pressure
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
                    guard doc.materials.indices.contains(hit.material) else { continue }
                    last = (hit, pressure)
                    if doc.painter.spaced(hit.position, pressure: pressure,
                                          unit: doc.positionMap(for: hit.material).texelWorldSize) {
                        stamp(hit, pressure)
                    }
                }
            }
            lastPoint = p
        }
        // End right under the Pencil, even if that's less than a full step from the last stamp.
        if let last, doc.painter.takeOwedStamp() { stamp(last.hit, last.pressure) }
        doc.requestRedraw()
    }
}

// MARK: - Apple Pencil double-tap and squeeze

extension ViewportView: UIPencilInteractionDelegate {
    func tapPreference() -> PencilTapPreference {
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser: return .switchEraser
        case .switchPrevious: return .switchPrevious
        case .showColorPalette: return .showColor
        case .showInkAttributes: return .showInk
        default: return .ignore
        }
    }

    func handleTap() {
        guard editor == nil, doc.editingNodeLayer == nil else { return }
        switch PencilActions.resolveTap(tapPreference(), current: doc.tool, previous: doc.previousTool) {
        case .setTool(let t): doc.tool = t
        case .openColor: doc.openPanel(.color, at: doc.lastPencilPoint)
        case .openBrush: doc.openPanel(.brush, at: doc.lastPencilPoint)
        case .none: break
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        handleTap()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        handleTap()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard doc.editingNodeLayer == nil, !strokeActive, editor?.busy != true,
              editor?.drawing == nil, editor?.uvEditor?.processing != true else { return }
        // This interaction lives on the 3D view even when the Pencil is over the UV view or
        // the 3D view is collapsed, so only trust the hover pose when it is over this view.
        var hover: CGPoint?
        var owner = CGRect.zero
        if let view = interaction.view {
            owner = view.overlaySpace.map { view.convert(view.bounds, to: $0) } ?? view.bounds
            if let pose = squeeze.hoverPose { hover = view.overlayPoint(pose.location) }
        }
        let point = RadialLayout.squeezePoint(hover:hover,ownerFrame:owner,lastPencil:doc.lastPencilPoint)
        // Over the other pane, the overlay's own hover is newer than the
        // last point recorded by the underlying (now covered) canvas.
        let localPose = hover.flatMap { owner.contains($0) ? $0 : nil }
        doc.ringInput.squeeze(squeeze,location:localPose,fallback:point,
                              isOpen:doc.radialAt != nil,dismiss:doc.closeRadial) { doc.openRadial(at:$0) }
    }
}
