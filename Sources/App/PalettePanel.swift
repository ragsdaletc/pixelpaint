import SwiftUI
import UniformTypeIdentifiers

/// Palettes: choose one, restrict painting to it, edit, import, swap.
struct PalettePanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var importing = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var showSwap = false
    @State private var showGradient = false

    private let swatchColumns = [GridItem(.adaptive(minimum: 28, maximum: 34), spacing: 4)]

    var body: some View {
        // A plain ScrollView, not a List: inside a List row, SwiftUI drags and context menus
        // lift the whole row (here, the entire swatch grid) instead of the one swatch.
        ScrollView {
            paletteSection.padding(12)
        }
        .reportsPanelHeight()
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
        .sheet(isPresented: $showGradient) {
            GradientPaletteSheet(doc: doc)
        }
    }

    @ViewBuilder
    private var paletteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Palettes").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Palette")
                    Spacer()
                    Picker("Palette", selection: $doc.activePaletteID) {
                        Text("None").tag(UUID?.none)
                        ForEach(doc.allPalettes) { p in
                            Text(p.name).tag(UUID?.some(p.id))
                        }
                    }
                    .labelsHidden()
                }
                if let pal = doc.activePalette {
                    LazyVGrid(columns: swatchColumns, spacing: 4) {
                        ForEach(Array(pal.colors.enumerated()), id: \.offset) { i, c in
                            swatch(c) { doc.pickPaletteColor(c) }
                                .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 3))
                                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 3))
                                .draggable("swatch:\(i)")
                                .dropDestination(for: String.self) { items, _ in
                                    guard let raw = items.first, raw.hasPrefix("swatch:"),
                                          let from = Int(raw.dropFirst("swatch:".count)) else { return false }
                                    doc.movePaletteColor(from: from, to: i)
                                    return true
                                }
                                .contextMenu {
                                    Button("Remove from palette", systemImage: "minus.circle", role: .destructive) {
                                        doc.removeColorFromPalette(i)
                                    }
                                }
                        }
                    }
                    Toggle("Paint only palette colors", isOn: $doc.restrictToPalette)
                    Divider()
                    rowButton("Add brush color to palette", "plus") { doc.addColorToPalette() }
                    if !pal.builtIn {
                        rowButton("Rename palette", "pencil") {
                            newName = pal.name
                            renaming = true
                        }
                        rowButton("Delete palette", "trash", role: .destructive) { doc.deleteActivePalette() }
                    }
                }
                Divider()
                rowButton("New palette", "square.grid.3x3") { doc.newPalette() }
                rowButton("Import palette file", "square.and.arrow.down") { importing = true }
                rowButton("Gradient\u{2026}", "circle.lefthalf.filled") { showGradient = true }
                rowButton("Palette swap\u{2026}", "arrow.left.arrow.right") { showSwap = true }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            Text("Imports .gpl, .hex, .txt, .pal and palette images (.png), as Lospec offers them. "
                 + "Editing a built-in palette makes your own copy. Press and hold a swatch, then drag it to "
                 + "reorder; press and hold without dragging to remove it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func rowButton(_ title: String, _ icon: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    private static var paletteTypes: [UTType] {
        var types: [UTType] = [.png, .gif, .plainText, .text, .data]
        for ext in ["gpl", "hex", "pal"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }

    private func swatch(_ c: RGB8, action: @escaping () -> Void) -> some View {
        let selected = RGB8(doc.brush.color) == c
        return Button(action: action) {
            RoundedRectangle(cornerRadius: 3)
                .fill(ColorPanel.color(c))
                .frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: selected ? 3 : 1))
        }
        .buttonStyle(.plain)
    }
}
