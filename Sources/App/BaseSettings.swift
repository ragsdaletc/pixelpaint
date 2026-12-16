import SwiftUI

/// The material's base values (shown where no layer has paint) and its global strengths.
/// Shown in the layers panel when the Base row is selected.
struct BaseSettings: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        let m = doc.activeMaterialObject
        VStack(alignment: .leading, spacing: 12) {
            Text("Base").font(.headline)
            Text("Values shown where no layer has paint for that channel.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Channel.allCases) { ch in
                if ch.isColor {
                    ColorPicker(ch.label, selection: doc.fillColorBinding(ch), supportsOpacity: false)
                } else {
                    ValueSlider(label: ch.label, value: doc.fillBinding(ch))
                }
            }

            Divider()

            ValueSlider(label: "Normal strength", value: Binding(
                get: { Double(m.normalStrength) },
                set: { m.normalStrength = Float($0); doc.materialChanged() }), range: 0...10)
            ValueSlider(label: "Emissive strength", value: Binding(
                get: { Double(m.emissiveStrength) },
                set: { m.emissiveStrength = Float($0); doc.materialChanged() }), range: 0...8)
        }
    }
}

struct ValueSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) \(value, specifier: "%.2f")")
            Slider(value: $value, in: range)
        }
    }
}
