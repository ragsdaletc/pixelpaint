import Foundation
import simd

/// Maps raw stylus pressure (0...1) to the pressure the brush uses, through a cubic
/// Bezier from (0,0) to (1,1) with two control points.
struct PressureCurve: Codable, Equatable {
    enum Preset: String, Codable, CaseIterable {
        case `default`, soft, linear, firm, custom

        var label: String {
            switch self {
            case .default: return "Default"
            case .soft: return "Soft"
            case .linear: return "Linear"
            case .firm: return "Firm"
            case .custom: return "Custom"
            }
        }
    }

    var preset: Preset
    var c1: SIMD2<Float>
    var c2: SIMD2<Float>

    static func preset(_ p: Preset) -> PressureCurve {
        switch p {
        case .default, .linear, .custom:
            return PressureCurve(preset: p, c1: SIMD2<Float>(0.33, 0.33), c2: SIMD2<Float>(0.67, 0.67))
        case .soft:
            return PressureCurve(preset: p, c1: SIMD2<Float>(0.1, 0.5), c2: SIMD2<Float>(0.4, 0.95))
        case .firm:
            return PressureCurve(preset: p, c1: SIMD2<Float>(0.6, 0.05), c2: SIMD2<Float>(0.9, 0.5))
        }
    }

    func evaluate(_ pressure: Float) -> Float {
        if preset == .default { return min(1, max(0, pressure * 1.6)) }
        let p = min(1, max(0, pressure))
        let a = PressureCurve.clamp01(c1)
        var b = PressureCurve.clamp01(c2)
        b.y = max(b.y, a.y)
        var lo: Float = 0
        var hi: Float = 1
        for _ in 0..<20 {
            let mid = (lo + hi) / 2
            if PressureCurve.bezier(mid, 0, a.x, b.x, 1) < p { lo = mid } else { hi = mid }
        }
        let t = (lo + hi) / 2
        return min(1, max(0, PressureCurve.bezier(t, 0, a.y, b.y, 1)))
    }

    private static func clamp01(_ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(min(1, max(0, v.x)), min(1, max(0, v.y)))
    }

    private static func bezier(_ t: Float, _ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float) -> Float {
        let u = 1 - t
        let a = u * u * u * p0
        let b = 3 * u * u * t * p1
        let c = 3 * u * t * t * p2
        let d = t * t * t * p3
        return a + b + c + d
    }
}
