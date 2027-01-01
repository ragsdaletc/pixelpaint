import Foundation
import simd

/// Layer blend modes. Raw values are stored in project files and passed to the
/// compositing shader, so they must never change.
enum BlendMode: Int, CaseIterable, Identifiable, Hashable, Codable {
    case normal = 0, replace = 1, passthrough = 2
    case multiply = 3, darken = 4, linearBurn = 5, colorBurn = 6, subtract = 7, divide = 8
    case screen = 9, lighten = 10, add = 11, colorDodge = 12
    case overlay = 13, softLight = 14, hardLight = 15, linearLight = 16, vividLight = 17, pinLight = 18
    case difference = 19, exclusion = 20
    case hue = 21, saturation = 22, color = 23, value = 24
    case signedAdd = 25

    var id: Self { self }

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .replace: return "Replace"
        case .passthrough: return "Passthrough"
        case .multiply: return "Multiply"
        case .darken: return "Darken"
        case .linearBurn: return "Linear burn"
        case .colorBurn: return "Color burn"
        case .subtract: return "Subtract"
        case .divide: return "Divide"
        case .screen: return "Screen"
        case .lighten: return "Lighten"
        case .add: return "Add (linear dodge)"
        case .colorDodge: return "Color dodge"
        case .overlay: return "Overlay"
        case .softLight: return "Soft light"
        case .hardLight: return "Hard light"
        case .linearLight: return "Linear light"
        case .vividLight: return "Vivid light"
        case .pinLight: return "Pin light"
        case .difference: return "Difference"
        case .exclusion: return "Exclusion"
        case .hue: return "Hue"
        case .saturation: return "Saturation"
        case .color: return "Color"
        case .value: return "Value"
        case .signedAdd: return "Signed add"
        }
    }

    /// Normals can only be laid on top of each other, or take each other's place.
    static let forNormals: [BlendMode] = [.normal, .replace, .passthrough]

    func label(on channel: Channel) -> String {
        guard channel == .normal else { return label }
        return self == .replace || self == .passthrough ? label : "Combine"
    }

    /// Short tag shown under a channel chip.
    var shortLabel: String {
        switch self {
        case .normal: return "Nor"
        case .replace: return "Rep"
        case .passthrough: return "Pass"
        case .multiply: return "Mul"
        case .darken: return "Dark"
        case .linearBurn: return "LBrn"
        case .colorBurn: return "CBrn"
        case .subtract: return "Sub"
        case .divide: return "Div"
        case .screen: return "Scr"
        case .lighten: return "Lght"
        case .add: return "Add"
        case .colorDodge: return "CDdg"
        case .overlay: return "Ovr"
        case .softLight: return "Soft"
        case .hardLight: return "Hard"
        case .linearLight: return "LLgt"
        case .vividLight: return "Vivd"
        case .pinLight: return "Pin"
        case .difference: return "Diff"
        case .exclusion: return "Excl"
        case .hue: return "Hue"
        case .saturation: return "Sat"
        case .color: return "Col"
        case .value: return "Val"
        case .signedAdd: return "SAdd"
        }
    }

    static let groups: [(title: String, modes: [BlendMode])] = [
        ("Normal", [.normal, .replace, .passthrough]),
        ("Darken", [.multiply, .darken, .linearBurn, .colorBurn, .subtract, .divide]),
        ("Lighten", [.screen, .lighten, .add, .colorDodge]),
        ("Contrast", [.overlay, .softLight, .hardLight, .linearLight, .vividLight, .pinLight]),
        ("Compare", [.difference, .exclusion]),
        ("Color components", [.hue, .saturation, .color, .value]),
        ("Height", [.signedAdd]),
    ]

    /// Blend values stored by project format version 1.
    static func fromLegacy(_ raw: Int) -> BlendMode {
        switch raw {
        case 1: return .multiply
        case 2: return .add
        case 3: return .overlay
        case 4: return .replace
        default: return .normal
        }
    }

    var isComponent: Bool { self == .hue || self == .saturation || self == .color || self == .value }
}

/// Blend mode and opacity for one channel of a layer.
struct ChannelBlend: Codable, Equatable {
    var mode: BlendMode = .normal
    var opacity: Float = 1

    static let normal = ChannelBlend()
    var isDefault: Bool { mode == .normal && opacity >= 1 }
}

/// CPU blend math. `Shaders.metal` `blendColor` mirrors it exactly.
enum BlendMath {
    /// The blended color before alpha compositing, clamped to 0...1. Replace and passthrough
    /// return the source; callers handle them.
    static func blend(_ cb: SIMD3<Float>, _ cs: SIMD3<Float>, _ mode: BlendMode, isColor: Bool) -> SIMD3<Float> {
        let r: SIMD3<Float>
        if mode.isComponent {
            r = isColor ? component(cb, cs, mode) : cs
        } else {
            r = SIMD3(separable(cb.x, cs.x, mode), separable(cb.y, cs.y, mode), separable(cb.z, cs.z, mode))
        }
        return simd_clamp(r, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    static func separable(_ b: Float, _ s: Float, _ mode: BlendMode) -> Float {
        switch mode {
        case .multiply: return b * s
        case .darken: return min(b, s)
        case .linearBurn: return b + s - 1
        case .colorBurn: return colorBurn(b, s)
        case .subtract: return b - s
        case .divide: return s <= 0 ? 1 : min(1, b / s)
        case .screen: return b + s - b * s
        case .lighten: return max(b, s)
        case .add: return b + s
        case .colorDodge: return colorDodge(b, s)
        case .overlay: return hardLight(s: b, b: s)
        case .softLight: return softLight(b, s)
        case .hardLight: return hardLight(s: s, b: b)
        case .linearLight: return b + 2 * s - 1
        case .vividLight: return s <= 0.5 ? colorBurn(b, 2 * s) : colorDodge(b, 2 * (s - 0.5))
        case .pinLight: return s <= 0.5 ? min(b, 2 * s) : max(b, 2 * s - 1)
        case .difference: return abs(b - s)
        case .exclusion: return b + s - 2 * b * s
        case .signedAdd: return b + (s - 0.5) * 2
        default: return s
        }
    }

    private static func colorBurn(_ b: Float, _ s: Float) -> Float {
        if b >= 1 { return 1 }
        if s <= 0 { return 0 }
        return 1 - min(1, (1 - b) / s)
    }

    private static func colorDodge(_ b: Float, _ s: Float) -> Float {
        if b <= 0 { return 0 }
        if s >= 1 { return 1 }
        return min(1, b / (1 - s))
    }

    private static func hardLight(s: Float, b: Float) -> Float {
        if s <= 0.5 { return 2 * s * b }
        let s2 = 2 * s - 1
        return b + s2 - b * s2
    }

    private static func softLight(_ b: Float, _ s: Float) -> Float {
        if s <= 0.5 { return b - (1 - 2 * s) * b * (1 - b) }
        let d: Float = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : b.squareRoot()
        return b + (2 * s - 1) * (d - b)
    }

    private static func component(_ cb: SIMD3<Float>, _ cs: SIMD3<Float>, _ mode: BlendMode) -> SIMD3<Float> {
        let hb = Adjustment.rgbToHsv(cb)
        let hs = Adjustment.rgbToHsv(cs)
        let out: SIMD3<Float>
        switch mode {
        case .hue: out = SIMD3(hs.x, hb.y, hb.z)
        case .saturation: out = SIMD3(hb.x, hs.y, hb.z)
        case .color: out = SIMD3(hs.x, hs.y, hb.z)
        default: out = SIMD3(hb.x, hb.y, hs.z)
        }
        return Adjustment.hsvToRgb(out)
    }
}
