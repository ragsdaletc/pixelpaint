import MetalKit
import os.signpost
import UIKit
import UIKit.UIGestureRecognizerSubclass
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
    var view: SIMD4<Float>    // view mode, solid from this opacity up, object, 1 = see-through pass

    /// The highest opacity below 255/255 still blends.
    static let solidOpacity: Float = 254.5 / 255

    init(material m: PaintMaterial, index: Int, viewMode: ViewMode, blended: Bool = false) {
        baseFill = m.fillValue(.baseColor)
        emissiveFill = m.fillValue(.emissive)
        scalars = SIMD4(m.fillValue(.roughness).x, m.fillValue(.metallic).x,
                        m.fillValue(.opacity).x, m.fillValue(.ao).x)
        params = SIMD4(m.fillValue(.height).x, m.normalStrength, m.emissiveStrength, Float(index))
        view = SIMD4(Float(viewMode.rawValue), Self.solidOpacity, 0, blended ? 1 : 0)
    }
}

/// 3D view: PBR preview, finger camera (orbit / pan / pinch), Apple Pencil painting.
/// As the node workspace's preview (`isPreview`) it only looks: the shared camera, no painting,
/// menus or undo gestures, and it can show a node's result instead (`overrideTexture`).
final class ViewportView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate {
    private let doc: PaintDocument
    let isPreview: Bool
    /// Drawn unlit on the material `overrideMaterial` instead of its composite (inspect a step).
    var overrideTexture: MTLTexture?
    var overrideMaterial = 0
    /// What the override holds: 0 value, 1 vector, 2 color (`SocketType.gpuIndex`).
    var overrideType: Int32 = 0
    private let overridePipeline: MTLRenderPipelineState
    private lazy var idPipeline = GPU.shared.makePipeline(vertex:"mesh_vertex",fragment:"selection_id",colorFormats:[.r32Float],depth:.depth32Float)
    private lazy var outlinePipeline = GPU.shared.makePipeline(vertex:"outline_vertex",fragment:"selection_outline",colorFormats:[.bgra8Unorm],depth:.depth32Float,blending:true)
    private var outlineMask:MTLTexture?
    private var outlineDepth:MTLTexture?
    private let mainPipeline: MTLRenderPipelineState
    private let xrayPipeline: MTLRenderPipelineState
    private let pickPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let wirePipeline: MTLRenderPipelineState
    private let stencilPipeline: MTLRenderPipelineState
    private let overlayDepth: MTLDepthStencilState
    private let wireDepth: MTLDepthStencilState
    private let hoverPipeline: MTLRenderPipelineState

    // Orbit camera
    private var target = SIMD3<Float>(repeating: 0)
    private var distance: Float = 3
    private var yaw: Float = 0.7
    private var pitch: Float = 0.45
    private let fovY: Float = 45 * .pi / 180

    var camera: ViewCamera {
        get { ViewCamera(target: target, distance: distance, yaw: yaw, pitch: pitch, axis: axisProjection, mesh: doc.meshRevision) }
        set {
            take(newValue)
            cameraChanged()
        }
    }

    private func take(_ other: ViewCamera) {
        (target, distance, yaw, pitch) = (other.target, other.distance, other.yaw, other.pitch)
        axisProjection = other.axis
    }

    /// Model, UV, Paint and the node preview all look through the document's one camera.
    private func shareCamera() {
        guard seenMeshRevision == doc.meshRevision else { return }
        doc.camera = camera
        doc.redrawViewports(except: self)
    }

    /// Follows the shared camera, and frames a new model or a requested one.
    func updateCamera() {
        let newMesh = doc.meshRevision != seenMeshRevision
        // A view that was just built has no say in framing that was asked for before it.
        let asked = seenMeshRevision >= 0 && doc.frameRequest != seenFrameRequest
        seenMeshRevision = doc.meshRevision
        seenFrameRequest = doc.frameRequest
        if !asked, let shared = doc.camera, shared.mesh == doc.meshRevision {
            if shared != camera {
                take(shared)
                pickValid = false
                if !isPreview { doc.publishCamera(basis) }
            }
        } else if newMesh || asked { frameModel() }
        if doc.orthographic, axisProjection.temporary {
            axisProjection.moved()
            shareCamera()
        }
    }

    private func shown(_ object: Int) -> Bool { editor?.visible(object) ?? doc.objectVisible(object) }

    // Picking buffers, re-rendered when the camera or mesh changes.
    private var pickUV: MTLTexture?
    private var pickPos: MTLTexture?
    private var pickDepth: MTLTexture?
    var editor: ModelEdit?
    private var geometryRevision = -1
    private var gizmo: GizmoOverlay?
    private let dial = NavigationDial()
    private func positionDial() {
        let target = NavigationDial.placement(width: bounds.width, trailingInset: 0)
        if dial.frame != target { dial.frame = target }
    }

    private var draggingDial = false
    /// The Pencil is on Paint's view gizmo or a projection handle, so it doesn't paint.
    private enum Holding { case dial(last: CGPoint, moved: CGFloat), projection(start: CGPoint) }
    private var holding: Holding?

    private func grab(_ p: CGPoint) -> Bool {
        if dial.frame.contains(p) { holding = .dial(last: p, moved: 0); return true }
        guard let shape = projectionShape, let drag = gizmo?.layoutData?.hit([Float(p.x), Float(p.y)]) else { return false }
        projectionStart = shape
        handleDrag = drag
        holding = .projection(start: p)
        return true
    }

    private func dragHeld(to p: CGPoint) {
        switch holding {
        case .dial(let last, let moved):
            let far = moved + hypot(p.x - last.x, p.y - last.y)
            if far > 6 { orbit(CGPoint(x: p.x - last.x, y: p.y - last.y)) }
            holding = .dial(last: p, moved: far)
        case .projection(let start):
            guard let from = projectionStart, let drag = handleDrag, var mapping = doc.projectionMapping else { return }
            let box = doc.projectionBox
            let shape = from.dragged(drag, [Float(p.x - start.x), Float(p.y - start.y)], right: basis.right, up: basis.up,
                                     units: gizmo?.layoutData?.units ?? 0)
            mapping.take(shape, center: box.center, extent: box.extent)
            doc.previewProjection(mapping)
        case nil: break
        }
    }

    private func releaseHeld(cancelled: Bool) {
        switch holding {
        case .dial(let last, let moved): if moved <= 6, !cancelled { snapToAxis(at: last) }
        case .projection: doc.endProjection(commit: !cancelled)
        case nil: break
        }
        holding = nil
        projectionStart = nil
        handleDrag = nil
    }

    /// The shape around the model while the Projection tab is open. UV projections have theirs in the UV view.
    private var projectionShape: UVProjectionShape? {
        guard editor == nil, !isPreview, let mapping = doc.projectionMapping else { return nil }
        let box = doc.projectionBox
        return mapping.shape(center: box.center, extent: box.extent)
    }

    private func refreshProjection() {
        guard let shape = projectionShape else {
            if gizmo?.layoutData != nil || gizmo?.shape.isEmpty == false {
                gizmo?.shape = []
                gizmo?.seam = []
                gizmo?.layoutData = nil
            }
            return
        }
        show(shape)
    }

    private func show(_ shape: UVProjectionShape) {
        let vp = viewProjection()
        gizmo?.shape = shape.outline.map { line in line.map { screenPoint($0,vp) } }
        gizmo?.seam = shape.seam.map { screenPoint($0,vp) }
        guard let p = screenPoint(shape.center,vp) else { gizmo?.layoutData = nil; return }
        let depth = usesParallelProjection ? distance : simd_dot(shape.center-eye,basis.forward)
        let units = 2*depth*tan(fovY*0.5)/Float(max(1,bounds.height))
        gizmo?.layoutData = TransformGizmo(center:[Float(p.x),Float(p.y)],right:basis.right,up:basis.up,
                                           units:units,frame:shape.rotation)
    }
    private var curveDragStart: SIMD3<Float>?
    private var curveStroke = false
    private var curveLast = CGPoint.zero
    private func result(picking: Bool) -> GeneratedMesh? {
        if let editor { return editor.viewportResult(picking: picking) }
        return doc.showBaseForHiddenFaces ? nil : doc.generated
    }

    private var evaluated: GeneratedMesh? { result(picking: false) }
    private weak var pickedResult: GeneratedMesh?
    private var pickGenerated = false
    private var pickOrtho = false
    private var knifeStart: CGPoint?
    private var region: RegionStroke?
    private var brushBefore = Set<Int>()
    private var brushed = Set<Int>()
    private let outline = CAShapeLayer()
    private var handleDrag: TransformGizmo.Drag?
    /// The Pencil came down between the gizmo's controls, so this drag does nothing.
    private var missedGizmo = false
    /// The curve as it was when this point drag began.
    private var curveStart: CurveDraft?
    private var curveIndex = 0
    /// Points already under the Pencil when the drag began can't be dropped on until it leaves them.
    private var curveIgnored = Set<Int>()
    private var lastCurveTap: (point: Int, time: CFTimeInterval)?
    private var projectionStart: UVProjectionShape?
    private var initialMovement = SIMD3<Float>.zero
    private var initialDrag: Float = 0
    private var pickVisibility = 0
    private var pickIsolation: UUID?
    private var pickValid = false
    private var pickHidden: Set<Int> = []

    private var seenMeshRevision = -1
    private var seenFrameRequest = -1
    private var strokeActive = false
    /// The shape being drawn on the model.
    private var shape: ShapeKind?
    private static let paintLog = OSLog(subsystem: "PixelPaint", category: "Stroke")
    private var pencilSample: TimeInterval?
    private var presentedPreview = 0
    /// Where the current lone finger went down (window coordinates), so a hold opens the wheel there.
    private var fingerDown: CGPoint?
    private var lastPoint: CGPoint?
    /// Triangles already filled in the current triangle-fill stroke, per material.
    private var trianglesFilled: [Int: Set<Int>] = [:]
    private var triangleFillAny = false
    /// The last sampled pick (material, uv) and last picked triangle of this stroke, so repeated
    /// samples on the same spot skip the triangle search and the next one tries that triangle first.
    private var lastFillSample: (material: Int, uv: SIMD2<Float>)?
    private var lastFillTriangle: (material: Int, triangle: Int)?

    init(doc: PaintDocument, preview: Bool = false) {
        self.doc = doc
        isPreview = preview
        let gpu = GPU.shared
        mainPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_fragment",
                                        colorFormats: [.bgra8Unorm], depth: .depth32Float)
        overridePipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_override_fragment",
                                            colorFormats: [.bgra8Unorm], depth: .depth32Float)
        xrayPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_fragment",
                                        colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        pickPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "pick_fragment",
                                        colorFormats: [.rgba32Float, .rgba32Float], depth: .depth32Float)
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less
        dd.isDepthWriteEnabled = true
        guard let ds = gpu.device.makeDepthStencilState(descriptor: dd) else {
            fatalError("Depth state creation failed")
        }
        depthState = ds
        wirePipeline = gpu.makePipeline(vertex: "wire3d_vertex", fragment: "wire3d_fragment",
                                        colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        hoverPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "hover_mesh_fragment",
                                         colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        stencilPipeline = gpu.makePipeline(vertex: "stencil_vertex", fragment: "stencil_fragment",
                                           colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        let wd = MTLDepthStencilDescriptor()
        wd.depthCompareFunction = .lessEqual
        wd.isDepthWriteEnabled = false
        let od = MTLDepthStencilDescriptor()
        od.depthCompareFunction = .always
        od.isDepthWriteEnabled = false
        guard let wds = gpu.device.makeDepthStencilState(descriptor: wd),
              let ods = gpu.device.makeDepthStencilState(descriptor: od) else {
            fatalError("Depth state creation failed")
        }
        wireDepth = wds
        overlayDepth = ods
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
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = fingers
        pan.delegate = self
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = fingers
        pinch.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)

        // A finger double tap on an object frames it. The Pencil and empty space do nothing.
        let fitTap = UITapGestureRecognizer(target: self, action: #selector(handleFitTap(_:)))
        fitTap.numberOfTapsRequired = 2
        fitTap.numberOfTouchesRequired = 1
        fitTap.delegate = self
        fitTap.allowedTouchTypes = fingers
        addGestureRecognizer(fitTap)
        let paintTap = UITapGestureRecognizer(target:self,action:#selector(selectPaintTarget(_:)))
        paintTap.allowedTouchTypes = fingers
        paintTap.require(toFail:fitTap)
        paintTap.cancelsTouchesInView = false
        addGestureRecognizer(paintTap)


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
        undoTap.require(toFail: redoTap)
        redoTap.require(toFail: pinch)
        redoTap.require(toFail: pan)
        addGestureRecognizer(undoTap)
        addGestureRecognizer(redoTap)
        if preview { return }
        addOverlays()

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)

        // Finger long press opens the radial menu (a still Pencil starts a stroke instead).
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowableMovement = 10
        hold.allowedTouchTypes = fingers
        addGestureRecognizer(hold)

        doc.projectStencilAction = { [weak self] in self?.projectWholeStencil() }

        // One Pencil interaction for the whole app: this view stays in the hierarchy
        // even when the 3D view is collapsed.
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
    }

    /// While moving the stencil, finger gestures move/scale it instead of the camera.
    private var movingStencil: Stencil? {
        guard !isPreview, doc.stencilEditing, doc.stencilVisible, let s = doc.stencil else { return nil }
        return s
    }

    @objc private func selectPaintTarget(_ gesture:UITapGestureRecognizer) {
        guard editor == nil,!isPreview,movingStencil == nil,!doc.strokeInProgress,doc.editingNodeLayer == nil else { return }
        if dial.frame.contains(gesture.location(in:self)) { snapToAxis(at:gesture.location(in:self)); return }
        guard let hit = pick(at:gesture.location(in:self)) else { return }
        let mesh = result(picking:true)?.mesh ?? doc.mesh
        guard mesh.objects.indices.contains(hit.objectIndex) else { return }
        let item = mesh.objects[hit.objectIndex]
        guard item.selectionLocked != true else { return }
        guard doc.materials.indices.contains(hit.material) else {
            doc.flash("Assign a material to this face before painting.")
            return
        }
        doc.paintObject = item.id
        doc.activeMaterial = hit.material
        doc.requestUVFit()
        doc.flash(item.name+" · "+doc.activeMaterialObject.name)
    }

    @objc private func handleFitTap(_ g: UITapGestureRecognizer) {
        let point = g.location(in:self)
        guard isPreview && editor == nil || !dial.frame.contains(point) else { return }
        if let e = editor {
            guard e.drawing == nil else { return }
            if let i = pathHit(point,e) { e.focusObject(i); return }
        }
        if let hit = pick(at:point) {
            let mesh = result(picking:true)?.mesh ?? editor?.preview ?? doc.mesh
            if mesh.objects.indices.contains(hit.objectIndex) { frameObject(mesh.objects[hit.objectIndex].id) }
        }
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            guard g.zOffset > 0, !strokeActive else { return }
            let p = g.location(in: self)
            doc.lastPencilPoint = overlayPoint(g.location(in: self))
            var roll: Float = 0
            if #available(iOS 17.5, *), doc.barrelRoll { roll = Float(g.rollAngle) }
            if doc.stencilEditing, doc.barrelRoll, let s = doc.stencil {
                s.rotation = CGFloat(roll)
                doc.requestRedraw()
            }
            guard doc.tool == .brush || doc.tool == .eraser || doc.tool == .shade, !dial.frame.contains(p),
                  let hit = pick(at: p) else {
                clearHover()
                return
            }
            doc.painter.brushRotation = doc.brushShape == .square ? roll : 0
            let texels = doc.painter.previewStampWorld(hit: hit, camera: basis)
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
        guard !strokeActive, doc.editingNodeLayer == nil, editor?.busy != true, editor?.drawing == nil, editor?.uvEditor?.processing != true else { return }
        let point = overlayPoint(g.location(in:self))
        doc.ringInput.hold(g.state,point:point) {
            doc.openRadial(at:RadialLayout.holdPoint(touchDown:fingerDown,recognized:point,slop:g.allowableMovement+2))
        }
    }

    @objc private func handleUndoTap() { history(redo: false) }
    @objc private func handleRedoTap() { history(redo: true) }

    private func history(redo: Bool) {
        if let editor, editor.drawing != nil { editor.curveHistory(redo); setNeedsDisplay(); return }
        if let editor, editor.surfaceTool != nil {
            editor.surfaceHistory(redo:redo)
            pickValid = false
            setNeedsDisplay()
            return
        }
        guard !isPreview || editor != nil, editor?.busy != true,
              redo ? doc.canRedo : doc.canUndo else { return }
        if let uv = editor?.uvEditor { uv.history(redo); return }
        if let editor { editor.modelHistory(redo) }
        else if redo { doc.performRedo() } else { doc.performUndo() }
        pickValid = false
        setNeedsDisplay()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Camera

    private var multiTouchPan = false
    private var axisProjection = AxisProjection()
    /// Stops the view from turning. Panning, zooming and framing still work.
    private var rotationLocked: Bool { editor?.rotationLocked == true }
    private var usesParallelProjection: Bool {
        axisProjection.usesParallelProjection(orthographic: doc.orthographic)
    }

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
        if usesParallelProjection {
            let hWorld = 2 * distance * tan(fovY * 0.5)
            let ortho = parallelProjection(height: hWorld, aspect: w/h, near: distance*0.01, far: distance*100)
            return ortho * lookAt(eye: eye, center: target, up: SIMD3<Float>(0,1,0))
        }
        let proj = perspective(fovY: fovY, aspect: w / h, near: distance * 0.01, far: distance * 100)
        return proj * lookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
    }

    private func frameObject(_ id:UUID) {
        let mesh = evaluated?.mesh ?? editor?.preview ?? doc.mesh
        guard let i = mesh.objects.firstIndex(where:{ $0.id == id }) else { return }
        let ids:Set<Int> = mesh.objects[i].group ? mesh.branch([i]) : [i]
        var lo = SIMD3<Float>(repeating:.infinity), hi = -lo
        for k in ids where shown(k) {
            for v in mesh.vertices[mesh.objects[k].vertices] {
                lo = simd_min(lo,v.position)
                hi = simd_max(hi,v.position)
            }
        }
        guard lo.x.isFinite else { return }
        target = (lo+hi)*0.5
        let radius = max(0.001,simd_length(hi-lo)*0.5)
        let aspect = Float(max(bounds.width,1)/max(bounds.height,1))
        distance = radius*1.1/sin(atan(tan(fovY*0.5)*min(1,aspect)))
        cameraChanged()
    }

    private func frameModel() {
        axisProjection.moved()
        let b = (evaluated?.mesh ?? doc.mesh).bounds()
        target = (b.min + b.max) * 0.5
        let radius = max(simd_length(b.max - b.min) * 0.5, 1e-3)
        distance = radius / sin(fovY * 0.5) * 1.1
        cameraChanged()
    }

    private func cameraChanged() {
        pickValid = false
        shareCamera()
        if !isPreview { doc.publishCamera(basis) }
        setNeedsDisplay()
    }

    private func handleOrbit(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if let s = movingStencil {
            s.origin.x += t.x
            s.origin.y += t.y
            g.setTranslation(.zero, in: self)
            setNeedsDisplay()
            return
        }
        g.setTranslation(.zero, in: self)
        orbit(t)
    }

    private func orbit(_ t: CGPoint) {
        guard !rotationLocked, t != .zero else { return }
        axisProjection.moved()
        yaw -= Float(t.x) * 0.008
        pitch = min(1.5, max(-1.5, pitch + Float(t.y) * 0.008))
        cameraChanged()
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        // UIKit keeps translation continuous when the touch count changes.
        if g.state == .began { multiTouchPan = false }
        if g.numberOfTouches >= 2 { multiTouchPan = true }
        if g.numberOfTouches == 1 {
            if !multiTouchPan { handleOrbit(g) }
            return
        }
        guard g.numberOfTouches == 2 else { return }
        let t = g.translation(in: self)
        if let s = movingStencil {
            s.origin.x += t.x
            s.origin.y += t.y
            g.setTranslation(.zero, in: self)
            setNeedsDisplay()
            return
        }
        guard t != .zero else { return }
        let worldPerPoint = 2 * distance * tan(fovY * 0.5) / Float(max(bounds.height, 1))
        let b = basis
        target -= b.right * Float(t.x) * worldPerPoint
        target += b.up * Float(t.y) * worldPerPoint
        g.setTranslation(.zero, in: self)
        cameraChanged()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        if let s = movingStencil {
            let loc = g.location(in: self)
            let f = max(0.2, min(5, g.scale))
            let newW = max(16, min(8000, s.size.width * f))
            let k = newW / s.size.width
            s.origin = CGPoint(x: loc.x - (loc.x - s.origin.x) * k, y: loc.y - (loc.y - s.origin.y) * k)
            s.size = CGSize(width: s.size.width * k, height: s.size.height * k)
            g.scale = 1
            setNeedsDisplay()
            return
        }
        guard g.scale != 1 else { return }
        distance = max(1e-3, distance / Float(max(g.scale, 0.01)))
        g.scale = 1
        cameraChanged()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Keep pinch and pan simultaneous, but a recognized hold owns the menu drag.
        !(gestureRecognizer is UILongPressGestureRecognizer || other is UILongPressGestureRecognizer)
    }

    // MARK: Rendering

    /// Outlines the texels the hovering Pencil would paint, on top of the lit model.
    private func encodeHover(_ enc: MTLRenderCommandEncoder) {
        guard let vb = evaluated?.vertices ?? editor?.buffer ?? doc.vertexBuffer, let ib = evaluated?.indices ?? doc.indexBuffer else { return }
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(hoverPipeline)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        let mesh = evaluated?.mesh ?? doc.mesh
        for sub in mesh.submeshes where sub.indexCount > 0 && !doc.hiddenMaterials.contains(sub.materialIndex) {
            guard let tex = doc.hoverPreview.texture(for: sub.materialIndex), shown(mesh.owner(sub) ?? 0) else { continue }
            enc.setFragmentTexture(tex, index: 0)
            for range in doc.faceVisibility.visibleRanges(sub, in: mesh) {
                enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                          indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
            }
        }
    }

    private var surfaceFrames = [UUID:SurfaceFrame]()
    private weak var surfaceBuffer:MTLBuffer?
    private let noSurface = SurfaceProgram()
    private let draftAnalysis = AnalysisCache()
    /// Middle of each submesh (by first index), for drawing see-through surfaces back to front.
    private var submeshCenters = [Int:SIMD3<Float>]()

    private func backToFront(_ mesh: MeshData) -> [Submesh] {
        let camera = basis.forward
        func depth(_ sub: Submesh) -> Float {
            if let c = submeshCenters[sub.indexStart] { return simd_dot(c, camera) }
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for i in mesh.indices[sub.indexStart..<(sub.indexStart + sub.indexCount)] {
                lo = simd_min(lo, mesh.vertices[Int(i)].position)
                hi = simd_max(hi, mesh.vertices[Int(i)].position)
            }
            let c = (lo + hi) * 0.5
            submeshCenters[sub.indexStart] = c
            return simd_dot(c, camera)
        }
        return mesh.submeshes.filter { $0.indexCount > 0 }.map { ($0, depth($0)) }
            .sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    /// `blended` draws only the partly see-through texels, over what's already there.
    private func encodeMesh(_ enc: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState,
                            override: MTLTexture? = nil, blended: Bool = false) {
        let evaluated = result(picking: pipeline === pickPipeline)
        let mesh = evaluated?.mesh ?? editor?.preview ?? doc.mesh
        guard let vb = evaluated?.vertices ?? editor?.buffer ?? doc.vertexBuffer, let ib = evaluated?.indices ?? editor?.surfaceIndices ?? doc.indexBuffer else { return }
        let light = doc.lightDirection
        let typeIndex = Float(overrideType)
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: SIMD4(light, 0), params: SIMD4<Float>(typeIndex, 0, 0, 0))
        if editor?.uvEditor?.inspection == .checker && doc.viewMode == .lit { frame.params.y = 4 }
        if doc.display3D == .orientation { frame.params.y = 3 }
        if doc.display3D == .solid { frame.params.y = 1 }
        if doc.display3D == .xray || doc.display3D == .wire { frame.params.y = 2; frame.params.z = doc.xrayOpacity }
        if blended && (frame.params.y != 0 || !(doc.viewMode == .lit || doc.viewMode == .baseColor)) { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(blended ? wireDepth : (pipeline === xrayPipeline ? overlayDepth : depthState))
        enc.setCullMode(.none)
        // Imported meshes (glTF, OBJ, FBX via ufbx right-handed) wind front faces
        // counter-clockwise; Metal's default is clockwise, which made the shader treat every
        // visible face as a back face, flip its normal, and light the model from the
        // opposite side of the light.
        enc.setFrontFacing(.counterClockwise)
        let live = evaluated == nil ? editor?.uvEditor?.liveCorners : nil
        enc.setVertexBuffer(live ?? vb, offset: 0, index: 0)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        doc.lighting.bind(enc)
        if surfaceBuffer !== vb {
            surfaceFrames.removeAll()
            submeshCenters.removeAll()
            surfaceBuffer = vb
        }
        var programs = [Int:SurfaceProgram]()
        for sub in blended ? backToFront(mesh) : mesh.submeshes where sub.indexCount > 0
            && !doc.hiddenMaterials.contains(sub.materialIndex) {
            let owner = mesh.owner(sub) ?? 0
            let bare = sub.materialIndex == Submesh.unassigned
            if blended && (bare || (override != nil && sub.materialIndex == overrideMaterial)) { continue }
            var surface = frame
            if bare && frame.params.y == 0 { surface.params.y = 1 }
            enc.setFragmentBytes(&surface,length:MemoryLayout<FrameUniforms>.stride,index:1)
            if !shown(owner) { continue }
            let ranges = doc.faceVisibility.visibleRanges(sub, in: mesh)
            if pipeline !== pickPipeline {
                let slot = sub.materialIndex
                let inspecting = override != nil && slot == overrideMaterial
                if programs[slot] == nil {
                    if doc.materials.indices.contains(slot), surface.params.y == 0, !inspecting || isPreview {
                        let pin = inspecting ? doc.nodeInspect : nil
                        programs[slot] = doc.nodes.surfaceProgram(doc.materials[slot],inspect:pin) ?? noSurface
                    } else { programs[slot] = noSurface }
                }
                if let program = programs[slot], program !== noSurface, mesh.objects.indices.contains(owner) {
                    let item = mesh.objects[owner]
                    let basis = surfaceFrames[item.id] ?? SurfaceFrame(mesh,item)
                    surfaceFrames[item.id] = basis
                    var scene = doc.nodes.sceneAnalysis.buffer
                    if !program.analysisKinds.isEmpty, vb !== (doc.generated?.vertices ?? doc.vertexBuffer) {
                        _ = draftAnalysis.request(mesh,source:vb,kinds:program.analysisKinds) { [weak self] in
                            self?.doc.requestRedraw()
                        }
                        scene = draftAnalysis.buffer ?? scene
                    }
                    program.bind(enc,frame:basis,empty:Compositor.shared.transparent,scene:scene,owner:owner)
                } else { noSurface.bind(enc,frame:nil,empty:Compositor.shared.transparent) }
            }
            if let override, sub.materialIndex == overrideMaterial {
                enc.setRenderPipelineState(overridePipeline)
                enc.setFragmentTexture(override, index: 0)
                for range in ranges {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                              indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
                }
                enc.setRenderPipelineState(pipeline)
                continue
            }
            guard let m = bare ? doc.materials.first : (doc.materials.indices.contains(sub.materialIndex) ? doc.materials[sub.materialIndex] : nil) else { continue }
            if blended, m.fillValue(.opacity).x >= MaterialUniforms.solidOpacity, m.existingComposite(.opacity) == nil,
               programs[sub.materialIndex].map({ $0 === noSurface }) ?? true { continue }
            var mu = MaterialUniforms(material: m, index: sub.materialIndex, viewMode: doc.viewMode, blended: blended)
            mu.view.z = Float(owner)
            enc.setFragmentBytes(&mu, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
            if pipeline !== pickPipeline { // picking needs no textures
                let comp = Compositor.shared
                let order: [Channel] = [.baseColor, .roughness, .metallic, .opacity]
                for (i, ch) in order.enumerated() {
                    enc.setFragmentTexture(m.existingComposite(ch) ?? comp.transparent, index: i)
                }
                enc.setFragmentTexture(m.normalTexture ?? comp.flatNormal, index: 4)
                enc.setFragmentTexture(m.existingComposite(.emissive) ?? comp.transparent, index: 5)
                enc.setFragmentTexture(m.existingComposite(.ao) ?? comp.transparent, index: 6)
                enc.setFragmentTexture(m.existingComposite(.height) ?? comp.transparent, index: 7)
            }
            // The far side of a see-through object goes under its near side.
            let sides: [MTLCullMode] = blended ? [.front, .back] : [.none]
            for side in sides {
                enc.setCullMode(side)
                for range in ranges {
                    if live != nil {
                        enc.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
                    } else {
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                                  indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
                    }
                }
            }
        }
        enc.setCullMode(.none)
    }

    private func objectMask(_ commands:MTLCommandBuffer,_ target:MTLTexture)->MTLTexture? {
        guard let e = editor,e.mode == .object,!e.selection.isEmpty else {
            outlineMask = nil
            outlineDepth = nil
            return nil
        }
        let generated = evaluated
        let mesh = generated?.mesh ?? e.preview ?? doc.mesh
        guard let vb = generated?.vertices ?? e.buffer ?? doc.vertexBuffer,
              let ib = generated?.indices ?? e.surfaceIndices ?? doc.indexBuffer else { return nil }
        let w = target.width, h = target.height
        if outlineMask?.width != w || outlineMask?.height != h {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:w,height:h,mipmapped:false)
            desc.storageMode = .private
            desc.usage = [.shaderRead,.renderTarget]
            outlineMask = GPU.shared.device.makeTexture(descriptor:desc)
            outlineDepth = makeTarget(.depth32Float,w,h,shared:false)
        }
        guard let mask = outlineMask,let depth = outlineDepth else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = mask
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc = commands.makeRenderCommandEncoder(descriptor:pass) else { return nil }
        var frame = FrameUniforms(viewProj:viewProjection(),cameraPos:.zero,lightDir:.zero,params:.zero)
        enc.setRenderPipelineState(idPipeline)
        enc.setDepthStencilState(depthState)
        enc.setVertexBuffer(vb,offset:0,index:0)
        enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
        let selected = e.selectedObjects
        for sub in mesh.submeshes where !doc.hiddenMaterials.contains(sub.materialIndex) {
            guard let i = mesh.owner(sub),e.visible(i) else { continue }
            guard var key = outlineKey(i,selected:selected,active:e.selectionOrder.last,display:doc.display3D) else { continue }
            enc.setFragmentBytes(&key,length:4,index:0)
            for range in doc.faceVisibility.visibleRanges(sub,in:mesh) where !range.isEmpty {
                enc.drawIndexedPrimitives(type:.triangle,indexCount:range.count,indexType:.uint32,indexBuffer:ib,indexBufferOffset:4*range.lowerBound)
            }
        }
        enc.endEncoding()
        return mask
    }

    func draw(in view: MTKView) {
        if !isPreview { doc.viewportSize = bounds.size }
        updateCamera()
        if let editor {
            if let request = editor.focusRequest {
                editor.focusRequest = nil
                frameObject(request)
            }
            editor.cameraAxis = -basis.forward
            editor.uvEditor?.projectionView = viewProjection()
            editor.uvEditor?.projectionAspect = Float(bounds.width/max(1,bounds.height))
            refreshGizmo(editor)
        } else if !isPreview { refreshProjection() }
        if !isPreview || editor != nil {
            positionDial()
            dial.refresh(basis)
        }
        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        doc.prepareFrame(commands)
        let mask = objectMask(commands,drawable.texture)
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else {
            commands.commit()
            return
        }
        updateOverride()
        let override = editor == nil && doc.display3D == .material ? overrideTexture : nil
        if doc.display3D != .wire || doc.xrayOpacity > 0 {
            encodeMesh(enc, pipeline: (doc.display3D == .xray || doc.display3D == .wire) ? xrayPipeline : mainPipeline,
                       override: override)
        }
        if doc.showGrid { encodeGrid(enc) }
        // After the grid, so it shows through.
        if doc.display3D == .material { encodeMesh(enc, pipeline: xrayPipeline, override: override, blended: true) }
        if !isPreview && doc.display3D != .wire && !doc.hoverPreview.isEmpty { encodeHover(enc) }
        if let editor { encodeEdit(enc, editor) }
        else {
            if doc.show3DWire || doc.display3D == .wire { encodeWireframe(enc) }
            if !isPreview { encodeMirror(enc) }
        }
        if let mask {
            enc.setRenderPipelineState(outlinePipeline)
            enc.setDepthStencilState(overlayDepth)
            enc.setFragmentTexture(mask,index:0)
            var radius = Float(max(1,contentScaleFactor))
            enc.setFragmentBytes(&radius,length:4,index:0)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        }
        if !isPreview, doc.stencilVisible, let s = doc.stencil, let tex = s.texture { encodeStencil(enc, s, tex) }
        enc.endEncoding()
        #if !targetEnvironment(simulator)
        if strokeActive, let sample = pencilSample, presentedPreview != doc.nodes.previewSerial {
            presentedPreview = doc.nodes.previewSerial
            pencilSample = nil
            drawable.addPresentedHandler { frame in
                os_signpost(.event, log: ViewportView.paintLog, name: "Processed stroke",
                            "Latest sample to presentation %.2f ms", (frame.presentedTime - sample) * 1000)
            }
        }
        #endif
        commands.present(drawable)
        commands.commit()
    }

    /// The preview follows the inspected node (only if it lives on this view's GPU).
    private func updateOverride() {
        if !isPreview {
            overrideMaterial = doc.activeMaterial
            overrideTexture = doc.maskViewTexture(material: overrideMaterial)
            overrideType = SocketType.value.gpuIndex
            return
        }
        guard let inspect = doc.inspectedNodeTexture(),
              (inspect.texture.device as AnyObject) === (GPU.shared.device as AnyObject) else {
            overrideTexture = nil
            return
        }
        overrideTexture = inspect.texture
        overrideMaterial = inspect.material
        overrideType = inspect.type.gpuIndex
    }

    private func encodeGrid(_ enc: MTLRenderCommandEncoder) {
        guard doc.gridOpacity > 0 else { return }
        var frame = FrameUniforms(viewProj:viewProjection(),cameraPos:SIMD4(eye,1),lightDir:.zero,params:.zero)
        var tint = SIMD4<Float>(0.53,0.56,0.6,Float(doc.gridOpacity))
        let unit = powf(10, floorf(log10(distance/4)))
        let (a,b) = AxisProjection.gridAxes(forward:basis.forward,parallel:usesParallelProjection)
        let x = (target[a]/unit).rounded()*unit
        let z = (target[b]/unit).rounded()*unit
        func point(_ x:Float,_ z:Float)->SIMD4<Float> {
            var p = SIMD4<Float>(0,0,0,1)
            p[a] = x
            p[b] = z
            return p
        }
        var grid: [SIMD4<Float>] = []
        for n in -30...30 {
            let d = Float(n)*unit, width = 30*unit
            grid.append(point(x+d,z-width))
            grid.append(point(x+d,z+width))
            grid.append(point(x-width,z+d))
            grid.append(point(x+width,z+d))
        }
        let buffer = GPU.shared.device.makeBuffer(bytes: grid, length: grid.count*16, options: .storageModeShared)
        guard let buffer else { return }
        enc.setRenderPipelineState(wirePipeline)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
        enc.setFragmentBytes(&tint,length:MemoryLayout<SIMD4<Float>>.stride,index:1)
        enc.setVertexBuffer(buffer,offset:0,index:0)
        enc.drawPrimitives(type:.line,vertexStart:0,vertexCount:grid.count)
    }

    private func encodeWireframe(_ enc: MTLRenderCommandEncoder) {
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(wirePipeline)
        var tint = doc.wireRGBA
        enc.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        for mi in Array(doc.materials.indices)+[Submesh.unassigned] where !doc.hiddenMaterials.contains(mi) {
            let w = doc.wireframe3D(for: mi)
            guard let buf = w.buffer, w.count > 0 else { continue }
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: w.count)
        }
    }

    private struct MirrorKey: Equatable {
        let object: UUID, axes: [Int], frame: MirrorFrame, mesh: Int, geometry: Int
    }
    private var mirrorKey: MirrorKey?
    private var mirrorGuides: [(axis: Int, plane: MTLBuffer?, lines: MTLBuffer?, count: Int)] = []

    /// The mirror planes of the object being painted, and the lines where they cut its surface.
    private func encodeMirror(_ enc: MTLRenderCommandEncoder) {
        let axes = doc.mirrorAxes
        guard !axes.isEmpty, let object = doc.mirrorTarget else { return }
        let mesh = doc.paintMesh
        let key = MirrorKey(object: mesh.objects[object].id, axes: axes, frame: doc.mirrorFrame(object),
                            mesh: doc.meshRevision, geometry: doc.geometryRevision)
        if key != mirrorKey {
            mirrorKey = key
            func buffer(_ points: [SIMD4<Float>]) -> MTLBuffer? {
                points.isEmpty ? nil : GPU.shared.device.makeBuffer(bytes: points, length: points.count * 16, options: .storageModeShared)
            }
            mirrorGuides = axes.map { axis in
                let guide = MirrorGuide(mesh, object: object, frame: key.frame, axis: axis)
                let lines = guide.outline + guide.contour
                return (axis, buffer(guide.plane), buffer(lines), lines.count)
            }
        }
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1), lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(wirePipeline)
        enc.setDepthStencilState(wireDepth)
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        // Red, green and blue like the gizmo.
        let colors = [SIMD3<Float>(1, 0.33, 0.32), SIMD3<Float>(0.4, 0.85, 0.35), SIMD3<Float>(0.35, 0.6, 1)]
        let size = SIMD2(Double(drawableSize.width), Double(drawableSize.height))
        for guide in mirrorGuides {
            guard let plane = guide.plane, let lines = guide.lines else { continue }
            var tint = SIMD4(colors[guide.axis], 0.1)
            enc.setFragmentBytes(&tint, length: 16, index: 1)
            enc.setVertexBuffer(plane, offset: 0, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            tint.w = 0.9
            enc.setFragmentBytes(&tint, length: 16, index: 1)
            enc.setVertexBuffer(lines, offset: 0, index: 0)
            // Metal lines are one pixel wide; three passes a pixel apart make one that can be seen.
            for shift in [SIMD2(0.0, 0), SIMD2(1, 0), SIMD2(0, 1)] {
                enc.setViewport(MTLViewport(originX: shift.x, originY: shift.y, width: size.x, height: size.y, znear: 0, zfar: 1))
                enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: guide.count)
            }
            enc.setViewport(MTLViewport(originX: 0, originY: 0, width: size.x, height: size.y, znear: 0, zfar: 1))
        }
    }

    private func encodeStencil(_ enc: MTLRenderCommandEncoder, _ s: Stencil, _ tex: MTLTexture) {
        let opacity = doc.stencilEditing ? max(0.6, doc.stencilOverlayOpacity) : doc.stencilOverlayOpacity
        var u = UVUniforms(
            originSize: SIMD4(Float(s.origin.x), Float(s.origin.y), Float(s.size.width), Float(s.size.height)),
            viewSize: SIMD4(Float(bounds.width), Float(bounds.height), Float(opacity), Float(s.rotation)),
            fill: .zero)
        enc.setRenderPipelineState(stencilPipeline)
        enc.setDepthStencilState(overlayDepth)
        enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    // MARK: Stencil projection

    /// World position to view point (points), or nil if behind the camera.
    private func screenPoint(_ p: SIMD3<Float>, _ vp: simd_float4x4) -> CGPoint? {
        let c = vp * SIMD4<Float>(p, 1)
        guard c.w > 1e-6 else { return nil }
        let nx = c.x / c.w, ny = c.y / c.w
        return CGPoint(x: CGFloat(nx * 0.5 + 0.5) * bounds.width, y: CGFloat(0.5 - ny * 0.5) * bounds.height)
    }

    private func makeStencilProjector() -> ((SIMD3<Float>) -> SIMD4<UInt8>?)? {
        guard doc.stencilVisible, let s = doc.stencil else { return nil }
        let vp = viewProjection()
        return { [weak self] p in
            guard let self = self, let q = self.screenPoint(p, vp) else { return nil }
            return s.sample(at: q)
        }
    }

    /// Stamps the whole stencil onto every visible, camera-facing texel under it.
    private func projectWholeStencil() {
        guard let s = doc.stencil, doc.stencilVisible else { doc.flash("Add a stencil image first."); return }
        if doc.tool != .brush { doc.tool = .brush }
        if let reason = doc.paintBlockReason() { doc.flash(reason); return }
        ensurePickBuffers()
        guard pickValid, let posTex = pickPos else { return }
        let vp = viewProjection()
        let e = eye
        let scale = contentScaleFactor
        doc.painter.beginStroke()
        doc.painter.stencilProject = makeStencilProjector()
        var count = 0
        for mi in doc.materials.indices where !doc.hiddenMaterials.contains(mi) {
            let pm = doc.paintMap(for: mi)
            let tolerance = pm.texelWorldSize * 3
            for idx in 0..<(pm.width * pm.height) where pm.covered[idx] {
                let p = pm.positions[idx], n = pm.normals[idx]
                if simd_length_squared(n) > 0 && simd_dot(n, e - p) <= 0 { continue }
                guard let q = screenPoint(p, vp), s.contains(q) else { continue }
                // Hidden behind other geometry? Compare with what the pick buffer saw there.
                let x = Int(q.x * scale), y = Int(q.y * scale)
                guard x >= 0, y >= 0, x < posTex.width, y < posTex.height else { continue }
                var wp = SIMD4<Float>(repeating: 0)
                posTex.getBytes(&wp, bytesPerRow: 16, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
                guard wp.w > 0.5, simd_length(SIMD3(wp.x, wp.y, wp.z) - p) <= tolerance else { continue }
                doc.painter.projectTexel(material: mi, x: idx % pm.width, y: idx / pm.width, at: p)
                count += 1
            }
        }
        doc.painter.endStroke()
        doc.requestRedraw()
        doc.flash(count == 0 ? "The stencil isn't over any visible part of the model." : "Stencil projected.")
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
        if pickHidden != doc.hiddenMaterials {
            pickHidden = doc.hiddenMaterials
            pickValid = false
        }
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

    // MARK: Apple Pencil

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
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
                if doc.tool == .brush || doc.tool == .shade { doc.painter.stencilProject = makeStencilProjector() }
            }
            process(touch, event)
        }
    }

    /// A pixel and its neighbors: points on an edge can round to the wrong side of it.
    private static let nearbyPixels: [SIMD2<Int>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)]

    private func beginShape(_ kind: ShapeKind, at p: CGPoint) {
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

    private func moveShape(to p: CGPoint) {
        guard let shape else { return }
        let camera = basis, flat = usesParallelProjection, vp = viewProjection()
        let tall = tan(fovY * 0.5), wide = tall * Float(max(bounds.width, 1) / max(bounds.height, 1))
        let x = Float(p.x / max(bounds.width, 1)) * 2 - 1, y = 1 - Float(p.y / max(bounds.height, 1)) * 2
        let aside = camera.right * (x * wide) + camera.up * (y * tall)
        doc.painter.updateShape(kind: shape, origin: flat ? camera.eye + aside * distance : camera.eye,
                                ray: flat ? camera.forward : camera.forward + aside, filled: doc.shapeFilled) { point in
            screenPoint(point, vp).flatMap { bounds.contains($0) ? pick(at: $0) : nil }
        }
        doc.requestRedraw()
    }

    private func fillTap(at p: CGPoint) {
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

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if holding != nil {
            if let pencil = touches.first(where: { $0.type == .pencil }) { dragHeld(to: pencil.location(in: self)) }
            return
        }
        for touch in touches where touch.type == .pencil && strokeActive {
            pencilSample = touch.timestamp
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
    private func fillTriangle(at p: CGPoint) {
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
    private func fillTriangleSegment(to p: CGPoint) {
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
    private func noteFingerDown(_ touches: Set<UITouch>, _ event: UIEvent?) {
        guard let finger = touches.first(where: { $0.type == .direct }) else { return }
        let down = event?.allTouches?.filter { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled }.count ?? 1
        fingerDown = down == 1 ? finger.overlayLocation(from: self) : nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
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

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if holding != nil {
            if touches.contains(where: { $0.type == .pencil }) { releaseHeld(cancelled: true) }
            return
        }
        finishStroke(touches)
    }

    private func finishStroke(_ touches: Set<UITouch>) {
        guard strokeActive, touches.contains(where: { $0.type == .pencil }) else { return }
        strokeActive = false
        lastPoint = nil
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

    private func process(_ touch: UITouch, _ event: UIEvent?, ending: Bool = false) {
        let samples = event?.coalescedTouches(for: touch) ?? [touch]
        let cam = basis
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
                    if doc.dynamics.spacing <= 0 || doc.painter.spaced(hit.position, pressure: pressure,
                        unit: doc.positionMap(for: hit.material).texelWorldSize) {
                        doc.painter.stampWorld(hit: hit, pressure: pressure, camera: cam) { position in
                            guard let projected = self.screenPoint(position, self.viewProjection()),
                                  self.bounds.contains(projected) else { return nil }
                            return self.pick(at: projected)
                        }
                    }
                }
            }
            lastPoint = p
        }
        doc.requestRedraw()
    }
}

// MARK: - Apple Pencil double-tap and squeeze

extension ViewportView: UIPencilInteractionDelegate {
    private func tapPreference() -> PencilTapPreference {
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser: return .switchEraser
        case .switchPrevious: return .switchPrevious
        case .showColorPalette: return .showColor
        case .showInkAttributes: return .showInk
        default: return .ignore
        }
    }

    private func handleTap() {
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

extension ViewportView {
    /// The handles and the view gizmo, over every 3D view but the node preview.
    private func addOverlays() {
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
    private func snapToAxis(at p: CGPoint) {
        guard !rotationLocked, var i = dial.axis(at: convert(p, to: dial)) else { return }
        axisProjection.snap(orthographic: doc.orthographic)
        let v = TransformGizmo.axes[i%3] * Float(i < 3 ? 1 : -1)
        if simd_dot(v,-basis.forward) > 0.99999 { i = (i+3)%6 }
        yaw = [Float.pi/2, .pi, 0, -.pi/2, 0, 0][i]
        pitch = i == 2 ? .pi/2-0.00001 : (i == 5 ? -.pi/2+0.00001 : 0)
        cameraChanged()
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

    @objc private func editorHover(_ g:UIHoverGestureRecognizer) {
        if g.state == .changed || g.state == .began { doc.lastPencilPoint = overlayPoint(g.location(in:self)) }
    }

    private func refreshGizmo(_ e: ModelEdit) {
        gizmo?.curvePoints = []
        gizmo?.curveLine = []
        gizmo?.latheAxis = nil
        gizmo?.shape = []
        gizmo?.seam = []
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
        gizmo?.layoutData = TransformGizmo(center: SIMD2(Float(p.x),Float(p.y)), right: basis.right,
                                            up: basis.up, units: units, frame: e.frame)
    }

    private func dragProjection(_ g: UIPanGestureRecognizer, _ uv: UVEditor) {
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

    @objc private func modelDrag(_ g: UIPanGestureRecognizer) {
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
                e.endAdjustment(cancelled: g.state != .ended)
                handleDrag = nil
            }
        }
        let d = g.translation(in: self)
        if g.state == .began {
            if let h = handleDrag?.handle { e.useHandle(h.operation, h.constraint) }
            initialDrag = e.value
            initialMovement = e.movement
        }
        if let handleDrag {
            let delta = SIMD2<Float>(Float(d.x), Float(d.y))
            if handleDrag.handle.kind == .plane || handleDrag.handle.kind == .hub {
                let offset = handleDrag.displacement(delta, right:basis.right, up:basis.up,
                                                     frame:e.frame, units:gizmo?.layoutData?.units ?? 0)
                e.move(to:initialMovement + offset)
            } else {
                e.update(initialDrag + handleDrag.change(delta))
            }
            return
        }
        if e.surfaceTool == nil && e.action == .move && e.axes.count > 1 {
            let units = 2 * distance * tan(fovY * 0.5) / Float(max(1,bounds.height))
            let offset = basis.right * Float(d.x) - basis.up * Float(d.y)
            e.move(to: initialMovement + offset * units)
            return
        }
        let change = Float(d.x - d.y) / 400
        e.update(initialDrag + change * e.range.upperBound)
    }

    @discardableResult
    private func applyRegion(_ path: CGPath, _ e: ModelEdit, toggle: Bool = false, liveBrush: Bool = false) -> Set<Int> {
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

    @objc private func modelTap(_ g: UITapGestureRecognizer) {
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

    private func pathHit(_ p:CGPoint,_ e:ModelEdit)->Int? {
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

    private func encodeEdit(_ enc: MTLRenderCommandEncoder, _ e: ModelEdit) {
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
        for (index,sub) in mesh.submeshes.enumerated() where !doc.hiddenMaterials.contains(sub.materialIndex) {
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
                    if !doc.hiddenMaterials.isEmpty && cage.submeshes.contains(where: {
                        doc.hiddenMaterials.contains($0.materialIndex) && side >= $0.indexStart && side < $0.indexStart+$0.indexCount
                    }) { continue }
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
    private func cutStroke(_ start: CGPoint, _ end: CGPoint, _ e: ModelEdit) {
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
    private func curvePoint(at point: CGPoint, _ draft: CurveDraft) -> Int? {
        var best: Int?, distance: CGFloat = 16
        let vp = viewProjection()
        for (i,p) in draft.points.enumerated() {
            guard let q = screenPoint(p,vp) else { continue }
            let d = hypot(point.x-q.x,point.y-q.y)
            if d < distance { best = i; distance = d }
        }
        return best
    }

    private func placement(_ point: CGPoint, _ draft: CurveDraft, anchor: SIMD3<Float>? = nil) -> SIMD3<Float>? {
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
    private func curveInsertion(at point: CGPoint, _ draft: CurveDraft) -> (index: Int, point: SIMD3<Float>)? {
        let vp = viewProjection()
        return draft.insertion(near:[Float(point.x),Float(point.y)],tolerance:16) { v in
            guard let p = screenPoint(v,vp) else { return nil }
            return [Float(p.x),Float(p.y),(vp*SIMD4<Float>(v,1)).w]
        }
    }

    /// Where the Pencil actually came down. The pan itself only starts once it has moved.
    private func dragStart(_ g: UIPanGestureRecognizer) -> CGPoint {
        if let g = g as? TouchPan { return g.start }
        let p = g.location(in:self), d = g.translation(in:self)
        return CGPoint(x:p.x-d.x,y:p.y-d.y)
    }

    private func dragCurve(_ g: UIPanGestureRecognizer, _ edit: ModelEdit) {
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

    private func endCurveDrag() {
        handleDrag = nil
        curveDragStart = nil
        curveStart = nil
        curveStroke = false
        curveIgnored = []
        gizmo?.doomedPoint = nil
        gizmo?.setNeedsDisplay()
    }

    /// Control points under a touch, nearest first.
    private func curvePoints(near point: CGPoint, _ draft: CurveDraft) -> [Int] {
        let vp = viewProjection()
        return draft.points.enumerated().compactMap { i,p -> (Int,CGFloat)? in
            guard let q = screenPoint(p,vp) else { return nil }
            let d = hypot(point.x-q.x,point.y-q.y)
            return d < 18 ? (i,d) : nil
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}

/// A pan that remembers where the touch came down, before the movement that started it.
final class TouchPan: UIPanGestureRecognizer {
    private(set) var start = CGPoint.zero
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if numberOfTouches == 0, let touch = touches.first { start = touch.location(in:view) }
        super.touchesBegan(touches,with:event)
    }
}

// A zero writes depth for an occluder. Skipping it exposes objects behind it.
func outlineKey(_ i:Int,selected:Set<Int>,active:Int?,display:ModelEdit.Display)->Float? {
    guard selected.contains(i) else { return display == .wire ? nil : 0 }
    return Float(i+1) * (i == active ? -1 : 1)
}
