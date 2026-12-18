import Foundation
import simd

struct BrushTip: Codable, Equatable {
    static let side = 64
    var pixels: Data

    init(rgba: [UInt8], width: Int, height: Int) {
        let n = Self.side
        let usesAlpha = stride(from: 3, to: rgba.count, by: 4).contains { rgba[$0] < 255 }
        var data = Data(count: n * n)
        let scale = Float(max(width, height)) / Float(n)
        for y in 0..<n {
            for x in 0..<n {
                let sx = Int(floor((Float(x) - 31.5) * scale + Float(width) / 2))
                let sy = Int(floor((Float(y) - 31.5) * scale + Float(height) / 2))
                guard sx >= 0, sy >= 0, sx < width, sy < height else { continue }
                let i = (sy * width + sx) * 4
                data[y * n + x] = usesAlpha ? rgba[i+3] : Painter.maskGray(SIMD4(rgba[i], rgba[i+1], rgba[i+2], 255))
            }
        }
        pixels = data
    }

    /// Coordinates are centered and normalized to the brush radius.
    func sample(_ x: Float, _ y: Float) -> Float {
        guard abs(x) <= 1, abs(y) <= 1, pixels.count == Self.side * Self.side else { return 0 }
        let u = min(63, Int((x + 1) * 32)), v = min(63, Int((y + 1) * 32))
        return Float(pixels[v * 64 + u]) / 255
    }
}

struct BrushDynamics: Codable, Equatable {
    var tip: BrushTip?
    var spacing = 0
    var stabilization = 0
}

struct BrushSetup: Codable, Equatable {
    var dynamics: BrushDynamics
    var size: Int
    var round: Bool
    var pressure: String
    var curve: PressureCurve
}

struct StrokeSampler {
    var filtered: SIMD2<Float>?
    var pressure: Float = 1
    private var previous: SIMD3<Float>?
    private var remainder: Float = 0

    mutating func smooth(_ point: SIMD2<Float>, amount: Int, ending: Bool = false) -> SIMD2<Float> {
        let weight = Float(min(95, max(0, amount))) / 100
        let result = ending || weight == 0 ? point : point + ((filtered ?? point) - point) * weight
        filtered = result
        return result
    }

    mutating func accepts(_ point: SIMD3<Float>, interval: Float) -> Bool {
        defer { previous = point }
        guard let previous, interval > 0 else { return true }
        remainder += simd_distance(previous, point)
        guard remainder >= interval else { return false }
        remainder.formTruncatingRemainder(dividingBy: interval)
        return true
    }
}
