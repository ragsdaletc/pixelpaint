import Foundation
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

    // MARK: - Arrow gizmo

    /// Drag rotation: points of finger travel per radian of arrow turn.
    static let radiansPerPoint: Float = .pi / 120

    /// The arrow as drawn: it points the way the light travels (toward bottom-left light,
    /// it points up-right), seen from the camera.
    struct Arrow: Equatable {
        /// Tail and head, from the gizmo center (screen y down), at most `radius` away.
        var tail: CGPoint
        var head: CGPoint
        /// The arrow points toward the viewer (its head is in front of the center).
        var towardViewer: Bool
        /// Pointing almost straight at or away from the viewer: drawn end-on.
        var endOn: Bool
    }

    /// The arrow for world light direction `light` (toward the light) seen by `camera`.
    static func arrow(light: SIMD3<Float>, camera: CameraBasis, radius: CGFloat) -> Arrow {
        let t = toCamera(-light, camera: camera)
        let p = CGPoint(x: CGFloat(t.x) * radius, y: -CGFloat(t.y) * radius)
        return Arrow(tail: CGPoint(x: -p.x, y: -p.y), head: p, towardViewer: t.z > 0,
                     endOn: (t.x * t.x + t.y * t.y).squareRoot() < 0.2)
    }

    /// The light after dragging the arrow by `drag` (screen points, y down): sideways turns it
    /// about the camera's up axis, vertically about its right axis, so the near end of the
    /// arrow follows the finger. Light stays fixed to the world.
    static func rotated(_ light: SIMD3<Float>, drag: CGSize, camera: CameraBasis) -> SIMD3<Float> {
        var t = toCamera(-light, camera: camera)
        let a = Float(drag.width) * radiansPerPoint
        let b = Float(drag.height) * radiansPerPoint
        t = SIMD3<Float>(t.x * cos(a) + t.z * sin(a), t.y, -t.x * sin(a) + t.z * cos(a))
        t = SIMD3<Float>(t.x, t.y * cos(b) - t.z * sin(b), t.y * sin(b) + t.z * cos(b))
        let world = -toWorld(t, camera: camera)
        let len = simd_length(world)
        return len > 1e-6 ? world / len : light
    }
}
