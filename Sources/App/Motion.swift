import SwiftUI
import UIKit

/// Fades in when it appears, growing from `origin` or sliding from `offset`.
struct Arrive: ViewModifier {
    var origin = UnitPoint.center
    var scale: CGFloat = 1
    var offset = CGSize.zero
    var duration = 0.15
    @State private var here = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(here ? 1 : scale, anchor: origin)
            .offset(here ? .zero : offset)
            .opacity(here ? 1 : 0)
            .onAppear { withAnimation(.easeOut(duration: duration)) { here = true } }
    }
}

/// A panel at the right of a workspace. The canvas makes room in one step and the panel slides
/// over it, so the canvas isn't resized on every frame.
struct SidePanel<Content: View>: View {
    let open: Bool
    @ViewBuilder let content: () -> Content
    /// Takes up room.
    @State private var present: Bool
    /// Has slid into place.
    @State private var shown: Bool

    init(open: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.open = open
        self.content = content
        _present = State(initialValue: open)
        _shown = State(initialValue: open)
    }

    var body: some View {
        HStack(spacing: 0) {
            if present {
                HStack(spacing: 0) { content() }
                    // Wider than any panel can be dragged.
                    .offset(x: shown ? 0 : 520)
                    .onAppear { slide(true) }
            }
        }
        .onChange(of: open) { _, on in
            if on, !present { present = true } else { slide(on) }
        }
    }

    private func slide(_ on: Bool) {
        guard shown != on else { return }
        withAnimation(on ? .easeOut(duration: 0.2) : .easeIn(duration: 0.16)) { shown = on } completion: {
            if !shown { present = false }
        }
    }
}

/// The light taps an Apple Pencil Pro gives when something lines up or drops into place.
@MainActor
enum PencilFeel {
    enum Moment { case snapped, dropped }
    private static weak var view: UIView?
    private static var maker: AnyObject?
    private static var last: CFTimeInterval = 0

    /// Without a view it's felt wherever the Pencil is.
    static func tap(_ moment: Moment, in canvas: UIView? = nil, at point: CGPoint? = nil) {
        guard #available(iOS 17.5, *) else { return }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let canvas = canvas ?? window else { return }
        // A fast drag over many pixels would turn into a buzz.
        let now = CACurrentMediaTime()
        guard now - last > 0.05 else { return }
        last = now
        let feel: UICanvasFeedbackGenerator
        if let old = maker as? UICanvasFeedbackGenerator, view === canvas { feel = old }
        else {
            feel = UICanvasFeedbackGenerator(view: canvas)
            maker = feel
            view = canvas
        }
        let at = point ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        switch moment {
        case .snapped: feel.alignmentOccurred(at: at)
        case .dropped: feel.pathCompleted(at: at)
        }
        feel.prepare()
    }
}
