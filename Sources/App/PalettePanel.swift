import SwiftUI

/// Palettes (choose, restrict, import, edit, swap). Until the palette UI moves out of the
/// color panel, this shows the color panel.
struct PalettePanel: View {
    @ObservedObject var doc: PaintDocument
    var body: some View { ColorPanel(doc: doc) }
}
