import MetalKit
import QuartzCore
import UIKit
import simd

struct UVUniforms {
    var originSize: SIMD4<Float> // origin.xy and size.xy of the texture, in points
    var viewSize: SIMD4<Float>
    var fill: SIMD4<Float>
}

/// 2D view of the active material's texture with its UV wireframe.
/// Fingers pan and pinch-zoom; Apple Pencil paints texels directly.
/// As the node workspace's preview (`isPreview`) it only looks, and shows an inspected
/// node's result instead of the composite.
final class UVView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    private struct FitKey: Equatable {
        var material: Int
        var width: Int
        var height: Int
        var request: Int
    }

    private let doc: PaintDocument
    let isPreview: Bool
    private let quadPipeline: MTLRenderPipelineState
    private let overridePipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let hoverPipeline: MTLRenderPipelineState
    private let selectionPipeline: MTLRenderPipelineState

    /// Top-left of the texture, in points, and points per texel.
    private var origin = CGPoint.zero
    private var scale: CGFloat = 1
    private var fitKey: FitKey?

    private var strokeActive = false
    /// What was drawn last changes by itself.
    private(set) var showsMovement = false
    private let shaderPlaces = ShaderPlaces()
    private var triangleMaterial: Int?
    private var previousTriangle: Int?
    private var filled = Set<Int>()
    private var filledAny = false

    private func paintTriangles(_ touch: UITouch, _ event: UIEvent?) {
        guard let mi = triangleMaterial, doc.materials.indices.contains(mi), activeIndex == mi else { return }
        let m = doc.materials[mi]
        let size = SIMD2(Float(m.width), Float(m.height))
        var batch: [Int] = []
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            let end = texelPoint(sample.location(in: self))
            let start = lastTexel ?? end
            let delta = end - start
            let steps = max(1, min(128, Int(ceil(max(abs(delta.x), abs(delta.y))))))
            for i in 1...steps {
                let uv = (start + delta * (Float(i) / Float(steps))) / size
                guard (0...1).contains(uv.x), (0...1).contains(uv.y) else { continue }
                previousTriangle = TriangleFill.triangle(in: doc.paintMesh, material: mi, uv: uv,
                                                         preferring: previousTriangle)
                if let t = previousTriangle, filled.insert(t).inserted { batch.append(t) }
            }
            lastTexel = end
        }
        if doc.painter.fillTriangles(material: mi, batch) {
            filledAny = true
            doc.requestRedraw()
        }
    }

    // MARK: Picking pixels and dragging a gradient

    private enum Drag {
        /// Drawing a box or a lasso, in texels.
        case outline([SIMD2<Float>])
        /// Moving the picked pixels from where they were.
        case pixels(PixelArea, from: SIMD2<Int>, by: SIMD2<Int>?)
        case gradient(from: SIMD2<Float>, to: SIMD2<Float>)
    }
    private var drag: Drag?
    private let dragLine = DragLine()

    private func screen(_ t: SIMD2<Float>) -> CGPoint {
        CGPoint(x: origin.x + CGFloat(t.x) * scale, y: origin.y + CGFloat(t.y) * scale)
    }

    /// The texels in opposite corners of the box being drawn.
    private func corners(_ points: [SIMD2<Float>]) -> (SIMD2<Int>, SIMD2<Int>) {
        func texel(_ p: SIMD2<Float>) -> SIMD2<Int> { SIMD2(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) }
        return (texel(points[0]), texel(points[points.count - 1]))
    }

    private func refreshDragLine() {
        switch drag {
        case .outline(let points):
            if doc.selectMethod == .box {
                let (a, b) = corners(points)
                let from = screen(SIMD2(Float(min(a.x, b.x)), Float(min(a.y, b.y))))
                let to = screen(SIMD2(Float(max(a.x, b.x) + 1), Float(max(a.y, b.y) + 1)))
                dragLine.show(CGPath(rect: CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y), transform: nil), in: self)
            } else {
                let line = CGMutablePath()
                line.addLines(between: points.map(screen))
                line.closeSubpath()
                dragLine.show(line, in: self)
            }
        case .gradient(let a, let b): dragLine.show(DragLine.path(from: screen(a), to: screen(b)), in: self)
        case .pixels: dragLine.show(nil, in: self)
        case nil:
            let source = doc.tool == .clone && !isPreview ? doc.painter.cloneNow ?? doc.cloneSource : nil
            let mark = source.flatMap { s in
                s.material == activeIndex ? DragLine.target(at: screen(SIMD2(Float(s.texel.x) + 0.5, Float(s.texel.y) + 0.5))) : nil
            }
            dragLine.show(mark, in: self)
        }
    }

    private func beginSelecting(_ p: CGPoint) {
        let t = texelInt(p)
        if doc.pixelSelectionOp == .replace, let area = doc.selectedPixels, area.contains(t.x, t.y) {
            drag = .pixels(area, from: t, by: nil)
        } else if doc.selectMethod == .color {
            doc.selectColor(material: activeIndex, x: t.x, y: t.y)
            return
        } else {
            drag = .outline([texelPoint(p)])
        }
        strokeActive = true
        setNeedsDisplay()
    }

    private func beginGradient(_ p: CGPoint) {
        guard doc.painter.beginGradient(material: activeIndex, at: texelInt(p)) else {
            doc.flash(doc.gradient.island ? "No UV island there." : "Nothing to fill there.")
            return
        }
        strokeActive = true
        drag = .gradient(from: texelPoint(p), to: texelPoint(p))
        setNeedsDisplay()
    }

    private func moveDrag(_ touch: UITouch, _ event: UIEvent?) {
        let p = touch.location(in: self)
        switch drag {
        case .outline(var points):
            points.append(contentsOf: (event?.coalescedTouches(for: touch) ?? [touch]).map { texelPoint($0.location(in: self)) })
            drag = .outline(points)
        case .pixels(let area, let from, let by):
            let next = texelInt(p) &- from
            guard next != by, by != nil || next != .zero else { return }
            if by == nil {
                if let reason = doc.pixelBlockReason() {
                    doc.flash(reason)
                    drag = nil
                    strokeActive = false
                    return
                }
                doc.beginPixelMove()
            }
            drag = .pixels(area, from: from, by: next)
            doc.movePixels(to: area.moved(next))
        case .gradient(let from, _):
            let to = texelPoint(p)
            drag = .gradient(from: from, to: to)
            doc.painter.updateGradient(from: from, to: to)
            doc.requestRedraw()
        case nil: return
        }
        setNeedsDisplay()
    }

    private func endDrag(cancelled: Bool) {
        guard let ended = drag else { return }
        drag = nil
        strokeActive = false
        defer { doc.requestRedraw() }
        switch ended {
        case .pixels(_, let from, let by):
            if by != nil { doc.endPixelMove() }
            else if cancelled { return }
            else if doc.selectMethod == .color { doc.selectColor(material: activeIndex, x: from.x, y: from.y) }
            else { doc.deselectPixels() }
        case .outline(let points):
            guard !cancelled, let m = doc.materials[safe: activeIndex] else { return }
            let (a, b) = corners(points)
            // So short that it was meant as a tap: that lets go of what was picked.
            let tap = points.allSatisfy { simd_length($0 - points[0]) * Float(scale) < 8 }
            if tap, doc.pixelSelectionOp == .replace, doc.pixelSelection != nil { doc.deselectPixels(); return }
            let area = tap || doc.selectMethod == .box ? PixelArea.box(a, tap ? a : b, width: m.width, height: m.height)
                : PixelArea.inside(points, width: m.width, height: m.height)
            doc.selectPixels(area, doc.pixelSelectionOp, on: activeIndex)
        case .gradient(let from, let to):
            doc.painter.endGradient(keep: simd_length(to - from) * Float(scale) > 6)
        }
    }

    // MARK: Projection handles

    private let frameLine = CAShapeLayer(), frameDots = CAShapeLayer()
    private enum HeldFrame { case projection(ProjectionFrame), transform(TransformFrame) }
    private var frameDrag: (frame: HeldFrame, handle: ProjectionFrame.Handle, start: SIMD2<Float>)?
    /// The node preview shows the selected Transform node's handles.
    weak var nodeHandles: TransformHandles?

    private var heldFrame: HeldFrame? {
        if isPreview { return nodeHandles?.transformFrame.map { HeldFrame.transform($0) } }
        return projectionFrame.map { HeldFrame.projection($0) }
    }

    private func outline(_ held: HeldFrame) -> any SheetFrame {
        switch held {
        case .projection(let frame): return frame
        case .transform(let frame): return frame
        }
    }

    private var projectionFrame: ProjectionFrame? {
        guard !isPreview, let mapping = doc.projectionMapping, mapping.projection == .uv else { return nil }
        return ProjectionFrame(mapping: mapping)
    }

    private func uv(_ p: CGPoint) -> SIMD2<Float> {
        let m = doc.materials[activeIndex]
        return texelPoint(p) / SIMD2(Float(m.width), Float(m.height))
    }

    private func onScreen(_ uv: SIMD2<Float>) -> CGPoint {
        let m = doc.materials[activeIndex]
        return CGPoint(x: origin.x + CGFloat(uv.x) * CGFloat(m.width) * scale, y: origin.y + CGFloat(uv.y) * CGFloat(m.height) * scale)
    }

    /// The rotation handle stands off the middle of the top edge. In the small preview it's on the inside,
    /// where there's room for it.
    private func rotateDot(_ frame: any SheetFrame) -> (edge: CGPoint, dot: CGPoint) {
        let edge = onScreen(frame.point(SIMD2(0, -0.5))), middle = onScreen(frame.center)
        let dx = edge.x - middle.x, dy = edge.y - middle.y, length = max(0.001, hypot(dx, dy))
        let out: CGFloat = isPreview && length > 60 ? -30 : 30
        return (edge, CGPoint(x: edge.x + dx / length * out, y: edge.y + dy / length * out))
    }

    private func refreshFrame() {
        guard let frame = heldFrame.map(outline) else {
            if frameLine.path != nil { frameLine.path = nil; frameDots.path = nil }
            return
        }
        let corners = frame.corners.map(onScreen), middle = onScreen(frame.center), rotate = rotateDot(frame)
        let line = UIBezierPath()
        line.move(to: corners[0])
        for p in corners.dropFirst() { line.addLine(to: p) }
        line.close()
        line.move(to: rotate.edge)
        line.addLine(to: rotate.dot)
        frameLine.path = line.cgPath
        let dots = UIBezierPath()
        for p in corners { dots.append(UIBezierPath(rect: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))) }
        for p in [middle, rotate.dot] { dots.append(UIBezierPath(ovalIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))) }
        frameDots.path = dots.cgPath
    }

    /// The rotation dot, a corner, the middle or an edge. Elsewhere the Pencil works as usual.
    private func grabFrame(_ p: CGPoint) -> Bool {
        guard let held = heldFrame else { return false }
        let frame = outline(held)
        func near(_ q: CGPoint, _ reach: CGFloat) -> Bool { hypot(q.x - p.x, q.y - p.y) <= reach }
        let corners = frame.corners.map(onScreen)
        var handle: ProjectionFrame.Handle?
        if near(rotateDot(frame).dot, 22) { handle = .rotate }
        else if let i = corners.indices.filter({ near(corners[$0], 20) })
            .min(by: { hypot(corners[$0].x - p.x, corners[$0].y - p.y) < hypot(corners[$1].x - p.x, corners[$1].y - p.y) }) { handle = .corner(i) }
        else if near(onScreen(frame.center), 22) { handle = .move }
        else {
            for i in 0..<4 {
                let a = corners[i], b = corners[(i + 1) % 4], dx = b.x - a.x, dy = b.y - a.y
                let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(0.001, dx * dx + dy * dy)))
                if near(CGPoint(x: a.x + dx * t, y: a.y + dy * t), 12) { handle = .move }
            }
        }
        guard let handle else { return false }
        frameDrag = (held, handle, uv(p))
        return true
    }

    /// Where the current lone finger went down (window coordinates), so a hold opens the wheel there.
    private var fingerDown: CGPoint?
    private var lastTexel: SIMD2<Float>?
    private var lineHeading: Int?
    /// Start texel of a line/rectangle being drawn.
    private var shapeStart: SIMD2<Int>?

    init(doc: PaintDocument, preview: Bool = false) {
        self.doc = doc
        isPreview = preview
        let gpu = GPU.shared
        quadPipeline = gpu.makePipeline(vertex: "uv_quad_vertex", fragment: "uv_quad_fragment",
                                        colorFormats: [.bgra8Unorm])
        overridePipeline = gpu.makePipeline(vertex: "uv_quad_vertex", fragment: "uv_override_fragment",
                                            colorFormats: [.bgra8Unorm])
        linePipeline = gpu.makePipeline(vertex: "uv_line_vertex", fragment: "uv_line_fragment",
                                        colorFormats: [.bgra8Unorm], blending: true)
        hoverPipeline = gpu.makePipeline(vertex: "uv_quad_vertex", fragment: "hover_uv_fragment",
                                         colorFormats: [.bgra8Unorm], blending: true)
        selectionPipeline = gpu.makePipeline(vertex: "uv_quad_vertex", fragment: "selection_uv_fragment",
                                             colorFormats: [.bgra8Unorm], blending: true)
        super.init(frame: .zero, device: gpu.device)

        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 27.0 / 255, green: 27.0 / 255, blue: 29.0 / 255, alpha: 1)
        isMultipleTouchEnabled = true
        enableSetNeedsDisplay = true
        isPaused = true
        delegate = self
        doc.register(self)
        for shape in [frameLine, frameDots] {
            shape.actions = ["path": NSNull()]
            shape.strokeColor = UIColor.cyan.cgColor
            shape.lineWidth = 1.5
            layer.addSublayer(shape)
        }
        frameLine.fillColor = nil
        frameDots.fillColor = UIColor.white.cgColor

        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = fingers
        pan.delegate = self
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = fingers
        pinch.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)

        // One-finger double-tap fits the texture.
        let fitTap = UITapGestureRecognizer(target: self, action: #selector(handleFitTap(_:)))
        fitTap.numberOfTapsRequired = 2
        fitTap.numberOfTouchesRequired = 1
        fitTap.allowedTouchTypes = fingers
        addGestureRecognizer(fitTap)

        // The preview only looks: the rest belongs to the main UV view.
        if preview { return }

        let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = fingers
        undoTap.delegate = self
        undoTap.require(toFail: pinch)
        undoTap.require(toFail: pan)
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = fingers
        redoTap.delegate = self
        addGestureRecognizer(undoTap)
        addGestureRecognizer(redoTap)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        // Finger long press opens the radial menu (a still Pencil starts a stroke instead).
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowableMovement = 10
        hold.allowedTouchTypes = fingers
        addGestureRecognizer(hold)
    }

    @objc private func handleFitTap(_ g: UITapGestureRecognizer) {
        if isPreview {
            guard !doc.materials.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
            fit(doc.materials[activeIndex], gliding: true)
        } else {
            doc.requestUVFit()
        }
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            // Track the Pencil for every tool, as the 3D view does, so a squeeze over this
            // view never falls back to a point left behind in the 3D view.
            guard g.zOffset > 0, !strokeActive else { clearHover(); return }
            doc.lastPencilPoint = overlayPoint(g.location(in: self))
            guard !doc.materials.isEmpty,
                  doc.tool.hovers else { clearHover(); return }
            var roll: Float = 0
            if #available(iOS 17.5, *), doc.barrelRoll { roll = Float(g.rollAngle) }
            doc.painter.brushRotation = doc.brushShape == .square ? roll : 0
            let texels = doc.painter.previewStampUV(material: activeIndex, at: texelPoint(g.location(in: self)))
            doc.hoverPreview.set(texels) { [doc] m in
                m < doc.materials.count ? (doc.materials[m].width, doc.materials[m].height) : (0, 0)
            }
            doc.requestRedraw()
        default:
            clearHover()
        }
    }

    private func clearHover() {
        guard !doc.hoverPreview.isEmpty else { return }
        doc.hoverPreview.clear()
        doc.requestRedraw()
    }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard !strokeActive, doc.editingNodes == nil else { return }
        let point = overlayPoint(g.location(in:self))
        doc.ringInput.hold(g.state) {
            doc.openRadial(at:RadialLayout.holdPoint(touchDown:fingerDown,recognized:point,slop:g.allowableMovement+2))
        }
    }

    @objc private func handleUndoTap() { doc.performUndo() }
    @objc private func handleRedoTap() { doc.performRedo() }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Navigation

    private let glide = Glide()
    private var place: SheetPlace {
        get { SheetPlace(origin: origin, scale: scale) }
        set { (origin, scale) = (newValue.origin, newValue.scale) }
    }

    private func fit(_ m: PaintMaterial, gliding: Bool) {
        let w = CGFloat(m.width), h = CGFloat(m.height)
        let scale = min(bounds.width / w, bounds.height / h) * 0.9
        let goal = SheetPlace(origin: CGPoint(x: (bounds.width - w * scale) / 2, y: (bounds.height - h * scale) / 2), scale: scale)
        glide.stop()
        guard gliding, scale > 0 else { place = goal; return }
        let start = place
        glide.start { [weak self] t in
            self?.place = start.toward(goal, t)
            self?.setNeedsDisplay()
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        origin.x += t.x
        origin.y += t.y
        g.setTranslation(.zero, in: self)
        setNeedsDisplay()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        let loc = g.location(in: self)
        let factor = max(0.01, g.scale)
        let newScale = min(400, max(0.05, scale * factor))
        let applied = newScale / scale
        origin = CGPoint(x: loc.x - (loc.x - origin.x) * applied, y: loc.y - (loc.y - origin.y) * applied)
        scale = newScale
        g.scale = 1
        setNeedsDisplay()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Keep pinch and pan simultaneous, but a recognized hold owns the menu drag.
        !(gestureRecognizer is UILongPressGestureRecognizer || other is UILongPressGestureRecognizer)
    }

    // MARK: Rendering

    func draw(in view: MTKView) {
        let started = CACurrentMediaTime()
        defer { Timing.add("Texture view", CACurrentMediaTime() - started) }
        guard !doc.materials.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let mi = min(max(doc.activeMaterial, 0), doc.materials.count - 1)
        let m = doc.materials[mi]
        let key = FitKey(material: mi, width: m.width, height: m.height, request: doc.uvFitRequest)
        if key != fitKey {
            // Only a fit that was asked for glides; another texture is simply shown.
            fit(m, gliding: fitKey.map { $0.material == mi && $0.width == m.width && $0.height == m.height } ?? false)
            fitKey = key
        }
        refreshFrame()
        refreshDragLine()

        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        let mixing = CACurrentMediaTime()
        doc.prepareFrame(commands)
        Timing.add("Layers", CACurrentMediaTime() - mixing)
        Timing.watch("Texture view, graphics chip", commands)
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else {
            commands.commit()
            return
        }

        // Show the channel the view mode picks; the normal map is shown as-is.
        let mode = doc.viewMode
        let showRaw = mode == .normal
        let channel = mode.channel
        let comp = Compositor.shared
        let texture: MTLTexture = showRaw
            ? (m.normalTexture ?? comp.flatNormal)
            : (m.existingComposite(channel) ?? comp.transparent)
        let f = m.fillValue(channel)
        let fill = !channel.isGray ? f : SIMD4<Float>(f.x, f.x, f.x, 1)

        var u = UVUniforms(
            originSize: SIMD4(Float(origin.x), Float(origin.y),
                              Float(CGFloat(m.width) * scale), Float(CGFloat(m.height) * scale)),
            viewSize: SIMD4(Float(bounds.width), Float(bounds.height), showRaw ? 1 : 0, m.smooth ? 1 : 0),
            fill: fill)

        showsMovement = false
        if isPreview, let node = doc.nodeInspect.flatMap({ doc.shaders.nodes.shown($0) }), node.material === m {
            encodeNode(enc, node)
            commands.addCompletedHandler { [weak doc] done in
                guard done.gaveUp else { return }
                DispatchQueue.main.async { doc?.shaders.nodes.stop() }
            }
        } else if let inspect = inspectedTexture(material: mi) {
            var o = u
            o.fill = SIMD4<Float>(Float(inspect.type), 0, 0, 0)
            enc.setRenderPipelineState(overridePipeline)
            enc.setVertexBytes(&o, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentBytes(&o, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentTexture(inspect.texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else {
            enc.setRenderPipelineState(quadPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentTexture(texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if !isPreview, let preview = doc.hoverPreview.texture(for: mi) {
            enc.setRenderPipelineState(hoverPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentTexture(preview, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        let wire = doc.wireframe(for: mi)
        if doc.showUVWire, let buffer = wire.buffer, wire.count > 0 {
            enc.setRenderPipelineState(linePipeline)
            var tint = doc.uvWireRGBA
            enc.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setVertexBuffer(buffer, offset: 0, index: 1)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: wire.count)
        }

        if !isPreview, let picked = doc.selectionTexture(for: mi) {
            enc.setRenderPipelineState(selectionPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
            enc.setFragmentTexture(picked, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        enc.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// One node of a material's shader, over the whole texture. What needs the model is drawn where its UVs are.
    private func encodeNode(_ enc: MTLRenderCommandEncoder, _ node: ShaderNodePictures.Shown) {
        guard let pipeline = node.shader.build[.nodeFlat] else { return }
        let m = node.material, w = Float(bounds.width), h = Float(bounds.height), k = Float(scale)
        let place = SIMD4(Float(origin.x) / w * 2 - 1, 1 - Float(origin.y) / h * 2,
                          Float(m.width) * k / w * 2, -Float(m.height) * k / h * 2)
        let time = doc.shaders.clock.time
        if node.shader.code.usesTime {
            showsMovement = true
            doc.shaders.clock.keepGoing()
        }
        enc.setRenderPipelineState(pipeline)
        if node.isFlat {
            ShaderStage.square?.draw(enc, node.shader, m, pick: node.pick, time: time, place: place)
            return
        }
        let mesh = doc.generated?.mesh ?? doc.mesh
        guard let vb = doc.generated?.vertices ?? doc.vertexBuffer, let ib = doc.generated?.indices ?? doc.indexBuffer else { return }
        var pick = node.pick
        var frame = FrameUniforms(viewProj: matrix_identity_float4x4, cameraPos: SIMD4(doc.cameraBasis.eye, 1), lightDir: .zero, params: .zero)
        enc.setCullMode(.none)
        enc.setFrontFacing(.counterClockwise)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&pick, length: 16, index: 9)
        for (i, map) in m.maps.enumerated() { enc.setFragmentTexture(map, index: i) }
        for sub in mesh.submeshes where sub.indexCount > 0 && doc.materials[safe: sub.materialIndex] === m {
            guard let item = mesh.owner(sub).flatMap({ mesh.objects[safe: $0] }) else { continue }
            var u = shaderPlaces.uniforms(mesh, item, vb)
            u.info = SIMD4(time, -1, Float(m.width), Float(m.height))
            u.place = place
            var mu = MaterialUniforms(material: m, index: sub.materialIndex, viewMode: .lit)
            enc.setFragmentBytes(&mu, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 8)
            node.shader.bind(enc, u)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sub.indexCount, indexType: .uint32,
                                      indexBuffer: ib, indexBufferOffset: sub.indexStart * 4)
        }
    }

    /// The preview shows the inspected node when it belongs to the material on screen.
    private func inspectedTexture(material: Int) -> (texture: MTLTexture, type: Int32)? {
        if !isPreview {
            if let found = doc.bakeViewTexture(material: material) { return (found, SocketType.color.gpuIndex) }
            guard let mask = doc.maskViewTexture(material: material) else { return nil }
            return (mask, SocketType.value.gpuIndex)
        }
        guard let inspect = doc.inspectedNodeTexture(), inspect.material == material,
              (inspect.texture.device as AnyObject) === (GPU.shared.device as AnyObject) else { return nil }
        if let pin = doc.nodeInspect, doc.nodes.normalPreview(pin) { return (inspect.texture,3) }
        return (inspect.texture, inspect.type.gpuIndex)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        fitKey = nil
        setNeedsDisplay()
    }

    // MARK: Apple Pencil

    private func texelPoint(_ p: CGPoint) -> SIMD2<Float> {
        SIMD2(Float((p.x - origin.x) / scale), Float((p.y - origin.y) / scale))
    }

    private var activeIndex: Int {
        min(max(doc.activeMaterial, 0), doc.materials.count - 1)
    }

    private func texelInt(_ p: CGPoint) -> SIMD2<Int> {
        let t = texelPoint(p)
        return SIMD2(Int(t.x.rounded(.down)), Int(t.y.rounded(.down)))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        glide.stop()
        if isPreview {
            if let pencil = touches.first(where: { $0.type == .pencil }) { _ = grabFrame(pencil.location(in: self)) }
            return
        }
        if EndEditingOnTap.dismissIfEditing(in: window) { return }
        noteFingerDown(touches, event)
        for touch in touches where touch.type == .pencil {
            doc.lastPencilPoint = touch.overlayLocation(from: self)
            clearHover()
            guard !doc.materials.isEmpty else { return }
            if grabFrame(touch.location(in: self)) { return }
            if doc.tool.paints, let reason = doc.paintBlockReason() {
                doc.flash(reason)
                return
            }
            let mi = activeIndex
            let t = texelInt(touch.location(in: self))
            if doc.needsCloneSource {
                doc.setCloneSource(material: mi, texel: t)
                return
            }
            switch doc.tool {
            case .fill, .islandFill:
                doc.painter.beginStroke()
                let ok = doc.tool == .islandFill
                    ? doc.painter.fillIsland(material: mi, x: t.x, y: t.y)
                    : doc.painter.fill(material: mi, x: t.x, y: t.y)
                doc.painter.endStroke()
                if !ok { doc.flash(doc.tool == .islandFill ? "No UV island there." : "Nothing to fill there.") }
                doc.requestRedraw()
                return
            case .triangleFill:
                strokeActive = true
                triangleMaterial = mi
                filled.removeAll(keepingCapacity: true)
                previousTriangle = nil
                lastTexel = nil
                filledAny = false
                doc.painter.beginStroke()
                paintTriangles(touch, event)
                return
            case .select:
                beginSelecting(touch.location(in: self))
                return
            case .gradient:
                beginGradient(touch.location(in: self))
                return
            case .line, .rect, .ellipse, .triangle, .polygon:
                strokeActive = true
                shapeStart = t
                doc.painter.beginShape()
                doc.painter.updateShape(material: mi, kind: ShapeKind(rawValue: doc.tool.rawValue) ?? .line,
                                        from: t, to: t, filled: doc.shapeFilled)
                doc.requestRedraw()
                return
            default:
                break
            }
            strokeActive = true
            lastTexel = nil
            if doc.tool != .eyedropper { doc.painter.beginStroke() }
            process(touch, event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let drag = frameDrag {
            if let pencil = touches.first(where: { $0.type == .pencil }) {
                let to = uv(pencil.location(in: self))
                switch drag.frame {
                case .projection(let frame): doc.previewProjection(frame.dragged(drag.handle, from: drag.start, to: to))
                case .transform(let frame): nodeHandles?.moveTransform(to: frame.dragged(drag.handle, from: drag.start, to: to))
                }
            }
            return
        }
        for touch in touches where touch.type == .pencil && strokeActive {
            if drag != nil {
                moveDrag(touch, event)
                continue
            }
            if triangleMaterial != nil {
                paintTriangles(touch, event)
                continue
            }
            if let start = shapeStart {
                let t = texelInt(touch.location(in: self))
                doc.painter.updateShape(material: activeIndex, kind: ShapeKind(rawValue: doc.tool.rawValue) ?? .line,
                                        from: start, to: t, filled: doc.shapeFilled)
                feelLine(touch.location(in: self))
                doc.requestRedraw()
                continue
            }
            process(touch, event)
        }
    }

    /// A tap when the line being drawn comes to one of the 45° directions.
    private func feelLine(_ p: CGPoint) {
        let now = doc.painter.heading
        if let now, now != lineHeading { PencilFeel.tap(.snapped, in: self, at: p) }
        lineHeading = now
    }

    /// Remembers where a lone finger went down; a second finger means no hold point.
    private func noteFingerDown(_ touches: Set<UITouch>, _ event: UIEvent?) {
        guard let finger = touches.first(where: { $0.type == .direct }) else { return }
        let down = event?.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? 1
        fingerDown = down == 1 ? finger.overlayLocation(from: self) : nil
    }

    /// True when the Pencil was on a handle of the frame.
    private func releaseFrame(_ touches: Set<UITouch>, commit: Bool) -> Bool {
        guard let drag = frameDrag else { return false }
        if touches.contains(where: { $0.type == .pencil }) {
            frameDrag = nil
            switch drag.frame {
            case .projection: doc.endProjection(commit: commit)
            case .transform(let frame):
                if !commit { nodeHandles?.moveTransform(to: frame) }
                nodeHandles?.endTransform()
            }
        }
        return true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if releaseFrame(touches, commit: true) { return }
        if drag != nil {
            if touches.contains(where: { $0.type == .pencil }) { endDrag(cancelled: false) }
            return
        }
        if strokeActive, doc.dynamics.stabilization > 0, doc.tool == .brush || doc.tool == .eraser,
           let pencil = touches.first(where: { $0.type == .pencil }) {
            process(pencil, nil, ending: true)
        }
        if triangleMaterial != nil, let pencil = touches.first(where: { $0.type == .pencil }) {
            paintTriangles(pencil, nil)
        }
        finishStroke(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if releaseFrame(touches, commit: false) { return }
        if drag != nil {
            if touches.contains(where: { $0.type == .pencil }) { endDrag(cancelled: true) }
            return
        }
        finishStroke(touches)
    }

    private func finishStroke(_ touches: Set<UITouch>) {
        guard strokeActive, touches.contains(where: { $0.type == .pencil }) else { return }
        strokeActive = false
        lastTexel = nil
        shapeStart = nil
        if triangleMaterial != nil {
            triangleMaterial = nil
            doc.painter.endStroke()
            if !filledAny { doc.flash("No paintable UV triangle there.") }
            return
        }
        if doc.tool == .eyedropper {
            doc.noteRecentColor()
            doc.tool = .brush
        } else {
            doc.painter.endStroke()
        }
    }

    private func process(_ touch: UITouch, _ event: UIEvent?, ending: Bool = false) {
        guard !doc.materials.isEmpty else { return }
        let mi = min(max(doc.activeMaterial, 0), doc.materials.count - 1)
        let started = CACurrentMediaTime()
        defer { Timing.add("Brush", CACurrentMediaTime() - started) }
        var last: (texel: SIMD2<Float>, pressure: Float)?
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        for sample in samples {
            let location = sample.location(in: self)
            let active = doc.tool == .brush || doc.tool == .eraser
            let point = doc.painter.sampler.smooth(SIMD2(Float(location.x), Float(location.y)),
                amount: active ? doc.dynamics.stabilization : 0, ending: ending)
            let p = active && doc.dynamics.stabilization > 0 ? CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)) : location
            let t = texelPoint(p)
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
                doc.sampleColor(material: mi, x: Int(t.x.rounded(.down)), y: Int(t.y.rounded(.down)))
                continue
            }
            // Step one texel at a time from the previous sample so lines have no gaps.
            let from = lastTexel ?? t
            let d = t - from
            let steps = max(1, Int(max(abs(d.x), abs(d.y)).rounded(.up)))
            for k in 1...steps {
                let q = from + d * (Float(k) / Float(steps))
                last = (q, pressure)
                if doc.painter.spaced(SIMD3(q.x, q.y, 0), pressure: pressure, unit: 1) {
                    doc.painter.stampUV(material: mi, at: q, pressure: pressure)
                } else {
                    doc.painter.passOver(q)
                }
            }
            lastTexel = t
        }
        if let last, doc.painter.takeOwedStamp() {
            doc.painter.stampUV(material: mi, at: last.texel, pressure: last.pressure)
        }
        doc.requestRedraw()
    }
}
