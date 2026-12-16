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
        List {
            paletteSection
        }
        .listStyle(.insetGrouped)
        .reportsPanelHeight()
        .scrollContentBackground(.hidden)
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
            Button("Gradient…", systemImage: "circle.lefthalf.filled") { showGradient = true }
            Button("Palette swap…", systemImage: "arrow.left.arrow.right") { showSwap = true }
        } header: {
            Text("Palettes")
        } footer: {
            Text("Imports .gpl, .hex, .txt, .pal and palette images (.png), as Lospec offers them. "
                 + "Editing a built-in palette makes your own copy. Drag a swatch to reorder it; long-press for more.")
        }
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
