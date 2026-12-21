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
    let model: ModelEdit
    @Published var chart: UVChart
    @Published var mode = UVSelection.face { didSet { select([]) } }
    @Published private(set) var selected = Set<Int>()
    var additive: Bool {
        get { model.selectionOp == .add }
        set { model.selectionOp = newValue ? .add : .replace }
    }
    @Published var transformTool = UVTransform.select {
        didSet { model.regionTool = transformTool == .brush ? .brush : .tap }
    }
    @Published var margin = 2
    @Published var equalDensity = true
    @Published var inspection = UVInspection.layout {
        didSet { model.objectWillChange.send() }
    }
    @Published var processing = false
    @Published var fit = 0
    @Published var uv: [UVPoint]
    private(set) var affected = Set<Int>()

    init(_ doc: PaintDocument) {
        self.doc = doc
        let m = ModelEdit(doc)
        m.mode = .face
        model = m
        let c = UVChart(doc.mesh,material:doc.activeMaterial,topo:m.topology)
        chart = c
        uv = c.coordinates
        m.uvEditor = self
    }

    // Per-corner preview keeps both sides of a split independent without rebuilding
    // topology or invalidating the document's paint maps on every Pencil sample.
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
        liveCorners = buffer
        uv = values
        model.objectWillChange.send()
    }

    func cancelPreview() {
        liveCorners = nil
        uv = chart.coordinates
        model.objectWillChange.send()
    }

    func reload() {
        liveCorners = nil
        model.rebuildScene()
        chart = UVChart(doc.mesh,material:doc.activeMaterial,topo:model.topology)
        uv = chart.coordinates
        select([])
    }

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

    func select(_ ids: Set<Int>) {
        selected = ids
        let hits = chart.corners.filter { ids.contains(key($0)) }
        var roots = Set(hits.map { chart.vertex[$0] })
        if mode == .edge { for i in hits { roots.insert(chart.vertex[EditTopology.next(i)]) } }
        affected = Set(chart.corners.filter { roots.contains(chart.vertex[$0]) })
        model.mode = mode == .vertex ? .vertex : (mode == .edge ? .edge : .face)
        switch mode {
        case .vertex: model.selection = Set(hits.map { chart.topo.points[$0] })
        case .edge: model.selection = ids
        case .face, .island: model.selection = Set(hits.map { chart.topo.faceID[$0/3] })
        }
    }

    func tap(_ corner: Int?) {
        guard let corner else { if model.selectionOp == .replace { select([]) }; return }
        let id = key(corner)
        if id < 0 { return }
        select(model.selectionOp.combine(selected,[id]))
    }

    func history(_ redo: Bool) {
        let picking = doc.undo.isSelection(redo: redo)
        if redo { doc.performRedo() } else { doc.performUndo() }
        if !picking { reload() }
    }
}
