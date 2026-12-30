import Foundation
import simd

/// Points near the selection move along, less the farther away they are.
struct SoftSelection: Equatable {
    enum Shape: String, CaseIterable {
        case smooth = "Smooth", round = "Round", linear = "Linear", sharp = "Sharp"

        /// How much of the movement a point gets, from 0 next to the selection to 1 at the edge of the circle.
        func weight(_ t: Float) -> Float {
            let u = 1 - min(1, max(0, t))
            switch self {
            case .smooth: return u * u * (3 - 2 * u)
            case .round: return (max(0, u * (2 - u))).squareRoot()
            case .linear: return u
            case .sharp: return u * u
            }
        }
    }
    var on = false
    /// Nil until it's first used, when it fits the model.
    var radius: Float?
    var shape = Shape.smooth
}

/// Finds the nearest of many points.
struct NearestPoint {
    private var points: [SIMD3<Float>]

    init(_ source: [SIMD3<Float>]) {
        points = source
        // Each middle element splits its range along the axis that belongs to its depth.
        var work = [(0, source.count, 0)]
        while let (from, to, axis) = work.popLast() {
            guard to - from > 1 else { continue }
            points[from..<to].sort { $0[axis] < $1[axis] }
            let middle = (from + to) / 2
            work.append((from, middle, (axis + 1) % 3))
            work.append((middle + 1, to, (axis + 1) % 3))
        }
    }

    /// The distance to the nearest point, or nil when none is within `reach`.
    func distance(_ p: SIMD3<Float>, within reach: Float) -> Float? {
        var best = reach * reach
        var found = false
        func look(_ from: Int, _ to: Int, _ axis: Int) {
            guard from < to else { return }
            let middle = (from + to) / 2
            let d = simd_distance_squared(points[middle], p)
            if d <= best { best = d; found = true }
            let side = p[axis] - points[middle][axis]
            let next = (axis + 1) % 3
            if side < 0 { look(from, middle, next) } else { look(middle + 1, to, next) }
            if side * side <= best {
                if side < 0 { look(middle + 1, to, next) } else { look(from, middle, next) }
            }
        }
        look(0, points.count, 0)
        return found ? best.squareRoot() : nil
    }
}

extension EditTopology {
    /// How much each unselected point of the same objects moves with `targets`. Points out of reach aren't listed.
    func falloff(_ mesh: MeshData, targets: Set<Int>, radius: Float, shape: SoftSelection.Shape) -> [Int: Float] {
        guard radius > 0, !targets.isEmpty else { return [:] }
        var out = [Int: Float]()
        func add(_ range: Range<Int>, _ selected: [Int]) {
            guard !selected.isEmpty else { return }
            let nearest = NearestPoint(selected.map { mesh.vertices[$0].position })
            for i in range where corner[i] == i && !targets.contains(i) {
                guard let d = nearest.distance(mesh.vertices[i].position, within: radius) else { continue }
                let w = shape.weight(d / radius)
                if w > 0 { out[i] = w }
            }
        }
        let selected = targets.sorted()
        if mesh.objects.isEmpty { add(mesh.vertices.indices, selected) }
        for item in mesh.objects { add(item.vertices, selected.filter { item.vertices.contains($0) }) }
        return out
    }
}
