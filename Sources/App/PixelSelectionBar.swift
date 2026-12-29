import SwiftUI

/// What can be done with the picked pixels, at the bottom of the canvas. With another tool in hand
/// it only says why painting stops at an invisible edge.
struct PixelSelectionBar: View {
    let doc: PaintDocument

    var body: some View {
        let picked = doc.selectedPixels != nil
        if doc.tool == .select, picked || doc.pixelClip != nil {
            HStack(spacing: 0) {
                Group {
                    action("Copy", "duplicate") { doc.copyPixels() }.disabled(!picked)
                    action("Paste", "paste") { doc.pastePixels() }.disabled(doc.pixelClip == nil)
                    BarDivider()
                    action("Flip left to right", "flipu") { doc.turnPixels(.flipAcross) }.disabled(!picked)
                    action("Flip top to bottom", "flipv") { doc.turnPixels(.flipDown) }.disabled(!picked)
                    action("Turn a quarter", "rotate") { doc.turnPixels(.clockwise) }.disabled(!picked)
                    action("Delete pixels", "trash") { doc.deletePixels() }.disabled(!picked)
                }
                BarDivider()
                action("Select all", "all") { doc.selectAllPixels() }
                action("Invert selection", "invert") { doc.selectAllPixels(invert: true) }
                action("Deselect", "none") { doc.deselectPixels() }.disabled(!picked)
            }
            .padding(.horizontal, 4)
            .panelStyle()
            .disabled(doc.strokeInProgress)
        } else if picked {
            Button { doc.deselectPixels() } label: {
                HStack(spacing: 8) {
                    Icon("select")
                    Text("Painting inside the selection").font(.item)
                    Icon("close", size: 16)
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).frame(height: 44).chipStyle()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Deselect")
        }
    }

    private func action(_ label: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        ToggleIcon(on: false, systemImage: icon, label: label, action: run)
    }
}
