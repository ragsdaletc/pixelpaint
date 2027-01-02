import CoreGraphics
import simd

/// Where the clone brush copies from.
struct CloneSource: Equatable {
    var material: Int
    var texel: SIMD2<Int>
    /// The same place on the model. Nil on a part of the texture that no face uses.
    var position: SIMD3<Float>?
}

/// Where a clone stroke began. Everything it copies lies as far from the source as the brush is from here.
struct CloneStart {
    var material: Int
    var texel: SIMD2<Int>
    /// The two places on the model, and how the surface at one is turned to face like the other.
    var surface: (here: SIMD3<Float>, source: SIMD3<Float>, facing: SIMD3<Float>, turn: simd_quatf)?

    /// The shortest turn from one direction to the other, or a turn around the up axis between opposite sides.
    static func turn(from a: SIMD3<Float>, to b: SIMD3<Float>) -> simd_quatf {
        guard simd_length_squared(a) > 0, simd_length_squared(b) > 0 else { return simd_quatf(real: 1, imag: .zero) }
        let a = simd_normalize(a), b = simd_normalize(b)
        if simd_dot(a, b) < -0.999 {
            let up = abs(a.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
            return simd_quatf(angle: .pi, axis: simd_normalize(up - a * simd_dot(up, a)))
        }
        return simd_quatf(from: a, to: b)
    }
}

extension PaintDocument {
    /// The next touch says where to copy from.
    var needsCloneSource: Bool { tool == .clone && (pickingClone || cloneSource == nil) }

    func setCloneSource(material: Int, texel: SIMD2<Int>, position: SIMD3<Float>? = nil) {
        guard let m = materials[safe: material], texel.x >= 0, texel.y >= 0, texel.x < m.width, texel.y < m.height else {
            flash("Touch the place to copy from.")
            return
        }
        cloneSource = CloneSource(material: material, texel: texel, position: position)
        pickingClone = false
        flash("Source set. Now paint where the copy goes.")
    }
}
