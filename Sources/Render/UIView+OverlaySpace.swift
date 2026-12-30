import UIKit

/// SwiftUI's `.global` space is the root hosting view's space. Points that SwiftUI overlays
/// place (the shortcut wheel, floating panels, the layer list's drop check) must be measured
/// in that view, not with `location(in: nil)`: on iPad in landscape that can come back in the
/// screen's fixed portrait space, a quarter turn off.
extension UIView {
    /// The view whose coordinates match SwiftUI's `.global` space (the window's root view).
    var overlaySpace: UIView? { window?.rootViewController?.view ?? window }

    /// A point in this view, in overlay (SwiftUI `.global`) coordinates.
    func overlayPoint(_ p: CGPoint) -> CGPoint {
        guard let space = overlaySpace else { return p }
        return convert(p, to: space)
    }

    /// A point in overlay coordinates, in this view.
    func localPoint(overlay p: CGPoint) -> CGPoint {
        guard let space = overlaySpace else { return p }
        return convert(p, from: space)
    }
}

extension UITouch {
    /// Where the touch is, in overlay (SwiftUI `.global`) coordinates.
    func overlayLocation(from view: UIView) -> CGPoint { view.overlayPoint(location(in: view)) }
}

extension UIGestureRecognizer {
    /// Where the gesture is, in overlay (SwiftUI `.global`) coordinates.
    func overlayLocation() -> CGPoint? {
        guard let v = view else { return nil }
        return v.overlayPoint(location(in: v))
    }
}
