import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Follows the Pencil over the whole window. The canvases only notice it above themselves, so without
/// this a squeeze after using a slider or a panel would go by an old place.
struct PencilWatch: UIViewRepresentable {
    let doc: PaintDocument

    func makeUIView(context: Context) -> Watcher { Watcher(doc) }
    func updateUIView(_ view: Watcher, context: Context) {}

    final class Watcher: UIView, UIGestureRecognizerDelegate {
        private let doc: PaintDocument
        private let hover = UIHoverGestureRecognizer()
        private let touch = PencilTouch()

        init(_ doc: PaintDocument) {
            self.doc = doc
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            hover.addTarget(self, action: #selector(hovered(_:)))
            touch.moved = { [weak self] in self?.note($0.location(in: self)) }
            for g in [hover, touch] as [UIGestureRecognizer] {
                g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
                g.cancelsTouchesInView = false
                g.delaysTouchesEnded = false
                g.delegate = self
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            for g in [hover, touch] as [UIGestureRecognizer] {
                g.view?.removeGestureRecognizer(g)
                window?.addGestureRecognizer(g)
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func hovered(_ g: UIHoverGestureRecognizer) {
            if g.state == .began || g.state == .changed { note(g.location(in: self)) }
        }

        private func note(_ p: CGPoint) {
            guard window != nil else { return }
            doc.lastPencilPoint = overlayPoint(p)
        }
    }
}

/// Watches touches without ever recognizing anything, so it can't get in another gesture's way.
final class PencilTouch: UIGestureRecognizer {
    var moved: (UITouch) -> Void = { _ in }

    private func report(_ touches: Set<UITouch>) {
        if let touch = touches.first { moved(touch) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { report(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { report(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        report(touches)
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
