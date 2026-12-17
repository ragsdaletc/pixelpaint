import Foundation
import simd

/// HSV / RGB / hex conversions shared by the brush color panel and the node color picker.
enum ColorConvert {
    /// RGB (0...1) to HSV: h in 0..<360, s and v in 0...1. Grey gives h = 0.
    static func hsv(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let r = rgb.x, g = rgb.y, b = rgb.z
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h: Float = 0
        if d > 0 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        if h >= 360 { h -= 360 }
        let s: Float = mx > 0 ? d / mx : 0
        return SIMD3(h, s, mx)
    }

    /// HSV (h in degrees, s and v in 0...1) to RGB (0...1).
    static func rgb(h: Float, s: Float, v: Float) -> SIMD3<Float> {
        var hue = h.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        let hh = hue / 60
        let ss = max(0, min(1, s)), vv = max(0, min(1, v))
        let c = vv * ss
        let x = c * (1 - abs(hh.truncatingRemainder(dividingBy: 2) - 1))
        let m = vv - c
        let rgb: SIMD3<Float>
        switch Int(hh) {
        case 0: rgb = SIMD3(c, x, 0)
        case 1: rgb = SIMD3(x, c, 0)
        case 2: rgb = SIMD3(0, c, x)
        case 3: rgb = SIMD3(0, x, c)
        case 4: rgb = SIMD3(x, 0, c)
        default: rgb = SIMD3(c, 0, x)
        }
        return rgb + SIMD3(repeating: m)
    }

    /// Uppercase "RRGGBB" with no "#"; each channel rounds to nearest (0.5 gives 128).
    static func hex(_ rgb: SIMD3<Float>) -> String {
        func byte(_ f: Float) -> UInt32 { UInt32(max(0, min(255, (f * 255).rounded()))) }
        return String(format: "%02X%02X%02X", byte(rgb.x), byte(rgb.y), byte(rgb.z))
    }

    /// "RGB" or "RRGGBB" hex digits with an optional leading "#".
    static func parseHex(_ s: String) -> SIMD3<Float>? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") { t.removeFirst() }
        if t.count == 3 { t = t.flatMap { [$0, $0] }.map(String.init).joined() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xFF), Float((v >> 8) & 0xFF), Float(v & 0xFF)) / 255
    }

    /// The hue a picker should remember: the color's own hue while it has hue (s > 0 and v > 0),
    /// else the previous one (grey and black have no hue).
    static func rememberedHue(previous: Float, rgb: SIMD3<Float>) -> Float {
        let c = hsv(rgb)
        return (c.y > 0 && c.z > 0) ? c.x : previous
    }
}
