import SwiftUI

/// The palettes a node color picker offers: every palette plus the document's active one.
/// Injected by the views that know the document, so the picker itself needs no document.
struct NodePaletteSet: Equatable {
    var palettes: [Palette] = []
    var activeID: UUID?
}

private struct NodePaletteSetKey: EnvironmentKey {
    static let defaultValue = NodePaletteSet()
}

extension EnvironmentValues {
    var nodePalettes: NodePaletteSet {
        get { self[NodePaletteSetKey.self] }
        set { self[NodePaletteSetKey.self] = newValue }
    }
}

/// HSV / RGB / Palette tabs with an alpha slider and a hex field. Shown in a popover from
/// the color swatch.
struct NodeColorPicker: View {
    @Binding var color: SIMD4<Float>
    @Environment(\.nodePalettes) private var paletteSet
    @State private var tab = Tab.hsv
    @State private var paletteID: UUID?
    /// The hue to keep while the color is grey (HSV of grey has no hue).
    @State private var hueMemory: Float = 0
    @State private var hexText = ""

    enum Tab: String, CaseIterable, Identifiable {
        case hsv = "HSV", rgb = "RGB", palette = "Palette"
        var id: String { rawValue }
    }

    /// Called when a slider is released, so the owner can record one undo step.
    private let onEnd: (() -> Void)?

    init(color: Binding<SIMD4<Float>>, onEnd: (() -> Void)? = nil) {
        _color = color
        self.onEnd = onEnd
    }

    private var rgb: SIMD3<Float> { SIMD3(color.x, color.y, color.z) }

    private var hsv: SIMD3<Float> {
        var c = ColorConvert.hsv(rgb)
        c.x = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Mode", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            switch tab {
            case .hsv: hsvTab
            case .rgb: rgbTab
            case .palette: paletteTab
            }
            Divider()
            slider("Alpha", value: Binding(get: { Double(color.w) * 100 },
                                           set: { color.w = Float($0 / 100) }),
                   range: 0...100, format: "%.0f%%")
            HStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z)))
                    .frame(width: 32, height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.6)))
                Text("#").foregroundStyle(.secondary)
                TextField("RRGGBB", text: $hexText)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(applyHex)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
            hexText = ColorConvert.hex(rgb)
        }
        .onChange(of: color) { _, _ in
            hexText = ColorConvert.hex(rgb)
            hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
        }
    }

    // MARK: Tabs

    private var hsvTab: some View {
        VStack(spacing: 6) {
            slider("Hue", value: Binding(get: { Double(hsv.x) },
                                         set: { setHSV(h: Float($0), s: nil, v: nil) }),
                   range: 0...359.9, format: "%.0f°")
            slider("Saturation", value: Binding(get: { Double(hsv.y) * 100 },
                                                set: { setHSV(h: nil, s: Float($0 / 100), v: nil) }),
                   range: 0...100, format: "%.0f%%")
            slider("Value", value: Binding(get: { Double(hsv.z) * 100 },
                                           set: { setHSV(h: nil, s: nil, v: Float($0 / 100)) }),
                   range: 0...100, format: "%.0f%%")
        }
    }

    private var rgbTab: some View {
        VStack(spacing: 6) {
            channel("Red", 0)
            channel("Green", 1)
            channel("Blue", 2)
        }
    }

    private func channel(_ label: String, _ i: Int) -> some View {
        slider(label, value: Binding(get: { Double(rgb[i]) * 255 },
                                     set: { color[i] = Float($0.rounded() / 255) }),
               range: 0...255, format: "%.0f")
    }

    private var paletteTab: some View {
        let palettes = paletteSet.palettes
        let current = palettes.first(where: { $0.id == (paletteID ?? paletteSet.activeID) }) ?? palettes.first
        return VStack(alignment: .leading, spacing: 8) {
            if palettes.isEmpty {
                Text("No palettes available.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Palette", selection: Binding(get: { current?.id ?? UUID() },
                                                     set: { paletteID = $0 })) {
                    ForEach(palettes) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
                if let pal = current {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 28, maximum: 34), spacing: 4)], spacing: 4) {
                        ForEach(Array(pal.colors.enumerated()), id: \.offset) { _, c in
                            Button {
                                color = SIMD4(Float(c.r) / 255, Float(c.g) / 255, Float(c.b) / 255, color.w)
                            } label: {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(red: Double(c.r) / 255, green: Double(c.g) / 255,
                                                blue: Double(c.b) / 255))
                                    .frame(height: 28)
                                    .overlay(RoundedRectangle(cornerRadius: 3)
                                        .stroke(Color.secondary.opacity(0.4)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func slider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>,
                        format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, onEditingChanged: { editing in
                if !editing { onEnd?() }
            })
        }
    }

    private func setHSV(h: Float?, s: Float?, v: Float?) {
        let cur = hsv
        let nh = h ?? cur.x
        if h != nil { hueMemory = nh }
        let out = ColorConvert.rgb(h: nh, s: s ?? cur.y, v: v ?? cur.z)
        color = SIMD4(out.x, out.y, out.z, color.w)
        hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: out)
    }

    private func applyHex() {
        guard let c = ColorConvert.parseHex(hexText) else {
            hexText = ColorConvert.hex(rgb)
            return
        }
        color = SIMD4(c.x, c.y, c.z, color.w)
        hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: c)
    }
}
