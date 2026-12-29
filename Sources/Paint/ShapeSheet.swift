import simd

/// How the 3D view looks at the model while a shape is drawn.
struct ShapeCamera {
    var camera: CameraBasis
    /// Without perspective every line of sight runs straight ahead.
    var parallel: Bool

    func ray(to p: SIMD3<Float>) -> SIMD3<Float> { parallel ? camera.forward : p - camera.eye }
}

/// The flat sheet a shape is drawn on: the touched triangle, stretched out forever and ruled into its texels.
struct ShapePlane {
    private let origin: SIMD3<Float>, corner: SIMD2<Float>
    /// One texel along U and V in the world, and what measures a world offset in them.
    private let u: SIMD3<Float>, v: SIMD3<Float>
    private let alongU: SIMD3<Float>, alongV: SIMD3<Float>
    private let normal: SIMD3<Float>

    /// Three world points and their texel coordinates. Nil if either triangle has no area.
    init?(_ p: [SIMD3<Float>], _ t: [SIMD2<Float>]) {
        let e = p[1] - p[0], f = p[2] - p[0], s = t[1] - t[0], r = t[2] - t[0]
        let area = s.x * r.y - r.x * s.y
        guard abs(area) > 1e-6 else { return nil }
        u = (e * r.y - f * s.y) / area
        v = (f * s.x - e * r.x) / area
        let n = simd_cross(u, v), size = simd_length_squared(n)
        guard size > 0, size.isFinite else { return nil }
        normal = n
        alongU = simd_cross(v, n) / size
        alongV = simd_cross(n, u) / size
        origin = p[0]
        corner = t[0]
    }

    func point(_ texel: SIMD2<Float>) -> SIMD3<Float> {
        origin + u * (texel.x - corner.x) + v * (texel.y - corner.y)
    }

    /// Where a line from `start` meets the sheet, in texels. Nil if it runs alongside or away from it.
    func texel(_ start: SIMD3<Float>, _ ray: SIMD3<Float>, bothWays: Bool) -> SIMD2<Float>? {
        let slope = simd_dot(normal, ray)
        guard abs(slope) > 1e-5 * simd_length(normal) * simd_length(ray) else { return nil }
        let reach = simd_dot(normal, origin - start) / slope
        guard bothWays || reach > 0 else { return nil }
        let d = start + ray * reach - origin
        let at = corner + SIMD2(simd_dot(d, alongU), simd_dot(d, alongV))
        return max(abs(at.x), abs(at.y)) < 1e6 ? at : nil
    }

    /// The texel of the sheet that covers a world point on screen.
    func cell(_ p: SIMD3<Float>, _ view: ShapeCamera) -> SIMD2<Int>? {
        let ray = view.ray(to: p)
        // The nudge settles points that fall exactly between two texels.
        guard let at = texel(view.parallel ? p : view.camera.eye, ray, bothWays: view.parallel) else { return nil }
        return SIMD2(Int((at.x + 1e-3).rounded(.down)), Int((at.y + 1e-3).rounded(.down)))
    }
}

/// A shape in progress on the model: its sheet, and where every texel in sight falls on it.
struct ShapeSheet {
    struct Spot { let material, index, x, y: Int32 }

    let plane: ShapePlane
    let view: ShapeCamera
    let material: Int
    let start: SIMD2<Int>
    var end: SIMD2<Int>
    let spots: [Spot]

    init(plane: ShapePlane, view: ShapeCamera, material: Int, start: SIMD2<Int>, spots: [Spot]) {
        self.plane = plane
        self.view = view
        self.material = material
        self.start = start
        self.spots = spots
        end = start
    }
}
