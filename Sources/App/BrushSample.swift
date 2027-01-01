import SwiftUI
import simd

/// Fixed-seed pressure sweep. The example never opens a stroke on the document.
struct BrushSample: View {
    let setup: BrushSetup
    /// As it paints on a Smooth material.
    var smooth = false
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).interpolation(smooth ? .medium : .none).resizable()
            } else { Color.clear }
        }
        .task(id: Look(setup: setup, smooth: smooth)) {
            let snapshot = setup, smooth = smooth
            let work = Task.detached(priority: .userInitiated) { smooth ? Self.renderSmooth(snapshot) : Self.render(snapshot) }
            let result = await withTaskCancellationHandler(operation: { await work.value },
                                                           onCancel: { work.cancel() })
            if !Task.isCancelled { image = result }
        }
        .background(Theme.canvas)
        .clipShape(Stepped(.small))
        .accessibilityLabel("Sample stroke")
    }

    private struct Look: Equatable {
        let setup: BrushSetup
        let smooth: Bool
    }

    nonisolated static func renderSmooth(_ setup: BrushSetup) -> CGImage? {
        let w = 256, h = 96
        var cover = [Float](repeating: 0, count: w * h)
        var sequence = DabSequence(seed: 1729)
        var sampler = StrokeSampler()
        let d = setup.dynamics, tip = d.tip.map(TipPicture.init)
        let size = Float(min(64, max(1, setup.size))), flow = Float(d.rate) / 100
        let mode = PressureMode(rawValue: setup.pressure) ?? .off
        for x in 32...224 {
            if Task.isCancelled { return nil }
            let t = Float(x - 32) / 192
            let raw = SIMD2(Float(x), 48 - 16 * sin(t * 2 * .pi))
            let point = sampler.smooth(raw, amount: d.stabilization, ending: x == 224)
            let pressure = setup.curve.evaluate(0.25 + 0.75 * sin(t * .pi))
            let wide = mode == .size ? max(1, size * pressure) : size
            let interval = d.spacing > 0 ? wide * Float(d.spacing) / 100 : flow < 1 ? max(0.5, wide / 16) : 0
            guard sampler.accepts(SIMD3(point.x, point.y, 0), interval: interval) else { continue }
            let whole = max(1, Int(wide.rounded()))
            let dab = sequence.next(d.options, point: point, size: whole, opacity: mode == .opacity ? pressure : 1)
            let radius = wide * Float(dab.size) / Float(whole) / 2
            let edge = BrushEdge(radius: radius, hardness: tip == nil ? Float(d.edge) / 100 : 1), level = tip?.level(radius * 2) ?? 0
            let center = point + dab.offset, reach = edge.outer * 1.4143, c = cos(dab.angle), s = sin(dab.angle)
            let x0 = max(0, Int(center.x - reach)), x1 = min(w - 1, Int(center.x + reach))
            let y0 = max(0, Int(center.y - reach)), y1 = min(h - 1, Int(center.y + reach))
            guard x0 <= x1, y0 <= y1 else { continue }
            for py in y0...y1 {
                for px in x0...x1 {
                    let q = SIMD2(Float(px) + 0.5, Float(py) + 0.5) - center
                    let turned = SIMD2(c * q.x + s * q.y, c * q.y - s * q.x)
                    var weight = edge.fade(setup.round ? simd_length(q) : simd_reduce_max(simd_abs(turned)))
                    if let tip { weight *= tip.sample(turned / radius, level) }
                    let i = py * w + px
                    if flow < 1 { cover[i] = max(cover[i], cover[i] + flow * weight * (dab.opacity - cover[i])) }
                    else { cover[i] = max(cover[i], weight * dab.opacity) }
                }
            }
        }
        return picture(cover.flatMap { value in [UInt8](repeating: Painter.byte(value * 255), count: 4) }, w, h)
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
        return picture(pixels, w, h)
    }

    nonisolated private static func picture(_ pixels: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
