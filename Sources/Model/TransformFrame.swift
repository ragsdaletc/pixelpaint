import Foundation
import simd

/// What shows a Transform node's handles and moves them: the open node workspace.
protocol TransformHandles: AnyObject {
    /// The selected Transform node, or nil when something else is selected.
    var transformFrame: TransformFrame? { get }
    /// Part of a drag: the node changes, without an undo step.
    func moveTransform(to frame: TransformFrame)
    /// The drag is over, and becomes one undo step.
    func endTransform()
}

/// Where a Transform node puts its picture on the texture. The node moves the picture first, then scales and
/// turns it around the middle of the texture; the handles work around the middle of the picture.
struct TransformFrame: SheetFrame, Equatable {
    let node: UUID
    /// The texture's size in pixels.
    let size: SIMD2<Float>
    /// In pixels, before scaling.
    private(set) var offset: SIMD2<Float>
    /// Degrees.
    private(set) var rotation: Float
    private(set) var scale: SIMD2<Float>

    init(node: UUID, size: SIMD2<Float>, offset: SIMD2<Float> = .zero, rotation: Float = 0, scale: SIMD2<Float> = SIMD2(1, 1)) {
        self.node = node
        self.size = size
        self.offset = offset
        self.rotation = rotation
        self.scale = simd_max(scale, SIMD2(0.001, 0.001))
    }

    private static func turned(_ v: SIMD2<Float>, _ degrees: Float) -> SIMD2<Float> {
        let r = degrees * .pi / 180
        return SIMD2(cos(r) * v.x - sin(r) * v.y, sin(r) * v.x + cos(r) * v.y)
    }

    private static func neat(_ v: Float, _ steps: Float) -> Float { (v * steps).rounded() / steps }

    /// The middle of the picture, in pixels from the middle of the texture.
    private var middle: SIMD2<Float> {
        get { Self.turned(scale * offset, rotation) }
        set {
            let v = Self.turned(newValue, -rotation) / scale
            offset = SIMD2(Self.neat(v.x, 1000), Self.neat(v.y, 1000))
        }
    }

    var center: SIMD2<Float> { middle / size + 0.5 }

    func point(_ local: SIMD2<Float>) -> SIMD2<Float> {
        center + Self.turned(scale * local * size, rotation) / size
    }

    /// `a` and `b` are in UV units.
    func dragged(_ handle: ProjectionFrame.Handle, from a: SIMD2<Float>, to b: SIMD2<Float>) -> TransformFrame {
        var out = self
        let keep = middle
        let u = (a - 0.5) * size - keep, v = (b - 0.5) * size - keep
        switch handle {
        case .move:
            // Whole pixels, so the picture stays sharp.
            let by = (v - u).rounded(.toNearestOrAwayFromZero)
            guard by != .zero else { return self }
            out.middle = keep + by
        case .rotate:
            guard simd_length(u) > 1e-3, simd_length(v) > 1e-3 else { return self }
            let turned = rotation + (atan2(v.y, v.x) - atan2(u.y, u.x)) * 180 / .pi
            let degrees = Self.neat(turned - 360 * (turned / 360).rounded(.down), 10)
            out.rotation = degrees >= 360 ? 0 : degrees
            out.middle = keep
        case .corner:
            let was = simd_abs(Self.turned(u, -rotation)), now = simd_abs(Self.turned(v, -rotation))
            func scaled(_ scale: Float, _ was: Float, _ now: Float) -> Float {
                was > 1e-3 ? min(4096, max(0.01, Self.neat(scale * now / was, 1000))) : scale
            }
            out.scale = SIMD2(scaled(scale.x, was.x, now.x), scaled(scale.y, was.y, now.y))
            out.middle = keep
        }
        return out
    }
}
