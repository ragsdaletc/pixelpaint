import SwiftUI
import simd
import UniformTypeIdentifiers

/// Brush color, with the app's shared picker.
struct ColorPanel: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        let _ = doc.changes
        ScrollView {
            NodeColorPicker(color: Binding(
                get: { SIMD4<Float>(doc.brush.color) / 255 },
                set: { doc.brushColor = SIMD4<UInt8>(simd_clamp($0 * 255, .zero, SIMD4(repeating: 255))
                    .rounded(.toNearestOrAwayFromZero)) }), alpha: false, width: nil, onEnd: { doc.noteRecentColor() })
        }
        .reportsPanelHeight()
        .onDisappear { doc.noteRecentColor() }
    }

    static func color(_ c: RGB8) -> Color {
        Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }
}

/// Recolors base-color pixels from one palette to another.
struct PaletteSwapSheet: View {
    @Bindable var doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var fromID: UUID?
    @State private var toID: UUID?
    @State private var mode: SwapMode = .byIndex
    @State private var scope: SwapScope = .layer

    var body: some View {
        let _ = doc.changes
        NavigationStack {
            Form {
                Group {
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
                }.listRowBackground(Theme.well)
            }
            .sheetStyle()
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
