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
    }
    let corner: [Int]
    let points: [Int]
    let edges: [SIMD2<Int>]
    let sides: [Int]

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
        for i in ids.indices {
            let a = ids[i], b = ids[next(i)]
            let p = mesh.vertices[a].position, q = mesh.vertices[b].position
            if p == q { continue }
            if let other = open.removeValue(forKey: Side(a: q, b: p)) {
                join(a, other.y)
                join(b, other.x)
            } else { open[Side(a: p, b: q)] = SIMD2(a,b) }
        }
        let canonical = mesh.vertices.indices.map(root)
        corner = canonical
        let verts = ids.map { canonical[$0] }
        points = verts
        var unique: [SIMD2<Int>: Int] = [:], list: [SIMD2<Int>] = [], mapping: [Int] = []
        for i in verts.indices {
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
        case .face: return Set(selection.flatMap { Array(points[3*$0..<(3*$0+3)]) })
        }
    }

    func transform(_ source: MeshData, targets: Set<Int>, action: MeshAction, axis: Int, value: Float) -> MeshData {
        guard !targets.isEmpty, value.isFinite, value != (action == .scale ? 1 : 0) else { return source }
        var center = SIMD3<Float>.zero
        for i in targets.sorted() { center += source.vertices[i].position }
        center /= Float(targets.count)
        // Present Blender Z-up coordinates over the existing Y-up renderer.
        let direction: SIMD3<Float> = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)][axis]
        let rotation = simd_quatf(angle: value * .pi / 180, axis: direction)
        var result = source
        let whole = targets.count == Set(corner).count
        var affected = Set<Int>()
        for i in corner.indices where targets.contains(corner[i]) {
            let p = source.vertices[i].position
            switch action {
            case .move: result.vertices[i].position = p + direction * value
            case .rotate: result.vertices[i].position = center + rotation.act(p - center)
            case .scale: result.vertices[i].position = p + direction * (simd_dot(p-center, direction) * (value-1))
            }
            if whole {
                let n = source.vertices[i].normal
                if action == .rotate { result.vertices[i].normal = rotation.act(n) }
                if action == .scale && simd_length_squared(n) > 0 {
                    result.vertices[i].normal = simd_normalize(n + direction * (simd_dot(n,direction) * (1/value-1)))
                }
            }
        }
        if !whole {
            for i in stride(from: 0, to: points.count, by: 3) {
                if (i...i+2).contains(where: { targets.contains(points[$0]) }) {
                    for k in i...i+2 { affected.insert(Int(source.indices[k])) }
                }
            }
            for i in affected { result.vertices[i].normal = .zero }
            result.computeNormalsIfMissing()
        }
        result.computeTangents()
        return result
    }
}

final class ModelEdit: ObservableObject {
    let doc: PaintDocument
    let topology: EditTopology
    @Published var mode = MeshMode.object
    @Published var selection = Set<Int>()
    @Published var wheel: CGPoint?
    @Published var action: MeshAction?
    @Published var axis = 0
    @Published var value: Float = 0
    @Published var step: Float = 0
    @Published var units: Float = 1
    private(set) var preview: MeshData?
    private(set) var buffer: MTLBuffer?
    private var targets = Set<Int>()
    var neutral: Float { action == .scale ? 1 : 0 }
    var factor: Float { action == .move ? units : 1 }
    var span: Float = 1
    var range: ClosedRange<Float> {
        switch action {
        case .rotate: return -180...180
        case .scale: return 0.01...4
        default: return -span...span
        }
    }

    init(_ doc: PaintDocument) {
        self.doc = doc
        topology = EditTopology(doc.mesh)
        let b = doc.mesh.bounds()
        span = max(0.001, simd_length(b.max-b.min) / 2)
    }

    func select(_ id: Int?) {
        guard action == nil else { return }
        wheel = nil
        guard let id else { selection.removeAll(); return }
        if !selection.insert(id).inserted { selection.remove(id) }
    }

    func start(_ op: MeshAction) {
        guard !selection.isEmpty, action == nil else { return }
        targets = topology.targets(mode, selection)
        wheel = nil
        action = op
        value = neutral
        step = 0
    }

    func update(_ input: Float, snap: Bool = true) {
        guard let action, input.isFinite else { return }
        let v = snap && step > 0 ? (input / step).rounded() * step : input
        guard v.isFinite, abs(v) <= 1_000_000 else { return }
        value = action == .scale ? max(0.001,v) : v
        if value == neutral { preview = nil; buffer = nil; return }
        let mesh = topology.transform(doc.mesh, targets: targets, action: action, axis: axis, value: value)
        preview = mesh
        buffer = GPU.shared.device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared)
    }

    func finish(_ apply: Bool) {
        if apply, let preview { doc.commitGeometry(preview.vertices) }
        preview = nil
        buffer = nil
        action = nil
        targets.removeAll()
    }
}
