import SwiftUI
import simd
import Metal

enum UVSelection: String, CaseIterable {
    case vertex = "Vertex", edge = "Edge", face = "Face", island = "Island"
}

final class UVEditor: ObservableObject {
    var projectionView = matrix_identity_float4x4
    var projectionAspect: Float = 1
    let doc: PaintDocument
    private(set) var revision:Int
    let model: ModelEdit
    @Published var chart: UVChart { didSet { sheetRevision += 1 } }
    /// Counts changes to the layout, so the sheet knows when to redraw its outline.
    private(set) var sheetRevision = 0
    @Published var mode = UVSelection.face { didSet { select([]) } }
    @Published private(set) var selected = Set<Int>()
    @Published var transformTool = UVTransform.select {
        didSet { model.regionTool = RegionTool(rawValue:transformTool.rawValue) ?? .tap }
    }
    @Published private var chosenMargin: Int?
    /// Room between packed islands, in pixels. Until it's changed it suits the texture's size and style.
    var margin: Int {
        get {
            let m = doc.activeMaterialObject
            return chosenMargin ?? AutoUV.gap(max(m.width, m.height), smooth: m.smooth)
        }
        set { chosenMargin = newValue }
    }
    @Published var equalDensity = true
    static let packRotateKey = "uv.packRotate", packScaleKey = "uv.packScale"
    /// Packing may turn islands a quarter, and resize them to fill the sheet.
    @Published var packRotates = UserDefaults.standard.object(forKey: UVEditor.packRotateKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(packRotates, forKey: Self.packRotateKey) }
    }
    @Published var packScales = UserDefaults.standard.object(forKey: UVEditor.packScaleKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(packScales, forKey: Self.packScaleKey) }
    }
    static let pixelSnapKey = "uv.pixelSnap"
    /// Moving and scaling by dragging stay on the material's pixel grid.
    @Published var pixelSnap = UserDefaults.standard.bool(forKey: UVEditor.pixelSnapKey) {
        didSet { UserDefaults.standard.set(pixelSnap, forKey: Self.pixelSnapKey) }
    }
    /// Smart unwrap: the most a face may lean away from the rest of its island, in degrees.
    @Published var smartAngle: Float = 66
    @Published var keepSeams = false
    /// The projection being placed, until it's applied or cancelled.
    @Published var projection: UVProjectionShape? {
        didSet {
            guard projection != oldValue else { return }
            model.objectWillChange.send()
            refreshProjection()
        }
    }
    @Published var projectionLaidOut = true { didSet { if projectionLaidOut != oldValue { refreshProjection() } } }
    @Published var projectionSeams = true
    @Published var projectionProblem: String?
    /// The faces it covers; empty means everything shown.
    var projectionFaces = Set<Int>()
    var projecting = false
    var projectionStale = false
    @Published var inspection = UVInspection.layout {
        didSet { model.objectWillChange.send() }
    }
    @Published var processing = false
    @Published var fit = 0
    @Published var uv: [UVPoint] { didSet { sheetRevision += 1 } }
    /// What the hierarchy had selected when this view opened.
    let openedWith: Set<UUID>
    private(set) var affected = Set<Int>()

    init(_ doc: PaintDocument) {
        self.doc = doc
        revision = doc.geometryRevision
        let m = ModelEdit(doc)
        m.mode = .face
        model = m
        var shown = Self.startingObjects(doc)
        if let ids = doc.session.scope {
            shown = doc.session.objects.filter { ids.contains($0) }
            shown += ids.subtracting(shown)
        }
        m.scope = Set(shown)
        m.objectOrder = shown
        openedWith = Set(shown)
        let c = Self.objectChart(doc,shown:Set(shown),preferred:doc.activeMaterial,topology:m.topology)
        chart = c
        uv = c.coordinates
        m.uvEditor = self
        m.selectionOp = doc.session.operation
        if doc.session.scope != nil {
            m.loadComponents()
            let saved = m.selection
            let type = m.mode
            mode = UVSelection(rawValue:type.rawValue) ?? .face
            select(type == .vertex ? Set(visibleCorners.filter { saved.contains(c.topo.points[$0]) }.map { c.vertex[$0] }) : saved)
        }
    }

    // Per-corner preview keeps both sides of a split independent without rebuilding
    // topology or invalidating the document's paint maps on every Pencil sample.
    private(set) var modifierPreview: GeneratedMesh?
    private(set) var liveCorners: MTLBuffer?
    func preview(_ values: [UVPoint]) {
        let mesh = chart.mesh
        guard values.count == mesh.indices.count, !values.isEmpty,
              let buffer = GPU.shared.device.makeBuffer(length:values.count*MemoryLayout<Vertex>.stride,options:.storageModeShared) else { return }
        let dst = buffer.contents().bindMemory(to:Vertex.self,capacity:values.count)
        for i in values.indices {
            var v = mesh.vertices[Int(mesh.indices[i])]
            v.uv = values[i]
            dst[i] = v
        }
        modifierPreview = nil
        if doc.generated != nil, !model.showBaseForHiddenFaces,
           let updated = try? chart.updating(values, seams: chart.markedEdges, pins: chart.pinned) {
            modifierPreview = try? GeneratedMesh(updated.evaluated())
        }
        liveCorners = buffer
        uv = values
        model.objectWillChange.send()
    }

    func cancelPreview() {
        modifierPreview = nil
        liveCorners = nil
        uv = chart.coordinates
        model.objectWillChange.send()
    }

    /// Every UV of the objects shown, whichever materials they use.
    private static func objectChart(_ doc:PaintDocument,shown:Set<UUID>,preferred:Int,topology:EditTopology) -> UVChart {
        let mesh = doc.mesh
        let visible = visibleBatches(doc).filter { batch in mesh.owner(batch).map { shown.contains(mesh.objects[$0].id) } ?? false }
        let slot = visible.contains { $0.materialIndex == preferred } ? preferred :
            (visible.first?.materialIndex ?? doc.activeMaterial)
        return UVChart(mesh,material:slot,topo:topology,batches:Set(visible.map(\.indexStart)))
    }

    private static func visibleBatches(_ doc:PaintDocument) -> [Submesh] {
        let mesh = doc.mesh
        return mesh.submeshes.filter { batch in
            guard let owner = mesh.owner(batch) else { return false }
            return mesh.objects[owner].selectionLocked != true && doc.objectVisible(owner)
        }
    }

    /// The Model view's selected objects, or else one that uses the active material.
    private static func startingObjects(_ doc:PaintDocument) -> [UUID] {
        let mesh = doc.mesh, batches = visibleBatches(doc)
        let drawn = Set(batches.compactMap { mesh.owner($0) })
        var result = [UUID]()
        for id in doc.session.objects {
            guard let i = mesh.objects.firstIndex(where:{ $0.id == id }) else { continue }
            for k in mesh.picked([i]).sorted() where drawn.contains(k) && !result.contains(mesh.objects[k].id) {
                result.append(mesh.objects[k].id)
            }
        }
        if !result.isEmpty { return result }
        let batch = batches.first { $0.materialIndex == doc.activeMaterial } ?? batches.first
        return batch.flatMap { mesh.owner($0) }.map { [mesh.objects[$0].id] } ?? []
    }

    func selectAllVisible(invert:Bool = false) {
        let ids = Set(visibleCorners.map(key)).subtracting([-1])
        choose(invert ? ids.subtracting(selected) : ids)
    }

    func showMaterial(_ index:Int) {
        if doc.materials.indices.contains(index) { doc.activeMaterial = index }
        reload(preferred:index)
    }

    func reload(preferred:Int? = nil) {
        revision = doc.geometryRevision
        projection = nil
        projectionProblem = nil
        modifierPreview = nil
        liveCorners = nil
        model.rebuildScene()
        visibilityRevision = -1
        // Undo can bring back a scene without any of these objects.
        if let ids = model.scope, !ids.isEmpty, !doc.mesh.objects.contains(where:{ ids.contains($0.id) }) {
            model.objectOrder = Self.startingObjects(doc)
            model.scope = Set(model.objectOrder)
        }
        let slot = preferred ?? (chart.material == Submesh.unassigned ? Submesh.unassigned : doc.activeMaterial)
        chart = Self.objectChart(doc,shown:model.scope ?? [],preferred:slot,topology:model.topology)
        uv = chart.coordinates
        select([])
    }

    // Keep the full chart for topology and storage. Filter only the visible
    // sheet, so a temporarily hidden face never creates a permanent seam.
    private var visibilityRevision = -1
    private var sheetTriangles = [Int]()
    private var sheetCorners = [Int]()
    private var sheetSeams = Set<Int>()

    private func updateVisibility() {
        let visibility = doc.faceVisibility
        guard visibilityRevision != visibility.revision else { return }
        visibilityRevision = visibility.revision
        if visibility.isEmpty || visibility.showHidden {
            sheetTriangles = chart.triangles
            sheetCorners = chart.corners
        } else {
            sheetCorners = []
            for sub in chart.mesh.submeshes where chart.batches?.contains(sub.indexStart) == true {
                for range in visibility.visibleRanges(sub, in: chart.mesh) {
                    sheetCorners.append(contentsOf: range)
                }
            }
            sheetTriangles = sheetCorners.compactMap { $0 % 3 == 0 ? $0 / 3 : nil }
        }
        sheetSeams = chart.markedEdges.intersection(sheetCorners.map { chart.topo.sides[$0] })
    }

    var visibleTriangles: [Int] { updateVisibility(); return sheetTriangles }
    var visibleCorners: [Int] { updateVisibility(); return sheetCorners }
    var visibleSeams: Set<Int> { updateVisibility(); return sheetSeams }

    func key(_ i: Int) -> Int {
        switch mode {
        case .vertex: return chart.vertex[i]
        case .edge: return chart.topo.sides[i]
        case .face: return chart.topo.faceID[i/3]
        case .island: return chart.island[i/3]
        }
    }

    func choose(_ ids: Set<Int>, mode newMode: UVSelection? = nil) {
        model.changingSelection {
            if let newMode { mode = newMode }
            select(ids)
        }
    }

    // Only the overlay is filtered. Picking still uses the full visible sheet.
    // Expand a hit on either triangle of a quad to the complete editable face.
    private(set) var overlayTriangles = [Int]()
    private(set) var overlayVertices = [Int]()

    private func updateOverlay(hits: [Int]) {
        guard !hits.isEmpty else {
            overlayTriangles = []
            overlayVertices = []
            return
        }
        let faces = Set(hits.map { chart.topo.faceID[$0 / 3] })
        overlayTriangles = visibleTriangles.filter { faces.contains(chart.topo.faceID[$0]) }
        var seen = Set<Int>()
        overlayVertices = []
        for t in overlayTriangles {
            for i in (3*t)..<(3*t+3) where seen.insert(chart.vertex[i]).inserted {
                overlayVertices.append(i)
            }
        }
    }

    var activeFace: Int?
    var lastIsland:Int?
    @Published var angleStep:Float = 0

    func select(_ ids: Set<Int>) {
        let added = ids.subtracting(selected)
        if mode == .face, let face = added.min() { activeFace = face }
        else if mode != .face || !ids.contains(activeFace ?? -1) { activeFace = nil }
        let hits = visibleCorners.filter { ids.contains(key($0)) }
        if let corner = hits.first(where:{ added.contains(key($0)) }) { lastIsland = chart.island[corner/3] }
        else if hits.isEmpty { lastIsland = nil }
        selected = Set(hits.map(key))
        updateOverlay(hits: hits)
        var roots = Set(hits.map { chart.vertex[$0] })
        if mode == .edge { for i in hits { roots.insert(chart.vertex[EditTopology.next(i)]) } }
        affected = Set(chart.corners.filter { roots.contains(chart.vertex[$0]) })
        model.mode = mode == .vertex ? .vertex : (mode == .edge ? .edge : .face)
        switch mode {
        case .vertex: model.selection = Set(hits.map { chart.topo.points[$0] })
        case .edge: model.selection = selected
        case .face, .island: model.selection = Set(hits.map { chart.topo.faceID[$0/3] })
        }
    }

    func tap(_ corner: Int?) {
        guard let corner else { select([]); return }
        let id = key(corner)
        if id < 0 { return }
        select(model.selectionOp.combine(selected,[id]))
    }

    func history(_ redo: Bool) {
        if projection != nil { cancelProjection(); return }
        let picking = doc.undo.isSelection(redo: redo)
        let old = doc.mesh, face = activeFace
        let chosen = selected.isEmpty ? [] : visibleCorners.filter { selected.contains(key($0)) }
        if redo { doc.performRedo() } else { doc.performUndo() }
        guard !picking else { return }
        reload()
        if model.restore(doc.undo.landed) { return }
        guard !chosen.isEmpty, doc.mesh.sameFaces(as: old) else { return }
        select(Set(chosen.map(key)).subtracting([-1]))
        if mode == .face, let face, selected.contains(face) { activeFace = face }
    }
}
