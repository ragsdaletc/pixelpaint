import CoreGraphics
import simd

/// Maps between a point on the sun gizmo's disc, a light direction in camera space, and
/// that direction in world space. Camera space: +x right, +y up, +z toward the viewer.
enum SunGizmo {
    /// World-space direction toward the light when a project hasn't chosen one.
    static let defaultDirection = simd_normalize(SIMD3<Float>(0.45, 0.8, 0.4))

    /// Disc point (screen y down, from the disc center) to a unit camera-space direction.
    /// Points outside the disc clamp to the rim (z = 0).
    static func cameraDirection(discPoint: CGPoint, radius: CGFloat) -> SIMD3<Float> {
        let r = Float(max(radius, 0.0001))
        var x = Float(discPoint.x) / r
        var y = -Float(discPoint.y) / r
        let len2 = x * x + y * y
        if len2 > 1 {
            let len = len2.squareRoot()
            x /= len
            y /= len
            return SIMD3<Float>(x, y, 0)
        }
        return SIMD3<Float>(x, y, (1 - len2).squareRoot())
    }

    /// A camera-space direction to its disc point. Directions behind the model (z < 0)
    /// show on the rim.
    static func discPoint(cameraDirection d: SIMD3<Float>, radius: CGFloat) -> CGPoint {
        var x = d.x
        var y = d.y
        if d.z < 0 {
            let len = (x * x + y * y).squareRoot()
            if len > 1e-6 {
                x /= len
                y /= len
            } else {
                x = 1
                y = 0
            }
        }
        return CGPoint(x: CGFloat(x) * radius, y: -CGFloat(y) * radius)
    }

    static func toWorld(_ d: SIMD3<Float>, camera: CameraBasis) -> SIMD3<Float> {
        camera.right * d.x + camera.up * d.y - camera.forward * d.z
    }

    static func toCamera(_ d: SIMD3<Float>, camera: CameraBasis) -> SIMD3<Float> {
        SIMD3<Float>(simd_dot(d, camera.right), simd_dot(d, camera.up), -simd_dot(d, camera.forward))
    }

    /// The saved light, or the default when the file has none or it is unusable.
    static func direction(saved: [Float]?) -> SIMD3<Float> {
        guard let s = saved, s.count == 3, s.allSatisfy({ $0.isFinite }) else { return defaultDirection }
        let v = SIMD3<Float>(s[0], s[1], s[2])
        let len = simd_length(v)
        return len > 1e-6 ? v / len : defaultDirection
    }
}
