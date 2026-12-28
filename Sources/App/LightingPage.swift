import SwiftUI
import simd

/// The View menu's Lighting page. Narrow, so the model stays in sight while adjusting.
struct LightingPage: View {
    @ObservedObject var doc: PaintDocument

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
            slider("Strength", $doc.lighting.strength, 0...5) { String(format: "%.2f×", $0) }
            ColorPicker("Color", selection: color, supportsOpacity: false).font(.subheadline).frame(height: 44)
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
            Picker("Color", selection: $doc.lighting.tone) {
                ForEach(ViewportLighting.Tone.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(height: 44)
            slider("Exposure", $doc.lighting.exposure, -4...4) { String(format: "%+.1f", $0) }
            Divider()
            Button("Reset lighting", systemImage: "arrow.counterclockwise") { doc.lighting = ViewportLighting() }
                .frame(height: 44).disabled(doc.lighting == ViewportLighting())
        }.font(.callout)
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
