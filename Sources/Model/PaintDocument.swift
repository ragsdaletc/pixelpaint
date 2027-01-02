import Combine
import Observation
import simd
import Metal
import SwiftUI
import UIKit

enum Tool: String, Hashable { case brush, eraser, eyedropper, fill, islandFill, triangleFill, line, rect, ellipse, triangle, polygon, shade, gradient, select
    case clone, smudge, blur

    /// Tools that paint (and so need a paintable layer).
    var paints: Bool { self != .eyedropper && self != .select }
    /// Brushes that work on what is already painted.
    var retouches: Bool { self == .clone || self == .smudge || self == .blur }
    /// Brushes that show the pixels they cover while the Pencil hovers.
    var hovers: Bool { self == .brush || self == .eraser || self == .shade || retouches }
}
enum BrushShape: Hashable { case square, round }
enum ViewLayout: CaseIterable, Hashable {
    case model, split, uv
    var label: String { self == .model ? "Model" : (self == .split ? "Split" : "UV") }
    var icon: String { self == .model ? "cube" : (self == .split ? "split" : "uv") }
}

enum PressureMode: String, CaseIterable, Identifiable {
    case size, opacity, off
    var id: Self { self }

    /// The top bar's pressure button cycles size → opacity → off.
    var next: PressureMode {
        switch self {
        case .size: return .opacity
        case .opacity: return .off
        case .off: return .size
        }
    }
    var label: String {
        switch self {
        case .size: return "Size"
        case .opacity: return "Opacity"
        case .off: return "Off"
        }
    }
}

/// Shared state for the open model: mesh, materials, tool settings, undo.
///
/// A panel is refreshed only when something it reads here changes, so changing the brush size
/// leaves the layer list alone. What sits inside a material or a layer isn't tracked: call
/// `noteChange` after changing that.
@Observable
final class PaintDocument {
    /// Goes up when layers, pictures or node results change.
    private(set) var changes = 0

    func noteChange() {
        changes &+= 1
    }

    @ObservationIgnored var session = SelectionSession()
    @ObservationIgnored weak var currentEditor: ModelEdit?
    private(set) var mesh = MeshData()
    private var materialList: [PaintMaterial] = []
    /// Reading this also follows `changes`, since most of what a material holds isn't tracked.
    private(set) var materials: [PaintMaterial] {
        get { _ = changes; return materialList }
        set { materialList = newValue }
    }
    var activeMaterial = 0
    var tool: Tool = .brush {
        didSet {
            if oldValue != tool { previousTool = oldValue }
            if (oldValue == .eraser) != (tool == .eraser) { swap(&brushSize, &restingSize) }
            if tool != .select { pixelLift = nil }
            if tool.retouches { lastRetouch = tool }
            if tool != .clone { pickingClone = false }
            if tool == .clone || oldValue == .clone { requestRedraw() }
        }
    }
    /// The tool before the current one (Pencil double-tap "switch to previous").
    @ObservationIgnored private(set) var previousTool: Tool = .eraser
    /// The one of clone, smudge and blur used last.
    @ObservationIgnored private(set) var lastRetouch = Tool.clone
    var cloneSource: CloneSource? {
        didSet {
            painter.cloneStart = nil
            requestRedraw()
        }
    }
    var pickingClone = false
    /// Every stroke copies from the same distance away. Off, each one starts at the source again.
    var cloneAligned = true { didSet { painter.cloneStart = nil } }
    /// How strongly smudge and blur work.
    var retouchStrength = 0.6
    var gradient = GradientOptions()
    /// The color, and other channel values, a gradient ends in.
    var gradientEnd: BrushMaterial = {
        var end = BrushMaterial(name: "Gradient end")
        end.color = SIMD4(255, 255, 255, 255)
        return end
    }()
    /// The pixels picked on a texture. Painting there stays inside them.
    var pixelSelection: PixelSelection?
    var pixelSelectionOp = SelectionOp.replace
    var selectMethod = SelectMethod.box
    var pixelClip: PixelClip?
    /// How many pixels a selection fades over, on Smooth materials.
    var selectionSoftness = 0
    @ObservationIgnored var pixelLift: PixelLift?
    @ObservationIgnored var pixelsBefore: PixelSelection?
    @ObservationIgnored private var outlinedSelection: UUID?
    @ObservationIgnored private var selectionMask = HoverPreview()
    var dynamics = BrushDynamics()
    static let largestBrush = 1024
    /// The size of the tool in use. The eraser has its own, and every other brush shares one.
    var brushSize = 1
    /// The one that isn't in use: the eraser's while painting, the brush's while erasing.
    private var restingSize = 1
    var paintSize: Int {
        get { tool == .eraser ? restingSize : brushSize }
        set { if tool == .eraser { restingSize = newValue } else { brushSize = newValue } }
    }
    var eraserSize: Int {
        get { tool == .eraser ? brushSize : restingSize }
        set { if tool == .eraser { brushSize = newValue } else { restingSize = newValue } }
    }
    var brushShape: BrushShape = .square
    var pressureMode: PressureMode = .size
    /// Stylus pressure response, saved across launches.
    var pressureCurve: PressureCurve = PaintDocument.loadPressureCurve() {
        didSet {
            if let d = try? JSONEncoder().encode(pressureCurve) {
                UserDefaults.standard.set(d, forKey: "pressureCurve.v1")
            }
        }
    }
    private static func loadPressureCurve() -> PressureCurve {
        guard let d = UserDefaults.standard.data(forKey: "pressureCurve.v1"),
              let c = try? JSONDecoder().decode(PressureCurve.self, from: d) else { return .preset(.default) }
        return c
    }
    var brush = BrushMaterial(name: "Custom")
    var viewMode: ViewMode = .lit
    private(set) var savedPresets: [BrushMaterial] = BrushPresetStore.load()
    private(set) var customNodes: [CustomNode] = CustomNodeStore.load()

    // M4 tool settings
    var dither: DitherPattern = .off
    /// Mirror axes as the Model view names them (Z is up).
    var mirrorX = false { didSet { requestRedraw() } }
    var mirrorY = false { didSet { requestRedraw() } }
    var mirrorZ = false { didSet { requestRedraw() } }
    /// The axis strokes are repeated around, if any, and how many there are in a full turn.
    var radialAxis: Int? { didSet { requestRedraw() } }
    var radialCount = 6 { didSet { requestRedraw() } }
    var mirrorAround = MirrorAround.center { didSet { mirrorFrames = [:]; requestRedraw() } }
    /// Moves the mirror planes along X, Y and Z from there, in meters.
    var mirrorOffset = SIMD3<Float>.zero { didSet { mirrorFrames = [:]; requestRedraw() } }
    var fillContiguous = true
    var fillAllLayers = true
    var fillTolerance = 0
    /// How many pixels a color fill fades over at its edge, on Smooth materials.
    var fillSoftness = 0
    var polygonSides = 6
    var cornerRadius = 0
    var fromCenter = false
    var constrainShape = false
    var shapeFilled = false
    var faceVisibility = FaceVisibility() {
        didSet {
            wire3DCache.removeAll()
            for material in materials { material.wireframe = nil; material.visibleMap = nil }
            requestRedraw()
        }
    }
    /// The objects (or groups) being shown on their own, in every workspace. Never empty.
    var isolated: Set<UUID>? {
        didSet {
            guard oldValue != isolated else { return }
            wire3DCache.removeAll()
            for material in materials { material.wireframe = nil; material.visibleMap = nil }
            requestRedraw()
        }
    }
    /// Where every 3D view is looking from.
    @ObservationIgnored var camera: ViewCamera?
    // View preferences belong to the session, shared by Model, UV and Paint.
    var display3D = ModelEdit.Display.material
    var orthographic = false
    var xrayOpacity: Float = 0.35
    var showGrid = false
    var gridOpacity = 0.32
    var showUVWire = true
    var uvWireRGBA: SIMD4<Float> { wireRGBA }
    var wireColor = Color.white
    var wireOpacity = 0.4

    var wireRGBA: SIMD4<Float> {
        let c = wireColor.resolve(in: EnvironmentValues())
        return SIMD4(c.red, c.green, c.blue, Float(wireOpacity))
    }

    // Until explicitly changed, show topology in the editors and a clean Paint preview.
    private var wirePreference: Bool?
    var show3DWire: Bool {
        get { wirePreference ?? false }
        set { wirePreference = newValue }
    }
    func modelWire(editing:Bool) -> Bool { wirePreference ?? editing }

    func chooseChannel(_ channel: ViewMode) {
        display3D = .material
        viewMode = channel
    }

    // Palettes
    var userPalettes: [Palette] = PaletteStore.load()
    var activePaletteID: UUID? = UserDefaults.standard.string(forKey: "activePalette").flatMap(UUID.init) {
        didSet { UserDefaults.standard.set(activePaletteID?.uuidString, forKey: "activePalette") }
    }
    var restrictToPalette = false
    /// The shading brush steps toward the palette's light end (lighten) or dark end.
    var shadeDirection: ShadeDirection =
        ShadeDirection(rawValue: UserDefaults.standard.string(forKey: "shadeDirection") ?? "") ?? .lighten {
        didSet { UserDefaults.standard.set(shadeDirection.rawValue, forKey: "shadeDirection") }
    }
    private(set) var recentColors: [RGB8] = []

    // Stencil
    var stencil: Stencil?
    var stencilVisible = true
    var stencilEditing = false
    var stencilUse = StencilUse.colors

    /// Baking under way, if any (PaintDocument+Baking.swift).
    var baking: BakeWork?
    /// The dense model over the painted one, as the last preview found it.
    var bakeView: BakeView?
    /// A dense model that was opened for baking. It isn't saved.
    var bakeFile: BakeFile?
    /// Baked layers whose model or UVs have changed since.
    var outdatedBakes: Set<UUID> = []
    var stencilOverlayOpacity: Double = 0.5
    /// Set by the 3D view: projects the whole stencil onto the model.
    @ObservationIgnored var projectStencilAction: (() -> Void)?
    /// Size of the 3D view in points (for placing a new stencil).
    @ObservationIgnored var viewportSize = CGSize(width: 800, height: 600)

    /// Mirror planes by object, worked out when first needed (see MirrorFrame).
    @ObservationIgnored var mirrorFrames: [Int: MirrorFrame] = [:]
    /// The object last painted, hovered or picked in the 3D view.
    @ObservationIgnored var mirrorObject: UUID?
    @ObservationIgnored var wire3DCache: [Int: (buffer: MTLBuffer?, count: Int)] = [:]

    /// 0 = X, 1 = Y, 2 = Z.
    var mirrorAxes: [Int] {
        var a: [Int] = []
        if mirrorX { a.append(0) }
        if mirrorY { a.append(1) }
        if mirrorZ { a.append(2) }
        return a
    }

    /// Whether strokes appear in more than one place.
    var repeatsPaint: Bool { mirrorX || mirrorY || mirrorZ || radialAxis != nil }

    var allPalettes: [Palette] { Palette.builtIns + userPalettes }

    var activePalette: Palette? {
        guard let id = activePaletteID else { return nil }
        return allPalettes.first { $0.id == id }
    }

    /// The brush's base color. Snaps to the palette when painting is restricted to one.
    var brushColor: SIMD4<UInt8> {
        get { brush.color }
        set {
            var c = RGB8(newValue)
            if restrictToPalette, let pal = activePalette { c = pal.nearest(to: c) }
            brush.color = c.simd
        }
    }

    func noteRecentColor() {
        let c = RGB8(brush.color)
        recentColors.removeAll { $0 == c }
        recentColors.insert(c, at: 0)
        if recentColors.count > 16 { recentColors.removeLast() }
        RecentColors.shared.note(c)
    }
    var layout: ViewLayout = .split
    /// World-space direction toward the light. Not published (the gizmo listens to `sunChanged`)
    /// and not an undo step; the 3D views redraw.
    @ObservationIgnored var lightDirection: SIMD3<Float> = SunGizmo.defaultDirection {
        didSet {
            requestRedraw()
            sunChanged.send()
        }
    }
    /// Set while Paint's Projection tab is showing; its handles are in the views only then.
    var projectionOpen = false {
        didSet { if projectionOpen != oldValue { requestRedraw() } }
    }
    var pickedProjection: ProjectionTarget? { didSet { requestRedraw() } }
    /// Fires when a projection changes, also during a drag.
    let projectionChanged = PassthroughSubject<Void, Never>()
    /// A curve the Model view should open for editing when it appears.
    @ObservationIgnored var curveToEdit: UUID?
    /// Shared by every 3D view and remembered on this iPad.
    var lighting = ViewportLighting.load() {
        didSet {
            guard lighting != oldValue else { return }
            lighting.save()
            requestRedraw()
        }
    }
    /// The main 3D view's camera, kept current for the sun gizmo.
    @ObservationIgnored private(set) var cameraBasis = CameraBasis(eye: .zero, right: SIMD3<Float>(1, 0, 0),
                                               up: SIMD3<Float>(0, 1, 0), forward: SIMD3<Float>(0, 0, -1))
    /// Fires when the light or the main camera changes.
    let sunChanged = PassthroughSubject<Void, Never>()

    func publishCamera(_ basis: CameraBasis) {
        cameraBasis = basis
        sunChanged.send()
    }
    var importTextureSize = 256
    /// How normal maps from elsewhere were made. Blender, Substance's OpenGL setting and glTF have green up; Unreal has it down.
    var normalsGreenUp: Bool = UserDefaults.standard.object(forKey: "normals.greenUp") as? Bool ?? true {
        didSet { UserDefaults.standard.set(normalsGreenUp, forKey: "normals.greenUp") }
    }
    var softSelection = SoftSelection()
    /// What a selection dragged in Model lands on.
    var snapTarget = SnapTarget(rawValue: UserDefaults.standard.string(forKey: "model.snap") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(snapTarget.rawValue, forKey: "model.snap") }
    }
    var hierarchyOpen = false
    /// Objects whose children are folded away in the hierarchies of Model and UV. Saved with the project.
    var collapsedObjects = Set<UUID>()
    /// What sizes and positions are shown and typed in. The scene itself stays in meters.
    var unit = SceneUnit.m
    var projectURL:URL?
    /// Its entry among the recent projects.
    @ObservationIgnored var projectID: UUID?
    /// The start screen covers the workspace.
    var showStart = false
    var library: LibraryRequest?
    var reference: ReferencePicture?
    var referenceShown = false
    @ObservationIgnored var editSerial = 0
    var unsaved = false
    var deliveryOpen = false
    var deliveryReduced = false
    var deliverySkipped = Set<String>()
    var inspectExportUV = false
    var resumeExport = false
    var inspectorModelRequest = false
    var paintObject:UUID? {
        didSet {
            if let paintObject { mirrorObject = paintObject }
            if oldValue != paintObject { for m in materials { m.wireframe = nil } }
        }
    }
    /// What the project is called: its file's name once it has one, before that the imported model's.
    var modelName = ""
    private(set) var canUndo = false
    private(set) var canRedo = false
    var isLoading = false
    var errorMessage: String?
    var toast: String?
    var showLayers = true

    // Radial menu and floating panels (window coordinates).
    let ringInput = RingInput()
    var radialAt: CGPoint?
    var floating: FloatingPanelState?
    /// Pencil barrel roll rotates a square brush (and the stencil while placing it).
    var barrelRoll = UserDefaults.standard.bool(forKey: "pencil.roll") {
        didSet { UserDefaults.standard.set(barrelRoll, forKey: "pencil.roll") }
    }
    /// What the Pencil would paint if it touched down now.
    let hoverPreview = HoverPreview()
    /// Where the Pencil last touched or hovered, for the wheel and panels opened without a menu.
    @ObservationIgnored var lastPencilPoint: CGPoint?

    var nodeClipboard: NodeGraph?
    let undo = UndoStack()
    /// When node layers re-evaluate, and with what inputs.
    @ObservationIgnored private let nodeManager = NodeLayerManager()
    var nodes: NodeLayerManager {
        _ = changes
        return nodeManager
    }
    /// What the full-screen node workspace shows: a node layer, a material's shader, or the post process.
    private(set) var editingNodes: NodeTarget?
    var editingNodeLayer: UUID? {
        guard case .layer(let id) = editingNodes else { return nil }
        return id
    }
    /// The id of the material whose shader is open.
    var editingShader: UUID? {
        guard case .shader(let id) = editingNodes else { return nil }
        return id
    }
    var editingPost: Bool { editingNodes == .post }
    /// Changes the finished picture of the 3D view. There's one for the whole project.
    var postProcess: ShaderGraph? { didSet { postRevision &+= 1 } }
    @ObservationIgnored private(set) var postRevision = 0
    /// The shader or post process when the workspace opened: the session's one undo step.
    @ObservationIgnored private var shaderBefore: ShaderGraph?
    let shaders = MaterialShaders()
    /// The material's layers when the workspace opened: the session's one undo step.
    private(set) var nodeOpenSnapshot: LayerSnapshot?
    /// Bumped when the open node layer finishes an evaluation (its thumbnails are fresh).
    private(set) var nodeThumbnailRevision = 0
    /// The node (or output pin) whose result the workspace preview shows instead of the
    /// layer's (inspect a step). A pin target becomes its layer's evaluator `previewSocket`.
    private(set) var nodeInspect: NodeInspect? {
        didSet {
            guard nodeInspect != oldValue else { return }
            if let old = oldValue, old.layer != nodeInspect?.layer { nodes.setPreviewSocket(layer: old.layer, nil) }
            if let i = nodeInspect {
                nodes.setPreviewSocket(layer: i.layer, i.socket.map { OutputRef(node: i.node, socket: $0) })
            }
        }
    }
    /// The exposed parameter being dragged in the layer settings (its undo step is taken).
    var exposedDrag: ExposedDragKey?
    /// Ends a drag that has no end event (color wells) shortly after its last change.
    @ObservationIgnored var exposedDragEnd: DispatchWorkItem?
    /// A brush stroke (or shape) is being drawn; node layers update at a reduced rate.
    private(set) var strokeInProgress = false
    @ObservationIgnored private(set) lazy var painter = Painter(doc: self)
    @ObservationIgnored private(set) var vertexBuffer: MTLBuffer?
    @ObservationIgnored private(set) var indexBuffer: MTLBuffer?
    private(set) var generated: GeneratedMesh?
    var paintMesh: MeshData { generated?.mesh ?? mesh }
    private func refreshModifiers() {
        generated = nil
        mirrorFrames = [:]
        if cloneSource != nil { cloneSource = nil }
        guard mesh.hasModifiers else { return }
        do { generated = try GeneratedMesh(mesh.evaluated()) }
        catch { errorMessage = "Cannot preview the modifier stack. Showing the base mesh. Check modifier settings." }
    }

    private(set) var geometryRevision = 0
    private(set) var meshRevision = 0
    private(set) var frameRequest = 0
    private(set) var uvFitRequest = 0

    private let redrawTargets = NSHashTable<UIView>.weakObjects()

    @ObservationIgnored var autosaveWork: DispatchWorkItem?

    init() {
        nodes.attach(self)
        shaders.attach(self)
        if let saved = AutosaveStore.shared.load() {
            apply(saved)
            if let session = saved.session { resume(session) }
        } else {
            load(mesh: .sampleCube(), name: "Sample Cube", width: 32, height: 32)
        }
        followWhatViewsShow()
    }

    var activeMaterialObject: PaintMaterial {
        materials[min(max(activeMaterial, 0), materials.count - 1)]
    }

    func newModelProject() {
        var empty = MeshData()
        empty.materialNames = ["Default"]
        stencil = nil
        reference = nil
        referenceShown = false
        mirrorX = false
        mirrorY = false
        mirrorZ = false
        radialAxis = nil
        wirePreference = nil
        display3D = .material
        tool = .brush
        viewMode = .lit
        load(mesh:empty,name:"Untitled",width:importTextureSize,height:importTextureSize)
    }

    // MARK: Loading

    func load(mesh incoming: MeshData, name: String, width: Int, height: Int, materials prebuilt: [PaintMaterial]? = nil) {
        var mesh = incoming
        mesh.ensureScene(name)
        inspectExportUV = false
        resumeExport = false
        deliveryReduced = false
        deliverySkipped = []
        deliveryOpen = false
        if mesh.indices.isEmpty { showGrid = true }
        mesh.computeTangents()
        stopBaking()
        bakeView = nil
        outdatedBakes = []
        faceVisibility = FaceVisibility()
        isolated = nil
        collapsedObjects = []
        unit = .m
        camera = nil
        currentEditor = nil
        session = SelectionSession()
        for item in mesh.objects { session.memory[item.id] = item.components }
        self.mesh = mesh
        var mats: [PaintMaterial]
        if let pre = prebuilt {
            mats = pre
        } else {
            // Textures that came with the model become each material's starting layer.
            mats = mesh.materialNames.enumerated().map { (i, matName) -> PaintMaterial in
                let imp = i < mesh.imported.count ? mesh.imported[i] : ImportedMaterial()
                return ImportedTextures.makeMaterial(name: matName, imported: imp, defaultSize: (width, height), greenUp: normalsGreenUp)
            }
            self.mesh.imported = [] // the encoded images aren't needed any more
        }
        if mats.isEmpty { mats = [PaintMaterial(name: "Default", width: width, height: height)] }
        while mats.count < mesh.materialNames.count {
            mats.append(PaintMaterial(name: mesh.materialNames[mats.count], width: width, height: height))
        }
        for material in mats {
            let protected = LayerNode.rawGraphInputs(in: material.layers)
            for i in material.layers.indices {
                material.layers[i].upgradeGraphs(width: material.width, height: material.height, preserving: protected)
            }
        }
        materials = mats
        activeMaterial = 0
        modelName = name
        projectURL = nil
        projectID = nil
        paintObject = nil
        lightDirection = SunGizmo.defaultDirection
        wire3DCache = [:]
        mirrorObject = nil
        mirrorOffset = .zero
        pixelSelection = nil
        pixelLift = nil

        let device = GPU.shared.device
        vertexBuffer = mesh.vertices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride,
            options: .storageModeShared)
        indexBuffer = mesh.indices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride,
            options: .storageModeShared)

        undo.clear()
        nodes.reset()
        postProcess = nil
        shaders.reset()
        editingNodes = nil
        nodeOpenSnapshot = nil
        refreshUndoState()
        unsaved = false
        refreshModifiers()
        meshRevision += 1
        uvFitRequest += 1
        requestRedraw()
    }

    func importFiles(_ urls: [URL]) {
        isLoading = true
        let size = importTextureSize
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (mesh, name) = try ModelImporter.load(urls: urls)
                DispatchQueue.main.async {
                    self.load(mesh: mesh, name: name, width: size, height: size)
                    for i in self.materials.indices { self.nodes.sizeChanged(material: i) }
                    self.isLoading = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    // MARK: Custom nodes

    /// Saves a group as a custom node ("My nodes").
    func saveCustomNode(name: String, group: GraphNode, from graph: NodeGraph) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try CustomNodeStore.save(CustomNode.make(name: trimmed, group: group, from: graph))
            customNodes = CustomNodeStore.load()
            flash("Saved node \u{201C}\(trimmed)\u{201D}.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteCustomNode(_ id: UUID) {
        CustomNodeStore.delete(id)
        customNodes = CustomNodeStore.load()
    }

    func renameCustomNode(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try CustomNodeStore.rename(id, to: trimmed)
            customNodes = CustomNodeStore.load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Brush presets

    func applyPreset(_ preset: BrushMaterial) {
        if let setup = preset.setup {
            dynamics = setup.dynamics
            paintSize = max(1, min(Self.largestBrush, setup.size))
            brushShape = setup.round ? .round : .square
            pressureMode = PressureMode(rawValue: setup.pressure) ?? .size
            pressureCurve = setup.curve
        }
        var b = preset
        b.setup = nil
        b.favorite = nil
        b.id = brush.id
        brush = b
    }

    func savePreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var p = brush
        p.id = UUID()
        p.name = trimmed
        p.setup = brushSetup
        savedPresets.append(p)
        BrushPresetStore.save(savedPresets)
    }

    func toggleBrushFavorite(_ id: UUID) {
        guard let index = savedPresets.firstIndex(where: { $0.id == id }) else { return }
        let value = savedPresets[index].favorite != true
        savedPresets[index].favorite = value
        BrushPresetStore.save(savedPresets)
    }

    func renamePreset(_ id: UUID, to name: String) {
        guard let index = savedPresets.firstIndex(where: { $0.id == id }) else { return }
        savedPresets[index].name = name
        BrushPresetStore.save(savedPresets)
    }

    func deletePreset(_ id: UUID) {
        savedPresets.removeAll { $0.id == id }
        BrushPresetStore.save(savedPresets)
    }

    func setBrushChannel(_ channel: Channel, _ on: Bool) {
        if on { brush.channels.insert(channel) } else { brush.channels.remove(channel) }
    }

    /// Called when a stroke starts (both canvases, via the painter).
    func strokeBegan() {
        if !strokeInProgress { strokeInProgress = true }
    }

    func strokeEnded() {
        strokeInProgress = false
        // Readbacks during the stroke didn't tell SwiftUI; one change now.
        if nodes.strokeEnded() { noteChange() }
        // The final full-resolution evaluation needs a frame to run in.
        if nodes.hasPendingWork { requestRedraw() }
        refreshUndoState()
    }

    /// Why the Pencil can't paint right now, or nil if it can. `as` checks for another tool
    /// without switching to it.
    func paintBlockReason(as checkedTool: Tool? = nil) -> String? {
        let tool = checkedTool ?? self.tool
        guard !materials.isEmpty else { return "No material to paint on." }
        let m = activeMaterialObject
        if m.baseSelected { return "Select a layer to paint." }
        guard let layer = m.activeLayer else { return "Add a layer to paint on." }
        if layer.isGroup { return "Select a paint layer, not a group." }
        if m.layers.isLocked(layer.id) { return Self.lockedMessage }
        if !m.layers.isEffectivelyVisible(layer.id) { return "This layer is hidden." }
        if layer.requiresFlatten && !m.editingMask { return Self.mappedMessage }
        if layer.isNodeLayer && !m.editingMask {
            return "This is a node layer. Tap its mask to paint it, or open it to edit nodes."
        }
        if (layer.isFill || layer.isAdjustment || layer.isNodeLayer) && layer.mask == nil {
            return "Add a white or black mask to this layer to paint where it applies."
        }
        if tool == .shade {
            if m.editingMask || layer.isFill || layer.isAdjustment || layer.isNodeLayer {
                return "Shading works on layer color, not masks."
            }
            guard let pal = activePalette, pal.colors.count >= 2 else {
                return "Pick a palette with at least two colors to shade with."
            }
            if !layer.enabledChannels.contains(.baseColor) { return "This layer has the brush's channels turned off." }
            return nil
        }
        if tool.retouches {
            if m.editingMask || layer.isFill || layer.isAdjustment { return nil }
            return Painter.targets(for: m, brush: brush, erasing: true).isEmpty ? "There's nothing painted on this layer yet." : nil
        }
        if !m.editingMask && !layer.isFill && !layer.isAdjustment && tool != .eraser {
            let usable = brush.channels.intersection(layer.enabledChannels)
            if brush.channels.isEmpty { return "Turn on at least one channel in the brush." }
            if usable.isEmpty { return "This layer has the brush's channels turned off." }
        }
        return nil
    }

    func openRadial(at p: CGPoint) {
        floating = nil
        radialAt = p
    }

    func closeRadial() {
        radialAt = nil
    }

    func openPanel(_ kind: FloatingPanelState.Kind, at p: CGPoint) {
        radialAt = nil
        floating = FloatingPanelState(kind: kind, anchor: p)
    }

    func flash(_ message: String) {
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.toast == message { self?.toast = nil }
        }
    }

    /// Goes up when a material's layers were put together again.
    @ObservationIgnored private(set) var mixes = 0

    /// Re-composites any changed materials into `commands`, before views draw with them.
    /// Views also run pending node layers here (`commands` must then be committed).
    func prepareFrame(_ commands: MTLCommandBuffer, evaluateNodes: Bool = true) {
        if evaluateNodes { nodes.tick(self, commands: commands) }
        for (i, m) in materials.enumerated() {
            let surface = m.smooth ? finishedSurface(i) : nil
            let late = m.smooth && (m.finished.isOutdated(surface, width: m.width, height: m.height)
                || m.finished.isRough && !strokeInProgress)
            guard m.compositeDirty || late else { continue }
            Compositor.shared.encode(m, commands, surface: surface, painting: strokeInProgress)
            m.compositeDirty = false
            mixes += 1
        }
    }

    // MARK: Undo

    func performUndo() {
        // The node workspace has its own history; its session becomes one step on close.
        if editingNodes != nil { return }
        endExposedParamDrag()
        let picking = undo.isSelection(redo: false)
        let changed = undo.undo(self) && !picking
        if changed { afterUndoRedo() }
        refreshUndoState(edited:changed)
    }

    func performRedo() {
        if editingNodes != nil { return }
        endExposedParamDrag()
        let picking = undo.isSelection(redo: true)
        let changed = undo.redo(self) && !picking
        if changed { afterUndoRedo() }
        refreshUndoState(edited:changed)
    }

    /// Node layers that read what changed are found by the per-frame comparison.
    private func afterUndoRedo() {
        for m in materials { m.compositeDirty = true }
        noteChange()
        requestRedraw()
    }

    // MARK: Node workspace

    /// Opens the full-screen node workspace for a node layer. Edits inside it use the
    /// workspace's own history; closing turns the whole session into one undo step.
    func openNodeWorkspace(_ layer: UUID) {
        if editingNodeLayer == layer { return }
        if let lm = materials.first(where: { $0.layers.find(layer) != nil }), lm.layers.isLocked(layer) {
            flash(Self.lockedMessage)
            return
        }
        // Another layer's session ends first (its undo step is kept).
        closeNodeWorkspace()
        guard let i = materials.firstIndex(where: { $0.layers.find(layer) != nil }) else { return }
        materials[i].layers.update(layer) { $0.materializePaintGraph() }
        guard materials[i].layers.find(layer)?.hasGraph == true else { return }
        let m = materials[i]
        endExposedParamDrag()
        nodeOpenSnapshot = LayerSnapshot(material: i, layers: m.layers, activeLayerID: m.activeLayerID,
                                         editingMask: m.editingMask)
        floating = nil
        radialAt = nil
        editingNodes = .layer(layer)
        nodeInspect = nil
        nodes.setOpenLayer(layer)
    }

    /// Closes the workspace with the layer selected; one undo step if the graph changed.
    func closeNodeWorkspace() {
        guard let layer = editingNodeLayer else { closeShaderWorkspace(); return }
        let snap = nodeOpenSnapshot
        nodeOpenSnapshot = nil
        editingNodes = nil
        // Closed first, so dropping a pin preview doesn't re-run the layer.
        nodes.setOpenLayer(nil)
        nodeInspect = nil
        guard let snap, snap.material < materials.count else { return }
        let m = materials[snap.material]
        let before = snap.layers.find(layer)?.nodeGraph
        let after = m.layers.find(layer)?.nodeGraph
        if before != after { undo.push(snap) }
        if m.layers.find(layer) != nil {
            activeMaterial = snap.material
            m.baseSelected = false
            m.activeLayerID = layer
        }
        refreshUndoState()
        noteChange()
        requestRedraw()
    }

    /// Opens the node workspace for a material's shader. A material without one starts with its layers going straight through.
    func openShaderWorkspace(_ m: PaintMaterial) {
        guard editingShader != m.id, let i = materials.firstIndex(where: { $0 === m }) else { return }
        closeNodeWorkspace()
        endExposedParamDrag()
        if activeMaterial != i { activeMaterial = i }
        shaderBefore = m.shader
        if m.shader == nil { m.shader = .starter() }
        floating = nil
        radialAt = nil
        nodeInspect = nil
        editingNodes = .shader(m.id)
        shaders.showNodes(m)
        noteChange()
    }

    /// The same for the post process.
    func openPostWorkspace() {
        guard !editingPost else { return }
        closeNodeWorkspace()
        endExposedParamDrag()
        shaderBefore = postProcess
        let own = postProcess ?? .starter(for: .post)
        if postProcess == nil { postProcess = own }
        floating = nil
        radialAt = nil
        nodeInspect = nil
        editingNodes = .post
        shaders.showPostNodes(own.graph)
        noteChange()
    }

    private func closePostWorkspace() {
        editingNodes = nil
        nodeInspect = nil
        let before = shaderBefore
        shaderBefore = nil
        shaders.nodes.close()
        // Looked at, and left as it was.
        if before == nil, postProcess?.isPlain == true { postProcess = nil }
        let changed = postProcess != before
        if changed { undo.pushPost(before) }
        refreshUndoState(edited: changed)
        noteChange()
        requestRedraw()
    }

    private func closeShaderWorkspace() {
        if editingPost { closePostWorkspace(); return }
        guard let id = editingShader else { return }
        editingNodes = nil
        nodeInspect = nil
        let before = shaderBefore
        shaderBefore = nil
        shaders.nodes.close()
        guard let m = materials.first(where: { $0.id == id }) else { return }
        // Looked at, and left as it was.
        if before == nil, m.shader?.isPlain == true { m.shader = nil }
        if m.shader != before { undo.pushShader(m, before) }
        refreshUndoState(edited: m.shader != before)
        noteChange()
        requestRedraw()
    }

    /// The open node layer finished evaluating (called by the layer manager).
    func nodeThumbnailsChanged() {
        nodeThumbnailRevision &+= 1
    }

    /// The preview shows the layer's result again (it was hidden, say).
    func clearNodeInspect() {
        guard nodeInspect != nil else { return }
        nodeInspect = nil
        requestRedraw()
    }

    /// Shows a node's result (`socket` nil) or one output pin's in the preview, or (same
    /// target again) the layer's result. `node` is the flat id (`NodeGraph.flatID`).
    func toggleNodeInspect(layer: UUID, node: UUID, socket: String? = nil) {
        nodeInspect = NodeInspect.toggled(nodeInspect, layer: layer, node: node, socket: socket)
        requestRedraw()
    }

    /// The inspected texture while its layer's workspace is open: its material, the texture
    /// (the node's first output, or the inspected pin's) and what kind of data it holds.
    /// Only reads: the pin's texture is kept by `previewSocket`, set when the target changes.
    func inspectedNodeTexture() -> (material: Int, texture: MTLTexture, type: SocketType)? {
        guard let inspect = nodeInspect, editingNodeLayer == inspect.layer,
              let i = materials.firstIndex(where: { $0.layers.find(inspect.layer) != nil }),
              let r = nodes.resultTexture(layer: inspect.layer, node: inspect.node, socket: inspect.socket)
        else { return nil }
        return (i, r.texture, r.type)
    }

    func refreshUndoState(edited:Bool = true) {
        if canUndo != undo.canUndo { canUndo = undo.canUndo }
        if canRedo != undo.canRedo { canRedo = undo.canRedo }
        if edited { markEdited() }
    }

    // MARK: Materials

    func resizeActive(width: Int, height: Int) {
        activeMaterialObject.resize(width: width, height: height)
        let m = activeMaterialObject
        for var node in m.layers.allPaintLayers where !node.sources.isEmpty {
            if refreshSources(&node, all: true) { m.layers.update(node.id) { $0 = node } }
        }
        nodes.sizeChanged(material: activeMaterial)
        pixelSelection = nil
        pixelLift = nil
        undo.clear()
        // Undo is gone, so an open node workspace no longer adds its step on close.
        nodeOpenSnapshot = nil
        refreshUndoState()
        uvFitRequest += 1
        noteChange()
    }

    /// Call after changing a material's fill values or strengths.
    func materialChanged() {
        activeMaterialObject.compositeDirty = true
        markEdited()
        noteChange()
    }

    /// Changes how the material's texture is shown. Painted pixels stay as they are.
    func setSmooth(_ on: Bool) {
        let m = activeMaterialObject
        guard m.smooth != on, !strokeInProgress else { return }
        m.smooth = on
        if let limit = paintLimit, limit.material == activeMaterial {
            pixelSelection = PixelSelection(m, limit.area.softened(on ? selectionSoftness : 0, width: m.width, height: m.height))
        }
        remakeMapped(m)
        nodes.sizeChanged(material: activeMaterial)
        materialChanged()
    }

    /// Gives Height and Normal 16 bits, or 8 again. Going back rounds them, so it can be undone.
    func setDeep(_ on: Bool) {
        let m = activeMaterialObject
        guard m.deep != on, !strokeInProgress else { return }
        let before = LayerSnapshot(material: activeMaterial, layers: m.layers, activeLayerID: m.activeLayerID,
                                   editingMask: m.editingMask, deep: m.deep)
        // The step an open node workspace adds when it closes goes back to before this.
        if let open = nodeOpenSnapshot, open.material == activeMaterial, open.deep == nil { nodeOpenSnapshot?.deep = m.deep }
        pixelLift = nil
        m.deep = on
        m.fitBits()
        remakeMapped(m)
        undo.push(before)
        refreshUndoState()
        nodes.sizeChanged(material: activeMaterial)
        materialChanged()
        requestRedraw()
    }

    /// Pictures on layers that can't be painted are made again after their material changed.
    private func remakeMapped(_ m: PaintMaterial) {
        for var node in m.layers.allPaintLayers where node.requiresFlatten {
            if !node.sources.isEmpty {
                if refreshSources(&node, all: true) { m.layers.update(node.id) { $0 = node } }
            } else if let originals = node.mappingSource {
                let map = node.mapping.projection == .uv ? nil : positionMap(for: activeMaterial), box = projectionBox
                let images = node.mapping.render(originals, width: m.width, height: m.height, map: map,
                                                 center: box.center, extent: box.extent, smooth: m.smooth, deep: m.deep)
                m.layers.update(node.id) { $0.images = images }
            }
        }
    }

    func fillBinding(_ channel: Channel) -> Binding<Double> {
        Binding(
            get: { Double(self.activeMaterialObject.fillValue(channel).x) },
            set: { v in
                let f = Float(v)
                self.activeMaterialObject.fill[channel] = SIMD4(f, f, f, 1)
                self.materialChanged()
            })
    }

    func fillColorBinding(_ channel: Channel) -> Binding<Color> {
        Binding(
            get: {
                let f = self.activeMaterialObject.fillValue(channel)
                return Color(red: Double(f.x), green: Double(f.y), blue: Double(f.z))
            },
            set: { c in
                self.activeMaterialObject.fill[channel] = Self.rgbaFloat(from: c)
                self.materialChanged()
            })
    }

    // MARK: Views

    func requestFrame() {
        frameRequest += 1
        requestRedraw()
    }

    func requestUVFit() {
        uvFitRequest += 1
        requestRedraw()
    }

    func register(_ view: UIView) {
        redrawTargets.add(view)
    }

    /// Redraws the views that show something when it changes. What isn't here either redraws by
    /// itself (`requestRedraw` where it changes) or isn't on screen.
    private func followWhatViewsShow() {
        Watch.follow(self, { doc in
            _ = (doc.changes, doc.materialList.count, doc.activeMaterial, doc.viewMode, doc.mesh.objects.count)
            _ = (doc.generated == nil, doc.meshRevision, doc.geometryRevision, doc.layout, doc.showLayers)
            _ = (doc.wireColor, doc.wireOpacity, doc.paintObject, doc.editingNodes)
            _ = (doc.nodeInspect, doc.nodeThumbnailRevision, doc.projectionOpen, doc.pickedProjection)
            _ = (doc.pixelSelection, doc.activePalette, doc.bakeView == nil)
        }) { $0.requestRedraw() }
        Watch.follow(self, { doc in
            _ = (doc.display3D, doc.orthographic, doc.xrayOpacity, doc.showGrid, doc.gridOpacity, doc.show3DWire)
            _ = (doc.stencil, doc.stencilVisible, doc.stencilEditing, doc.stencilOverlayOpacity, doc.frameRequest)
            _ = doc.referenceShown
        }) { doc in
            for v in doc.redrawTargets.allObjects where v is ViewportView { v.setNeedsDisplay() }
        }
        Watch.follow(self, { _ = ($0.showUVWire, $0.uvFitRequest) }) { doc in
            for v in doc.redrawTargets.allObjects where v is UVView { v.setNeedsDisplay() }
        }
    }

    func redrawViewports(except view: UIView) {
        for v in redrawTargets.allObjects where v !== view && v is ViewportView { v.setNeedsDisplay() }
    }

    /// Time went on, for the shaders that use it.
    func redrawMoving() {
        for v in redrawTargets.allObjects {
            if (v as? ViewportView)?.showsMovement == true || (v as? UVView)?.showsMovement == true { v.setNeedsDisplay() }
        }
        shaders.nodes.advance(to: shaders.clock.time)
        if shaders.nodes.usesTime { shaders.clock.keepGoing() }
    }

    /// The picked pixels as a picture, for the views to outline.
    func selectionTexture(for material: Int) -> MTLTexture? {
        guard let selection = pixelSelection, let limit = paintLimit, limit.material == material else { return nil }
        if outlinedSelection != selection.id {
            outlinedSelection = selection.id
            let area = limit.area
            let list = area.on.indices.compactMap { i -> SIMD2<Int>? in
                area.on[i] ? SIMD2(area.x + i % area.width, area.y + i / area.width) : nil
            }
            selectionMask.set([material: list]) { _ in (selection.width, selection.height) }
        }
        return selectionMask.texture(for: material)
    }

    func requestRedraw() {
        for v in redrawTargets.allObjects { v.setNeedsDisplay() }
    }

    var brushColorBinding: Binding<Color> {
        Binding(
            get: {
                let c = self.brushColor
                return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
            },
            set: { self.brushColor = Self.rgba8(from: $0) }
        )
    }

    static func rgba8(from color: Color) -> SIMD4<UInt8> {
        let f = rgbaFloat(from: color)
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return SIMD4(byte(f.x), byte(f.y), byte(f.z), 255)
    }

    static func rgbaFloat(from color: Color) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Float { Float(max(0, min(1, v))) }
        return SIMD4(clamp(r), clamp(g), clamp(b), 1)
    }
}

/// The exposed parameter a layer-settings drag is changing.
struct ExposedDragKey: Equatable {
    let layer: UUID
    let path: [UUID]
    let node: UUID
    let param: String
}

/// What the node workspace has open.
enum NodeTarget: Equatable {
    case layer(UUID)
    /// The id of the material.
    case shader(UUID)
    case post

    var id: UUID {
        switch self {
        case .layer(let id), .shader(let id): return id
        case .post: return PostShader.id
        }
    }
}

/// Inspect a step: which node (flat id) of which node layer the preview shows, and which
/// output: `socket` nil is the node's first output; else a pin name, or a component
/// ("Color.r") of a split pin.
struct NodeInspect: Equatable {
    let layer: UUID
    let node: UUID
    var socket: String? = nil

    /// Tapping a node's thumbnail (or Preview on a pin): inspect it, or stop if it was
    /// already inspected.
    static func toggled(_ current: NodeInspect?, layer: UUID, node: UUID, socket: String? = nil) -> NodeInspect? {
        let next = NodeInspect(layer: layer, node: node, socket: socket)
        return current == next ? nil : next
    }
}

extension PaintDocument {
    func commitGeometry(_ vertices: [Vertex]) {
        guard vertices.count == mesh.vertices.count else { return }
        undo.pushGeometry(mesh.vertices, selection: currentEditor?.selectionForUndo)
        replaceGeometry(vertices)
        refreshUndoState()
    }

    func replaceGeometry(_ vertices: [Vertex]) {
        mesh.vertices = vertices
        refreshModifiers()
        wire3DCache.removeAll()
        vertexBuffer = vertices.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: vertices, length: vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared)
        for (i, material) in materials.enumerated() {
            material.wireframe = nil
            material.positionMap = nil
            material.invalidateModelMaps()
            nodes.sizeChanged(material: i)
        }
        geometryRevision += 1
        requestRedraw()
    }
}

extension PaintDocument {
    func installScene(_ state: SceneState) {
        // Retain only the UV inputs and graph plan while the new bake is pending.
        nodes.reset(keepingSurfaces:true)
        mesh = state.mesh
        if let id = paintObject,!mesh.objects.contains(where:{ $0.id == id }) { paintObject = nil }
        isolated = mesh.stillThere(isolated)
        for i in state.materials.indices where state.mesh.materialNames.indices.contains(i) { state.materials[i].name = state.mesh.materialNames[i] }
        materials = state.materials
        activeMaterial = state.active
        for m in materials { m.wireframe = nil }
        indexBuffer = mesh.indices.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
        replaceGeometry(state.mesh.vertices)
    }

    func changeScene(_ change: (inout SceneState) -> Void) {
        var next = SceneState(self)
        change(&next)
        guard next.mesh.validScene(), next.mesh.validQuads() else { return }
        undo.pushScene(SceneState(self), selection: currentEditor?.selectionForUndo)
        installScene(next)
        refreshUndoState()
    }
}
