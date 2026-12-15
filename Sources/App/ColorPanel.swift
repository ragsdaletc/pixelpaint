import SwiftUI
import UniformTypeIdentifiers

/// Brush color: HSV sliders, hex entry, recent colors, and palettes.
struct ColorPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var h: Double = 0
    @State private var s: Double = 0
    @State private var v: Double = 0
    @State private var hexText = ""
    @State private var importing = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var showSwap = false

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

            paletteSection
        }
        .listStyle(.insetGrouped)
        .onAppear(perform: syncFromBrush)
        .onChange(of: doc.brush.color) { _, _ in syncFromBrush() }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.paletteTypes) { result in
            if case .success(let url) = result { doc.importPalette(url: url) }
        }
        .alert("Rename palette", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { doc.renameActivePalette(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showSwap) {
            PaletteSwapSheet(doc: doc)
        }
    }

    @ViewBuilder
    private var paletteSection: some View {
        Section {
            Picker("Palette", selection: $doc.activePaletteID) {
                Text("None").tag(UUID?.none)
                ForEach(doc.allPalettes) { p in
                    Text(p.name).tag(UUID?.some(p.id))
                }
            }
            if let pal = doc.activePalette {
                LazyVGrid(columns: swatchColumns, spacing: 4) {
                    ForEach(Array(pal.colors.enumerated()), id: \.offset) { i, c in
                        swatch(c) { doc.pickPaletteColor(c) }
                            .contextMenu {
                                Button("Remove from palette", systemImage: "minus.circle", role: .destructive) {
                                    doc.removeColorFromPalette(i)
                                }
                            }
                    }
                }
                .padding(.vertical, 4)
                Toggle("Paint only palette colors", isOn: $doc.restrictToPalette)
                Button("Add brush color to palette", systemImage: "plus") { doc.addColorToPalette() }
                if !pal.builtIn {
                    Button("Rename palette", systemImage: "pencil") {
                        newName = pal.name
                        renaming = true
                    }
                    Button("Delete palette", systemImage: "trash", role: .destructive) { doc.deleteActivePalette() }
                }
            }
            Button("New palette", systemImage: "square.grid.3x3") { doc.newPalette() }
            Button("Import palette file", systemImage: "square.and.arrow.down") { importing = true }
            Button("Palette swap…", systemImage: "arrow.left.arrow.right") { showSwap = true }
        } header: {
            Text("Palettes")
        } footer: {
            Text("Imports .gpl, .hex, .txt, .pal and palette images (.png), as Lospec offers them. "
                 + "Editing a built-in palette makes your own copy. Long-press a swatch to remove it.")
        }
    }

    private static var paletteTypes: [UTType] {
        var types: [UTType] = [.png, .gif, .plainText, .text, .data]
        for ext in ["gpl", "hex", "pal"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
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
        let r = Double(c.x) / 255, g = Double(c.y) / 255, b = Double(c.z) / 255
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var hue: Double = 0
        if d > 0 {
            if mx == r { hue = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { hue = 60 * ((b - r) / d + 2) }
            else { hue = 60 * ((r - g) / d + 4) }
        }
        if hue < 0 { hue += 360 }
        // Keep the hue when the color goes gray, so dragging saturation back up feels natural.
        if d > 0 { h = hue }
        s = mx > 0 ? d / mx * 100 : 0
        v = mx * 100
        hexText = RGB8(c).hex
    }

    private func applyHSV() {
        let hh = h.truncatingRemainder(dividingBy: 360) / 60
        let ss = s / 100, vv = v / 100
        let c = vv * ss
        let x = c * (1 - abs(hh.truncatingRemainder(dividingBy: 2) - 1))
        let m = vv - c
        var rgb: (Double, Double, Double)
        switch Int(hh) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        func byte(_ f: Double) -> UInt8 { UInt8(max(0, min(255, ((f + m) * 255).rounded()))) }
        let next = SIMD4<UInt8>(byte(rgb.0), byte(rgb.1), byte(rgb.2), 255)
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
