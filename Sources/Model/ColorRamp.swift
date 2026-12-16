import Foundation
import simd

/// OKLab conversion (Bjorn Ottosson). L is 0...1; a/b are roughly -0.4...0.4.
enum OKLab {
    static func from(_ c: RGB8) -> SIMD3<Float> {
        let r = linear(Float(c.r) / 255)
        let g = linear(Float(c.g) / 255)
        let b = linear(Float(c.b) / 255)
        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
        let l3 = cbrt(l), m3 = cbrt(m), s3 = cbrt(s)
        let L = 0.2104542553 * l3 + 0.7936177850 * m3 - 0.0040720468 * s3
        let A = 1.9779984951 * l3 - 2.4285922050 * m3 + 0.4505937099 * s3
        let B = 0.0259040371 * l3 + 0.7827717662 * m3 - 0.8086757660 * s3
        return SIMD3<Float>(L, A, B)
    }

    /// Out-of-gamut values clamp per channel.
    static func toRGB8(_ lab: SIMD3<Float>) -> RGB8 {
        let l3 = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m3 = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s3 = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l = l3 * l3 * l3, m = m3 * m3 * m3, s = s3 * s3 * s3
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return RGB8(byte(gamma(r)), byte(gamma(g)), byte(gamma(b)))
    }

    private static func linear(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }

    private static func gamma(_ v: Float) -> Float {
        let c = min(1, max(0, v))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
    }

    private static func byte(_ v: Float) -> UInt8 {
        UInt8(min(255, max(0, (v * 255).rounded())))
    }
}

enum RampBlend: String, CaseIterable, Identifiable {
    case straight, hueShifted
    var id: Self { self }
    var label: String { self == .straight ? "Straight" : "Hue-shifted" }
}

enum ColorRamp {
    static let minSteps = 3
    static let maxSteps = 16
    /// OKLab hue angles (radians) the dark half cools toward and the light half warms toward.
    private static let coolHue: Float = 250 * .pi / 180
    private static let warmHue: Float = 90 * .pi / 180
    private static let maxShift: Float = 25 * .pi / 180

    /// An n-step ramp ordered dark to light by OKLab L; endpoints are exactly the two input colors.
    static func generate(from: RGB8, to: RGB8, steps: Int, blend: RampBlend, hueShift: Float = 0.5) -> [RGB8] {
        let n = min(maxSteps, max(minSteps, steps))
        var dark = from, light = to
        if OKLab.from(from).x > OKLab.from(to).x { dark = to; light = from }
        let a = OKLab.from(dark), b = OKLab.from(light)
        let shift = min(1, max(0, hueShift))
        var out: [RGB8] = []
        for i in 0..<n {
            if i == 0 { out.append(dark); continue }
            if i == n - 1 { out.append(light); continue }
            let t = Float(i) / Float(n - 1)
            var lab = a + (b - a) * t
            if blend == .hueShifted {
                let d = (t - 0.5) * 2                       // -1 (dark end) ... 1 (light end)
                let target = d < 0 ? coolHue : warmHue
                lab = rotated(lab, toward: target, by: shift * maxShift * abs(d))
            }
            out.append(OKLab.toRGB8(lab))
        }
        return out
    }

    /// Rotates the a/b hue toward `target` along the short arc by at most `angle`; L and chroma are kept.
    private static func rotated(_ lab: SIMD3<Float>, toward target: Float, by angle: Float) -> SIMD3<Float> {
        let chroma = sqrtf(lab.y * lab.y + lab.z * lab.z)
        guard chroma > 1e-5 else { return lab }
        let hue = atan2f(lab.z, lab.y)
        var diff = target - hue
        while diff > .pi { diff -= 2 * .pi }
        while diff < -.pi { diff += 2 * .pi }
        let step = min(abs(diff), angle) * (diff < 0 ? -1 : 1)
        let h = hue + step
        return SIMD3<Float>(lab.x, chroma * cosf(h), chroma * sinf(h))
    }
}

extension Palette {
    /// Moves a swatch so it ends up at index `to`; out-of-range indices change nothing.
    mutating func moveColor(from: Int, to: Int) {
        guard colors.indices.contains(from), colors.indices.contains(to), from != to else { return }
        let c = colors.remove(at: from)
        colors.insert(c, at: to)
    }
}
