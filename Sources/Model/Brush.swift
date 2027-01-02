import Foundation

/// What one stroke writes: a value for each channel, and which channels are on.
struct BrushMaterial: Codable, Equatable, Identifiable {
    var favorite: Bool? = nil
    var setup: BrushSetup? = nil
    var id = UUID()
    var name: String
    var color = SIMD4<UInt8>(139, 46, 46, 255)
    var roughness: Float = 0.8
    var metallic: Float = 0
    var opacity: Float = 1
    var height: Float = 0.75
    var emissive = SIMD4<UInt8>(255, 200, 80, 255)
    var ao: Float = 0.4
    var channels: Set<Channel> = [.baseColor]

    /// The RGBA8 value written into a channel's layer image.
    func sourceColor(_ channel: Channel) -> SIMD4<UInt8> {
        func gray(_ v: Float) -> SIMD4<UInt8> {
            let b = UInt8(max(0, min(255, (v * 255).rounded())))
            return SIMD4(b, b, b, 255)
        }
        switch channel {
        case .baseColor: return SIMD4(color.x, color.y, color.z, 255)
        case .emissive: return SIMD4(emissive.x, emissive.y, emissive.z, 255)
        case .roughness: return gray(roughness)
        case .metallic: return gray(metallic)
        case .opacity: return gray(opacity)
        case .height: return gray(height)
        case .ao: return gray(ao)
        case .normal: return NormalMath.flat
        }
    }

    /// The same with 16 bits. Only Height has more to say there.
    func deepColor(_ channel: Channel) -> SIMD4<UInt16> {
        guard channel == .height else { return deepened(sourceColor(channel)) }
        let v = UInt16.near(height * 65535)
        return SIMD4(v, v, v, 65535)
    }

    /// Sets a channel's value from a straight (0...1) RGBA sample.
    mutating func setValue(_ channel: Channel, _ v: SIMD4<Float>) {
        func byte(_ f: Float) -> UInt8 { UInt8(max(0, min(255, (f * 255).rounded()))) }
        switch channel {
        case .baseColor: color = SIMD4(byte(v.x), byte(v.y), byte(v.z), 255)
        case .emissive: emissive = SIMD4(byte(v.x), byte(v.y), byte(v.z), 255)
        case .roughness: roughness = v.x
        case .metallic: metallic = v.x
        case .opacity: opacity = v.x
        case .height: height = v.x
        case .ao: ao = v.x
        case .normal: break
        }
    }

    static let builtIn: [BrushMaterial] = {
        func make(_ name: String, _ c: (UInt8, UInt8, UInt8), rough: Float, metal: Float,
                  channels: Set<Channel> = [.baseColor, .roughness, .metallic]) -> BrushMaterial {
            var b = BrushMaterial(name: name)
            b.color = SIMD4(c.0, c.1, c.2, 255)
            b.roughness = rough
            b.metallic = metal
            b.channels = channels
            return b
        }
        var glow = make("Glow", (40, 30, 20), rough: 0.6, metal: 0,
                        channels: [.baseColor, .roughness, .metallic, .emissive])
        glow.emissive = SIMD4(255, 190, 70, 255)
        var grime = make("Grime", (45, 38, 30), rough: 1, metal: 0,
                         channels: [.baseColor, .roughness, .metallic, .ao])
        grime.ao = 0.35
        var raised = BrushMaterial(name: "Raise (height)")
        raised.height = 1
        raised.channels = [.height]
        var lowered = BrushMaterial(name: "Carve (height)")
        lowered.height = 0
        lowered.channels = [.height]
        var hole = BrushMaterial(name: "Cut out (opacity)")
        hole.opacity = 0
        hole.channels = [.opacity]
        return [
            make("Wood", (122, 82, 46), rough: 0.85, metal: 0),
            make("Dark wood", (70, 45, 28), rough: 0.8, metal: 0),
            make("Iron", (112, 112, 118), rough: 0.5, metal: 1),
            make("Rust", (142, 72, 36), rough: 0.95, metal: 0.15),
            make("Gold", (232, 182, 72), rough: 0.3, metal: 1),
            make("Copper", (196, 110, 70), rough: 0.4, metal: 1),
            make("Stone", (126, 121, 112), rough: 0.9, metal: 0),
            make("Cloth", (92, 102, 142), rough: 1, metal: 0),
            make("Leather", (96, 60, 38), rough: 0.7, metal: 0),
            glow, grime, raised, lowered, hole,
        ]
    }()
}

/// Brush presets you save yourself, kept in UserDefaults.
enum BrushPresetStore {
    private static let key = "brushPresets.v1"

    static func load() -> [BrushMaterial] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([BrushMaterial].self, from: data) else { return [] }
        return list
    }

    static func save(_ presets: [BrushMaterial]) {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// What the views display.
enum ViewMode: Int, CaseIterable, Identifiable {
    case lit = 0, baseColor, roughness, metallic, opacity, height, normal, emissive, ao
    var id: Self { self }

    /// The channel layer thumbnails show in this view.
    var thumbnailChannel: Channel {
        switch self {
        case .lit: return .baseColor
        default: return channel
        }
    }
    var label: String {
        switch self {
        case .lit: return "Lit"
        case .baseColor: return "Base color"
        case .roughness: return "Roughness"
        case .metallic: return "Metallic"
        case .opacity: return "Opacity"
        case .height: return "Height"
        case .normal: return "Normal"
        case .emissive: return "Emissive"
        case .ao: return "AO"
        }
    }
    /// The channel shown in the UV view (normal is special-cased).
    var channel: Channel {
        switch self {
        case .lit, .baseColor: return .baseColor
        case .roughness: return .roughness
        case .metallic: return .metallic
        case .opacity: return .opacity
        case .height: return .height
        case .normal: return .normal
        case .emissive: return .emissive
        case .ao: return .ao
        }
    }
}
