import Foundation
import simd

/// What a dragged selection lands on.
enum SnapTarget: String, CaseIterable {
    case off = "Off", points = "Points", edges = "Edges", grid = "Grid"
}

/// The points or edges that a drag can land on, with where they are on screen.
struct MoveSnap {
    typealias P = SIMD3<Float>
    /// How far away, in points on screen, something still catches the selection.
    static let reach: Float = 14

    struct Hit: Equatable {
        /// How far the selection moves from where it began.
        var offset: P
        /// What it landed on.
        var spot: P
    }

    /// Pairs of ends. A point is a pair with the same end twice.
    private var ends: [(P, P)]
    private var seen: [(SIMD2<Float>, SIMD2<Float>)?]
    private let screen: (P) -> SIMD2<Float>?

    init(points: [P], edges: [(P, P)], screen: @escaping (P) -> SIMD2<Float>?) {
        ends = points.map { ($0, $0) } + edges
        self.screen = screen
        seen = ends.map { pair in
            guard let a = screen(pair.0), let b = screen(pair.1) else { return nil }
            return (a, b)
        }
    }

    /// Where along a to b the point nearest to `p` is.
    private static func along<V: SIMD>(_ a: V, _ b: V, _ p: V) -> Float where V.Scalar == Float {
        let d = b - a
        let length = (d * d).sum()
        return length > 1e-12 ? min(1, max(0, ((p - a) * d).sum() / length)) : 0
    }

    /// Moves one of `sources` onto what is nearest, when something is near enough.
    /// `mask` keeps a movement to the axes in use; `units` is the size of a screen point there.
    func hit(_ offset: P, sources: [P], free: Bool, units: Float, mask: (P) -> P) -> Hit? {
        var best = Self.reach
        var result: Hit?
        for source in sources {
            if free {
                // The same place on screen counts, however far behind or in front it is.
                guard let p = screen(source + offset) else { continue }
                for (i, pair) in ends.enumerated() {
                    guard let (a, b) = seen[i] else { continue }
                    let t = Self.along(a, b, p)
                    let d = simd_distance(a + (b - a) * t, p)
                    guard d < best else { continue }
                    let spot = pair.0 + (pair.1 - pair.0) * t
                    best = d
                    result = Hit(offset: spot - source, spot: spot)
                }
            } else {
                // Along an axis it lines up with things beside it, too.
                for (i, pair) in ends.enumerated() where seen[i] != nil {
                    let a = mask(pair.0 - source), b = mask(pair.1 - source)
                    let t = Self.along(a, b, offset)
                    let lined = a + (b - a) * t
                    let d = simd_distance(lined, offset) / max(1e-9, units)
                    guard d < best else { continue }
                    best = d
                    result = Hit(offset: lined, spot: pair.0 + (pair.1 - pair.0) * t)
                }
            }
        }
        return result
    }

    /// The movement that puts `source` on a grid of `size`.
    static func grid(_ offset: P, source: P, size: Float, mask: (P) -> P) -> P {
        guard size > 0 else { return offset }
        let goal = ((source + offset) / size).rounded(.toNearestOrAwayFromZero) * size
        return mask(goal - source)
    }
}
