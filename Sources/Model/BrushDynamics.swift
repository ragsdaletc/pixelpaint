import Foundation
import simd

struct BrushTip: Codable, Equatable {
    static let side = 64
    var pixels: Data
    /// The same at a higher resolution, for Smooth materials.
    var detail: Data?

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
        detail = Self.detail(rgba, width, height, usesAlpha)
    }

    /// 64, 128 or 256 pixels a side, whichever holds the whole image.
    private static func detail(_ rgba: [UInt8], _ width: Int, _ height: Int, _ usesAlpha: Bool) -> Data? {
        let side = max(width, height)
        guard side > 0, rgba.count >= width * height * 4 else { return nil }
        let square = PixelImage(width: side, height: side, fill: SIMD4(0, 0, 0, 255))
        let left = (side - width) / 2, top = (side - height) / 2
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let v = usesAlpha ? rgba[i + 3] : Painter.maskGray(SIMD4(rgba[i], rgba[i + 1], rgba[i + 2], 255))
                square.set(x + left, y + top, SIMD4(v, v, v, 255))
            }
        }
        let n = side <= 64 ? 64 : side <= 128 ? 128 : 256
        let fitted = square.resizedSmooth(width: n, height: n)
        return Data((0..<n * n).map { fitted.get($0 % n, $0 / n).x })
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
    var variation: StampOptions?
    /// In percent. Nil for 100, and only on Smooth materials.
    var hardness: Int?
    /// How much of its color each stamp adds, in percent. Nil for 100.
    var flow: Int?
    var edge: Int {
        get { hardness ?? 100 }
        set { hardness = newValue >= 100 ? nil : max(0, newValue) }
    }
    var rate: Int {
        get { flow ?? 100 }
        set { flow = newValue >= 100 ? nil : max(1, newValue) }
    }
    var options: StampOptions {
        get { variation ?? StampOptions() }
        set { variation = newValue == StampOptions() ? nil : newValue }
    }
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

struct StampOptions: Codable, Equatable {
    var angle = 0
    var follow = false
    var rotation = 0
    var size = 0
    var opacity = 0
    var scatter = 0
}

struct BrushDab: Equatable {
    var size: Int
    var opacity: Float
    var angle: Float
    var offset: SIMD2<Float> = .zero
    /// The size before it's rounded, for Smooth materials.
    var width: Float?
}

/// One random draw sequence per accepted stamp, shared across channels and mirrors.
struct DabSequence {
    var seed: UInt64
    private var previous: SIMD2<Float>?
    private var direction: Float = 0

    init(seed: UInt64) { self.seed = seed }

    private mutating func draw() -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(seed >> 40) / 16777216
    }

    mutating func next(_ options: StampOptions, point: SIMD2<Float>, size: Int, opacity: Float) -> BrushDab {
        if let previous {
            let delta = point - previous
            if simd_length_squared(delta) > 0 { direction = atan2(delta.y, delta.x) }
        }
        previous = point
        var angle = Float(options.angle) * .pi / 180
        if options.follow { angle += direction }
        if options.rotation > 0 { angle += (2 * draw() - 1) * Float(options.rotation) * .pi / 180 }
        var dab = BrushDab(size: size, opacity: opacity, angle: angle)
        if options.size > 0 {
            let factor = 1 - draw() * Float(min(options.size, 100)) / 100
            dab.size = max(1, Int((Float(size) * factor).rounded()))
        }
        if options.opacity > 0 { dab.opacity *= 1 - draw() * Float(min(options.opacity, 100)) / 100 }
        if options.scatter > 0 {
            let theta = draw() * 2 * Float.pi
            let radius = sqrt(draw()) * Float(size) * Float(min(options.scatter, 300)) / 100
            dab.offset = SIMD2(cos(theta), sin(theta)) * radius
        }
        return dab
    }
}
