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
        for i in ids.indices {
            if boundaries.contains(i) { open.removeAll(keepingCapacity: true) }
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
                   viewAxis: SIMD3<Float> = SIMD3(0,0,1), translation: SIMD3<Float>? = nil) -> MeshData {
        guard !targets.isEmpty, value.isFinite, value != (action == .scale ? 1 : 0) else { return source }
        var center = SIMD3<Float>.zero
        for i in targets.sorted() { center += source.vertices[i].position }
        center /= Float(targets.count)
        // Present Blender Z-up coordinates over the existing Y-up renderer.
        let directions: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
        guard !axes.isEmpty else { return source }
        let direction = directions.indices.filter { axes.contains($0) }.reduce(SIMD3<Float>.zero) { $0 + directions[$1] }
        let mask = direction * direction
        // Two enabled axes describe a plane. Spin about its normal to preserve depth.
        let spin: SIMD3<Float>
        if axes.count == 3 { spin = viewAxis }
        else if let normal = directions.indices.first(where: { !axes.contains($0) }), axes.count == 2 {
            spin = directions[normal]
        } else { spin = direction }
        let rotation = simd_quatf(angle: value * .pi / 180, axis: spin)
        let delta = (translation ?? direction * value) * mask
        var result = source
        let whole = targets.count == Set(corner).count
        var affected = Set<Int>()
        for i in corner.indices where targets.contains(corner[i]) {
            let p = source.vertices[i].position
            switch action {
            case .move: result.vertices[i].position = p + delta
            case .rotate: result.vertices[i].position = center + rotation.act(p - center)
            case .scale: result.vertices[i].position = p + mask * (p-center) * (value-1)
            }
            if whole {
                let n = source.vertices[i].normal
                if action == .rotate { result.vertices[i].normal = rotation.act(n) }
                if action == .scale && simd_length_squared(n) > 0 {
                    result.vertices[i].normal = simd_normalize(n + mask * n * (1/value-1))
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
    var topology: EditTopology { didSet { wireBuffer = nil } }
    private var wireBuffer: MTLBuffer?
    func wireIndexBuffer() -> MTLBuffer? {
        if wireBuffer == nil && !topology.wireIndices.isEmpty {
            wireBuffer = GPU.shared.device.makeBuffer(bytes: topology.wireIndices, length: topology.wireIndices.count * 4, options: .storageModeShared)
        }
        return wireBuffer
    }
    @Published var isolated: UUID?
    @Published var expandedObjects = false
    @Published var mode = MeshMode.object
    @Published var selection = Set<Int>()
    @Published var wheel: CGPoint?
    @Published var action: MeshAction?
    @Published private(set) var axes: Set<Int> = [0,1,2]
    private(set) var pivot = SIMD3<Float>.zero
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
        var d = offset
        for i in 0..<3 {
            if !axes.contains([0,2,1][i]) { d[i] = 0 }
            else if snap && step > 0 { d[i] = (d[i] / step).rounded() * step }
        }
        let length = simd_length(d)
        guard length.isFinite, length <= 1_000_000 else { return }
        dragDirection = length > 0 ? d / length : nil
        update(length, snap: false)
    }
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
        if mode == .object {
            targets.removeAll()
            for i in selectedObjects {
                for v in doc.mesh.objects[i].vertices { targets.insert(topology.corner[v]) }
            }
        } else { targets = topology.targets(mode, selection) }
        guard !targets.isEmpty else { return }
        pivot = .zero
        for i in targets.sorted() { pivot += doc.mesh.vertices[i].position }
        pivot /= Float(targets.count)
        wheel = nil
        axes = [0,1,2]
        movement = .zero
        dragDirection = nil
        viewAxis = cameraAxis
        action = op
        value = neutral
        step = 0
    }

    func update(_ input: Float, snap: Bool = true) {
        guard let action, input.isFinite else { return }
        let v = snap && step > 0 ? (input / step).rounded() * step : input
        guard v.isFinite, abs(v) <= 1_000_000 else { return }
        value = action == .scale ? max(0.001,v) : v
        if action == .move {
            let defaultDirection = SIMD3<Float>(axes.contains(0) ? 1 : 0, axes.contains(2) ? 1 : 0, axes.contains(1) ? -1 : 0)
            movement = (dragDirection ?? defaultDirection) * value
        }
        if value == neutral { preview = nil; buffer = nil; return }
        let mesh = topology.transform(doc.mesh, targets: targets, action: action, axes: axes, value: value, viewAxis: viewAxis, translation: movement)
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

extension ModelEdit {
    var selectedObjects: Set<Int> { doc.mesh.branch(selection) }

    func visible(_ i: Int) -> Bool {
        let mesh = doc.mesh
        guard mesh.objects.indices.contains(i) else { return false }
        let path = [i] + mesh.ancestors(i)
        if let isolated { return path.contains { mesh.objects[$0].id == isolated } }
        return !path.contains { mesh.objects[$0].hidden }
    }

    func rebuildScene() {
        topology = EditTopology(doc.mesh)
        wheel = nil
        selection = []
        isolated = nil
        let b = doc.mesh.bounds()
        span = max(0.001, simd_length(b.max-b.min) / 2)
    }

    func sceneChange(_ body: (inout SceneState) -> Void) {
        guard action == nil else { return }
        doc.changeScene(body)
        rebuildScene()
        mode = .object
    }

    func addPrimitive(_ shape: PrimitiveShape, size: Float, segments: Int) {
        guard action == nil, size.isFinite, size > 0 else { return }
        sceneChange { $0.add(shape, size: size, segments: segments) }
        selection = [doc.mesh.objects.count-1]
        doc.requestFrame()
    }
}
