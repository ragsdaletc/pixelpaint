import SwiftUI
import UIKit

/// Touches on the reference picture: one finger or the Pencil moves its window, two fingers move and zoom the
/// picture inside it. While picking, a touch picks a color instead.
struct PictureTouches: UIViewRepresentable {
    let picking: Bool
    /// How far the window was dragged since the drag began.
    let move: (CGSize) -> Void
    /// Since the last call: how far two fingers moved, how much they spread, and the point between them.
    let look: (CGSize, CGFloat, CGPoint) -> Void
    /// A move or a zoom is over.
    let ended: () -> Void
    let pick: (CGPoint) -> Void
    let picked: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.owner = self
        context.coordinator.refresh()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: PictureTouches
        private let drag = UIPanGestureRecognizer()
        private let slide = UIPanGestureRecognizer()
        private let pinch = UIPinchGestureRecognizer()
        private let press = UILongPressGestureRecognizer()
        /// Two fingers were down. The one that stays last doesn't start moving the window.
        private var looked = false

        init(_ owner: PictureTouches) { self.owner = owner }

        func attach(to view: UIView) {
            drag.maximumNumberOfTouches = 1
            drag.addTarget(self, action: #selector(dragged(_:)))
            slide.minimumNumberOfTouches = 2
            slide.maximumNumberOfTouches = 2
            slide.addTarget(self, action: #selector(slid(_:)))
            pinch.addTarget(self, action: #selector(pinched(_:)))
            press.minimumPressDuration = 0
            press.addTarget(self, action: #selector(pressed(_:)))
            let all: [UIGestureRecognizer] = [drag, slide, pinch, press]
            for g in all {
                g.delegate = self
                view.addGestureRecognizer(g)
            }
            refresh()
        }

        func refresh() {
            let picking = owner.picking
            if press.isEnabled != picking { press.isEnabled = picking }
            let others: [UIGestureRecognizer] = [drag, slide, pinch]
            for g in others where g.isEnabled == picking { g.isEnabled = !picking }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            let mine: [UIGestureRecognizer] = [drag, slide, pinch]
            return mine.contains(g) && mine.contains(other)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g === drag, drag.numberOfTouches == 0, pinch.numberOfTouches == 0 { looked = false }
            return true
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { g !== drag || !looked }

        @objc private func dragged(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                // The view moves along, so measure in one that doesn't.
                let t = g.translation(in: g.view?.overlaySpace)
                owner.move(CGSize(width: t.x, height: t.y))
            case .ended, .cancelled, .failed: owner.ended()
            default: break
            }
        }

        /// Two fingers take over from one that was already moving the window.
        private func startLooking() {
            looked = true
            if drag.state == .began || drag.state == .changed {
                drag.isEnabled = false
                drag.isEnabled = true
            }
        }

        @objc private func slid(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                if g.state == .began { startLooking() }
                let t = g.translation(in: g.view)
                g.setTranslation(.zero, in: g.view)
                owner.look(CGSize(width: t.x, height: t.y), 1, g.location(in: g.view))
            case .ended, .cancelled, .failed: owner.ended()
            default: break
            }
        }

        @objc private func pinched(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                if g.state == .began { startLooking() }
                let scale = max(0.01, g.scale)
                g.scale = 1
                // Lifting one finger jumps to the other: nothing to zoom around then.
                if g.numberOfTouches >= 2 { owner.look(.zero, scale, g.location(in: g.view)) }
            case .ended, .cancelled, .failed: owner.ended()
            default: break
            }
        }

        @objc private func pressed(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began, .changed: owner.pick(g.location(in: g.view))
            case .ended, .cancelled: owner.picked()
            default: break
            }
        }
    }
}
