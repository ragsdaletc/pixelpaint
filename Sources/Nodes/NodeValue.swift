import Foundation
import simd

/// What kind of data travels along a wire. All three travel as float4 on the GPU.
enum SocketType: String, Codable {
    case value, vector, color
}

struct RampStop: Codable, Equatable {
    var position: Float
    var color: SIMD4<Float>
}

/// A palette copied into a node so presets look the same on any device.
struct PaletteCopy: Codable, Equatable {
    var name: String
    var colors: [SIMD4<Float>]
}

/// A parameter value on a node.
enum NodeValue: Codable, Equatable {
    case float(Float)
    case int(Int)
    case bool(Bool)
    case color(SIMD4<Float>)
    case vector(SIMD3<Float>)
    case option(String)
    case ramp([RampStop])
    case layer(UUID?)
    /// nil means "Active palette" (live).
    case palette(PaletteCopy?)
    case image(UUID?)
}

enum SocketConvert {
    /// Converts a float4 travelling on a wire between socket types. Values live in .x and
    /// travel as (v, v, v, 1). Mirrored by node_convert in NodeKernels.metal.
    static func convert(_ v: SIMD4<Float>, from: SocketType, to: SocketType) -> SIMD4<Float> {
        if from == to { return v }
        switch (from, to) {
        case (.value, .color):
            return SIMD4<Float>(v.x, v.x, v.x, 1)
        case (.value, .vector):
            return SIMD4<Float>(v.x, v.x, v.x, 1)
        case (.color, .value):
            let lum = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
            return SIMD4<Float>(lum, lum, lum, 1)
        case (.vector, .value):
            let mean = (v.x + v.y + v.z) / 3
            return SIMD4<Float>(mean, mean, mean, 1)
        case (.color, .vector):
            return SIMD4<Float>(v.x, v.y, v.z, 0)
        case (.vector, .color):
            return SIMD4<Float>(v.x, v.y, v.z, 1)
        default:
            return v
        }
    }
}
