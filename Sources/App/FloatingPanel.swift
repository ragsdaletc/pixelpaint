import SwiftUI

/// Brush, color, stencil and palette panels, floating beside where they were opened.
struct FloatingPanelOverlay: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        GeometryReader { geo in
            if let state = doc.floating {
                let origin = geo.frame(in: .global).origin
                let size = Self.size(state.kind)
                let anchor = CGPoint(x: state.anchor.x - origin.x, y: state.anchor.y - origin.y)
                let pos = Self.place(size: size, anchor: anchor, bounds: geo.size)
                ZStack {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { doc.floating = nil }
                    content(state.kind)
                        .frame(width: size.width, height: size.height)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .shadow(radius: 12)
                        .position(pos)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(doc.floating != nil)
    }

    @ViewBuilder
    private func content(_ kind: FloatingPanelState.Kind) -> some View {
        switch kind {
        case .brush: BrushPanel(doc: doc)
        case .color: ColorPanel(doc: doc)
        case .stencil: StencilPanel(doc: doc)
        case .palette: PalettePanel(doc: doc)
        }
    }

    static func size(_ kind: FloatingPanelState.Kind) -> CGSize {
        switch kind {
        case .brush: return CGSize(width: 360, height: 560)
        case .color: return CGSize(width: 360, height: 600)
        case .stencil: return CGSize(width: 380, height: 520)
        case .palette: return CGSize(width: 360, height: 560)
        }
    }

    /// Center point for the card: beside the anchor (right if it fits, else left), kept on screen.
    static func place(size: CGSize, anchor: CGPoint, bounds: CGSize) -> CGPoint {
        let gap: CGFloat = 40
        var x = anchor.x + gap + size.width / 2
        if x + size.width / 2 > bounds.width - 8 { x = anchor.x - gap - size.width / 2 }
        x = min(max(x, size.width / 2 + 8), max(size.width / 2 + 8, bounds.width - size.width / 2 - 8))
        let y = min(max(anchor.y, size.height / 2 + 8), max(size.height / 2 + 8, bounds.height - size.height / 2 - 8))
        return CGPoint(x: x, y: y)
    }
}
