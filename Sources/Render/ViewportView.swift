import MetalKit
import QuartzCore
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
final class ViewportView: MTKView, UIGestureRecognizerDelegate {
    let doc: PaintDocument
    let isPreview: Bool
    /// Drawn unlit on the material `overrideMaterial` instead of its composite (inspect a step).
    var overrideTexture: MTLTexture?
    var overrideMaterial = 0
    /// What the override holds: 0 value, 1 vector, 2 color (`SocketType.gpuIndex`).
    var overrideType: Int32 = 0
    let overridePipeline: MTLRenderPipelineState
    lazy var idPipeline = GPU.shared.makePipeline(vertex:"mesh_vertex",fragment:"selection_id",colorFormats:[.r32Float],depth:.depth32Float)
    lazy var outlinePipeline = GPU.shared.makePipeline(vertex:"outline_vertex",fragment:"selection_outline",colorFormats:[.bgra8Unorm],depth:.depth32Float,blending:true)
    var outlineMask:MTLTexture?
    var outlineDepth:MTLTexture?
    let mainPipeline: MTLRenderPipelineState
    let xrayPipeline: MTLRenderPipelineState
    let pickPipeline: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    let wirePipeline: MTLRenderPipelineState
    let stencilPipeline: MTLRenderPipelineState
    let backdropPipeline: MTLRenderPipelineState
    let overlayDepth: MTLDepthStencilState
    let wireDepth: MTLDepthStencilState
    let hoverPipeline: MTLRenderPipelineState
    let selectionPipeline: MTLRenderPipelineState
    let normalPipeline: MTLRenderPipelineState
    /// Replaces the depth of what it covers.
    let coverDepth: MTLDepthStencilState

    // Orbit camera
    var target = SIMD3<Float>(repeating: 0)
    var distance: Float = 3
    var yaw: Float = 0.7
    var pitch: Float = 0.45
    let fovY: Float = 45 * .pi / 180

    var camera: ViewCamera {
        get { ViewCamera(target: target, distance: distance, yaw: yaw, pitch: pitch, axis: axisProjection, mesh: doc.meshRevision) }
        set {
            take(newValue)
            cameraChanged()
        }
    }

    func take(_ other: ViewCamera) {
        (target, distance, yaw, pitch) = (other.target, other.distance, other.yaw, other.pitch)
        axisProjection = other.axis
    }

    /// Model, UV, Paint and the node preview all look through the document's one camera.
    func shareCamera() {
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
        } else if newMesh || asked { frameModel(gliding: !newMesh) }
        if doc.orthographic, axisProjection.temporary {
            axisProjection.moved()
            shareCamera()
        }
    }

    func shown(_ object: Int) -> Bool { editor?.visible(object) ?? doc.objectVisible(object) }

    // Picking buffers, re-rendered when the camera or mesh changes.
    var pickUV: MTLTexture?
    var pickPos: MTLTexture?
    var pickDepth: MTLTexture?
    var editor: ModelEdit?
    var geometryRevision = -1
    var gizmo: GizmoOverlay?
    let dial = NavigationDial()
    func positionDial() {
        let target = NavigationDial.placement(width: bounds.width, trailingInset: 0)
        if dial.frame != target { dial.frame = target }
    }

    var draggingDial = false
    /// The Pencil is on Paint's view gizmo or a projection handle, so it doesn't paint.
    enum Holding { case dial(last: CGPoint, moved: CGFloat), projection(start: CGPoint) }
    var holding: Holding?

    func grab(_ p: CGPoint) -> Bool {
        if dial.frame.contains(p) { holding = .dial(last: p, moved: 0); return true }
        guard let shape = projectionShape, let drag = gizmo?.layoutData?.hit([Float(p.x), Float(p.y)]) else { return false }
        projectionStart = shape
        handleDrag = drag
        holding = .projection(start: p)
        return true
    }

    func dragHeld(to p: CGPoint) {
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

    func releaseHeld(cancelled: Bool) {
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
    var projectionShape: UVProjectionShape? {
        guard editor == nil, !isPreview, let mapping = doc.projectionMapping else { return nil }
        let box = doc.projectionBox
        return mapping.shape(center: box.center, extent: box.extent)
    }

    func refreshProjection() {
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

    func show(_ shape: UVProjectionShape) {
        let vp = viewProjection()
        gizmo?.shape = shape.outline.map { line in line.map { screenPoint($0,vp) } }
        gizmo?.seam = shape.seam.map { screenPoint($0,vp) }
        guard let p = screenPoint(shape.center,vp) else { gizmo?.layoutData = nil; return }
        let depth = usesParallelProjection ? distance : simd_dot(shape.center-eye,basis.forward)
        let units = 2*depth*tan(fovY*0.5)/Float(max(1,bounds.height))
        gizmo?.layoutData = TransformGizmo(center:[Float(p.x),Float(p.y)],right:basis.right,up:basis.up,
                                           units:units,frame:shape.rotation)
    }
    var curveDragStart: SIMD3<Float>?
    var curveStroke = false
    var curveLast = CGPoint.zero
    func result(picking: Bool) -> GeneratedMesh? {
        if let editor { return editor.viewportResult(picking: picking) }
        return doc.showBaseForHiddenFaces ? nil : doc.generated
    }

    var evaluated: GeneratedMesh? { result(picking: false) }
    weak var pickedResult: GeneratedMesh?
    var pickGenerated = false
    var pickOrtho = false
    var knifeStart: CGPoint?
    var region: RegionStroke?
    var brushBefore = Set<Int>()
    var brushed = Set<Int>()
    let outline = CAShapeLayer()
    var handleDrag: TransformGizmo.Drag?
    /// The Pencil came down between the gizmo's controls, so this drag does nothing.
    var missedGizmo = false
    /// The curve as it was when this point drag began.
    var curveStart: CurveDraft?
    var curveIndex = 0
    /// Points already under the Pencil when the drag began can't be dropped on until it leaves them.
    var curveIgnored = Set<Int>()
    var lastCurveTap: (point: Int, time: CFTimeInterval)?
    var projectionStart: UVProjectionShape?
    var initialMovement = SIMD3<Float>.zero
    var snapField: MoveSnap?
    var initialDrag: Float = 0
    var pickVisibility = 0
    var pickIsolation: Set<UUID>?
    var pickValid = false
    var pickMovement: Movement?

    var seenMeshRevision = -1
    var seenFrameRequest = -1
    var strokeActive = false { didSet { doc.shaders.clock.held = strokeActive } }
    /// The shape being drawn on the model.
    var shape: ShapeKind?
    var lineHeading: Int?
    /// A gradient being dragged: where it starts, the surface it was started on, and the camera then.
    var gradientDrag: (start: CGPoint, end: CGPoint, position: SIMD3<Float>, camera: CameraBasis)?
    let dragLine = DragLine()
    static let paintLog = OSLog(subsystem: "PixelPaint", category: "Stroke")
    var pencilSample: TimeInterval?
    var presentedPreview = 0
    /// Where the current lone finger went down (window coordinates), so a hold opens the wheel there.
    var fingerDown: CGPoint?
    var lastPoint: CGPoint?
    /// Triangles already filled in the current triangle-fill stroke, per material.
    var trianglesFilled: [Int: Set<Int>] = [:]
    var triangleFillAny = false
    /// The last sampled pick (material, uv) and last picked triangle of this stroke, so repeated
    /// samples on the same spot skip the triangle search and the next one tries that triangle first.
    var lastFillSample: (material: Int, uv: SIMD2<Float>)?
    var lastFillTriangle: (material: Int, triangle: Int)?

    // Drawing
    var surfaceFrames = [UUID:SurfaceFrame]()
    weak var surfaceBuffer:MTLBuffer?
    let noSurface = SurfaceProgram()
    let shaderPlaces = ShaderPlaces()
    /// The node the workspace's preview shows of a material's shader.
    var shownNode: ShaderNodePictures.Shown?
    /// What was drawn last changes by itself.
    var showsMovement = false
    /// The materials that were drawn with a shader of their own.
    var drewShaders = Set<UUID>()
    /// What the model looks like before the post process.
    var scenePicture: ScenePicture?
    let draftAnalysis = AnalysisCache()
    /// Middle of each submesh (by first index), for drawing see-through surfaces back to front.
    var submeshCenters = [Int:SIMD3<Float>]()
    struct MirrorKey: Equatable {
        let object: UUID, axes: [Int], radial: Int?, turns: Int, frame: MirrorFrame, mesh: Int, geometry: Int
    }
    var mirrorKey: MirrorKey?
    var mirrorGuides: [(axis: Int, plane: MTLBuffer?, lines: MTLBuffer?, count: Int)] = []

    /// Carries the camera to a new place.
    let glide = Glide()
    /// Draws what is under each pixel shortly after the camera stops.
    var pickWork: DispatchWorkItem?
    var pickCommands: MTLCommandBuffer?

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
        selectionPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "selection_mesh_fragment",
                                             colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        stencilPipeline = gpu.makePipeline(vertex: "stencil_vertex", fragment: "stencil_fragment",
                                           colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        backdropPipeline = gpu.makePipeline(vertex: "uv_quad_vertex", fragment: "backdrop_fragment",
                                            colorFormats: [.bgra8Unorm], depth: .depth32Float, blending: true)
        normalPipeline = gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_normal_fragment",
                                          colorFormats: [ScenePicture.normalFormat], depth: .depth32Float)
        let wd = MTLDepthStencilDescriptor()
        wd.depthCompareFunction = .lessEqual
        wd.isDepthWriteEnabled = false
        let od = MTLDepthStencilDescriptor()
        od.depthCompareFunction = .always
        od.isDepthWriteEnabled = false
        let cd = MTLDepthStencilDescriptor()
        cd.depthCompareFunction = .always
        cd.isDepthWriteEnabled = true
        guard let wds = gpu.device.makeDepthStencilState(descriptor: wd),
              let ods = gpu.device.makeDepthStencilState(descriptor: od),
              let cds = gpu.device.makeDepthStencilState(descriptor: cd) else {
            fatalError("Depth state creation failed")
        }
        wireDepth = wds
        overlayDepth = ods
        coverDepth = cds
        super.init(frame: .zero, device: gpu.device)

        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        clearColor = MTLClearColor(red: 27.0 / 255, green: 27.0 / 255, blue: 29.0 / 255, alpha: 1)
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
    var movingStencil: Stencil? {
        guard !isPreview, doc.stencilEditing, doc.stencilVisible, let s = doc.stencil else { return nil }
        return s
    }

    @objc func selectPaintTarget(_ gesture:UITapGestureRecognizer) {
        guard editor == nil,!isPreview,movingStencil == nil,!doc.strokeInProgress,doc.editingNodes == nil else { return }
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

    @objc func handleFitTap(_ g: UITapGestureRecognizer) {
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

    @objc func handleHover(_ g: UIHoverGestureRecognizer) {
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
            guard doc.tool.hovers, !dial.frame.contains(p),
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

    func clearHover() {
        guard !doc.hoverPreview.isEmpty else { return }
        doc.hoverPreview.clear()
        doc.requestRedraw()
    }

    @objc func handleHold(_ g: UILongPressGestureRecognizer) {
        guard !strokeActive, doc.editingNodes == nil, editor?.busy != true, editor?.drawing == nil, editor?.uvEditor?.processing != true else { return }
        let point = overlayPoint(g.location(in:self))
        doc.ringInput.hold(g.state) {
            doc.openRadial(at:RadialLayout.holdPoint(touchDown:fingerDown,recognized:point,slop:g.allowableMovement+2))
        }
    }

    @objc func handleUndoTap() { history(redo: false) }
    @objc func handleRedoTap() { history(redo: true) }

    func history(redo: Bool) {
        if let editor { editor.history(redo: redo) }
        else if isPreview { return }
        else if redo { doc.performRedo() } else { doc.performUndo() }
        pickValid = false
        setNeedsDisplay()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Camera

    var multiTouchPan = false
    var axisProjection = AxisProjection()
    /// Stops the view from turning. Panning, zooming and framing still work.
    var rotationLocked: Bool { editor?.rotationLocked == true }
    var usesParallelProjection: Bool {
        axisProjection.usesParallelProjection(orthographic: doc.orthographic)
    }

    var eye: SIMD3<Float> {
        target + distance * SIMD3<Float>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
    }

    var basis: CameraBasis {
        let e = eye
        let f = simd_normalize(target - e)
        let r = simd_normalize(simd_cross(f, SIMD3<Float>(0, 1, 0)))
        let u = simd_cross(r, f)
        return CameraBasis(eye: e, right: r, up: u, forward: f)
    }

    func viewProjection() -> simd_float4x4 { projection() * lookAt(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0)) }

    func projection() -> simd_float4x4 {
        let w = Float(max(drawableSize.width, 1)), h = Float(max(drawableSize.height, 1))
        if usesParallelProjection {
            let hWorld = 2 * distance * tan(fovY * 0.5)
            return parallelProjection(height: hWorld, aspect: w/h, near: distance*0.01, far: distance*100)
        }
        return perspective(fovY: fovY, aspect: w / h, near: distance * 0.01, far: distance * 100)
    }

    func frameObject(_ id:UUID) {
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
        var goal = camera
        goal.target = (lo+hi)*0.5
        let radius = max(0.001,simd_length(hi-lo)*0.5)
        let aspect = Float(max(bounds.width,1)/max(bounds.height,1))
        goal.distance = radius*1.1/sin(atan(tan(fovY*0.5)*min(1,aspect)))
        travel(to:goal)
    }

    func frameModel(gliding: Bool = true) {
        var goal = camera
        goal.axis.moved()
        let b = (evaluated?.mesh ?? doc.mesh).bounds()
        goal.target = (b.min + b.max) * 0.5
        let radius = max(simd_length(b.max - b.min) * 0.5, 1e-3)
        goal.distance = radius / sin(fovY * 0.5) * 1.1
        if gliding { travel(to: goal) } else { glide.stop(); camera = goal }
    }

    /// Glides to a new view, unless another view's camera or a new model takes over first.
    func travel(to goal: ViewCamera) {
        let start = camera
        guard window != nil, start != goal else { glide.stop(); camera = goal; return }
        glide.start { [weak self] t in
            guard let self, self.doc.meshRevision == goal.mesh else { return }
            self.camera = start.toward(goal, Float(t))
        }
    }

    func cameraChanged() {
        pickValid = false
        shareCamera()
        if !isPreview { doc.publishCamera(basis) }
        setNeedsDisplay()
    }

    func handleOrbit(_ g: UIPanGestureRecognizer) {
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

    func orbit(_ t: CGPoint) {
        guard !rotationLocked, t != .zero else { return }
        axisProjection.moved()
        yaw -= Float(t.x) * 0.008
        pitch = min(1.5, max(-1.5, pitch + Float(t.y) * 0.008))
        cameraChanged()
    }

    @objc func handlePan(_ g: UIPanGestureRecognizer) {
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

    @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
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

    // The rest is in ViewportView+Painting. Overrides have to stay in the class.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        glide.stop()
        pencilBegan(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { pencilMoved(touches, event) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { pencilEnded(touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { pencilCancelled(touches) }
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
