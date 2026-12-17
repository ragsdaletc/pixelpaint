import SwiftUI
import UniformTypeIdentifiers

/// Brush color: HSV sliders, hex entry and recent colors. Palettes have their own panel.
struct ColorPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var h: Double = 0
    @State private var s: Double = 0
    @State private var v: Double = 0
    @State private var hexText = ""

    private let swatchColumns = [GridItem(.adaptive(minimum: 28, maximum: 34), spacing: 4)]

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Self.color(RGB8(doc.brush.color)))
                        .frame(width: 56, height: 56)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.6)))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("#").foregroundStyle(.secondary)
                            TextField("RRGGBB", text: $hexText)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .font(.body.monospaced())
                                .onSubmit(applyHex)
                        }
                        ColorPicker("System picker", selection: doc.brushColorBinding, supportsOpacity: false)
                            .font(.caption)
                    }
                }
                hsvSlider("Hue", value: $h, range: 0...360, format: "%.0f°")
                hsvSlider("Saturation", value: $s, range: 0...100, format: "%.0f%%")
                hsvSlider("Value", value: $v, range: 0...100, format: "%.0f%%")
            }

            if !doc.recentColors.isEmpty {
                Section("Recent") {
                    LazyVGrid(columns: swatchColumns, spacing: 4) {
                        ForEach(Array(doc.recentColors.enumerated()), id: \.offset) { _, c in
                            swatch(c) { doc.pickPaletteColor(c) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if let pal = doc.activePalette {
                Section(pal.name) {
                    LazyVGrid(columns: swatchColumns, spacing: 4) {
                        ForEach(Array(pal.colors.enumerated()), id: \.offset) { _, c in
                            swatch(c) { doc.pickPaletteColor(c) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .reportsPanelHeight()
        .onAppear(perform: syncFromBrush)
        .onChange(of: doc.brush.color) { _, _ in syncFromBrush() }
    }

    private func hsvSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>,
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
                if !editing { doc.noteRecentColor() }
            })
            .onChange(of: value.wrappedValue) { _, _ in applyHSV() }
        }
    }

    private func swatch(_ c: RGB8, action: @escaping () -> Void) -> some View {
        let selected = RGB8(doc.brush.color) == c
        return Button(action: action) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Self.color(c))
                .frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: selected ? 3 : 1))
        }
        .buttonStyle(.plain)
    }

    static func color(_ c: RGB8) -> Color {
        Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    // MARK: Conversions

    private func syncFromBrush() {
        let c = doc.brush.color
        let hsv = ColorConvert.hsv(SIMD3(Float(c.x), Float(c.y), Float(c.z)) / 255)
        // Keep the hue when the color goes gray, so dragging saturation back up feels natural.
        if hsv.y > 0 { h = Double(hsv.x) }
        s = Double(hsv.y) * 100
        v = Double(hsv.z) * 100
        hexText = RGB8(c).hex
    }

    private func applyHSV() {
        let rgb = ColorConvert.rgb(h: Float(h), s: Float(s / 100), v: Float(v / 100))
        func byte(_ f: Float) -> UInt8 { UInt8(max(0, min(255, (f * 255).rounded()))) }
        let next = SIMD4<UInt8>(byte(rgb.x), byte(rgb.y), byte(rgb.z), 255)
        // Slider changes caused by syncing from the brush round-trip to the same color.
        guard next != doc.brush.color else { return }
        doc.brushColor = next
    }

    private func applyHex() {
        guard let c = RGB8(hex: hexText) else {
            hexText = RGB8(doc.brush.color).hex
            return
        }
        doc.brushColor = c.simd
        doc.noteRecentColor()
    }
}

/// Recolors base-color pixels from one palette to another.
struct PaletteSwapSheet: View {
    @ObservedObject var doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var fromID: UUID?
    @State private var toID: UUID?
    @State private var mode: SwapMode = .byIndex
    @State private var scope: SwapScope = .layer

    var body: some View {
        NavigationStack {
            Form {
                Picker("How", selection: $mode) {
                    ForEach(SwapMode.allCases) { Text($0.label).tag($0) }
                }
                if mode == .byIndex {
                    Picker("From palette", selection: $fromID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(doc.allPalettes) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
                Picker("To palette", selection: $toID) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(doc.allPalettes) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                Picker("Apply to", selection: $scope) {
                    ForEach(SwapScope.allCases) { Text($0.label).tag($0) }
                }
                Section {
                    Button("Recolor") {
                        let pals = doc.allPalettes
                        guard let to = pals.first(where: { $0.id == toID }) else { return }
                        let from = pals.first(where: { $0.id == fromID })
                        doc.paletteSwap(from: from, to: to, mode: mode, scope: scope)
                        dismiss()
                    }
                    .disabled(toID == nil || (mode == .byIndex && fromID == nil))
                } footer: {
                    Text("By index, each pixel matching color N of the first palette becomes color N of the second. "
                         + "Snap moves every pixel to its nearest color in the target palette. Undo works as usual.")
                }
            }
            .navigationTitle("Palette swap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                fromID = doc.activePaletteID
            }
        }
    }
}
