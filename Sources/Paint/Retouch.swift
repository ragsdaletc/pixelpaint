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

/// The math of the smudge and blur brushes. Transparent pixels never add their color.
enum Retouch {
    static func average(_ pixels: [SIMD4<UInt8>]) -> SIMD4<UInt8> {
        var color = SIMD3<Float>.zero, alpha: Float = 0
        for p in pixels {
            let a = Float(p.w)
            color += SIMD3(Float(p.x), Float(p.y), Float(p.z)) * a
            alpha += a
        }
        guard alpha > 0 else { return .zero }
        color /= alpha
        return SIMD4(Painter.byte(color.x), Painter.byte(color.y), Painter.byte(color.z), Painter.byte(alpha / Float(pixels.count)))
    }

    static func mix(_ a: SIMD4<UInt8>, _ b: SIMD4<UInt8>, _ t: Float, keepAlpha: Bool) -> SIMD4<UInt8> {
        let from = Float(a.w) * (1 - t), to = Float(b.w) * t
        guard from + to > 0 else { return a }
        func channel(_ x: UInt8, _ y: UInt8) -> UInt8 { Painter.byte((Float(x) * from + Float(y) * to) / (from + to)) }
        return SIMD4(channel(a.x, b.x), channel(a.y, b.y), channel(a.z, b.z), keepAlpha ? a.w : Painter.byte(from + to))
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
