import SwiftUI
import Metal
import simd

enum MeshMode: String, CaseIterable { case object = "Object", vertex = "Vertex", edge = "Edge", face = "Face" }
enum MeshAction: String, CaseIterable { case move = "Move", rotate = "Rotate", scale = "Scale" }

/// Render vertices retain their own UVs and shading. Pair opposing triangle sides
/// to identify shared corners across seams without welding isolated point contacts.
struct EditTopology {
    struct Side: Hashable {
        let a, b: SIMD3<Float>
        let fromLayer, toLayer:Int
    }
    let corner: [Int]
    let points: [Int]
    let edges: [SIMD2<Int>]
    let sides: [Int]
    let faceID: [Int]
    let partners: [Int:Int]
    let wireIndices: [UInt32]
    let wireRanges: [Range<Int>]

    init(_ mesh: MeshData) {
        let ids = mesh.indices.map { Int($0) }
        var roots = Array(mesh.vertices.indices)
        func root(_ v: Int) -> Int {
            var i = v
            while roots[i] != i { i = roots[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) {
            let x = root(a), y = root(b)
            roots[max(x,y)] = min(x,y)
        }
        var open: [Side: SIMD2<Int>] = [:]
        func next(_ i: Int) -> Int { i % 3 == 2 ? i - 2 : i + 1 }
        // An overlapping duplicate must never weld to its source, even at an open seam.
        let boundaries = Set(mesh.objects.map { $0.indices.lowerBound })
        var layers = [Int:Int]()
        for item in mesh.objects {
            if let tags = item.rimLayers {
                for (k,layer) in tags where k >= 0 && k < item.indices.count {
                    layers[item.indices.lowerBound+k] = layer
                }
            }
        }
        for i in ids.indices {
            if boundaries.contains(i) { open.removeAll(keepingCapacity: true) }
            let a = ids[i], b = ids[next(i)]
            let p = mesh.vertices[a].position, q = mesh.vertices[b].position
            let x = layers[i] ?? 0, y = layers[next(i)] ?? 0
            if p == q && x == y { continue }
            if let other = open.removeValue(forKey: Side(a:q,b:p,fromLayer:y,toLayer:x)) {
                join(a, other.y)
                join(b, other.x)
            } else { open[Side(a:p,b:q,fromLayer:x,toLayer:y)] = SIMD2(a,b) }
        }
        let canonical = mesh.vertices.indices.map(root)
        corner = canonical
        let verts = ids.map { canonical[$0] }
        points = verts
        var faces = Array(0..<(ids.count/3))
        var mates: [Int:Int] = [:]
        var interior = Set<Int>()
        for pair in mesh.quads {
            guard let diagonal = mesh.diagonal(pair) else { continue }
            faces[pair.y] = pair.x
            mates[pair.x] = pair.y
            interior.insert(diagonal.x)
            interior.insert(diagonal.y)
        }
        faceID = faces
        partners = mates
        var lines: [UInt32] = [], ranges: [Range<Int>] = []
        for sub in mesh.submeshes {
            let start = lines.count
            for i in sub.indexStart..<(sub.indexStart+sub.indexCount) where !interior.contains(i) {
                lines.append(mesh.indices[i])
                lines.append(mesh.indices[next(i)])
            }
            ranges.append(start..<lines.count)
        }
        wireIndices = lines
        wireRanges = ranges
        var unique: [SIMD2<Int>: Int] = [:], list: [SIMD2<Int>] = [], mapping: [Int] = []
        for i in verts.indices {
            if interior.contains(i) { mapping.append(-1); continue }
            let a = verts[i], b = verts[next(i)]
            let key = SIMD2(min(a,b), max(a,b))
            if unique[key] == nil { unique[key] = list.count; list.append(key) }
            mapping.append(unique[key]!)
        }
        edges = list
        sides = mapping
    }

    func targets(_ mode: MeshMode, _ selection: Set<Int>) -> Set<Int> {
        switch mode {
        case .object: return selection.isEmpty ? [] : Set(corner)
        case .vertex: return selection
        case .edge: return Set(selection.flatMap { [edges[$0].x, edges[$0].y] })
        case .face: return Set(selection.flatMap { faceVertices($0) })
        }
    }

    func transform(_ source: MeshData, targets: Set<Int>, action: MeshAction, axes: Set<Int>, value: Float,
                   viewAxis: SIMD3<Float> = SIMD3(0,0,1), translation: SIMD3<Float>? = nil,
                   frame: simd_quatf = simd_quatf(real: 1, imag: .zero), rotateObjects: Set<Int> = [], pivot: SIMD3<Float>? = nil,
                   soft: [Int: Float] = [:]) -> MeshData {
        guard !targets.isEmpty, value.isFinite, value != (action == .scale ? 1 : 0) else { return source }
        var center = SIMD3<Float>.zero
        for i in targets.sorted() { center += source.vertices[i].position }
        center /= Float(targets.count)
        if let pivot { center = pivot }
        // Present Blender Z-up coordinates over the existing Y-up renderer.
        let directions: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
        guard !axes.isEmpty else { return source }
        let direction = directions.indices.filter { axes.contains($0) }.reduce(SIMD3<Float>.zero) { $0 + directions[$1] }
        let mask = direction * direction
        func masked(_ v: SIMD3<Float>) -> SIMD3<Float> {
            frame.act(frame.inverse.act(v) * mask)
        }
        // Two enabled axes describe a plane. Spin about its normal to preserve depth.
        let spin: SIMD3<Float>
        if axes.count == 3 { spin = viewAxis }
        else if let normal = directions.indices.first(where: { !axes.contains($0) }), axes.count == 2 {
            spin = frame.act(directions[normal])
        } else { spin = frame.act(direction) }
        let rotation = simd_quatf(angle: value * .pi / 180, axis: spin)
        let delta = masked(translation ?? frame.act(direction * value))
        var result = source
        if action == .rotate {
            for i in rotateObjects {
                let q = rotation * source.objects[i].rotation
                result.objects[i].orientation = q.normalized.vector
            }
        }
        func vector(_ v: SIMD3<Float>) -> SIMD3<Float> {
            switch action {
            case .move: return v
            case .rotate: return rotation.act(v)
            case .scale: return v + masked(v)*(value-1)
            }
        }
        for i in rotateObjects {
            let previous = source.objects[i].transform
            let linear = previous?.linear ?? matrix_identity_float3x3
            let matrix = simd_float3x3(columns: (vector(linear.columns.0),vector(linear.columns.1),vector(linear.columns.2)))
            let translation = previous?.offset ?? .zero
            let offset = action == .move ? translation + delta : center + vector(translation-center)
            result.objects[i].transform = ObjectTransform(matrix,offset)
            guard let p = source.objects[i].origin else { continue }
            switch action {
            case .move: result.objects[i].origin = p + delta
            case .rotate: result.objects[i].origin = center + rotation.act(p-center)
            case .scale: result.objects[i].origin = p + masked(p-center)*(value-1)
            }
        }
        let whole = soft.isEmpty && targets.count == Set(corner).count
        var affected = Set<Int>()
        for i in soft.isEmpty ? 0..<0 : corner.indices {
            guard let w = soft[corner[i]] else { continue }
            let p = source.vertices[i].position
            switch action {
            case .move: result.vertices[i].position = p + delta * w
            case .rotate: result.vertices[i].position = center + simd_quatf(angle: value * w * .pi / 180, axis: spin).act(p - center)
            case .scale: result.vertices[i].position = p + masked(p - center) * (value - 1) * w
            }
        }
        for i in corner.indices where targets.contains(corner[i]) {
            let p = source.vertices[i].position
            switch action {
            case .move: result.vertices[i].position = p + delta
            case .rotate: result.vertices[i].position = center + rotation.act(p - center)
            case .scale: result.vertices[i].position = p + masked(p-center) * (value-1)
            }
            if whole {
                let n = source.vertices[i].normal
                if action == .rotate { result.vertices[i].normal = rotation.act(n) }
                if action == .scale && simd_length_squared(n) > 0 {
                    result.vertices[i].normal = simd_normalize(n + masked(n) * (1/value-1))
                }
            }
        }
        if !whole {
            for i in stride(from: 0, to: points.count, by: 3) {
                if (i...i+2).contains(where: { targets.contains(points[$0]) || soft[points[$0]] != nil }) {
                    for k in i...i+2 { affected.insert(Int(source.indices[k])) }
                }
            }
            for i in affected { result.vertices[i].normal = .zero }
            result.computeNormalsIfMissing()
        }
        // Once the cap has separated, ordinary geometric welding works again.
        // Drop temporary tags so subsequent cuts can connect to the rim.
        if !whole {
            for (i,item) in result.objects.enumerated() {
                guard let tags = item.rimLayers else { continue }
                var byPosition = [SIMD3<Float>:Int]()
                var coincident = false
                for k in item.indices {
                    let layer = tags[k-item.indices.lowerBound] ?? 0
                    let p = result.vertices[Int(result.indices[k])].position
                    if let previous = byPosition[p], previous != layer { coincident = true; break }
                    byPosition[p] = layer
                }
                if !coincident { result.objects[i].rimLayers = nil }
            }
        }
        result.computeTangents()
        return result
    }
}

final class ModelEdit: ObservableObject {
    @Published var drawing: CurveDraft? { didSet { refreshCurve() } }
    @Published var control: Int?
    /// What was selected before a curve was opened or drawn.
    var beforeCurve: SelectionState?
    var curvePreview: GeneratedMesh?
    var curveBase: MeshData?
    var curveIssue: String?
    typealias CurveStep = (recipe: CurveSurface, control: Int?)
    var curveUndo = [CurveStep]()
    var curveRedo = [CurveStep]()
    weak var uvEditor: UVEditor?
    let doc: PaintDocument
    var topology: EditTopology { didSet { wireBuffer = nil } }
    var displayTopology: EditTopology { surfaceTopology ?? topology }
    private var surfaceTopology: EditTopology?
    private(set) var surfaceIndices: MTLBuffer?
    private(set) var surfaceResult: MeshResult?
    @Published var surfaceTool: SurfaceTool?
    @Published var segments = 1
    @Published var profile: Float = 0.42
    @Published var slideDirection = 0
    @Published var cutCount = 1
    @Published var individual = false
    @Published var surfaceAxis = -1
    @Published var issue: String?

    // Every width/offset is absolute against the selection at tool launch.
    // History keeps mesh snapshots in the document and only small control values here.
    struct SurfaceValues: Equatable {
        var amount: Float
        var segments: Int
        var profile: Float
        var direction: Int
        var cuts: Int
        var axis: Int
        var individual: Bool
        var applied: Bool
    }
    struct SurfaceStep {
        let session: UUID
        let before: SurfaceValues
        let after: SurfaceValues
    }
    private var surfaceSession = UUID()
    private var surfaceBase: SceneState?
    private var baseVertices: MTLBuffer?
    private var baseIndices: MTLBuffer?
    private var savedSurface: SurfaceValues?
    private var surfaceValues: SurfaceValues {
        SurfaceValues(amount:value,segments:segments,profile:profile,direction:slideDirection,
                      cuts:cutCount,axis:surfaceAxis,individual:individual,applied:surfaceResult != nil)
    }

    private func restoreSurface(_ state: SurfaceValues) {
        clearSurface()
        value = state.amount
        segments = state.segments
        profile = state.profile
        slideDirection = state.direction
        cutCount = state.cuts
        surfaceAxis = state.axis
        individual = state.individual
        savedSurface = state
        if state.applied { refreshSurface() }
        noteSurfaceSelection()
    }

    /// What the tool's last finished change left selected. The selection itself stays on the
    /// faces the tool started from until it's done.
    private var surfaceSelection: SelectionState?
    private func noteSurfaceSelection() {
        surfaceSelection = surfaceResult.map { SelectionState(self,mode:$0.mode,ids:$0.selection) }
    }

    // A completed drag, keypad entry or geometry control change is one document edit.
    // Keep the session alive so the next change adjusts the same feature.
    private func checkpointSurface(cancelled: Bool) {
        guard let tool = surfaceTool, !tool.immediate, let previous = savedSurface,
              var next = surfaceBase else { return }
        if cancelled || (surfaceResult == nil && (value != 0 || tool == .cut)) {
            let message = issue
            restoreSurface(previous)
            if !cancelled { issue = message }
            return
        }
        let current = surfaceValues
        guard current != previous else { return }
        if !current.applied && !previous.applied {
            // Options chosen before the first stroke have not changed the mesh.
            savedSurface = current
            return
        }
        if let result = surfaceResult {
            next.mesh = result.mesh
        }
        guard next.mesh.validScene(), next.mesh.validQuads() else {
            restoreSurface(previous)
            issue = "Invalid mesh."
            return
        }
        let step = SurfaceStep(session:surfaceSession,before:previous,after:current)
        doc.undo.pushScene(SceneState(doc),surface:step,selection:selectionForUndo)
        doc.installScene(next)
        doc.refreshUndoState()
        savedSurface = current
        noteSurfaceSelection()
        if !current.applied { clearSurface() }
    }

    func surfaceHistory(redo: Bool) {
        guard let tool = surfaceTool, !tool.immediate, redo ? doc.canRedo : doc.canUndo else { return }
        if doc.undo.isSelection(redo: redo) {
            endSurface(false)
            if redo { doc.performRedo() } else { doc.performUndo() }
            if !selection.isEmpty { beginSurface(tool) }
            return
        }
        let step = doc.undo.surfaceStep(redo:redo)
        if redo { doc.performRedo() } else { doc.performUndo() }
        if let step, step.session == surfaceSession {
            restoreSurface(redo ? step.after : step.before)
        } else {
            // Crossing the start of the tool invalidates its source selection.
            endSurface(false)
            rebuildScene()
            restore(doc.undo.landed)
        }
    }

    func beginSurface(_ tool: SurfaceTool) {
        guard action == nil, !selection.isEmpty, mode == .edge || mode == .face || (mode == .vertex && (tool == .merge || tool == .slide)) else { return }
        start(.move)
        surfaceTool = tool
        slideDirection = 0
        cutCount = 1
        segments = 1
        profile = 0.42
        surfaceAxis = -1
        individual = false
        issue = nil
        surfaceSession = UUID()
        surfaceBase = SceneState(doc)
        baseVertices = doc.vertexBuffer
        baseIndices = doc.indexBuffer
        savedSurface = surfaceValues
        if tool == .slide { return }
        if tool == .cut || tool == .merge || tool == .dissolve { refreshSurface(); return }
        if tool == .bridge { refreshSurface() }
    }

    private func clearSurface() {
        preview = nil
        buffer = nil
        surfaceIndices = nil
        surfaceResult = nil
        surfaceTopology = nil
        wireBuffer = nil
        issue = nil
    }

    private func previewSurface(_ tool: SurfaceTool) {
        clearSurface()
        guard let base = surfaceBase else { return }
        // During a zero or invalid drag the source topology is displayed. The
        // document may already contain a checkpoint with different submeshes.
        defer {
            if surfaceResult == nil, savedSurface?.applied == true {
                preview = base.mesh
                buffer = baseVertices
                surfaceIndices = baseIndices
            }
        }
        guard value != 0 || tool == .cut || tool.immediate else { return }
        do {
            let r: MeshResult
            switch tool {
            case .slide:
                guard let id = selection.first else { return }
                r = try topology.slide(base.mesh, mode: mode, id: id, direction: slideDirection, amount: value)
            case .merge:
                r = try mergeSelection()
            case .bridge:
                r = try topology.bridge(base.mesh, selected: selection)
            case .dissolve:
                r = try topology.dissolve(base.mesh, selected: selection)
            case .bevel:
                r = try topology.bevel(base.mesh, selected: selection, width: value, segments: segments,
                                       profile: profile)
            case .cut:
                guard let seed = selection.first else { return }
                r = try topology.cut(base.mesh, seed: seed, count: cutCount, slide: value)
            case .inset:
                r = try topology.inset(base.mesh, selected: selection, width: value, individual: individual)
            case .extrude:
                r = try topology.extrude(base.mesh, mode: mode, selected: selection, distance: value,
                                         axis: surfaceAxis < 0 ? nil : surfaceAxis, individual: individual)
            }
            let mesh = r.mesh
            let device = GPU.shared.device
            guard let vb = device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared),
                  let ib = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 4, options: .storageModeShared) else {
                issue = "Insufficient memory for preview."
                return
            }
            surfaceIndices = ib
            buffer = vb
            preview = mesh
            surfaceResult = r
            surfaceTopology = EditTopology(mesh)
            issue = r.notice
        } catch ModelingError.invalid(let message) { issue = message }
        catch { issue = "Cannot preview this selection." }
    }

    func extrudeInPlace() {
        guard surfaceTool == .extrude else { return }
        // Finish any prior distance adjustment. The new rim is its own undo entry.
        let separate = individual
        endSurface(false)
        do {
            let output = try topology.extrude(doc.mesh,mode:mode,selected:selection,distance:0,
                                              axis:nil,individual:separate)
            doc.changeScene { $0.mesh = output.mesh }
            topology = EditTopology(doc.mesh)
            mode = output.mode
            selection = output.selection
            armed = true
            start(.scale)
        } catch ModelingError.invalid(let reason) { doc.flash(reason); beginSurface(.extrude) }
        catch { doc.flash("Unable to extrude this selection."); beginSurface(.extrude) }
    }

    func refreshSurface() { update(value, snap: false) }

    private func endSurface(_ apply: Bool) {
        if surfaceTool?.immediate == false {
            if apply { checkpointSurface(cancelled:false) }
            if !apply, let savedSurface { restoreSurface(savedSurface) }
            if let result = surfaceResult, let surfaceTopology {
                topology = surfaceTopology
                selection = result.selection
                mode = result.mode
            }
        } else if apply, let result = surfaceResult {
            doc.changeScene { $0.mesh = result.mesh }
            if let surfaceTopology { topology = surfaceTopology }
            selection = result.selection
            mode = result.mode
        }
        clearSurface()
        surfaceBase = nil
        baseVertices = nil
        baseIndices = nil
        savedSurface = nil
        surfaceSelection = nil
        surfaceTool = nil
        action = nil
        targets.removeAll()
    }

    private var wireBuffer: MTLBuffer?
    func wireIndexBuffer() -> MTLBuffer? {
        let topology = displayTopology
        if wireBuffer == nil && !topology.wireIndices.isEmpty {
            wireBuffer = GPU.shared.device.makeBuffer(bytes: topology.wireIndices, length: topology.wireIndices.count * 4, options: .storageModeShared)
        }
        return wireBuffer
    }
    var isolated: Set<UUID>? {
        get { doc.isolated }
        set {
            guard newValue != doc.isolated else { return }
            objectWillChange.send()
            doc.isolated = newValue
        }
    }

    /// Shows only these objects, and keeps them selected.
    func isolate(_ objects: Set<Int>) {
        guard mode == .object, !busy, !objects.isEmpty else { return }
        changingSelection {
            releaseIdle()
            if selection != objects { selection = objects }
        }
        isolated = Set(objects.map { doc.mesh.objects[$0].id })
    }

    func endIsolation() {
        releaseIdle()
        isolated = nil
        // One that was hidden goes back to being hidden.
        if mode == .object { selection = selection.filter { visible($0) } }
        else if doc.mesh.objects.indices.contains(where: { scope?.contains(doc.mesh.objects[$0].id) == true && !visible($0) }) { select(nil) }
    }
    @Published var creation: Creation?
    var faceVisibility: FaceVisibility {
        get { doc.faceVisibility }
        set { doc.faceVisibility = newValue }
    }
    @Published var rotationLocked = false
    var focusRequest:UUID?
    func focusObject(_ index:Int) {
        guard doc.mesh.objects.indices.contains(index), visible(index) else { return }
        focusRequest = doc.mesh.objects[index].id
        doc.requestRedraw()
    }
    @Published var expandedObjects = false { didSet { doc.hierarchyOpen = expandedObjects } }
    var scope: Set<UUID>?
    var objectOrder = [UUID]()
    @Published var mode = MeshMode.object
    @Published var mergeTarget = MergeTarget.center
    @Published var mergeDistance: Float = 0.001
    private var selectionStart: SelectionState?

    struct SelectionState: Equatable {
        let mode: MeshMode
        let scope: Set<UUID>?
        let objects: [UUID]
        let uvMode: UVSelection?
        let material: Int
        let ids: Set<Int>
        let order: [Int]

        init(_ editor: ModelEdit) {
            scope = editor.scope
            objects = editor.objectOrder
            mode = editor.mode
            uvMode = editor.uvEditor?.mode
            material = editor.uvEditor?.chart.material ?? editor.doc.activeMaterial
            ids = editor.regionSelection
            order = uvMode == nil ? editor.selectionOrder : []
        }

        /// The same place, with something else selected.
        init(_ editor: ModelEdit, mode: MeshMode, ids: Set<Int>) {
            scope = editor.scope
            objects = editor.objectOrder
            self.mode = mode
            uvMode = nil
            material = editor.doc.activeMaterial
            self.ids = ids
            order = ids.sorted()
        }

        var estimatedBytes: Int { ids.count * 32 + order.count * 8 }
    }

    /// Set while the selection has already been cleared to make way for an edit.
    var heldSelection: SelectionState?

    /// What an edit made now should bring back when it's undone.
    var selectionForUndo: SelectionState? {
        if let heldSelection { return heldSelection }
        if surfaceTool != nil { return surfaceSelection ?? SelectionState(self) }
        // An editor that hasn't caught up with the model has nothing useful to say.
        guard topology.points.count == doc.mesh.indices.count else { return nil }
        return SelectionState(self)
    }

    /// Selects what was selected when a change was made. False if that was in the other kind of view.
    @discardableResult func restore(_ state: SelectionState?) -> Bool {
        guard let state, (state.uvMode == nil) == (uvEditor == nil) else { return false }
        if uvEditor == nil {
            let count: Int
            switch state.mode {
            case .object: count = doc.mesh.objects.count
            case .vertex: count = doc.mesh.vertices.count
            case .edge: count = topology.edges.count
            case .face: count = topology.faceID.count
            }
            guard state.ids.allSatisfy({ $0 >= 0 && $0 < count }) else { return false }
        }
        restoreSelection(state)
        return true
    }

    func restoreSelection(_ state: SelectionState) {
        releaseIdle()
        let moved = scope != state.scope
        scope = state.scope
        objectOrder = state.objects
        if let uv = uvEditor, let mode = state.uvMode {
            if moved || uv.chart.material != state.material { uv.showMaterial(state.material) }
            uv.mode = mode
            uv.select(state.ids)
        } else {
            mode = state.mode
            selection = state.ids
            selectionOrder = state.order
            retainVisibleSelection()
        }
        doc.requestRedraw()
    }

    func beginSelection() { selectionStart = SelectionState(self) }

    func endSelection(cancelled: Bool = false) {
        guard let start = selectionStart else { return }
        selectionStart = nil
        let end = SelectionState(self)
        guard drawing == nil, start != end else { return }
        if cancelled { restoreSelection(start); return }
        doc.undo.pushSelection(self, from: start, to: end)
        doc.refreshUndoState(edited:false)
    }

    func changingSelection(_ change: () -> Void) {
        if selectionStart != nil { change(); return }
        beginSelection()
        change()
        endSelection()
    }

    func discardSelectionHistory() {
        selectionStart = nil
        doc.undo.discardSelections(for: self)
        doc.refreshUndoState(edited:false)
    }

    private(set) var selectionOrder = [Int]()
    @Published var selection = Set<Int>() {
        didSet {
            if selection != oldValue { creation = nil }
            selectionOrder.removeAll { !selection.contains($0) }
            selectionOrder += selection.subtracting(oldValue).sorted()
        }
    }
    @Published var action: MeshAction?
    @Published private(set) var axes: Set<Int> = [0,1,2]
    private(set) var pivot = SIMD3<Float>.zero
    @Published var knife = false
    @Published var regionTool = RegionTool.tap
    @Published var selectionOp = SelectionOp.replace
    @Published var brushRadius: CGFloat = 32
    enum Display: String, CaseIterable {
        case orientation = "Face orientation", material = "Material preview", solid = "Solid", wire = "Wireframe", xray = "X-ray"
    }
    var orthographic: Bool {
        get { doc.orthographic }
        set { doc.orthographic = newValue }
    }
    var showGrid: Bool {
        get { doc.showGrid }
        set { doc.showGrid = newValue }
    }
    var display: Display {
        get { doc.display3D }
        set { doc.display3D = newValue }
    }
    var through: Bool { display == .wire || display == .xray }
    @Published var armed = false
    @Published var local = false
    private var staged: MeshData?
    private var owner: Int?
    var busy: Bool { surfaceTool != nil || preview != nil }
    var frame: simd_quatf {
        if local, let owner, (staged ?? doc.mesh).objects.indices.contains(owner) {
            return (staged ?? doc.mesh).objects[owner].rotation
        }
        return simd_quatf(real: 1, imag: .zero)
    }

    func releaseIdle() {
        if !busy && action != nil { finish(false) }
    }

    func retarget() {
        guard armed, !busy else { return }
        let op = action ?? .move
        let constraint = axes, increment = step, adjusting = action != nil
        releaseIdle()
        start(op)
        if adjusting { axes = constraint; step = increment }
    }

    func switchSpace() {
        guard let action, surfaceTool == nil else { return }
        stage(action, axes)
        local.toggle()
    }

    var gizmoCenter: SIMD3<Float> { pivot + movement }

    /// Selecting a handle sets the same constraint shown by the precision panel.
    func constrainToHandle(_ axis: Int) {
        guard let action, (0...2).contains(axis) else { return }
        if action == .rotate && axes.count == 2 && !axes.contains(axis) { return }
        guard axes.contains(axis), axes.count > 1 else { return }
        axes = [axis]
        if action == .move {
            dragDirection = nil
            update([movement.x, -movement.z, movement.y][axis], snap: false)
        } else { update(value, snap: false) }
    }

    var cameraAxis = SIMD3<Float>(0,0,1)
    private var viewAxis = SIMD3<Float>(0,0,1)
    private(set) var movement = SIMD3<Float>.zero
    private var dragDirection: SIMD3<Float>?

    func toggleAxis(_ axis: Int) {
        guard (0...2).contains(axis) else { return }
        if axes.contains(axis) {
            guard axes.count > 1 else { return }
            axes.remove(axis)
        } else { axes.insert(axis) }
        if action == .move, dragDirection != nil {
            if axes.count == 1, let axis = axes.first {
                dragDirection = nil
                update([movement.x, -movement.z, movement.y][axis], snap: false)
            } else {
                move(to: movement, snap: false)
            }
        } else { update(value, snap: false) }
    }

    func move(to offset: SIMD3<Float>, snap: Bool = true) {
        guard action == .move else { return }
        var d = frame.inverse.act(offset)
        for i in 0..<3 {
            if !axes.contains([0,2,1][i]) { d[i] = 0 }
            else if snap && step > 0 { d[i] = (d[i] / step).rounded() * step }
        }
        let length = simd_length(d)
        guard length.isFinite, length <= 1_000_000 else { return }
        dragDirection = length > 0 ? frame.act(d / length) : nil
        update(length, snap: false)
    }
    @Published var value: Float = 0
    @Published var step: Float = 0
    // Numeric modifier drafts never enter the document or its undo stack.
    @Published private(set) var modifierDraft: GeneratedMesh?
    private var pendingModifier: (index: Int, item: MeshModifier)?
    private var modifierScheduled = false

    func previewModifier(_ index: Int, _ item: MeshModifier?) {
        guard let item, item.enabled, !busy else {
            pendingModifier = nil
            if modifierDraft != nil { modifierDraft = nil }
            return
        }
        pendingModifier = (index, item)
        guard !modifierScheduled else { return }
        modifierScheduled = true
        // Coalesce Pencil samples before evaluating expensive stacks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
            self?.renderModifierDraft()
        }
    }

    func renderModifierDraft() {
        modifierScheduled = false
        guard let (index, item) = pendingModifier else { return }
        pendingModifier = nil
        var mesh = doc.mesh
        guard mesh.objects.indices.contains(index),
              let slot = mesh.objects[index].modifiers?.firstIndex(where: { $0.id == item.id }) else { return }
        mesh.objects[index].modifiers?[slot] = item
        modifierDraft = try? GeneratedMesh(mesh.evaluated())
    }

    // The shaded result can have a different vertex count and ordering from
    // the editable geometry. Component picking always uses original indices.
    func viewportResult(picking: Bool) -> GeneratedMesh? {
        if picking && mode != .object { return nil }
        if let curvePreview { return curvePreview }
        guard !showBaseForHiddenFaces else { return nil }
        if let modifierDraft { return modifierDraft }
        if preview != nil { return generatedPreview }
        if let uvEditor, uvEditor.liveCorners != nil { return uvEditor.modifierPreview }
        return doc.generated
    }

    private(set) var generatedPreview: GeneratedMesh?
    private(set) var preview: MeshData? {
        didSet {
            generatedPreview = nil
            if let preview, preview.hasModifiers, !showBaseForHiddenFaces {
                generatedPreview = try? GeneratedMesh(preview.evaluated())
            }
        }
    }
    private(set) var buffer: MTLBuffer?
    private var targets = Set<Int>()
    /// How much the points around the selection move with it.
    private(set) var softWeights = [Int: Float]()
    /// What the drag just landed on.
    var snapSpot: SIMD3<Float>?

    var softSelection: SoftSelection {
        get { doc.softSelection }
        set {
            objectWillChange.send()
            doc.softSelection = newValue
            if newValue.on && newValue.radius == nil { doc.softSelection.radius = span * 0.4 }
            weighSurroundings()
            if action != nil && surfaceTool == nil { update(value, snap: false) }
            doc.requestRedraw()
        }
    }

    private func weighSurroundings() {
        let soft = doc.softSelection
        guard soft.on, mode != .object, action != nil, surfaceTool == nil, let radius = soft.radius else {
            softWeights = [:]
            return
        }
        softWeights = topology.falloff(doc.mesh, targets: targets, radius: radius, shape: soft.shape)
    }

    /// Keeps a movement to the axes in use.
    func masked(_ v: SIMD3<Float>) -> SIMD3<Float> {
        var d = frame.inverse.act(v)
        for i in 0..<3 where !axes.contains([0,2,1][i]) { d[i] = 0 }
        return frame.act(d)
    }

    /// The points that land on things: each selected one while there are few, otherwise the pivot.
    var snapSources: [SIMD3<Float>] {
        let mesh = staged ?? doc.mesh
        return targets.count <= 8 ? targets.sorted().map { mesh.vertices[$0].position } : [pivot]
    }

    /// Everything in sight that isn't moving along.
    func snapField(_ screen: @escaping (SIMD3<Float>) -> SIMD2<Float>?) -> MoveSnap? {
        guard doc.snapTarget == .points || doc.snapTarget == .edges else { return nil }
        let mesh = doc.mesh
        var still = Set<Int>()
        for (i, item) in mesh.objects.enumerated() where visible(i) {
            for v in item.vertices where topology.corner[v] == v && !targets.contains(v) && softWeights[v] == nil { still.insert(v) }
        }
        if doc.snapTarget == .points {
            return MoveSnap(points: still.sorted().map { mesh.vertices[$0].position }, edges: [], screen: screen)
        }
        let edges = topology.edges.filter { still.contains($0.x) && still.contains($0.y) }
        return MoveSnap(points: [], edges: edges.map { (mesh.vertices[$0.x].position, mesh.vertices[$0.y].position) }, screen: screen)
    }
    var neutral: Float { action == .scale ? 1 : 0 }
    var factor: Float { (surfaceTool == .cut || surfaceTool == .slide) ? 100 : action == .move ? doc.unit.perMeter : 1 }
    /// `value` as the panel shows it.
    var shownValue: Float { shown(value) }
    func shown(_ x: Float) -> Float {
        action == .move && surfaceTool != .cut && surfaceTool != .slide ? doc.unit.shown(x) : x * factor
    }
    var span: Float = 1
    var range: ClosedRange<Float> {
        if surfaceTool == .bevel { return 0...span/2 }
        if surfaceTool == .slide { return 0...0.99 }
        if surfaceTool == .cut { return -0.95...0.95 }
        switch action {
        case .rotate: return -180...180
        case .scale: return 0.01...4
        default: return -span...span
        }
    }

    init(_ doc: PaintDocument, restoring:Bool = false) {
        self.doc = doc
        topology = EditTopology(doc.mesh)
        expandedObjects = doc.hierarchyOpen || doc.mesh.indices.isEmpty
        let b = doc.mesh.bounds()
        span = max(0.001, simd_length(b.max-b.min) / 2)
        if restoring {
            selectionOp = doc.session.operation
            if let ids = doc.session.scope {
                scope = ids
                objectOrder = doc.session.objects
                loadComponents()
            } else { restoreObjects(doc.session.objects) }
        }
    }

    func restoreObjects(_ ids:[UUID]) {
        let items = doc.mesh.objects
        let order = ids.compactMap { id in items.firstIndex { $0.id == id } }.filter { visible($0) }
        selection = Set(order)
        selectionOrder = order
    }

    func select(_ id: Int?) {
        if armed { releaseIdle() }
        guard action == nil else { return }
        guard let id else { selection.removeAll(); return }
        if !selection.insert(id).inserted { selection.remove(id) }
    }

    // Freeze the previous adjustment in memory, leaving the document and undo stack untouched.
    private func stage(_ op: MeshAction, _ constraint: Set<Int>) {
        staged = preview
        pivot += movement
        movement = .zero
        dragDirection = nil
        viewAxis = cameraAxis
        if action != op { step = 0 }
        action = op
        axes = constraint
        value = neutral
    }

    func chooseTransform(_ op: MeshAction) {
        guard surfaceTool == nil, action != op else { return }
        if action == nil { start(op) }
        else { stage(op, [0,1,2]) }
    }

    func useHandle(_ op: MeshAction, _ constraint: Set<Int>) {
        guard action != nil, surfaceTool == nil else { return }
        stage(op, constraint)
    }

    enum Pivot: String, CaseIterable {
        case origin = "Origin", median = "Median", bounds = "Bounds", world = "World"
    }
    @Published var pivotMode = Pivot.origin

    func setOrigin(_ point: SIMD3<Float>) {
        guard !busy, mode == .object, selection.count == 1, let i = selection.first else { return }
        releaseIdle()
        doc.changeScene { $0.mesh.objects[i].origin = point }
        pivotMode = .origin
        armed = true
        retarget()
    }

    func lockedAxes(_ op:MeshAction) -> Set<Int> {
        guard mode == .object else { return [] }
        return selection.reduce(into:Set<Int>()) { result,i in
            if doc.mesh.objects.indices.contains(i),let locked = doc.mesh.objects[i].axisLocks?[op.rawValue] {
                result.formUnion(locked)
            }
        }
    }

    func start(_ op: MeshAction) {
        if mode != .object { creation = nil }
        guard !selection.isEmpty, action == nil else { return }
        if mode == .object {
            targets = objectTargets(selectedObjects)
        } else { targets = topology.targets(mode, selection) }
        guard !targets.isEmpty else { return }
        if let first = targets.min() {
            owner = doc.mesh.objects.firstIndex { $0.vertices.contains(first) }
        }
        pivot = targetCenter(targets)
        switch pivotMode {
        case .origin:
            if mode == .object, selection.count == 1, let i = selection.first, let p = doc.mesh.objects[i].origin { pivot = p }
        case .world: pivot = .zero
        case .bounds:
            var low = SIMD3<Float>(repeating: Float.infinity), high = -low
            for i in targets {
                let p = doc.mesh.vertices[i].position
                low = simd_min(low,p)
                high = simd_max(high,p)
            }
            pivot = (low+high)/2
        case .median: break
        }
        axes = [0,1,2]
        movement = .zero
        dragDirection = nil
        viewAxis = cameraAxis
        action = op
        value = neutral
        step = 0
        weighSurroundings()
    }

    func update(_ input: Float, snap: Bool = true) {
        guard let action, input.isFinite else { return }
        let v = snap && step > 0 ? (input / step).rounded() * step : input
        guard v.isFinite, abs(v) <= 1_000_000 else { return }
        value = action == .scale ? max(0.001,v) : v
        if surfaceTool == .bevel { value = max(0,v) }
        if surfaceTool == .slide { value = min(0.99,max(0,v)) }
        if surfaceTool == .cut { value = min(0.95,max(-0.95,v)) }
        if let surfaceTool { previewSurface(surfaceTool); return }
        if action == .move {
            let defaultDirection = SIMD3<Float>(axes.contains(0) ? 1 : 0, axes.contains(2) ? 1 : 0, axes.contains(1) ? -1 : 0)
            movement = (dragDirection ?? frame.act(defaultDirection)) * value
        }
        if value == neutral && staged == nil { preview = nil; buffer = nil; return }
        let locks = lockedAxes(action)
        var allowed = axes.subtracting(locks)
        if action == .rotate && !locks.isEmpty {
            let requested = axes.count == 2 ? Set([0,1,2]).subtracting(axes) : axes
            allowed = requested.subtracting(locks)
            if allowed.count == 2 { allowed = [] }
        }
        guard !allowed.isEmpty else { preview = nil; buffer = nil; return }
        let mesh = topology.transform(staged ?? doc.mesh, targets: targets, action: action, axes: allowed,
                                      value: value, viewAxis: viewAxis, translation: movement,
                                      frame: frame, rotateObjects: mode == .object ? selectedObjects : [], pivot: pivot,
                                      soft: softWeights)
        preview = mesh
        buffer = GPU.shared.device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared)
    }

    func endAdjustment(cancelled: Bool = false) {
        if surfaceTool != nil { checkpointSurface(cancelled:cancelled); return }
        guard let op = action else { return }
        let snap = step, constraint = axes
        finish(!cancelled)
        start(op)
        axes = constraint
        step = snap
    }

    func finish(_ apply: Bool) {
        if surfaceTool != nil { endSurface(apply); return }
        if apply, let preview {
            if preview.objects != doc.mesh.objects {
                doc.changeScene { $0.mesh = preview }
                creation?.revision = doc.geometryRevision
            } else {
                doc.commitGeometry(preview.vertices)
            }
        }
        staged = nil
        preview = nil
        buffer = nil
        action = nil
        targets.removeAll()
        softWeights = [:]
        snapSpot = nil
    }
}

extension ModelEdit {
    /// What a transform moves: the selected objects, and the children that follow them.
    var selectedObjects: Set<Int> { doc.mesh.branch(selection) }
    /// What's selected and nothing else.
    var pickedObjects: Set<Int> { doc.mesh.picked(selection) }

    func visible(_ i: Int) -> Bool {
        let mesh = doc.mesh
        if curvePreview != nil && i == mesh.objects.count { return true }
        return doc.objectVisible(i)
    }

    struct Creation {
        let shape: PrimitiveShape
        let id: UUID
        let base: MeshData
        let slot: Int
        var revision: Int
    }

    // Preserve the active transform across history. Object indices can shift
    // after undoing hierarchy changes, so retarget by persistent identity.
    func modelHistory(_ redo:Bool) {
        guard !busy, redo ? doc.canRedo : doc.canUndo else { return }
        let picking = doc.undo.isSelection(redo:redo)
        let old = doc.mesh, oldMode = mode
        let op = action, mask = axes, snap = step
        let order = selectionOrder
        let isolation = isolated
        let corners = oldMode == .object ? [] : selectedCorners
        releaseIdle()
        if redo { doc.performRedo() } else { doc.performUndo() }
        if !picking {
            rebuildScene()
            let mesh = doc.mesh
            isolated = mesh.stillThere(isolation)
            if restore(doc.undo.landed) {
                // The step knew what was selected.
            } else if oldMode == .object {
                selectionOrder = []
                let ids = order.compactMap { i -> Int? in
                    guard old.objects.indices.contains(i) else { return nil }
                    return mesh.objects.firstIndex { $0.id == old.objects[i].id }
                }
                selection = Set(ids)
                selectionOrder = ids
            } else if old.indices == mesh.indices && old.quads == mesh.quads &&
                        old.objects.map({ $0.id }) == mesh.objects.map({ $0.id }) {
                selection = Set(order)
                selectionOrder = order
                retainVisibleSelection()
            } else if mesh.sameFaces(as: old) {
                selection = Set(corners.map { component($0,mode) }).subtracting([-1])
                retainVisibleSelection()
            }
        }
        if let op, !selection.isEmpty {
            start(op)
            axes = mask
            step = snap
        }
    }

    func rebuildScene() {
        creation = nil
        topology = EditTopology(doc.mesh)
        selection = []
        // The UV view rebuilds this whenever it reloads, which shouldn't end isolation.
        if uvEditor == nil { isolated = nil }
        let b = doc.mesh.bounds()
        span = max(0.001, simd_length(b.max-b.min) / 2)
    }

    func deleteObject(_ id:UUID) {
        guard let index = doc.mesh.objects.firstIndex(where:{ $0.id == id }) else { return }
        deleteObjects([index])
    }

    /// One undo step. Children and paint materials are kept.
    func deleteObjects(_ chosen:Set<Int>) {
        let indices = chosen.filter { doc.mesh.objects.indices.contains($0) }.sorted(by:>)
        guard !busy, drawing == nil, !indices.isEmpty else { return }
        // Dismiss the old selection before publishing any shorter geometry arrays.
        releaseIdle()
        heldSelection = selectionForUndo
        defer { heldSelection = nil }
        selection = []
        creation = nil
        focusRequest = nil
        for i in indices { previewModifier(i,nil) }
        // Last first, so the earlier ones keep their places.
        sceneChange { for i in indices { $0.remove(i) } }
    }

    func sceneChange(_ body: (inout SceneState) -> Void) {
        releaseIdle()
        guard action == nil else { return }
        doc.changeScene(body)
        rebuildScene()
        mode = .object
    }

    func addPrimitive(_ shape: PrimitiveShape, size: Float, segments: Int, options: ShapeOptions = ShapeOptions()) {
        releaseIdle()
        guard action == nil, size.isFinite, size > 0 else { return }
        var base = doc.mesh
        armed = false
        knife = false
        regionTool = .tap
        sceneChange { $0.add(shape, size: size, segments: segments, options: options) }
        guard doc.mesh.objects.count == base.objects.count + 1, let item = doc.mesh.objects.last else { return }
        selection = [doc.mesh.objects.count-1]
        base.materialNames = doc.mesh.materialNames
        creation = Creation(shape: shape, id: item.id, base: base, slot: doc.activeMaterial, revision: doc.geometryRevision)
        armed = true
        doc.requestFrame()
    }

    // Rebuild from the pre-add mesh, keeping the original undo entry, object ID and paint slot.
    func adjustPrimitive(id: UUID, size: Float, segments: Int, options: ShapeOptions) {
        guard !busy else { return }
        releaseIdle()
        guard var current = creation, current.id == id, current.revision == doc.geometryRevision,
              doc.mesh.objects.last?.id == id, doc.activeMaterial == current.slot,
              action == nil, mode == .object, size.isFinite, size > 0 else { return }
        var next = SceneState(doc)
        let previous = doc.mesh.objects.last!
        next.mesh = current.base
        next.appendPrimitive(current.shape, size: size, segments: segments, options: options, slot: Submesh.unassigned)
        let k = next.mesh.objects.count-1
        var restored = previous
        restored.vertices = next.mesh.objects[k].vertices
        restored.indices = next.mesh.objects[k].indices
        next.mesh.objects[k] = restored
        if let transform = previous.transform {
            let normals = transform.linear.inverse.transpose
            for v in restored.vertices {
                let source = next.mesh.vertices[v]
                next.mesh.vertices[v].position = transform.linear * source.position + transform.offset
                next.mesh.vertices[v].normal = simd_normalize(normals * source.normal)
            }
            next.mesh.computeTangents()
        }
        guard next.mesh.validScene(), next.mesh.validQuads() else { return }
        doc.installScene(next)
        topology = EditTopology(doc.mesh)
        let b = doc.mesh.bounds()
        span = max(0.001, simd_length(b.max-b.min) / 2)
        current.revision = doc.geometryRevision
        creation = current
        retarget()
    }
}
