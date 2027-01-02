import SwiftUI

/// The material's base values (shown where no layer has paint) and its global strengths.
/// Shown in the layers panel when the Base row is selected.
struct BaseSettings: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        let _ = doc.changes
        let m = doc.activeMaterialObject
        VStack(alignment: .leading, spacing: 12) {
            Text("Base").font(.panelTitle)
            Text("Values shown where no layer has paint for that channel.")
                .font(.note)
                .foregroundStyle(Theme.dim)

            ForEach(Channel.allCases.filter { $0 != .normal }) { ch in
                if ch.isColor {
                    ColorWell(ch.label, doc.fillColorBinding(ch).rgba)
                } else {
                    ValueSlider(label: ch.label, value: doc.fillBinding(ch))
                }
            }

            Divider()

            HStack(spacing: 10) {
                Text("Texture style")
                TextureStyle(doc: doc)
            }
            HStack(spacing: 10) {
                Text(TextureDepth.title)
                TextureDepth(doc: doc)
            }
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
        Bar(label, Binding(get: { Float(value) }, set: { value = Double($0) }),
            Float(range.lowerBound)...Float(range.upperBound))
    }
}
