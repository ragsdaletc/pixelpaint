import SwiftUI
import simd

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

/// The last colors chosen anywhere, newest first.
final class RecentColors: ObservableObject {
    static let shared = RecentColors()
    @Published private(set) var colors: [RGB8] = []

    func note(_ c: RGB8) {
        guard colors.first != c else { return }
        colors.removeAll { $0 == c }
        colors.insert(c, at: 0)
        if colors.count > 16 { colors.removeLast() }
    }
}

extension SIMD4 where Scalar == Float {
    var swiftColor: Color { Color(red: Double(x), green: Double(y), blue: Double(z)) }
}

extension Binding where Value == Color {
    /// The same color for the shared picker.
    var rgba: Binding<SIMD4<Float>> {
        Binding<SIMD4<Float>>(get: { PaintDocument.rgbaFloat(from: wrappedValue) },
                              set: { wrappedValue = $0.swiftColor })
    }
}

/// A labeled swatch that opens the shared picker.
struct ColorWell: View {
    let label: String
    let color: Binding<SIMD4<Float>>
    @State private var open = false

    init(_ label: String, _ color: Binding<SIMD4<Float>>) {
        self.label = label
        self.color = color
    }

    var body: some View {
        HStack {
            if !label.isEmpty {
                Text(label)
                Spacer()
            }
            ColorSwatchButton(color: color.wrappedValue, open: $open) {
                NodeColorPicker(color: color, alpha: false)
            }
            .accessibilityLabel(label.isEmpty ? "Color" : label)
        }
    }
}

/// The app's one color picker: HSV / RGB / Palette tabs, a hex field and recent colors.
/// The alpha slider is there only where transparency is used.
struct NodeColorPicker: View {
    @Binding var color: SIMD4<Float>
    @Environment(\.nodePalettes) private var paletteSet
    @State private var tab = Tab.hsv
    @State private var paletteID: UUID?
    /// The hue to keep while the color is grey (HSV of grey has no hue).
    @State private var hueMemory: Float = 0
    @State private var hexText = ""
    @FocusState private var typingHex: Bool
    /// The last HSV picked and the color it made. Dark and gray colors can't be turned back into it.
    @State private var held: (hsv: SIMD3<Float>, rgb: SIMD3<Float>)?
    @ObservedObject private var recent = RecentColors.shared

    enum Tab: String, CaseIterable, Identifiable {
        case hsv = "HSV", rgb = "RGB", palette = "Palette"
        var id: String { rawValue }
    }

    /// Called when a slider is released, so the owner can record one undo step.
    private let onEnd: (() -> Void)?
    private let alpha: Bool
    private let width: CGFloat?

    init(color: Binding<SIMD4<Float>>, alpha: Bool = true, width: CGFloat? = 300, onEnd: (() -> Void)? = nil) {
        _color = color
        self.alpha = alpha
        self.width = width
        self.onEnd = onEnd
    }

    private static func rgb8(_ c: SIMD3<Float>) -> RGB8 {
        RGB8(SIMD4<UInt8>(simd_clamp(SIMD4(c, 1) * 255, .zero, SIMD4(repeating: 255)).rounded(.toNearestOrAwayFromZero)))
    }

    private func note() { RecentColors.shared.note(Self.rgb8(rgb)) }

    /// A tapped swatch.
    private func pick(_ c: RGB8) {
        color = SIMD4(Float(c.r) / 255, Float(c.g) / 255, Float(c.b) / 255, color.w)
        RecentColors.shared.note(c)
    }

    private var rgb: SIMD3<Float> { SIMD3(color.x, color.y, color.z) }

    private var hsv: SIMD3<Float> {
        if let held, Self.rgb8(held.rgb) == Self.rgb8(rgb) { return held.hsv }
        var c = ColorConvert.hsv(rgb)
        c.x = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Segments("Mode", selection: $tab, Tab.allCases.map { ($0, $0.rawValue) })
            switch tab {
            case .hsv: hsvTab
            case .rgb: rgbTab
            case .palette: paletteTab
            }
            if alpha {
                Divider()
                slider("Alpha", value: Binding(get: { Double(color.w) * 100 },
                                               set: { color.w = Float($0 / 100) }),
                       range: 0...100, unit: "%")
            }
            HStack {
                Stepped(.small)
                    .fill(Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z)))
                    .frame(width: 32, height: 32)
                    .overlay(Stepped(.small).stroke(Theme.line))
                Text("#").foregroundStyle(Theme.dim)
                TextField("RRGGBB", text: $hexText)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.item.monospaced())
                    .padding(.horizontal, 8).frame(height: 36).wellStyle()
                    .focused($typingHex)
                    .submitLabel(.done)
                    .onSubmit(applyHex)
                    .onChange(of: typingHex) { _, on in if !on { keepHex() } }
            }
            if !recent.colors.isEmpty {
                Text("Recent").font(.note).foregroundStyle(Theme.dim)
                swatches(recent.colors)
            }
        }
        .padding(14)
        .frame(width: width)
        .onAppear {
            hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
            hexText = ColorConvert.hex(rgb)
        }
        .onChange(of: color) { _, _ in
            hexText = ColorConvert.hex(rgb)
            hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: rgb)
        }
        .onDisappear(perform: keepHex)
    }

    // MARK: Tabs

    private var hsvTab: some View {
        VStack(spacing: 6) {
            slider("Hue", value: Binding(get: { Double(hsv.x) },
                                         set: { setHSV(h: Float($0), s: nil, v: nil) }),
                   range: 0...359.9, unit: "°")
            slider("Saturation", value: Binding(get: { Double(hsv.y) * 100 },
                                                set: { setHSV(h: nil, s: Float($0 / 100), v: nil) }),
                   range: 0...100, unit: "%")
            slider("Value", value: Binding(get: { Double(hsv.z) * 100 },
                                           set: { setHSV(h: nil, s: nil, v: Float($0 / 100)) }),
                   range: 0...100, unit: "%")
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
               range: 0...255, unit: "")
    }

    private var paletteTab: some View {
        let palettes = paletteSet.palettes
        let current = palettes.first(where: { $0.id == (paletteID ?? paletteSet.activeID) }) ?? palettes.first
        return VStack(alignment: .leading, spacing: 8) {
            if palettes.isEmpty {
                Text("No palettes available.").font(.note).foregroundStyle(Theme.dim)
            } else {
                Picker("Palette", selection: Binding(get: { current?.id ?? UUID() },
                                                     set: { paletteID = $0 })) {
                    ForEach(palettes) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
                if let pal = current {
                    swatches(pal.colors)
                }
            }
        }
    }

    private func swatches(_ colors: [RGB8]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 28, maximum: 34), spacing: 4)], spacing: 4) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                let selected = Self.rgb8(rgb) == c
                Button { pick(c) } label: {
                    Stepped(.small)
                        .fill(ColorPanel.color(c))
                        .frame(height: 28)
                        .overlay(Stepped(.small)
                            .stroke(selected ? Theme.accent : Theme.line, lineWidth: selected ? 3 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("#" + c.hex)
            }
        }
    }

    // MARK: Helpers

    private func slider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>,
                        unit: String) -> some View {
        Bar(label, Binding(get: { Float(value.wrappedValue) }, set: { value.wrappedValue = Double($0) }),
            Float(range.lowerBound)...Float(range.upperBound), integer: true, unit: unit, onEnd: {
                note()
                onEnd?()
            })
    }

    private func setHSV(h: Float?, s: Float?, v: Float?) {
        let cur = hsv
        let nh = h ?? cur.x
        if h != nil { hueMemory = nh }
        let next = SIMD3(nh, s ?? cur.y, v ?? cur.z)
        let out = ColorConvert.rgb(h: next.x, s: next.y, v: next.z)
        held = (next, out)
        color = SIMD4(out.x, out.y, out.z, color.w)
        hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: out)
    }

    /// A color that was typed counts without Return too.
    private func keepHex() {
        if hexText != ColorConvert.hex(rgb) { applyHex() }
    }

    private func applyHex() {
        guard let c = ColorConvert.parseHex(hexText) else {
            hexText = ColorConvert.hex(rgb)
            return
        }
        color = SIMD4(c.x, c.y, c.z, color.w)
        RecentColors.shared.note(Self.rgb8(c))
        hueMemory = ColorConvert.rememberedHue(previous: hueMemory, rgb: c)
    }
}
