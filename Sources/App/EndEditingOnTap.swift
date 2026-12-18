import SwiftUI
import UIKit

struct EndEditingOnTap: UIViewRepresentable {
    nonisolated static func shouldEndEditing(firstResponderFrame: CGRect?, touch: CGPoint) -> Bool {
        guard let frame = firstResponderFrame else { return false }
        return !frame.contains(touch)
    }

    private static func editor(in view: UIView) -> UIView? {
        if view.isFirstResponder && (view is UITextField || view is UITextView) { return view }
        for child in view.subviews {
            if let found = editor(in: child) { return found }
        }
        return nil
    }

    // endEditing can return true even when there was no active editor.
    static func dismissIfEditing(in window: UIWindow?) -> Bool {
        guard let window, editor(in: window) != nil else { return false }
        return window.endEditing(true)
    }

    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {}

    final class Observer: UIView, UIGestureRecognizerDelegate {
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(dismiss))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window?.addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, let field = EndEditingOnTap.editor(in: window) else { return false }
            return EndEditingOnTap.shouldEndEditing(firstResponderFrame: field.convert(field.bounds, to: window),
                                                    touch: touch.location(in: window))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func dismiss() { window?.endEditing(true) }
    }
}
