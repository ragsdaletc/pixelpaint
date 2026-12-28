import Foundation
import Metal
import simd

/// How the 3D views light the model. It only changes the view, never the textures or exports.
struct ViewportLighting: Codable, Equatable {
    enum Environment: String, Codable, CaseIterable, Identifiable {
        case studio = "Studio", outdoor = "Outdoor", overcast = "Overcast", simple = "Simple"
        var id: String { rawValue }
        var index: Float { Float(Self.allCases.firstIndex(of: self)!) }
    }
    enum Tone: String, Codable, CaseIterable, Identifiable {
        case unreal = "Unreal style", original = "Original"
        var id: String { rawValue }
    }

    var strength: Float = 1
    /// Linear RGB.
    var color = SIMD3<Float>(1, 0.96, 0.9)
    var environment = Environment.studio
    var environmentStrength: Float = 1
    /// Degrees around the vertical axis.
    var rotation: Float = 0
    var tone = Tone.unreal
    /// In stops.
    var exposure: Float = 0

    private static let key = "viewport.lighting"
    static func load() -> ViewportLighting {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ViewportLighting.self, from: $0) } ?? ViewportLighting()
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func bind(_ enc: MTLRenderCommandEncoder) {
        var u = LightingUniforms(self)
        enc.setFragmentBytes(&u, length: MemoryLayout<LightingUniforms>.stride, index: 6)
    }
}

/// Must match the struct in Shaders.metal.
struct LightingUniforms {
    var light: SIMD4<Float>       // main light radiance, exposure multiplier
    var environment: SIMD4<Float> // which, strength, sine and cosine of the rotation
    var tone: SIMD4<Float>        // 1 = original curve

    init(_ s: ViewportLighting) {
        let angle = s.rotation * .pi / 180
        light = SIMD4(s.color * (2.2 * s.strength), exp2(s.exposure))
        environment = SIMD4(s.environment.index, s.environmentStrength, sin(angle), cos(angle))
        tone = SIMD4(s.tone == .original ? 1 : 0, 0, 0, 0)
    }
}
