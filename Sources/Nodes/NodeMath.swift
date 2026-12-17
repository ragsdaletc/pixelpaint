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

    /// UV mapping node (`node_uvMapping` uses the same order of operations).
    /// `c` is the incoming coordinate (UV 0...1, or texels when `texel`); `aspect` = width / height.
    static func uvMap(_ c: SIMD2<Float>, _ p: UVMapParams, aspect: Float,
                      texel: Bool) -> (coords: SIMD2<Float>, inside: Bool) {
        let inside = c.x >= p.cropLeft && c.x <= 1 - p.cropRight
            && c.y >= p.cropTop && c.y <= 1 - p.cropBottom
        var q = c
        if p.polar {
            var d = c - p.polarCenter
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
                q = SIMD2<Float>(1 - abs(fmodf(q.x, 2) - 1), 1 - abs(fmodf(q.y, 2) - 1))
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
