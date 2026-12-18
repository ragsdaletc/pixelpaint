import SwiftUI

/// Fixed-seed pressure sweep. The example never opens a stroke on the document.
struct BrushSample: View {
    let setup: BrushSetup
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
            } else { Color.clear }
        }
        .task(id: setup) {
            let snapshot = setup
            let work = Task.detached(priority: .userInitiated) { Self.render(snapshot) }
            let result = await withTaskCancellationHandler(operation: { await work.value },
                                                           onCancel: { work.cancel() })
            if !Task.isCancelled { image = result }
        }
        .background(Color(white: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("Sample stroke")
    }

    nonisolated static func render(_ setup: BrushSetup) -> CGImage? {
        let w = 256, h = 96
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var sequence = DabSequence(seed: 1729)
        var sampler = StrokeSampler()
        let d = setup.dynamics
        let size = min(64, max(1, setup.size))
        let mode = PressureMode(rawValue: setup.pressure) ?? .off
        for x in 32...224 {
            if Task.isCancelled { return nil }
            let t = Float(x - 32) / 192
            let raw = SIMD2(Float(x), 48 - 16 * sin(t * 2 * .pi))
            let point = sampler.smooth(raw, amount: d.stabilization, ending: x == 224)
            let pressure = setup.curve.evaluate(0.25 + 0.75 * sin(t * .pi))
            let diameter = mode == .size ? max(1, Int(ceil(Float(size) * pressure))) : size
            let interval = Float(diameter) * Float(d.spacing) / 100
            guard sampler.accepts(SIMD3(point.x, point.y, 0), interval: interval) else { continue }
            let dab = sequence.next(d.options, point: point, size: diameter, opacity: mode == .opacity ? pressure : 1)
            let half = Float(dab.size) / 2
            let origin = point + dab.offset - SIMD2<Float>(repeating: half - 0.5)
            let c = cos(dab.angle), s = sin(dab.angle)
            for o in Footprint.square(size: dab.size, rotation: dab.angle, round: setup.round) {
                let px = Int(floor(origin.x)) + o.x, py = Int(floor(origin.y)) + o.y
                guard px >= 0, py >= 0, px < w, py < h else { continue }
                let dx = (Float(o.x) + 0.5 - half) / half
                let dy = (Float(o.y) + 0.5 - half) / half
                let weight = d.tip?.sample(c*dx + s*dy, c*dy - s*dx) ?? 1
                let i = (py * w + px) * 4
                let alpha = UInt8(clamping: Int((weight * dab.opacity * 255).rounded()))
                if alpha > pixels[i+3] {
                    pixels[i] = alpha
                    pixels[i+1] = alpha
                    pixels[i+2] = alpha
                    pixels[i+3] = alpha
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
