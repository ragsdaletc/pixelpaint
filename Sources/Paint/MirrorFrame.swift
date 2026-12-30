import Foundation
import simd

/// What paint mirroring is measured from.
enum MirrorAround: String, CaseIterable { case center = "Mesh center", origin = "Origin" }

/// Three mirror planes through one point, facing the object's own X, Y and Z as the Model view names them.
struct MirrorFrame: Equatable {
    var center: SIMD3<Float>
    var axes: [SIMD3<Float>]

    init(center: SIMD3<Float>, rotation: simd_quatf = simd_quatf(real: 1, imag: .zero)) {
        self.center = center
        axes = TransformGizmo.axes.map { rotation.act($0) }
    }

    /// Reflects across the planes in `use` (0 = X, 1 = Y, 2 = Z).
    func point(_ p: SIMD3<Float>, _ use: [Int]) -> SIMD3<Float> {
        center + direction(p - center, use)
    }

    func direction(_ v: SIMD3<Float>, _ use: [Int]) -> SIMD3<Float> {
        use.reduce(v) { $0 - 2 * simd_dot($0, axes[$1]) * axes[$1] }
    }

    func point(_ p: SIMD3<Float>, _ copy: PaintCopy) -> SIMD3<Float> {
        center + direction(p - center, copy)
    }

    func direction(_ v: SIMD3<Float>, _ copy: PaintCopy) -> SIMD3<Float> {
        turned(direction(v, copy.mirror), copy, 1)
    }

    /// Where a point of the copy came from.
    func source(_ p: SIMD3<Float>, _ copy: PaintCopy) -> SIMD3<Float> {
        center + sourceDirection(p - center, copy)
    }

    func sourceDirection(_ v: SIMD3<Float>, _ copy: PaintCopy) -> SIMD3<Float> {
        direction(turned(v, copy, -1), copy.mirror)
    }

    private func turned(_ v: SIMD3<Float>, _ copy: PaintCopy, _ way: Float) -> SIMD3<Float> {
        guard copy.turn != 0 else { return v }
        return simd_quatf(angle: copy.angle * way, axis: axes[copy.axis]).act(v)
    }
}

/// A place where everything painted appears again: reflected across planes, then turned around an axis.
struct PaintCopy: Equatable {
    var mirror: [Int] = []
    var axis = 2
    var turn = 0
    var turns = 1

    var angle: Float { Float(turn) * 2 * .pi / Float(max(1, turns)) }

    /// Every copy that the mirror axes in use and `turns` around `axis` make together, without the original.
    static func all(mirror axes: [Int], around axis: Int?, turns: Int) -> [PaintCopy] {
        var out = [PaintCopy]()
        var seen = [[SIMD3<Float>]]()
        let frame = MirrorFrame(center: .zero)
        let count = axis == nil ? 1 : max(1, turns)
        for turn in 0..<count {
            for mask in 0..<(1 << axes.count) {
                let copy = PaintCopy(mirror: axes.indices.filter { mask & (1 << $0) != 0 }.map { axes[$0] },
                                     axis: axis ?? 2, turn: turn, turns: count)
                // Two mirrors can do the same as a half turn. Painting there twice would show.
                let image = frame.axes.map { frame.direction($0, copy) }
                if seen.contains(where: { old in (0..<3).allSatisfy { simd_distance(old[$0], image[$0]) < 1e-3 } }) { continue }
                seen.append(image)
                if turn != 0 || mask != 0 { out.append(copy) }
            }
        }
        return out
    }
}

extension PaintDocument {
    /// Everywhere a stroke is repeated with the settings in use.
    var paintCopies: [PaintCopy] { PaintCopy.all(mirror: mirrorAxes, around: radialAxis, turns: radialCount) }

    /// The mirror planes for one object of `paintMesh`; an index outside it means the whole mesh.
    func mirrorFrame(_ object: Int) -> MirrorFrame {
        if let known = mirrorFrames[object] { return known }
        let mesh = paintMesh
        let item = mesh.objects.indices.contains(object) ? mesh.objects[object] : nil
        var frame = MirrorFrame(center: .zero, rotation: item?.rotation ?? simd_quatf(real: 1, imag: .zero))
        frame.center = mirrorAround == .origin
            ? mirrorOrigin(object)
            : Self.boxCenter(mesh.vertices[item?.vertices ?? mesh.vertices.indices], frame.axes)
        for k in 0..<3 { frame.center += frame.axes[k] * mirrorOffset[k] }
        mirrorFrames[object] = frame
        return frame
    }

    /// Imported meshes may have no origin of their own. The Model view then shows the average of
    /// their welded points, so this does too.
    private func mirrorOrigin(_ object: Int) -> SIMD3<Float> {
        let item = mesh.objects.indices.contains(object) ? mesh.objects[object] : nil
        if let origin = item?.origin { return origin }
        let points = Set(mesh.vertices[item?.vertices ?? mesh.vertices.indices].map(\.position))
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(SIMD3<Double>.zero) { $0 + SIMD3<Double>($1) }
        return SIMD3<Float>(sum / Double(points.count))
    }

    /// The middle of the box around the points, measured along the object's own axes.
    private static func boxCenter(_ vertices: ArraySlice<Vertex>, _ axes: [SIMD3<Float>]) -> SIMD3<Float> {
        guard !vertices.isEmpty else { return .zero }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for v in vertices {
            let p = SIMD3(simd_dot(v.position, axes[0]), simd_dot(v.position, axes[1]), simd_dot(v.position, axes[2]))
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        let middle = (lo + hi) / 2
        return axes[0] * middle.x + axes[1] * middle.y + axes[2] * middle.z
    }

    /// Remembers the object under the brush, so the planes on screen are the ones it paints across.
    func noteMirrorObject(_ object: Int) {
        guard paintMesh.objects.indices.contains(object) else { return }
        mirrorObject = paintMesh.objects[object].id
    }

    /// The object whose mirror planes are drawn: the last one painted or picked, else the first
    /// visible one that uses the active material. Nil if there's nothing to mirror.
    var mirrorTarget: Int? {
        let mesh = paintMesh
        if let i = mesh.objects.firstIndex(where: { $0.id == mirrorObject }), objectVisible(i) { return i }
        let shown = mesh.submeshes.filter { mesh.owner($0).map(objectVisible) ?? false }
        return (shown.first { $0.materialIndex == activeMaterial } ?? shown.first).flatMap(mesh.owner)
    }
}

/// The lines and planes drawn on the model while mirroring is on. Points are line or triangle lists.
struct MirrorGuide {
    /// Where the plane cuts the object's surface.
    let contour: [SIMD4<Float>]
    let outline: [SIMD4<Float>]
    let plane: [SIMD4<Float>]

    init(_ mesh: MeshData, object: Int, frame: MirrorFrame, axis: Int) {
        let item = mesh.objects[object]
        let n = frame.axes[axis], u = frame.axes[(axis + 1) % 3], v = frame.axes[(axis + 2) % 3]
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for vertex in mesh.vertices[item.vertices] {
            let d = vertex.position - frame.center
            let p = SIMD2(simd_dot(d, u), simd_dot(d, v))
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        guard !item.vertices.isEmpty else { contour = []; outline = []; plane = []; return }
        let size = max(hi.x - lo.x, hi.y - lo.y, 1e-4)
        lo -= size * 0.08
        hi += size * 0.08
        let corners = [SIMD2(lo.x, lo.y), SIMD2(hi.x, lo.y), SIMD2(hi.x, hi.y), SIMD2(lo.x, hi.y)]
            .map { SIMD4(frame.center + u * $0.x + v * $0.y, 1) }
        outline = (0..<4).flatMap { [corners[$0], corners[($0 + 1) % 4]] }
        plane = [0, 1, 2, 0, 2, 3].map { corners[$0] }

        var lines: [SIMD4<Float>] = []
        let flat = size * 1e-5
        for t in stride(from: item.indices.lowerBound, to: item.indices.upperBound - 2, by: 3) {
            let p = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])].position }
            let d = p.map { q -> Float in
                let side = simd_dot(q - frame.center, n)
                return abs(side) < flat ? 0 : side
            }
            // Nothing to cut, or the face lies in the plane.
            guard d.min()! <= 0, d.max()! >= 0, d.contains(where: { $0 != 0 }) else { continue }
            var cut: [SIMD3<Float>] = []
            for k in 0..<3 {
                let j = (k + 1) % 3
                if d[k] == 0 { cut.append(p[k]) }
                else if d[k] * d[j] < 0 { cut.append(p[k] + (p[j] - p[k]) * (d[k] / (d[k] - d[j]))) }
            }
            if cut.count == 2 { lines += cut.map { SIMD4($0, 1) } }
        }
        contour = lines
    }
}

/// The axis strokes are repeated around, and a spoke for each repeat. Points are a line list.
enum RadialGuide {
    static func lines(_ mesh: MeshData, object: Int, frame: MirrorFrame, axis: Int, turns: Int) -> [SIMD4<Float>] {
        let item = mesh.objects[object]
        let n = frame.axes[axis], u = frame.axes[(axis + 1) % 3], v = frame.axes[(axis + 2) % 3]
        var low: Float = 0, high: Float = 0, reach: Float = 1e-4
        for vertex in mesh.vertices[item.vertices] {
            let d = vertex.position - frame.center
            let along = simd_dot(d, n)
            low = min(low, along)
            high = max(high, along)
            reach = max(reach, simd_length(d - n * along))
        }
        let over = max(high - low, reach) * 0.12
        var out = [SIMD4(frame.center + n * (low - over), 1), SIMD4(frame.center + n * (high + over), 1)]
        func rim(_ angle: Float) -> SIMD4<Float> {
            SIMD4(frame.center + (u * cosf(angle) + v * sinf(angle)) * (reach + over), 1)
        }
        for k in 0..<max(1, turns) { out += [SIMD4(frame.center, 1), rim(Float(k) * 2 * .pi / Float(max(1, turns)))] }
        for k in 0..<96 { out += [rim(Float(k) * .pi / 48), rim(Float(k + 1) * .pi / 48)] }
        return out
    }
}
