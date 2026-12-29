import SwiftUI
import simd

/// The View menu's Lighting page, for Model, UV and Paint. Narrow, so the model stays in sight while adjusting.
struct LightingPage: View {
    @ObservedObject var doc: PaintDocument
    @State private var light = SunGizmo.defaultDirection
    @State private var camera: CameraBasis?
    /// Kept while the light is straight overhead, where it has no direction.
    @State private var around: Float = 0

    private var shown: Bool { doc.display3D == .material && doc.viewMode == .lit }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !shown {
                Button("Show the lit material", systemImage: "circle.lefthalf.filled") {
                    doc.display3D = .material
                    doc.viewMode = .lit
                }.buttonStyle(.bordered).frame(height: 44)
                Text("Lighting only shows on the lit material.").font(.caption).foregroundStyle(.secondary)
                Divider()
            }
            title("MAIN LIGHT")
            HStack(spacing: 14) {
                LightBall(doc: doc, light: light, camera: camera ?? doc.cameraBasis)
                VStack(spacing: 0) {
                    angle("Direction °", around, 0...360) { doc.lightDirection = SunGizmo.direction(around: $0, height: height) }
                    angle("Height °", height, -90...90) { doc.lightDirection = SunGizmo.direction(around: around, height: $0) }
                }
            }
            slider("Strength", $doc.lighting.strength, 0...5) { String(format: "%.2f×", $0) }
            ColorWell("Color", color.rgba).font(.subheadline)
            Divider()
            title("ENVIRONMENT")
            Grid(horizontalSpacing: 6, verticalSpacing: 5) {
                GridRow { choice(.studio); choice(.outdoor) }
                GridRow { choice(.overcast); choice(.simple) }
            }
            slider("Strength", $doc.lighting.environmentStrength, 0...3) { String(format: "%.2f×", $0) }
            slider("Rotate", $doc.lighting.rotation, 0...360) { "\(Int($0.rounded()))°" }
                .disabled(doc.lighting.environment == .simple)
            Divider()
            title("COLOR")
            slider("Exposure", $doc.lighting.exposure, -4...4) { String(format: "%+.1f", $0) }
            Divider()
            Button("Reset lighting", systemImage: "arrow.counterclockwise") {
                doc.lighting = ViewportLighting()
                doc.lightDirection = SunGizmo.defaultDirection
            }.frame(height: 44).disabled(doc.lighting == ViewportLighting() && light == SunGizmo.defaultDirection)
        }.font(.callout)
            .onAppear(perform: follow)
            .onReceive(doc.sunChanged) { follow() }
    }

    private var height: Float { SunGizmo.angles(light).height }

    /// The light and the camera aren't published.
    private func follow() {
        light = doc.lightDirection
        camera = doc.cameraBasis
        if abs(height) < 89.9 {
            let now = SunGizmo.angles(light).direction
            if abs(now - around) > 0.01, abs(abs(now - around) - 360) > 0.01 { around = now }
        }
    }

    private func angle(_ label: String, _ value: Float, _ range: ClosedRange<Float>,
                       _ set: @escaping (Float) -> Void) -> some View {
        HStack {
            Text(label).fixedSize()
            Spacer(minLength: 4)
            NumberField(value: Binding(get: { value }, set: { v in
                if range.lowerBound == 0 { around = v }
                set(v)
            }), range: range, clamp: true)
        }.font(.subheadline)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(.secondary)
    }

    private func choice(_ environment: ViewportLighting.Environment) -> some View {
        let selected = doc.lighting.environment == environment
        return Button { doc.lighting.environment = environment } label: {
            Text(environment.rawValue).frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func slider(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>,
                        _ text: (Float) -> String) -> some View {
        HStack {
            Text(label).fixedSize()
            Slider(value: value, in: range).accessibilityLabel(label)
            Text(text(value.wrappedValue)).monospacedDigit().frame(width: 52, alignment: .trailing)
        }.font(.subheadline).frame(minHeight: 44)
    }

    /// The light is stored linear; the picker works in display colors.
    private var color: Binding<Color> {
        Binding(get: {
            let c = doc.lighting.color
            return Color(.sRGBLinear, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
        }, set: { picked in
            let c = picked.resolve(in: EnvironmentValues())
            doc.lighting.color = simd_clamp(SIMD3(c.linearRed, c.linearGreen, c.linearBlue), .zero, .one)
        })
    }
}
