import Foundation
import simd

/// Swift mirrors of node kernel logic, so it can be unit tested without a GPU.
enum NodeMath {
    /// Gradient repeat: `t` is clamped to 0...1, scaled by `count`, then sawtoothed or mirrored.
    /// The `node_gradient` kernel uses the same formula.
    static func gradientRepeat(_ t: Float, count: Int, mirror: Bool) -> Float {
        let n = Float(max(count, 1))
        let g = min(max(t, 0), 1) * n
        if mirror {
            return 1 - abs(fmodf(g, 2) - 1)
        }
        return g >= n ? 1 : g - floorf(g)
    }

    /// Splatter base position of instance `i` before jitter. Grid and circle match `node_splatter` exactly.
    /// Random is the grid with `columns = rows = ceil(sqrt(count))`; the kernel picks which cells are
    /// used by a permutation, so for counts that are not perfect squares only the cell positions match.
    static func splatterCenter(index i: Int, layout: String, count: Int, columns: Int, rows: Int,
                               radius: Float, center: SIMD2<Float>) -> SIMD2<Float> {
        switch layout {
        case "circle":
            let theta = 2 * Float.pi * Float(i) / Float(max(count, 1))
            return center + radius * SIMD2<Float>(cosf(theta), sinf(theta))
        case "grid":
            let c = max(columns, 1)
            let r = max(rows, 1)
            return SIMD2<Float>((Float(i % c) + 0.5) / Float(c), (Float(i / c) + 0.5) / Float(r))
        default:
            let n = max(Int(ceilf(sqrtf(Float(max(count, 1))))), 1)
            return SIMD2<Float>((Float(i % n) + 0.5) / Float(n), (Float(i / n) + 0.5) / Float(n))
        }
    }

    /// What the Value node outputs: its number, rounded to a whole number when Integer is on.
    /// `node_value` does the same (Metal `round` and Swift `rounded()` both round halves away from zero).
    static func valueOutput(_ node: GraphNode) -> Float {
        var x: Float = 0.5
        if case .float(let f) = node.value("value") { x = f }
        if case .bool(true) = node.value("integer") { x = x.rounded() }
        return x
    }

    /// UV mapping node (`node_uvMapping` uses the same order of operations).
    /// `c` is the incoming coordinate (UV 0...1, or texels when `texel`); `aspect` = width / height;
    /// `size` = texture size in texels (used to normalise texel input for crop and polar).
    static func uvMap(_ c: SIMD2<Float>, _ p: UVMapParams, aspect: Float,
                      texel texelIn: Bool,
                      size: SIMD2<Float> = SIMD2<Float>(1, 1)) -> (coords: SIMD2<Float>, inside: Bool) {
        var texel = texelIn
        let cn = texel ? c / size : c
        let inside = cn.x >= p.cropLeft && cn.x <= 1 - p.cropRight
            && cn.y >= p.cropTop && cn.y <= 1 - p.cropBottom
        var q = c
        if p.polar {
            texel = false   // polar output is UV-like: angle, distance
            var d = cn - p.polarCenter
            d.x *= aspect
            let turns = atan2f(d.y, d.x) / (2 * Float.pi) + 0.5
            let t = turns * Float(max(p.polarRepeat, 1))
            q = SIMD2<Float>(t - floorf(t), simd_length(d))
        }
        let pivot: Float = texel ? 0 : 0.5
        let a = p.rotation * (Float.pi / 180)
        let s = sinf(a)
        let co = cosf(a)
        let v = q - SIMD2<Float>(repeating: pivot)
        let r = SIMD2<Float>(co * v.x - s * v.y, s * v.x + co * v.y)
        q = r * p.scale + SIMD2<Float>(repeating: pivot) + p.offset
        if !texel {
            switch p.edge {
            case .none: break
            case .wrap: q = q - SIMD2<Float>(floorf(q.x), floorf(q.y))
            case .clamp: q = simd_clamp(q, SIMD2<Float>(repeating: 0), SIMD2<Float>(repeating: 1))
            case .mirror:
                let mx = fmodf(fmodf(q.x, 2) + 2, 2)
                let my = fmodf(fmodf(q.y, 2) + 2, 2)
                q = SIMD2<Float>(1 - abs(mx - 1), 1 - abs(my - 1))
            }
        }
        return (q, inside)
    }
}

/// Params of the UV mapping node, mirroring its catalog entry.
struct UVMapParams {
    enum Edge { case none, wrap, clamp, mirror }
    var scale = SIMD2<Float>(1, 1)
    var offset = SIMD2<Float>(0, 0)
    /// Degrees.
    var rotation: Float = 0
    var edge: Edge = .none
    var cropLeft: Float = 0
    var cropRight: Float = 0
    var cropTop: Float = 0
    var cropBottom: Float = 0
    var polar = false
    var polarCenter = SIMD2<Float>(0.5, 0.5)
    var polarRepeat = 1
}
