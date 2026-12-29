import Combine
import Observation
import simd
import Metal
import SwiftUI
import UIKit

enum Tool: String, Hashable { case brush, eraser, eyedropper, fill, islandFill, triangleFill, line, rect, ellipse, triangle, polygon, shade

    /// Tools that paint (and so need a paintable layer).
    var paints: Bool { self != .eyedropper }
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
        }
    }
    /// The tool before the current one (Pencil double-tap "switch to previous").
    @ObservationIgnored private(set) var previousTool: Tool = .eraser
    var dynamics = BrushDynamics()
    var brushSize = 1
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
    var mirrorAround = MirrorAround.center { didSet { mirrorFrames = [:]; requestRedraw() } }
    /// Moves the mirror planes along X, Y and Z from there, in meters.
    var mirrorOffset = SIMD3<Float>.zero { didSet { mirrorFrames = [:]; requestRedraw() } }
    var fillContiguous = true
    var fillAllLayers = true
    var fillTolerance = 0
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
    /// The one object (or group) being shown on its own, in every workspace.
    var isolated: UUID? {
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
    var stencilUseColor = true
    var stencilOverlayOpacity: Double = 0.5
    /// Set by the 3D view: projects the whole stencil onto the model.
    @ObservationIgnored var projectStencilAction: (() -> Void)?
    /// Size of the 3D view in points (for placing a new stencil).
    @ObservationIgnored var viewportSize = CGSize(width: 800, height: 600)

    /// Mirror planes by object, worked out when first needed (see MirrorFrame).
    @ObservationIgnored var mirrorFrames: [Int: MirrorFrame] = [:]
    /// The object last painted, hovered or picked in the 3D view.
    @ObservationIgnored var mirrorObject: UUID?
    @ObservationIgnored private var wire3DCache: [Int: (buffer: MTLBuffer?, count: Int)] = [:]

    /// 0 = X, 1 = Y, 2 = Z.
    var mirrorAxes: [Int] {
        var a: [Int] = []
        if mirrorX { a.append(0) }
        if mirrorY { a.append(1) }
        if mirrorZ { a.append(2) }
        return a
    }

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
    var hierarchyOpen = false
    var projectURL:URL?
    @ObservationIgnored var editSerial = 0
    var unsaved = false
    var paintObject:UUID? {
        didSet {
            if let paintObject { mirrorObject = paintObject }
            if oldValue != paintObject { for m in materials { m.wireframe = nil } }
        }
    }
    private(set) var modelName = ""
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
    /// Where the Pencil last touched or hovered, for panels opened without a menu.
    @ObservationIgnored var lastPencilPoint = CGPoint(x: 400, y: 300)

    var nodeClipboard: NodeGraph?
    let undo = UndoStack()
    /// When node layers re-evaluate, and with what inputs.
    @ObservationIgnored private let nodeManager = NodeLayerManager()
    var nodes: NodeLayerManager {
        _ = changes
        return nodeManager
    }
    /// The node layer whose full-screen workspace is open.
    private(set) var editingNodeLayer: UUID?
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
        guard mesh.hasModifiers else { return }
        do { generated = try GeneratedMesh(mesh.evaluated()) }
        catch { errorMessage = "Cannot preview the modifier stack. Showing the base mesh. Check modifier settings." }
    }

    private(set) var geometryRevision = 0
    private(set) var meshRevision = 0
    private(set) var frameRequest = 0
    private(set) var uvFitRequest = 0

    private let redrawTargets = NSHashTable<UIView>.weakObjects()

    @ObservationIgnored private var autosaveWork: DispatchWorkItem?

    init() {
        nodes.attach(self)
        if let saved = AutosaveStore.shared.load() {
            apply(saved)
            DispatchQueue.main.async { self.flash("Reopened your last session.") }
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
        mirrorX = false
        mirrorY = false
        mirrorZ = false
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
        if mesh.indices.isEmpty { showGrid = true }
        mesh.computeTangents()
        faceVisibility = FaceVisibility()
        isolated = nil
        camera = nil
        currentEditor = nil
        session = SelectionSession()
        for item in mesh.objects { session.memory[item.id] = item.components }
        self.mesh = mesh
        var mats: [PaintMaterial]
        var skippedNormal = false
        if let pre = prebuilt {
            mats = pre
        } else {
            // Textures that came with the model become each material's starting layer.
            mats = mesh.materialNames.enumerated().map { (i, matName) -> PaintMaterial in
                let imp = i < mesh.imported.count ? mesh.imported[i] : ImportedMaterial()
                let r = ImportedTextures.makeMaterial(name: matName, imported: imp, defaultSize: (width, height))
                if r.skippedNormal { skippedNormal = true }
                return r.material
            }
            self.mesh.imported = [] // the encoded images aren't needed any more
        }
        if mats.isEmpty { mats = [PaintMaterial(name: "Default", width: width, height: height)] }
        while mats.count < mesh.materialNames.count {
            mats.append(PaintMaterial(name: mesh.materialNames[mats.count], width: width, height: height))
        }
        if skippedNormal {
            DispatchQueue.main.async {
                self.flash("Textures imported. Normal maps aren't (paint height instead).")
            }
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
        paintObject = nil
        lightDirection = SunGizmo.defaultDirection
        wire3DCache = [:]
        mirrorObject = nil
        mirrorOffset = .zero

        let device = GPU.shared.device
        vertexBuffer = mesh.vertices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride,
            options: .storageModeShared)
        indexBuffer = mesh.indices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride,
            options: .storageModeShared)

        undo.clear()
        nodes.reset()
        editingNodeLayer = nil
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

    // MARK: Painting support

    func positionMap(for index: Int) -> PositionMap {
        let m = materials[index]
        if let pm = m.positionMap { return pm }
        let pm = PositionMap(mesh: paintMesh, materialIndex: index, width: m.width, height: m.height)
        m.positionMap = pm
        return pm
    }

    /// What a brush on the model can reach: the position map without hidden objects and faces.
    func paintMap(for index: Int) -> PositionMap {
        let m = materials[index]
        if let pm = m.visibleMap { return pm }
        let full = positionMap(for: index)
        let base = showBaseForHiddenFaces
        let mesh = base ? self.mesh : paintMesh
        var parts = [Int: [Range<Int>]]()
        var hides = base
        for sub in mesh.submeshes where sub.materialIndex == index {
            let ranges = mesh.owner(sub).map(objectVisible) == false ? [] : faceVisibility.visibleRanges(sub, in: mesh)
            if ranges.reduce(0, { $0 + $1.count }) != sub.indexCount { hides = true }
            parts[sub.indexStart] = ranges
        }
        let pm = hides ? PositionMap(mesh: mesh, materialIndex: index, width: m.width, height: m.height, parts: parts) : full
        m.visibleMap = pm
        return pm
    }

    /// Model maps (position in texels, normal, curvature, AO, island, coverage) for node
    /// inputs. Cached per material; the completion runs on the main thread. Concurrent
    /// requests for one material share a single bake.
    func modelMaps(for index: Int, completion: @escaping (ModelMapData) -> Void) {
        guard let m = materials[safe: index] else { return }
        if let cached = m.modelMaps {
            completion(cached)
            return
        }
        m.modelMapWaiters.append(completion)
        startModelMapBake(m, index: index)
    }

    private func startModelMapBake(_ m: PaintMaterial, index: Int) {
        guard !m.modelMapBaking else { return }
        m.modelMapBaking = true
        let generation = m.modelMapGeneration
        let pm = positionMap(for: index)
        let meshCopy = paintMesh
        DispatchQueue.global(qos: .userInitiated).async {
            let data = ModelMapData.build(mesh: meshCopy, positionMap: pm)
            DispatchQueue.main.async {
                m.modelMapBaking = false
                if generation != m.modelMapGeneration {
                    // Mesh, UVs or size changed while baking; the result is stale.
                    if !m.modelMapWaiters.isEmpty, let i = self.materials.firstIndex(where: { $0 === m }) {
                        self.startModelMapBake(m, index: i)
                    }
                    return
                }
                m.modelMaps = data
                let waiters = m.modelMapWaiters
                m.modelMapWaiters = []
                for w in waiters { w(data) }
            }
        }
    }

    /// Drops every cached model map (curvature, AO, ...) so the next request re-bakes.
    func rebakeModelMaps() {
        for m in materials { m.positionMap = nil; m.invalidateModelMaps() }
    }

    /// UV wireframe as a line list (pairs of UV points) for a material.
    func wireframe(for index: Int) -> (buffer: MTLBuffer?, count: Int) {
        let m = materials[index]
        if let w = m.wireframe { return w }
        let mesh = showBaseForHiddenFaces ? self.mesh : paintMesh
        var seen = Set<UInt64>()
        var points: [SIMD2<Float>] = []
        for sub in mesh.submeshes where sub.materialIndex == index {
            if let id = paintObject,let i = mesh.owner(sub),mesh.objects[i].id != id { continue }
            if let i = mesh.owner(sub), !objectVisible(i) { continue }
            for range in faceVisibility.visibleRanges(sub, in: mesh) {
                for t in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                    let tri = [mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]]
                    for e in 0..<3 {
                        let a = tri[e], b = tri[(e + 1) % 3]
                        let key = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
                        if seen.insert(key).inserted {
                            points.append(mesh.vertices[Int(a)].uv)
                            points.append(mesh.vertices[Int(b)].uv)
                        }
                    }
                }
            }
        }
        let buffer = points.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared)
        let result = (buffer: buffer, count: points.count)
        m.wireframe = result
        return result
    }

    /// Model edges of one material as a line list in world space, for the 3D wireframe.
    func wireframe3D(for index: Int) -> (buffer: MTLBuffer?, count: Int) {
        if let w = wire3DCache[index] { return w }
        let mesh = showBaseForHiddenFaces ? self.mesh : paintMesh
        var seen = Set<UInt64>()
        var points: [SIMD4<Float>] = []
        // Weld by position so UV seams don't show as doubled edges.
        var weld: [SIMD3<Float>: UInt32] = [:]
        func id(_ i: UInt32) -> UInt32 {
            let p = mesh.vertices[Int(i)].position
            if let w = weld[p] { return w }
            weld[p] = i
            return i
        }
        for sub in mesh.submeshes where sub.materialIndex == index {
            if let i = mesh.owner(sub), !objectVisible(i) { continue }
            for range in faceVisibility.visibleRanges(sub, in: mesh) {
                for t in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                    let tri = [id(mesh.indices[t]), id(mesh.indices[t + 1]), id(mesh.indices[t + 2])]
                    for e in 0..<3 {
                        let a = tri[e], b = tri[(e + 1) % 3]
                        let key = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
                        if seen.insert(key).inserted {
                            points.append(SIMD4(mesh.vertices[Int(a)].position, 1))
                            points.append(SIMD4(mesh.vertices[Int(b)].position, 1))
                        }
                    }
                }
            }
        }
        let buffer = points.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<SIMD4<Float>>.stride,
            options: .storageModeShared)
        let result = (buffer: buffer, count: points.count)
        wire3DCache[index] = result
        return result
    }

    func sampleColor(material: Int, x: Int, y: Int) {
        guard material < materials.count else { return }
        let m = materials[material]
        guard x >= 0, y >= 0, x < m.width, y < m.height else { return }
        // Pick up every channel's value, so the brush reproduces this exact material.
        var b = brush
        for ch in Channel.allCases {
            b.setValue(ch, m.displayValue(ch, x, y))
        }
        brush = b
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
            brushSize = max(1, min(64, setup.size))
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

    /// Re-composites any changed materials into `commands`, before views draw with them.
    /// Views also run pending node layers here (`commands` must then be committed).
    func prepareFrame(_ commands: MTLCommandBuffer, evaluateNodes: Bool = true) {
        if evaluateNodes { nodes.tick(self, commands: commands) }
        for m in materials where m.compositeDirty {
            Compositor.shared.encode(m, commands)
            m.compositeDirty = false
        }
    }

    // MARK: Undo

    func performUndo() {
        // The node workspace has its own history; its session becomes one step on close.
        if editingNodeLayer != nil { return }
        endExposedParamDrag()
        let picking = undo.isSelection(redo: false)
        let changed = undo.undo(self) && !picking
        if changed { afterUndoRedo() }
        refreshUndoState(edited:changed)
    }

    func performRedo() {
        if editingNodeLayer != nil { return }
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
        if editingNodeLayer != nil { closeNodeWorkspace() }
        guard let i = materials.firstIndex(where: { $0.layers.find(layer) != nil }) else { return }
        materials[i].layers.update(layer) { $0.materializePaintGraph() }
        guard materials[i].layers.find(layer)?.hasGraph == true else { return }
        let m = materials[i]
        endExposedParamDrag()
        nodeOpenSnapshot = LayerSnapshot(material: i, layers: m.layers, activeLayerID: m.activeLayerID,
                                         editingMask: m.editingMask)
        floating = nil
        radialAt = nil
        editingNodeLayer = layer
        nodeInspect = nil
        nodes.setOpenLayer(layer)
    }

    /// Closes the workspace with the layer selected; one undo step if the graph changed.
    func closeNodeWorkspace() {
        guard let layer = editingNodeLayer else { return }
        let snap = nodeOpenSnapshot
        nodeOpenSnapshot = nil
        editingNodeLayer = nil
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

    // MARK: Layers

    /// `refusingLoops`: if the edit would make a node layer read itself, it is undone and a
    /// toast says why.
    func editLayers(undoable: Bool = true, refusingLoops: Bool = false, _ body: (PaintMaterial) -> Void) {
        guard !materials.isEmpty else { return }
        let m = activeMaterialObject
        let before = LayerSnapshot(material: activeMaterial, layers: m.layers,
                                   activeLayerID: m.activeLayerID, editingMask: m.editingMask)
        let baseWasSelected = m.baseSelected
        body(m)
        if refusingLoops, NodeDependencies.introducesCycle(from: before.layers, to: m.layers) {
            m.layers = before.layers
            m.activeLayerID = before.activeLayerID
            m.baseSelected = baseWasSelected
            m.editingMask = before.editingMask
            flash(NodeDependencies.selfReadMessage)
            return
        }
        if undoable { undo.push(before) }
        m.compositeDirty = true
        refreshUndoState()
        noteChange()
        requestRedraw()
    }

    func selectBase() {
        editLayers(undoable: false) { m in m.baseSelected = true; m.maskView = false }
    }

    func selectLayer(_ id: UUID) {
        editLayers(undoable: false) { m in
            guard m.baseSelected || m.activeLayerID != id, let layer = m.layers.find(id) else { return }
            m.activeLayerID = id
            m.editingMask = layer.isFill || layer.isAdjustment
            m.maskView = false
        }
    }

    func addLayer() {
        editLayers { m in
            var node = LayerNode.paint(name: m.nextLayerName(), width: m.width, height: m.height)
            node.materializePaintGraph()
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
    }

    func addGroup() {
        editLayers { m in
            let node = LayerNode.group(name: m.nextGroupName(), children: [])
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
    }

    static let lockedMessage = "This layer is locked."

    /// True (after flashing the lock toast) if a lock forbids editing this layer of the
    /// active material. Nil (no layer) is never refused.
    func refusedByLock(_ id: UUID?) -> Bool {
        guard !materials.isEmpty, let id, activeMaterialObject.layers.isLocked(id) else { return false }
        flash(Self.lockedMessage)
        return true
    }

    /// Locks or unlocks a layer or group (one undo step). A layer inside a locked group
    /// can't be changed: only the locked group can be unlocked.
    func toggleLock(_ id: UUID) {
        guard !materials.isEmpty, let node = activeMaterialObject.layers.find(id) else { return }
        let layers = activeMaterialObject.layers
        if let p = layers.location(of: id)?.parent, layers.isLocked(p) {
            flash(Self.lockedMessage)
            return
        }
        let on = !node.locked
        editLayers { m in m.layers.update(id) { n in n.locked = on } }
    }

    func duplicateActive() {
        guard !materials.isEmpty, let id = activeMaterialObject.activeLayerID else { return }
        duplicateLayer(id)
    }

    /// Adds an unlocked copy just above the layer (above its group if that's locked) and
    /// selects it.
    func duplicateLayer(_ id: UUID) {
        guard !materials.isEmpty, let layer = activeMaterialObject.layers.find(id) else { return }
        editLayers { m in
            let copy = layer.duplicated()
            m.insert(copy, above: id)
            m.activeLayerID = copy.id
        }
    }

    func deleteActive() {
        guard !materials.isEmpty, let id = activeMaterialObject.activeLayerID else { return }
        deleteLayer(id)
    }

    /// Deletes a layer or group. Refused if it's locked or holds a locked layer. If the
    /// selection goes with it, the next layer is selected.
    func deleteLayer(_ id: UUID) {
        guard !materials.isEmpty, let node = activeMaterialObject.layers.find(id) else { return }
        if refusedByLock(id) { return }
        if node.children.containsLock() { flash(Self.lockedMessage); return }
        editLayers { m in
            let selectionGoes = m.activeLayerID.map { m.layers.isSelfOrDescendant($0, of: id) } ?? true
            let loc = m.layers.location(of: id)
            m.layers.removeNode(id)
            guard selectionGoes else { return }
            m.editingMask = false
            guard let loc = loc else { m.activeLayerID = m.layers.first?.id; return }
            let sibs = m.layers.siblings(parent: loc.parent)
            if loc.index < sibs.count {
                m.activeLayerID = sibs[loc.index].id
            } else if !sibs.isEmpty {
                m.activeLayerID = sibs[sibs.count - 1].id
            } else {
                m.activeLayerID = loc.parent ?? m.layers.first?.id
            }
        }
    }

    /// Drag and drop: one undo step, nothing happens if the move isn't allowed.
    func moveLayer(_ id: UUID, to target: UUID, _ pos: DropPosition) {
        guard !materials.isEmpty else { return }
        var probe = activeMaterialObject.layers
        if probe.find(id) != nil, probe.find(target) != nil, !probe.canMove(id, to: target, pos) {
            flash(Self.lockedMessage)
            return
        }
        guard probe.move(id, to: target, pos) else { return }
        editLayers(refusingLoops: true) { m in
            m.layers.move(id, to: target, pos)
            if pos == .inside { m.layers.update(target) { $0.isExpanded = true } }
        }
    }

    func setLayerVisible(_ id: UUID, _ visible: Bool) {
        editLayers { m in _ = m.layers.update(id) { n in n.visible = visible } }
    }

    func toggleExpanded(_ id: UUID) {
        editLayers(undoable: false) { m in _ = m.layers.update(id) { n in n.isExpanded.toggle() } }
    }

    func renameLayer(_ id: UUID, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !refusedByLock(id) else { return }
        editLayers { m in _ = m.layers.update(id) { n in n.name = trimmed } }
    }

    func groupLayer(_ id: UUID) {
        if refusedByLock(id) { return }
        editLayers(refusingLoops: true) { m in
            guard let loc = m.layers.location(of: id), let node = m.layers.removeNode(id) else { return }
            let group = LayerNode.group(name: m.nextGroupName(), children: [node])
            m.layers.insertNode(group, parent: loc.parent, at: loc.index)
        }
    }

    func ungroup(_ id: UUID) {
        if refusedByLock(id) { return }
        editLayers(refusingLoops: true) { m in
            guard let loc = m.layers.location(of: id), let group = m.layers.find(id), group.isGroup else { return }
            m.layers.removeNode(id)
            for (k, child) in group.children.enumerated() {
                m.layers.insertNode(child, parent: loc.parent, at: loc.index + k)
            }
            if m.activeLayerID == id { m.activeLayerID = group.children.first?.id }
        }
    }

    /// Call when a slider drag starts, so the whole drag is one undo step.
    func beginLayerPropertyEdit() {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { _ in }
    }

    func setLayerOpacity(_ value: Float) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers(undoable: false) { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in n.opacity = value }
        }
    }

    /// Live change of one channel's blend (nil = every channel). Call beginLayerPropertyEdit()
    /// first for undo.
    func setChannelBlend(_ ch: Channel?, _ b: ChannelBlend) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers(undoable: false) { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                for c in ch.map({ [$0] }) ?? Channel.allCases {
                    if b.isDefault { n.channelBlend[c] = nil } else { n.channelBlend[c] = b }
                }
            }
            m.dirtyChannels.formUnion(ch.map { [$0] } ?? Set(Channel.allCases))
        }
    }

    func setLayerLockAlpha(_ on: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in n.lockAlpha = on }
        }
    }

    func setLayerChannel(_ channel: Channel, _ on: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                if on { n.enabledChannels.insert(channel) } else { n.enabledChannels.remove(channel) }
            }
        }
    }

    func addMask(white: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            let v: UInt8 = white ? 255 : 0
            let mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(v, v, v, 255))
            m.layers.update(id) { n in
                n.mask = mask
                if n.hasPaintSource { n.nodeGraph?.attachPaintMask() }
            }
            m.editingMask = true
        }
    }

    func removeMask() {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                n.mask = nil
                if n.hasPaintSource, var graph = n.nodeGraph {
                    if let source = graph.maskID { graph.remove(source) }
                    if let output = graph.outputNode { graph.disconnect(to: output.id, socket: "Mask") }
                    n.nodeGraph = graph
                    n.processedMask = nil
                }
                if n.procedural != nil {
                    if !n.hasPaintSource { n.nodeGraph = nil }
                    n.procedural = nil
                }
            }
            m.editingMask = false
        }
    }

    func invertMask() {
        guard let id = activeLayerIDForEdit, !refusedByLock(id),
              let source = activeMaterialObject.activeLayer?.mask else { return }
        if activeMaterialObject.activeLayer?.procedural != nil {
            editLayers { m in m.layers.update(id) { $0.procedural?.inverted.toggle() } }
            return
        }
        // Layer snapshots share images. Replace the image so undo retains the original.
        let mask = source.copy()
        var bytes = source.pixels
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let v = 255 - bytes[i]
            bytes[i] = v
            bytes[i + 1] = v
            bytes[i + 2] = v
        }
        mask.replacePixels(bytes)
        editLayers { m in m.layers.update(id) { $0.mask = mask } }
    }

    func paintLayer(_ id: UUID) {
        editLayers(undoable: false) { m in
            guard let layer = m.layers.find(id) else { return }
            m.activeLayerID = id
            m.editingMask = layer.isFill || layer.isAdjustment
            m.maskView = false
        }
    }

    func paintMask(_ id: UUID) {
        if let layer = activeMaterialObject.layers.find(id), layer.hasPaintSource,
           layer.mask == nil, layer.nodeGraph?.hasMaskOutput == true {
            guard !refusedByLock(id) else { return }
            editLayers { m in
                m.activeLayerID = id
                m.layers.update(id) { n in
                    n.mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(repeating: 255))
                    n.procedural = ProceduralMask(generated: n.processedMask ?? PixelImage(width: m.width, height: m.height),
                                                  corrections: PixelImage(width: m.width, height: m.height))
                    n.nodeGraph?.attachPaintMask(corrections: true)
                }
                m.editingMask = true
                m.maskView = false
            }
            return
        }
        selectMask(id, toggleView: false)
    }
    func toggleMaskView(_ id: UUID) { selectMask(id, toggleView: true) }

    private func selectMask(_ id: UUID, toggleView: Bool) {
        guard !materials.isEmpty, let target = activeMaterialObject.layers.find(id), target.mask != nil || target.resolvedMask != nil else { return }
        editLayers(undoable: false) { m in
            m.activeLayerID = id
            m.editingMask = m.activeLayer?.mask != nil
            m.maskView = toggleView && !m.maskView
        }
    }

    func maskViewLayer(material: Int) -> UUID? {
        guard materials.indices.contains(material) else { return nil }
        let m = materials[material]
        return m.maskView && m.activeLayer?.resolvedMask != nil ? m.activeLayerID : nil
    }

    func maskViewTexture(material: Int) -> MTLTexture? {
        guard maskViewLayer(material: material) != nil else { return nil }
        return materials[material].activeLayer?.resolvedMask?.gpuTexture()
    }

    var paintingMask: Bool {
        guard !materials.isEmpty else { return false }
        let m = activeMaterialObject
        return !m.baseSelected && m.editingMask && m.activeLayer?.mask != nil
    }

    var displayedBrushColor: Color {
        let c = Self.swatchColor(brush: brush.color, onMask: paintingMask)
        return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
    }

    static func swatchColor(brush: SIMD4<UInt8>, onMask: Bool) -> SIMD4<UInt8> {
        guard onMask else { return brush }
        let g = Painter.maskGray(brush)
        return SIMD4(g, g, g, 255)
    }

    /// The selected layer, if a layer (not the base) is selected.
    var activeLayerIDForEdit: UUID? {
        guard !materials.isEmpty, !activeMaterialObject.baseSelected else { return nil }
        return activeMaterialObject.activeLayerID
    }

    func refreshUndoState(edited:Bool = true) {
        if canUndo != undo.canUndo { canUndo = undo.canUndo }
        if canRedo != undo.canRedo { canRedo = undo.canRedo }
        if edited { markEdited() }
    }

    // MARK: Project files and autosave

    /// Schedules an autosave a few seconds after the last change.
    func markEdited() {
        editSerial &+= 1
        if !unsaved { unsaved = true }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.autosaveNow() }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func autosaveNow() {
        autosaveWork?.cancel()
        autosaveWork = nil
        guard !materials.isEmpty else { return }
        AutosaveStore.shared.save(ProjectFile.snapshot(self))
    }

    /// The whole project as a .pxpaint file.
    func projectData() throws -> Data {
        try ProjectFile.encode(ProjectFile.snapshot(self))
    }

    func openProject(url: URL) {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let decoded = try ProjectFile.decode(try Data(contentsOf: url))
                DispatchQueue.main.async {
                    self.apply(decoded)
                    self.projectURL = url
                    self.isLoading = false
                    self.flash("Opened \(decoded.modelName).")
                }
            } catch {
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func apply(_ d: ProjectFile.Decoded) {
        load(mesh: d.mesh, name: d.modelName, width: 64, height: 64, materials: d.materials)
        let st = d.settings
        brush = st.brush
        brushSize = max(1, min(64, st.brushSize))
        dynamics = st.dynamics ?? BrushDynamics()
        brushShape = st.roundBrush ? .round : .square
        pressureMode = PressureMode(rawValue: st.pressureMode) ?? .size
        activeMaterial = min(max(0, st.activeMaterial), max(0, materials.count - 1))
        viewMode = ViewMode(rawValue: st.viewMode) ?? .lit
        lightDirection = d.lightDirection
    }

    /// Adds an image file as a new layer on one channel of the active material.
    /// Scalar channels use the image's brightness.
    func importImageLayer(data: Data, name: String, channel: Channel) {
        guard !materials.isEmpty, let src = PixelImage.decodeRGBA(data) else {
            errorMessage = "That image couldn't be read."
            return
        }
        let m = activeMaterialObject
        let original = Self.sourceImage(src, channel: channel)
        let img = original.resizedNearest(width: m.width, height: m.height)
        editLayers { mat in
            var node = LayerNode.paint(name: name, width: mat.width, height: mat.height)
            node.images = [channel: img]
            node.sources = [channel: original]
            mat.insertAboveActive(node)
            mat.activeLayerID = node.id
            mat.editingMask = false
        }
        if src.width != m.width || src.height != m.height {
            flash("Source preserved. Preview scaled from \(src.width)×\(src.height) to \(m.width)×\(m.height).")
        }
    }

    // MARK: Materials

    func resizeActive(width: Int, height: Int) {
        activeMaterialObject.resize(width: width, height: height)
        let m = activeMaterialObject
        for var node in m.layers.allPaintLayers where !node.sources.isEmpty {
            if refreshSources(&node, all: true) { m.layers.update(node.id) { $0 = node } }
        }
        nodes.sizeChanged(material: activeMaterial)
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
            _ = (doc.wireColor, doc.wireOpacity, doc.paintObject, doc.editingNodeLayer)
            _ = (doc.nodeInspect, doc.nodeThumbnailRevision, doc.projectionOpen, doc.pickedProjection)
        }) { $0.requestRedraw() }
        Watch.follow(self, { doc in
            _ = (doc.display3D, doc.orthographic, doc.xrayOpacity, doc.showGrid, doc.gridOpacity, doc.show3DWire)
            _ = (doc.stencil, doc.stencilVisible, doc.stencilEditing, doc.stencilOverlayOpacity, doc.frameRequest)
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
        undo.pushGeometry(mesh.vertices)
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
        if let id = isolated,!mesh.objects.contains(where:{ $0.id == id }) { isolated = nil }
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
        undo.pushScene(SceneState(self))
        installScene(next)
        refreshUndoState()
    }
}
