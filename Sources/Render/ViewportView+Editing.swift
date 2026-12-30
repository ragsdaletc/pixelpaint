import MetalKit
import QuartzCore
import UIKit
import simd

extension ViewportView {
    /// The handles and the view gizmo, over every 3D view but the node preview.
    func addOverlays() {
        clipsToBounds = true
        let overlay = GizmoOverlay(frame: bounds)
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.isUserInteractionEnabled = false
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay)
        gizmo = overlay
        dial.backgroundColor = .clear
        dial.isUserInteractionEnabled = false
        positionDial()
        dial.autoresizingMask = [.flexibleLeftMargin,.flexibleBottomMargin]
        addSubview(dial)
    }

    /// Looks along the axis tapped on the view gizmo, or its other end when already there.
    func snapToAxis(at p: CGPoint) {
        guard !rotationLocked, var i = dial.axis(at: convert(p, to: dial)) else { return }
        let v = TransformGizmo.axes[i%3] * Float(i < 3 ? 1 : -1)
        if simd_dot(v,-basis.forward) > 0.99999 { i = (i+3)%6 }
        var goal = camera
        goal.axis.snap(orthographic: doc.orthographic)
        goal.yaw = [Float.pi/2, .pi, 0, -.pi/2, 0, 0][i]
        goal.pitch = i == 2 ? .pi/2-0.00001 : (i == 5 ? -.pi/2+0.00001 : 0)
        travel(to: goal)
    }

    func configureEditor(_ model: ModelEdit) {
        editor = model
        let hold = UILongPressGestureRecognizer(target:self,action:#selector(handleHold(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(hold)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(editorHover(_:))))
        addOverlays()
        outline.fillColor = UIColor.systemOrange.withAlphaComponent(0.18).cgColor
        outline.strokeColor = UIColor.systemOrange.cgColor
        outline.lineWidth = 2
        outline.actions = ["path": NSNull()]
        gizmo?.layer.addSublayer(outline)
        let tap = UITapGestureRecognizer(target: self, action: #selector(modelTap(_:)))
        let drag = TouchPan(target: self, action: #selector(modelDrag(_:)))
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        for recognizer in [tap, drag] as [UIGestureRecognizer] { addGestureRecognizer(recognizer) }
    }

    @objc func editorHover(_ g:UIHoverGestureRecognizer) {
        if g.state == .changed || g.state == .began { doc.lastPencilPoint = overlayPoint(g.location(in:self)) }
    }

    func refreshGizmo(_ e: ModelEdit) {
        gizmo?.curvePoints = []
        gizmo?.curveLine = []
        gizmo?.latheAxis = nil
        gizmo?.shape = []
        gizmo?.seam = []
        gizmo?.soft = nil
        gizmo?.softPoints = []
        gizmo?.snapSpot = nil
        if let shape = e.uvEditor?.projection {
            show(shape)
            return
        }
        if let draft = e.drawing {
            let vp = viewProjection()
            if draft.recipe.lathe {
                let axis = draft.recipe.path.world([0,distance*0.7])
                if let a = screenPoint(draft.world(-axis),vp), let b = screenPoint(draft.world(axis),vp) {
                    gizmo?.latheAxis = (a,b)
                }
            }
            gizmo?.curvePoints = draft.points.map { screenPoint($0,vp) }
            let line = draft.line()?.points ?? (draft.points + (draft.recipe.path.closed ? draft.points.prefix(1) : []))
            gizmo?.curveLine = line.map { screenPoint($0,vp) }
            gizmo?.linearPoints = Set(draft.points.indices.filter { !draft.recipe.path.automatic($0) })
            gizmo?.selectedPoint = e.control
            gizmo?.layoutData = nil
            if let i = e.control, draft.points.indices.contains(i), !draft.recipe.lathe {
                let world = draft.points[i]
                if let p = screenPoint(world,vp) {
                    let depth = usesParallelProjection ? distance : simd_dot(world-eye,basis.forward)
                    let units = 2*depth*tan(fovY*0.5)/Float(max(1,bounds.height))
                    gizmo?.layoutData = TransformGizmo(center:[Float(p.x),Float(p.y)],right:basis.right,up:basis.up,units:units,moveOnly:true)
                }
            }
            return
        }
        guard e.surfaceTool == nil, e.action != nil, let p = screenPoint(e.gizmoCenter, viewProjection()) else {
            gizmo?.layoutData = nil
            return
        }
        let depth = usesParallelProjection ? distance : simd_dot(e.gizmoCenter - eye, basis.forward)
        let units = 2 * depth * tan(fovY * 0.5) / Float(max(1,bounds.height))
        if let spot = e.snapSpot { gizmo?.snapSpot = screenPoint(spot, viewProjection()) }
        if e.softSelection.on, e.mode != .object, let radius = e.softSelection.radius {
            gizmo?.soft = (p, CGFloat(radius / max(1e-9, units)))
            // Too many dots would hide the model.
            if e.softWeights.count <= 1500 {
                let vp = viewProjection(), mesh = e.preview ?? doc.mesh
                gizmo?.softPoints = e.softWeights.compactMap { i, w in
                    mesh.vertices.indices.contains(i) ? screenPoint(mesh.vertices[i].position, vp).map { ($0, CGFloat(w)) } : nil
                }
            }
        }
        gizmo?.layoutData = TransformGizmo(center: SIMD2(Float(p.x),Float(p.y)), right: basis.right,
                                            up: basis.up, units: units, frame: e.frame)
    }

    func dragProjection(_ g: UIPanGestureRecognizer, _ uv: UVEditor) {
        let d = g.translation(in:self), delta = SIMD2<Float>(Float(d.x),Float(d.y))
        if g.state == .began {
            let p = dragStart(g)
            projectionStart = uv.projection
            handleDrag = gizmo?.layoutData?.hit([Float(p.x),Float(p.y)])
        }
        guard let start = projectionStart, let drag = handleDrag else { return }
        let finished = g.state == .ended || g.state == .cancelled || g.state == .failed
        if g.state == .cancelled || g.state == .failed { uv.projection = start }
        else {
            uv.projection = start.dragged(drag,delta,right:basis.right,up:basis.up,units:gizmo?.layoutData?.units ?? 0)
        }
        if finished { projectionStart = nil; handleDrag = nil }
        setNeedsDisplay()
    }

    @objc func modelDrag(_ g: UIPanGestureRecognizer) {
        guard let e = editor else { return }
        if g.state == .began { draggingDial = dial.frame.contains(g.location(in: self)) }
        if draggingDial {
            if g.state == .began || g.state == .changed { handleOrbit(g) }
            return
        }
        if e.drawing != nil { dragCurve(g,e); return }
        if let uv = e.uvEditor, uv.projection != nil { dragProjection(g,uv); return }
        if e.knife && e.mode == .face && e.action == nil {
            let point = g.location(in: self)
            if g.state == .began {
                let d = g.translation(in: self)
                knifeStart = CGPoint(x: point.x-d.x, y: point.y-d.y)
            }
            guard let start = knifeStart else { return }
            let line = UIBezierPath()
            line.move(to: start)
            line.addLine(to: point)
            outline.path = line.cgPath
            if g.state == .ended { cutStroke(start,point,e) }
            if g.state == .ended || g.state == .cancelled || g.state == .failed {
                outline.path = nil
                knifeStart = nil
            }
            return
        }
        if e.regionTool != .tap && e.action == nil {
            let point = g.location(in: self)
            if g.state == .began {
                e.beginSelection()
                let d = g.translation(in: self)
                if e.regionTool == .brush {
                    brushBefore = e.regionSelection
                    brushed.removeAll()
                }
                region = RegionStroke(tool: e.regionTool, radius: e.brushRadius,
                                      points: [CGPoint(x: point.x-d.x, y: point.y-d.y)])
            }
            if e.regionTool == .brush, let last = region?.points.last {
                outline.fillColor = UIColor.clear.cgColor
                outline.path = RegionStroke(tool:.brush,radius:e.brushRadius,points:[point]).path
                if g.state == .cancelled || g.state == .failed {
                    e.regionSelection = brushBefore
                } else {
                    // Test only this segment. Keep the visible outline at the Pencil tip.
                    let segment = RegionStroke(tool:.brush,radius:e.brushRadius,points:last == point ? [point] : [last,point])
                    region = segment
                    applyRegion(segment.path,e,liveBrush:true)
                }
                setNeedsDisplay()
            } else {
                outline.fillColor = UIColor.systemOrange.withAlphaComponent(0.18).cgColor
                region?.points.append(point)
                outline.path = region?.path
                if g.state == .ended, let path = outline.path { applyRegion(path, e, toggle: region?.isTap == true) }
            }
            if g.state == .ended || g.state == .cancelled || g.state == .failed {
                let slide = g.translation(in: self)
                if g.state == .ended, e.regionTool == .brush, brushed.isEmpty, hypot(slide.x,slide.y) <= 24, pick(at: point) == nil {
                    e.regionSelection = []
                }
                e.endSelection(cancelled: g.state != .ended)
                outline.path = nil
                region = nil
                brushed.removeAll()
                brushBefore.removeAll()
            }
            return
        }
        guard e.action != nil, e.surfaceTool?.immediate != true else { return }
        if g.state == .began {
            let p = dragStart(g), start = SIMD2<Float>(Float(p.x),Float(p.y))
            handleDrag = e.surfaceTool == nil ? gizmo?.layoutData?.hit(start) : nil
            missedGizmo = e.surfaceTool == nil && handleDrag == nil && gizmo?.layoutData?.surrounds(start) == true
        }
        if missedGizmo { return }
        defer {
            if g.state == .ended || g.state == .cancelled || g.state == .failed {
                e.snapSpot = nil
                snapField = nil
                e.endAdjustment(cancelled: g.state != .ended)
                handleDrag = nil
            }
        }
        let d = g.translation(in: self)
        if g.state == .began {
            if let h = handleDrag?.handle { e.useHandle(h.operation, h.constraint) }
            initialDrag = e.value
            initialMovement = e.movement
            snapField = nil
            if e.surfaceTool == nil, e.action == .move {
                let vp = viewProjection()
                snapField = e.snapField { [weak self] p in self?.screenPoint(p, vp).map { SIMD2(Float($0.x), Float($0.y)) } }
            }
        }
        if let handleDrag {
            let delta = SIMD2<Float>(Float(d.x), Float(d.y))
            if handleDrag.handle.kind == .plane || handleDrag.handle.kind == .hub {
                let offset = handleDrag.displacement(delta, right:basis.right, up:basis.up,
                                                     frame:e.frame, units:gizmo?.layoutData?.units ?? 0)
                drag(e, to: initialMovement + offset)
            } else if handleDrag.handle.kind == .arrow, doc.snapTarget != .off, e.axes.count == 1, let axis = e.axes.first {
                let way = e.frame.act(TransformGizmo.axes[axis])
                let along = initialDrag + handleDrag.change(delta)
                if let offset = snapped(e, way * along) { e.update(simd_dot(offset, way), snap: false) } else { e.update(along) }
            } else {
                e.update(initialDrag + handleDrag.change(delta))
            }
            return
        }
        if e.surfaceTool == nil && e.action == .move && e.axes.count > 1 {
            let units = 2 * distance * tan(fovY * 0.5) / Float(max(1,bounds.height))
            let offset = basis.right * Float(d.x) - basis.up * Float(d.y)
            drag(e, to: initialMovement + offset * units)
            return
        }
        let change = Float(d.x - d.y) / 400
        e.update(initialDrag + change * e.range.upperBound)
    }

    /// Moves the selection, onto something near it if that's asked for.
    private func drag(_ e: ModelEdit, to offset: SIMD3<Float>) {
        if let found = snapped(e, offset) { e.move(to: found, snap: false) } else { e.move(to: offset) }
    }

    /// The movement that lands on a point, an edge or the grid. Nil when nothing is near enough.
    private func snapped(_ e: ModelEdit, _ offset: SIMD3<Float>) -> SIMD3<Float>? {
        guard e.action == .move, e.surfaceTool == nil else { return nil }
        let before = e.snapSpot
        e.snapSpot = nil
        if doc.snapTarget == .grid {
            let goal = MoveSnap.grid(offset, source: e.pivot, size: e.step > 0 ? e.step : gridUnit) { e.masked($0) }
            if simd_distance(goal, e.movement) > gridUnit * 0.01 { PencilFeel.tap(.snapped, in: self) }
            return goal
        }
        guard let snapField else { return nil }
        let center = e.gizmoCenter
        let depth = usesParallelProjection ? distance : max(1e-6, simd_dot(center - eye, basis.forward))
        let units = 2 * depth * tan(fovY * 0.5) / Float(max(1, bounds.height))
        guard let hit = snapField.hit(e.masked(offset), sources: e.snapSources, free: e.axes.count == 3, units: units, mask: { e.masked($0) })
        else { return nil }
        e.snapSpot = hit.spot
        if before != hit.spot { PencilFeel.tap(.snapped, in: self) }
        return hit.offset
    }

    @discardableResult
    func applyRegion(_ path: CGPath, _ e: ModelEdit, toggle: Bool = false, liveBrush: Bool = false) -> Set<Int> {
        let vp = viewProjection(), box = path.boundingBoxOfPath
        let axis = basis.forward
        let tolerance = distance * 3 / Float(max(1,bounds.height))
        func matches(_ position: SIMD3<Float>) -> Bool {
            guard let p = screenPoint(position,vp), bounds.contains(p), box.contains(p), path.contains(p) else { return false }
            if e.through { return true }
            guard let surface = pick(at: p) else { return true }
            return simd_dot(position-surface.position,axis) <= tolerance
        }
        // Include strokes inside large faces and along long edges even when their centers are outside.
        var probes = [CGPoint(x: box.midX,y: box.midY)]
        if let stroke = region, stroke.tool != .box {
            probes += stride(from: 0, to: stroke.points.count, by: max(1,stroke.points.count/64)).map { stroke.points[$0] }
        }
        let hits = e.regionHits(interior: { a,b,c in
            guard let u = screenPoint(a,vp), let v = screenPoint(b,vp), let w = screenPoint(c,vp) else { return false }
            guard max(u.x,v.x,w.x) >= box.minX, min(u.x,v.x,w.x) <= box.maxX,
                  max(u.y,v.y,w.y) >= box.minY, min(u.y,v.y,w.y) <= box.maxY else { return false }
            let triangle = UIBezierPath()
            triangle.move(to: u)
            triangle.addLine(to: v)
            triangle.addLine(to: w)
            triangle.close()
            guard box.intersects(triangle.bounds) else { return false }
            for p in probes where triangle.contains(p) && path.contains(p) {
                if e.through { return true }
                if let hit = pick(at: p) {
                    let n = simd_cross(b-a,c-a)
                    if abs(simd_dot(n,hit.position-a)) <= tolerance * simd_length(n) { return true }
                }
            }
            return false
        }, edgeHit: { a,b in
            guard let u = screenPoint(a,vp), let v = screenPoint(b,vp) else { return false }
            let x = v.x-u.x, y = v.y-u.y
            guard max(u.x,v.x) >= box.minX, min(u.x,v.x) <= box.maxX,
                  max(u.y,v.y) >= box.minY, min(u.y,v.y) <= box.maxY else { return false }
            let count = min(512, max(2,Int(min(512,hypot(x,y)/5))))
            for i in 1..<count where matches(a+(b-a)*(Float(i)/Float(count))) { return true }
            return false
        }, matches)
        if liveBrush {
            brushed.formUnion(hits)
            let next = e.selectionOp.combine(brushBefore,brushed)
            if next != e.regionSelection { e.regionSelection = next }
        } else if toggle {
            if hits.isEmpty { selectElement(CGPoint(x: box.midX, y: box.midY),e) }
            else { e.regionSelection = e.selectionOp.combine(e.regionSelection,hits) }
        } else { e.regionSelection = e.selectionOp.combine(e.regionSelection,hits) }
        return hits
    }

    @objc func modelTap(_ g: UITapGestureRecognizer) {
        guard let e = editor else { return }
        let p = g.location(in: self)
        if dial.frame.contains(p) {
            snapToAxis(at: p)
            return
        }
        guard e.surfaceTool == nil, e.uvEditor?.projection == nil else { return }
        if var draft = e.drawing {
            if let i = curvePoint(at:p,draft) {
                let now = CACurrentMediaTime()
                if let last = lastCurveTap, last.point == i, now-last.time < 0.4 {
                    lastCurveTap = nil
                    e.recordCurve()
                    e.drawing?.recipe.path.toggleHandle(i)
                } else { lastCurveTap = (i,now) }
                if e.control != i { e.recordCurve(); e.control = i }
                return
            }
            lastCurveTap = nil
            if let spot = curveInsertion(at:p,draft) {
                e.recordCurve()
                draft.insert(spot.point,at:spot.index)
                e.drawing = draft
                e.control = spot.index
            }
            else if let world = placement(p,draft) {
                e.recordCurve()
                draft.place(world)
                e.drawing = draft
                e.control = draft.points.indices.last
            }
            return
        }
        if e.action != nil, let h = gizmo?.layoutData?.hit(SIMD2(Float(p.x),Float(p.y)))?.handle {
            e.useHandle(h.operation, h.constraint)
            return
        }
        guard !e.busy else { return }
        e.beginSelection()
        defer { e.endSelection() }
        e.releaseIdle()
        if e.regionTool == .brush {
            let hits = applyRegion(RegionStroke(tool: .brush, radius: e.brushRadius, points: [p]).path, e)
            // Over empty space, adding or subtracting clears the selection too, as replacing does.
            if hits.isEmpty, pick(at: p) == nil { e.regionSelection = [] }
        } else if e.through {
            let path = UIBezierPath(ovalIn: CGRect(origin: p, size: .zero).insetBy(dx: -12, dy: -12))
            applyRegion(path.cgPath, e, toggle: true)
        } else {
            selectElement(p, e)
        }
    }

    func pathHit(_ p:CGPoint,_ e:ModelEdit)->Int? {
        if e.uvEditor == nil {
            let vp = viewProjection()
            var closest: Int?
            var distance: CGFloat = 12
            let mesh = result(picking:true)?.mesh ?? doc.mesh
            for (i,item) in mesh.objects.enumerated() where item.isPath && e.visible(i) && item.selectionLocked != true {
                for v in item.pathStrips.flatMap({ $0.dropFirst() }) {
                    let a = mesh.vertices[v-1].position, b = mesh.vertices[v].position
                    guard let u = screenPoint(a,vp), let w = screenPoint(b,vp) else { continue }
                    let dx = w.x-u.x, dy = w.y-u.y
                    let t = max(0,min(1,((p.x-u.x)*dx+(p.y-u.y)*dy)/max(0.001,dx*dx+dy*dy)))
                    let d = hypot(p.x-u.x-dx*t,p.y-u.y-dy*t)
                    if d < distance {
                        if let hit = pick(at:CGPoint(x:u.x+t*dx,y:u.y+t*dy)),
                           simd_dot(a+(b-a)*Float(t)-hit.position,basis.forward) > self.distance*0.003 { continue }
                        distance = d
                        closest = i
                    }
                }
            }
            return closest
        }
        return nil
    }

    func selectElement(_ p: CGPoint, _ e: ModelEdit) {
        if e.mode == .object, let closest = pathHit(p,e) {
            if e.mode == .object { e.tapSelection(closest) } else { e.beginCurve(index: closest) }
            return
        }
        guard let hit = pick(at: p) else { if let uv = e.uvEditor { uv.tap(nil) } else { e.tapSelection(nil) }; return }
        guard e.canEdit(hit.objectIndex) else {
            // Another object: in the UV view it takes over, here it's like tapping empty space.
            if let uv = e.uvEditor {
                if uv.canShow(hit.objectIndex) { uv.show([hit.objectIndex]) } else { uv.tap(nil) }
            } else { e.tapSelection(nil) }
            return
        }
        if doc.mesh.objects.indices.contains(hit.objectIndex), doc.mesh.objects[hit.objectIndex].selectionLocked == true { return }
        if e.mode == .object { e.tapSelection(hit.objectIndex); return }
        if doc.mesh.objects.indices.contains(hit.objectIndex), doc.mesh.objects[hit.objectIndex].liveCurve == true, e.uvEditor == nil {
            e.beginCurve(index:hit.objectIndex)
            return
        }
        guard let t = TriangleFill.triangle(in: doc.mesh, material: hit.material, uv: hit.uv, position: hit.position, object: hit.objectIndex) else { return }
        if let uv = e.uvEditor, !uv.chart.includes(triangle:t) { uv.showMaterial(hit.material) }
        if e.mode == .face {
            if let uv = e.uvEditor { uv.tap(t*3) } else { e.tapSelection(e.topology.faceID[t]) }
            return
        }
        let vp = viewProjection()
        var best: Int?
        var distance: CGFloat = 30
        for i in e.topology.boundary(t) {
            let a = e.topology.points[i], b = e.topology.points[i % 3 == 2 ? i-2 : i+1]
            guard let u = screenPoint(doc.mesh.vertices[a].position, vp),
                  let v = screenPoint(doc.mesh.vertices[b].position, vp) else { continue }
            let dx = v.x-u.x, dy = v.y-u.y
            let projection = ((p.x-u.x)*dx + (p.y-u.y)*dy) / max(0.001, dx*dx+dy*dy)
            let f: CGFloat = e.mode == .edge ? min(1,max(0,projection)) : 0
            let d = hypot(p.x-u.x-dx*f,p.y-u.y-dy*f)
            if d < distance { distance = d; best = e.uvEditor != nil ? i : (e.mode == .edge ? e.topology.sides[i] : a) }
        }
        if let uv = e.uvEditor { uv.tap(best) } else if let best { e.tapSelection(best) }
    }

    func encodeEdit(_ enc: MTLRenderCommandEncoder, _ e: ModelEdit) {
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye,1), lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(wirePipeline)
        enc.setDepthStencilState(e.through ? overlayDepth : wireDepth)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        // Draw the editable cage over the evaluated surface. Wireframe
        // display also needs to expose generated copies and subdivisions.
        let evaluated = e.mode == .object || doc.display3D == .wire ? self.evaluated : nil
        let mesh = evaluated?.mesh ?? e.preview ?? doc.mesh
        func draw(_ type: MTLPrimitiveType, _ buffer: MTLBuffer?, _ count: Int, _ color: SIMD4<Float>) {
            guard let buffer, count > 0 else { return }
            var tint = color
            enc.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.drawPrimitives(type: type, vertexStart: 0, vertexCount: count)
        }
        let gold = SIMD4<Float>(1,0.62,0.08,1)
        let selected = e.mode == .object ? e.selectedObjects : []
        let active = e.mode == .object ? e.selectionOrder.last : nil
        func tintFor(_ owner: Int) -> SIMD4<Float> {
            if active == owner { return SIMD4(1,0.72,0.18,1) }
            return selected.contains(owner) ? SIMD4(1,0.28,0.035,1) : doc.wireRGBA
        }
        for (i,item) in mesh.objects.enumerated() where item.isPath && e.visible(i) {
            guard let vb = evaluated?.vertices ?? e.buffer ?? doc.vertexBuffer else { continue }
            var color = selected.contains(i) ? tintFor(i) : SIMD4<Float>(0.66,0.85,1,1)
            enc.setFragmentBytes(&color, length: 16, index: 1)
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            frame.params.x = 1
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            for strip in item.pathStrips {
                enc.drawPrimitives(type: .lineStrip, vertexStart: strip.lowerBound, vertexCount: strip.count)
            }
        }
        for (index,sub) in mesh.submeshes.enumerated() {
            guard let owner = mesh.owner(sub), e.visible(owner), e.canEdit(owner) else { continue }
            guard doc.display3D == .wire || doc.modelWire(editing:e.mode != .object) else { continue }
            let ranges = (evaluated?.topology ?? e.displayTopology).wireRanges
            guard ranges.indices.contains(index) else { continue }
            let range = ranges[index]
            guard !range.isEmpty, let ib = evaluated?.wires ?? e.wireIndexBuffer(), let vb = evaluated?.vertices ?? e.buffer ?? doc.vertexBuffer else { continue }
            var tint = doc.wireRGBA
            if e.faceVisibility.applies(mesh.objects[owner]) {
                let topo = evaluated?.topology ?? e.displayTopology
                var lines = [SIMD4<Float>]()
                for part in e.faceVisibility.ranges(sub, item: mesh.objects[owner]) {
                    for side in part where topo.sides[side] >= 0 {
                        for k in [side, EditTopology.next(side)] {
                            lines.append(SIMD4(mesh.vertices[Int(mesh.indices[k])].position,1))
                        }
                    }
                }
                if !lines.isEmpty {
                    frame.params.x = 0
                    enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    draw(.line, GPU.shared.device.makeBuffer(bytes: lines, length: lines.count*16, options: .storageModeShared), lines.count, tint)
                }
                continue
            }
            enc.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            frame.params.x = 1
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .line, indexCount: range.count, indexType: .uint32,
                                      indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
        }
        if e.mode == .object {
            frame.params.x = 0
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setDepthStencilState(overlayDepth)
            for i in e.selectionOrder where doc.mesh.objects.indices.contains(i) && e.visible(i) {
                let item = (e.preview ?? doc.mesh).objects[i]
                var location = item.origin
                if location == nil {
                    let display = e.objectDetails(i).position
                    location = SIMD3(display.x,display.z,-display.y)
                }
                guard let location else { continue }
                var point = SIMD4(location,Float(1))
                let dot = GPU.shared.device.makeBuffer(bytes: &point,length:16,options:.storageModeShared)
                frame.params.y = 12
                enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                draw(.point,dot,1,SIMD4(0.07,0.05,0.02,1))
                frame.params.y = 8
                enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                draw(.point,dot,1,tintFor(i))
            }
            return
        }
        frame.params.x = 0
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        let cage = e.preview ?? doc.mesh
        if e.uvEditor == nil {
            var sharp = [SIMD4<Float>]()
            for (owner,item) in cage.objects.enumerated() {
                guard let marks = item.sharpSides, e.visible(owner), e.canEdit(owner) else { continue }
                for offset in marks where (0..<item.indices.count).contains(offset) {
                    let side = item.indices.lowerBound + offset
                    if e.faceVisibility.contains(side, in: item) { continue }
                    for k in [side, EditTopology.next(side)] {
                        sharp.append(SIMD4(cage.vertices[Int(cage.indices[k])].position,1))
                    }
                }
            }
            if !sharp.isEmpty {
                let buffer = GPU.shared.device.makeBuffer(bytes: sharp, length: sharp.count*16, options: .storageModeShared)
                draw(.line,buffer,sharp.count,SIMD4(0,1,1,1))
            }
        }
        if let uv = e.uvEditor {
            var lines = [SIMD4<Float>]()
            for id in uv.visibleSeams where e.topology.edges.indices.contains(id) {
                let edge = e.topology.edges[id]
                lines.append(SIMD4(cage.vertices[edge.x].position,1))
                lines.append(SIMD4(cage.vertices[edge.y].position,1))
            }
            if !lines.isEmpty {
                let buf = GPU.shared.device.makeBuffer(bytes:lines,length:lines.count*16,options:.storageModeShared)
                draw(.line,buf,lines.count,SIMD4(1,0.1,0.18,1))
            }
        }
        var positions: [SIMD4<Float>] = []
        let topology = e.displayTopology
        let mode = e.surfaceResult?.mode ?? e.mode
        for i in e.surfaceResult?.selection ?? e.selection {
            let ids: [Int]
            switch mode {
            case .vertex: ids = [i]
            case .edge: ids = [topology.edges[i].x, topology.edges[i].y]
            case .face: ids = topology.faceVertices(i)
            case .object: continue
            }
            for id in ids { positions.append(SIMD4(cage.vertices[id].position, 1)) }
        }
        guard !positions.isEmpty else { return }
        let buf = GPU.shared.device.makeBuffer(bytes: positions, length: positions.count * 16, options: .storageModeShared)
        if mode == .face { draw(.triangle, buf, positions.count, SIMD4(1,0.55,0.06,0.65)) }
        if mode == .edge { draw(.line, buf, positions.count, gold) }
        draw(.point, buf, positions.count, gold)
    }
}

extension ViewportView {
    func cutStroke(_ start: CGPoint, _ end: CGPoint, _ e: ModelEdit) {
        let vp = viewProjection(), topo = e.topology
        let mesh = doc.mesh
        let dx = end.x-start.x, dy = end.y-start.y
        var cuts = [Int:Float](), seen = Set<Int>(), faces = Set<Int>()
        e.visibleTriangles { t, _, _ in
            let f = topo.faceID[t]
            guard f == t, e.selection.isEmpty || e.selection.contains(f) else { return }
            let path = topo.boundary(f)
            for i in path {
                let edge = topo.sides[i]
                guard seen.insert(edge).inserted else { continue }
                let pair = topo.edges[edge]
                let p = mesh.vertices[pair.x].position, q = mesh.vertices[pair.y].position
                guard let a = screenPoint(p,vp), let b = screenPoint(q,vp) else { continue }
                let x = b.x-a.x, y = b.y-a.y
                let det = dx*y - dy*x
                guard abs(det) > 0.001 else { continue }
                let s = ((a.x-start.x)*y - (a.y-start.y)*x)/det
                let u = ((a.x-start.x)*dy - (a.y-start.y)*dx)/det
                guard s >= 0, s <= 1, u > 0.001, u < 0.999 else { continue }
                let w0 = (vp * SIMD4<Float>(p,1)).w
                let w1 = (vp * SIMD4<Float>(q,1)).w
                let fraction = Float(u)*w0 / (Float(1-u)*w1 + Float(u)*w0)
                cuts[edge] = abs(fraction-0.5)*Float(hypot(x,y)) < 7 ? 0.5 : fraction
            }
            let crossing = path.map { topo.sides[$0] }.filter { cuts[$0] != nil }
            guard crossing.count == 2 else { return }
            if !e.through {
                let locations = crossing.map { edge -> SIMD3<Float> in
                    let v = topo.edges[edge], a = mesh.vertices[v.x].position
                    return a + (mesh.vertices[v.y].position-a)*(cuts[edge] ?? 0)
                }
                let mid = (locations[0]+locations[1])/2
                guard let p = screenPoint(mid,vp), let hit = pick(at:p),
                      simd_dot(mid-hit.position,basis.forward) < distance*0.003 else { return }
            }
            faces.insert(f)
        }
        guard !faces.isEmpty else { doc.errorMessage = "Cross two edges of the same face. Clear selection to cut any visible face."; return }
        let used = Set(faces.flatMap { topo.boundary($0).map { topo.sides[$0] } })
        e.performMesh {
            try topo.splitFaces(mesh, faces: [], fractions: cuts.filter { used.contains($0.key) }, knifeFaces: faces)
        }
    }
}

extension ViewportView {
    func curvePoint(at point: CGPoint, _ draft: CurveDraft) -> Int? {
        var best: Int?, distance: CGFloat = 16
        let vp = viewProjection()
        for (i,p) in draft.points.enumerated() {
            guard let q = screenPoint(p,vp) else { continue }
            let d = hypot(point.x-q.x,point.y-q.y)
            if d < distance { best = i; distance = d }
        }
        return best
    }

    func placement(_ point: CGPoint, _ draft: CurveDraft, anchor: SIMD3<Float>? = nil) -> SIMD3<Float>? {
        let camera = basis
        var normal = camera.forward
        var center = anchor ?? draft.points.last ?? target
        if draft.recipe.lathe {
            let axis = draft.recipe.path.world(.zero,depth:1)
            normal = simd_normalize(draft.transform.linear.inverse.transpose * axis)
            center = draft.world(.zero)
        }
        let scale = 2*tan(fovY*0.5)/Float(max(1,bounds.height))
        let dx = Float(point.x-bounds.midX)*scale
        let dy = Float(bounds.midY-point.y)*scale
        let offset = camera.right*dx+camera.up*dy
        let parallel = usesParallelProjection
        let origin = parallel ? eye+offset*distance : eye
        let ray = parallel ? camera.forward : camera.forward+offset
        let dot = simd_dot(normal,ray)
        guard abs(dot)>0.05 else { return nil }
        let t = simd_dot(center-origin,normal)/dot
        guard t>0 && t<distance*100 else { return nil }
        return origin+ray*t
    }

    /// The spot on the line under a touch, and the index a point there would get.
    func curveInsertion(at point: CGPoint, _ draft: CurveDraft) -> (index: Int, point: SIMD3<Float>)? {
        let vp = viewProjection()
        return draft.insertion(near:[Float(point.x),Float(point.y)],tolerance:16) { v in
            guard let p = screenPoint(v,vp) else { return nil }
            return [Float(p.x),Float(p.y),(vp*SIMD4<Float>(v,1)).w]
        }
    }

    /// Where the Pencil actually came down. The pan itself only starts once it has moved.
    func dragStart(_ g: UIPanGestureRecognizer) -> CGPoint {
        if let g = g as? TouchPan { return g.start }
        let p = g.location(in:self), d = g.translation(in:self)
        return CGPoint(x:p.x-d.x,y:p.y-d.y)
    }

    func dragCurve(_ g: UIPanGestureRecognizer, _ edit: ModelEdit) {
        guard var draft = edit.drawing else { return }
        let p = g.location(in:self), start = dragStart(g)
        let delta = CGPoint(x:p.x-start.x,y:p.y-start.y)
        if g.state == .began {
            let picked = curvePoint(at:start,draft)
            handleDrag = picked == nil ? gizmo?.layoutData?.hit([Float(start.x),Float(start.y)]) : nil
            let spot = picked == nil && handleDrag == nil ? curveInsertion(at:start,draft) : nil
            curveStroke = picked == nil && handleDrag == nil && spot == nil
            curveDragStart = nil
            curveStart = nil
            lastCurveTap = nil
            if curveStroke {
                guard let world = placement(start,draft) else { curveStroke = false; return }
                edit.recordCurve()
                draft.place(world)
                curveLast = start
            } else {
                guard let i = picked ?? spot?.index ?? edit.control else { return }
                if let spot {
                    edit.recordCurve()
                    draft.insert(spot.point,at:spot.index)
                } else {
                    guard draft.points.indices.contains(i) else { return }
                    edit.recordCurve()
                }
                edit.control = i
                curveDragStart = draft.points[i]
                curveStart = draft
                curveIndex = i
                curveIgnored = Set(curvePoints(near:start,draft))
            }
        }
        if g.state == .cancelled || g.state == .failed {
            if curveStroke || curveDragStart != nil { edit.curveHistory(false) }
            endCurveDrag()
            return
        }
        if curveStroke {
            let d = hypot(p.x-curveLast.x,p.y-curveLast.y)
            if (d >= 24 || (g.state == .ended && d>5)), let world = placement(p,draft) {
                draft.place(world)
                curveLast = p
            }
            edit.control = draft.points.indices.last
        } else if let base = curveDragStart, let original = curveStart {
            let i = curveIndex
            draft = original
            var target: Int?
            if let drag = handleDrag {
                let change = drag.change([Float(delta.x),Float(delta.y)])
                draft.place(base+TransformGizmo.axes[drag.axis]*change,at:i)
            } else {
                let under = curvePoints(near:p,original)
                curveIgnored.formIntersection(under)
                target = under.first { $0 != i && !curveIgnored.contains($0) }
                if target != nil { draft.remove(i) }
                else if let q = screenPoint(base,viewProjection()),
                        let world = placement(CGPoint(x:q.x+delta.x,y:q.y+delta.y),draft,anchor:base) {
                    draft.place(world,at:i)
                }
            }
            gizmo?.doomedPoint = target == nil ? nil : p
            let control = target.map { $0 > i ? $0-1 : $0 } ?? i
            if edit.control != control { edit.control = control }
        }
        edit.drawing = draft
        if g.state == .ended { endCurveDrag() }
        setNeedsDisplay()
    }

    func endCurveDrag() {
        handleDrag = nil
        curveDragStart = nil
        curveStart = nil
        curveStroke = false
        curveIgnored = []
        gizmo?.doomedPoint = nil
        gizmo?.setNeedsDisplay()
    }

    /// Control points under a touch, nearest first.
    func curvePoints(near point: CGPoint, _ draft: CurveDraft) -> [Int] {
        let vp = viewProjection()
        return draft.points.enumerated().compactMap { i,p -> (Int,CGFloat)? in
            guard let q = screenPoint(p,vp) else { return nil }
            let d = hypot(point.x-q.x,point.y-q.y)
            return d < 18 ? (i,d) : nil
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
