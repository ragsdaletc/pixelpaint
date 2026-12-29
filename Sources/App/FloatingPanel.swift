import SwiftUI

/// Brush, color, stencil and palette panels, floating beside where they were opened.
struct FloatingPanelOverlay: View {
    @ObservedObject var doc: PaintDocument
    /// Ideal content height reported by the open panel's list; nil until measured.
    @State private var measured: (kind: FloatingPanelState.Kind, height: CGFloat)?

    var body: some View {
        GeometryReader { geo in
            if let state = doc.floating {
                let origin = geo.frame(in: .global).origin
                let base = Self.size(state.kind)
                let fit = PanelFit.height(content: measured.flatMap { $0.kind == state.kind ? $0.height : nil } ?? base.height, available: geo.size.height)
                let size = CGSize(width: min(base.width, geo.size.width - 16), height: fit.height)
                let anchor = CGPoint(x: state.anchor.x - origin.x, y: state.anchor.y - origin.y)
                let pos = Self.place(size: size, anchor: anchor, bounds: geo.size)
                ZStack {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { doc.floating = nil }
                    content(state.kind)
                        .environment(\.panelContentHeight, heightBinding(for: state.kind))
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

    /// Heights are stored with their panel kind, so a new panel never sizes from the last one's.
    private func heightBinding(for kind: FloatingPanelState.Kind) -> Binding<CGFloat?> {
        Binding(get: { measured.flatMap { $0.kind == kind ? $0.height : nil } },
                set: { h in measured = h.map { (kind, $0) } })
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
        case .brush: return CGSize(width: 600, height: 460)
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

// MARK: - Content height measurement

private struct PanelContentHeightKey: EnvironmentKey {
    static let defaultValue: Binding<CGFloat?>? = nil
}

extension EnvironmentValues {
    var panelContentHeight: Binding<CGFloat?>? {
        get { self[PanelContentHeightKey.self] }
        set { self[PanelContentHeightKey.self] = newValue }
    }
}

extension View {
    /// Put on a List/Form/ScrollView inside a floating panel: reports its full content height
    /// so the panel can size to fit, and stops the list scrolling or bouncing when it fits.
    func reportsPanelHeight() -> some View {
        scrollBounceBehavior(.basedOnSize)
            .background(PanelHeightReader())
    }
}

/// Finds the neighbouring scroll view (List/Form/ScrollView) and watches its content size.
private struct PanelHeightReader: UIViewRepresentable {
    @Environment(\.panelContentHeight) private var sink

    func makeUIView(context: Context) -> ReaderView { ReaderView() }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.sink = sink
        view.attach()
    }

    final class ReaderView: UIView {
        var sink: Binding<CGFloat?>?
        private var observation: NSKeyValueObservation?
        private weak var scroll: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { observation = nil; scroll = nil } else { attach() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if scroll == nil { attach() }
        }

        func attach() {
            guard window != nil, scroll == nil else { return }
            // Not found yet (no frame, or the List isn't in the hierarchy): layoutSubviews retries.
            scroll = PanelScrollFinder.scrollView(matching: self)
            guard let sv = scroll else { return }
            observation = sv.observe(\.contentSize, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.report() }
            }
        }

        private func report() {
            guard let sv = scroll else { return }
            let inset = sv.adjustedContentInset
            let h = (sv.contentSize.height + inset.top + inset.bottom).rounded(.up)
            guard h > 0, sink?.wrappedValue != h else { return }
            sink?.wrappedValue = h
        }
    }
}

/// Finds the List/Form/ScrollView a `.background` reader sits behind. SwiftUI wraps both in
/// host views of its own, so ancestors are searched outward; a background always gets its
/// view's frame, so only a scroll view covering the reader's frame (within `tolerance`) counts.
/// That skips other scroll views nearby, such as a scrolling row inside the list.
enum PanelScrollFinder {
    static func scrollView(matching reader: UIView, tolerance: CGFloat = 1) -> UIScrollView? {
        guard reader.bounds.width > 0, reader.bounds.height > 0 else { return nil }
        let target = reader.convert(reader.bounds, to: nil)
        var ancestor = reader.superview
        while let a = ancestor {
            var queue = [a]
            while !queue.isEmpty {
                let v = queue.removeFirst()
                // bounds carries the content offset, so this is where the scroll view sits on screen.
                if let s = v as? UIScrollView, framesMatch(s.convert(s.bounds, to: nil), target, tolerance: tolerance) {
                    return s
                }
                queue.append(contentsOf: v.subviews.filter { $0 !== reader })
            }
            ancestor = a.superview
        }
        return nil
    }

    static func framesMatch(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
