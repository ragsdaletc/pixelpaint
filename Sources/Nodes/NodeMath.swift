import Foundation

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
}
