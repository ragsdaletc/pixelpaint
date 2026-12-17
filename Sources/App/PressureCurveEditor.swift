import SwiftUI
import simd

/// A 160x120 box showing the pressure curve with two draggable handles, plus presets.
struct PressureCurveEditor: View {
    @Binding var curve: PressureCurve
    private let boxW: CGFloat = 160
    private let boxH: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            box
                .frame(width: boxW, height: boxH)
                .frame(maxWidth: .infinity)
            HStack {
                ForEach([PressureCurve.Preset.default, .soft, .linear, .firm], id: \.self) { p in
                    Button(p.label) { curve = .preset(p) }
                        .buttonStyle(.bordered)
                        .tint(curve.preset == p ? .accentColor : .gray)
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var box: some View {
        // Control points as drawn: default shows the legacy ramp via sampling.
        let shown = curve.preset == .default ? PressureCurve.preset(.linear) : curve
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.secondary.opacity(0.12))
            gridPath.stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            Path { path in
                path.move(to: point(SIMD2<Float>(0, 0)))
                path.addLine(to: point(shown.c1))
                path.move(to: point(SIMD2<Float>(1, 1)))
                path.addLine(to: point(shown.c2))
            }
            .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            curvePath.stroke(Color.accentColor, lineWidth: 2)
            handle(shown.c1, isFirst: true)
            handle(shown.c2, isFirst: false)
        }
        .coordinateSpace(name: "pressureBox")
        .clipShape(Rectangle())
        .overlay(Rectangle().stroke(Color.secondary.opacity(0.5)))
    }

    private var gridPath: Path {
        Path { path in
            for i in 1..<4 {
                let x = boxW * CGFloat(i) / 4
                let y = boxH * CGFloat(i) / 4
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: boxH))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: boxW, y: y))
            }
        }
    }

    private var curvePath: Path {
        Path { path in
            let steps = 40
            for i in 0...steps {
                let x = Float(i) / Float(steps)
                let pt = point(SIMD2<Float>(x, curve.evaluate(x)))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
        }
    }

    private func point(_ v: SIMD2<Float>) -> CGPoint {
        CGPoint(x: CGFloat(v.x) * boxW, y: (1 - CGFloat(v.y)) * boxH)
    }

    private func handle(_ v: SIMD2<Float>, isFirst: Bool) -> some View {
        let c = point(v)
        return Circle()
            .fill(Color.accentColor)
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .frame(width: 16, height: 16)
            .position(x: c.x, y: c.y)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("pressureBox"))
                    .onChanged { g in
                        let x = Float(min(1, max(0, g.location.x / boxW)))
                        let y = Float(min(1, max(0, 1 - g.location.y / boxH)))
                        drag(isFirst: isFirst, to: SIMD2<Float>(x, y))
                    })
    }

    private func drag(isFirst: Bool, to v: SIMD2<Float>) {
        var next = curve
        if next.preset == .default { next = .preset(.linear) }
        if isFirst { next.c1 = v } else { next.c2 = v }
        next.preset = .custom
        curve = next
    }
}
