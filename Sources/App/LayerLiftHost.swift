import SwiftUI
import UIKit

/// Where the finger is during a press-and-hold layer move.
struct LayerLiftPoint {
    /// y in the layer list's content (0 = top of the first row); unaffected by scrolling.
    let contentY: CGFloat
    /// y from the visible top of the list.
    let viewportY: CGFloat
    /// The finger is over the layers panel (releasing outside it cancels).
    let insidePanel: Bool
}

/// Sits behind the layer rows and installs a press-and-hold recognizer on the enclosing
/// scroll view (finger or Pencil, `LayerDrop.liftDelay`, at most `LayerDrop.liftSlop` of
/// movement), limited to touches that start on the rows. A sideways swipe or a scroll moves
/// more than the slop first, so neither ever lifts; once lifted, the row swipes and the
/// list's scrolling are blocked until release, and the list auto-scrolls near its edges.
struct LayerLiftHost: UIViewRepresentable {
    /// The whole layers panel in window coordinates (`.zero` = unknown: counts as inside).
    let panelFrame: CGRect
    /// The hold completed here: may it lift? Asked before the recognizer begins, so a refusal
    /// (locked, renaming, off the rows) leaves the touch with the row (e.g. a rename field).
    let canLift: (LayerLiftPoint) -> Bool
    /// The lift starts here (after `canLift` agreed); return false to refuse it anyway.
    let onLift: (LayerLiftPoint) -> Bool
    /// The lifted row moved, or the list scrolled under it (also sent every frame).
    let onMove: (LayerLiftPoint) -> Void
    let onDrop: (LayerLiftPoint) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HostView {
        let v = HostView()
        v.coordinator = context.coordinator
        v.isUserInteractionEnabled = false // touches go to the rows; the recognizer is on the scroll view
        update(context.coordinator)
        return v
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        update(context.coordinator)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: Coordinator) {
        coordinator.detach()
    }

    private func update(_ c: Coordinator) {
        c.panelFrame = panelFrame
        c.canLift = canLift
        c.onLift = onLift
        c.onMove = onMove
        c.onDrop = onDrop
        c.onCancel = onCancel
    }

    final class HostView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let c = coordinator else { return }
            if window == nil {
                c.detach()
            } else {
                c.attach(host: self)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var panelFrame: CGRect = .zero
        var canLift: (LayerLiftPoint) -> Bool = { _ in false }
        var onLift: (LayerLiftPoint) -> Bool = { _ in false }
        var onMove: (LayerLiftPoint) -> Void = { _ in }
        var onDrop: (LayerLiftPoint) -> Void = { _ in }
        var onCancel: () -> Void = {}
        private var recognizer: UILongPressGestureRecognizer?
        private weak var scrollView: UIScrollView?
        private weak var host: UIView?
        private var displayLink: CADisplayLink?
        private var lifted = false

        func attach(host: UIView) {
            self.host = host
            var sv: UIView? = host.superview
            while let s = sv, !(s is UIScrollView) { sv = s.superview }
            guard let scroll = sv as? UIScrollView else { return }
            if scrollView === scroll, recognizer != nil { return }
            detach()
            self.host = host
            let r = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            r.minimumPressDuration = LayerDrop.liftDelay
            r.allowableMovement = LayerDrop.liftSlop
            r.delegate = self
            scroll.addGestureRecognizer(r)
            recognizer = r
            scrollView = scroll
        }

        func detach() {
            finish()
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            recognizer = nil
            scrollView = nil
        }

        /// Only touches that start on the rows.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let host = host else { return false }
            return host.bounds.contains(touch.location(in: host))
        }

        /// The hold finished: refusing here fails the recognizer quietly, without cancelling
        /// the row's own touches the way ending it after `.began` would.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === recognizer else { return true }
            guard let p = point(gestureRecognizer) else { return false }
            return canLift(p)
        }

        private func point(_ r: UIGestureRecognizer) -> LayerLiftPoint? {
            guard let host = host, let scroll = scrollView else { return nil }
            let inScroll = r.location(in: scroll)
            let inHost = r.location(in: host)
            let inside = panelFrame == .zero || panelFrame.contains(host.overlayPoint(r.location(in: host)))
            // Past the list's visible edge counts as at the edge (not at rows out of sight).
            let clamped = LayerDrop.clampedContentY(y: inScroll.y, offset: scroll.contentOffset.y,
                                                    height: scroll.bounds.height)
            return LayerLiftPoint(contentY: inHost.y + (clamped - inScroll.y),
                                  viewportY: inScroll.y - scroll.contentOffset.y,
                                  insidePanel: inside)
        }

        @objc private func handle(_ r: UILongPressGestureRecognizer) {
            switch r.state {
            case .began:
                guard let p = point(r), onLift(p) else {
                    // Refused after all (state changed since canLift): end the hold here.
                    r.isEnabled = false
                    r.isEnabled = true
                    return
                }
                lifted = true
                // Block scrolling while the row is held (it also cancels a pending pan).
                scrollView?.panGestureRecognizer.isEnabled = false
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            case .changed:
                if lifted, let p = point(r) { onMove(p) }
            case .ended:
                if lifted, let p = point(r) { onDrop(p) } else if lifted { onCancel() }
                finish()
            case .cancelled, .failed:
                if lifted { onCancel() }
                finish()
            default:
                break
            }
        }

        /// Auto-scrolls near the list's edges and keeps the drop slot current while the
        /// finger is still (the list moving under it, the group-hover timer).
        @objc private func tick(_ link: CADisplayLink) {
            guard lifted, let r = recognizer, let scroll = scrollView, let p = point(r) else { return }
            let speed = LayerDrop.autoScrollSpeed(viewportY: p.viewportY, viewportHeight: scroll.bounds.height)
            if speed != 0 && p.insidePanel {
                let dt = CGFloat(max(0, link.targetTimestamp - link.timestamp))
                let minY = -scroll.adjustedContentInset.top
                let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height
                                     + scroll.adjustedContentInset.bottom)
                let y = min(maxY, max(minY, scroll.contentOffset.y + speed * dt))
                if y != scroll.contentOffset.y {
                    scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: y)
                }
            }
            if let p2 = point(r) { onMove(p2) }
        }

        private func finish() {
            lifted = false
            displayLink?.invalidate()
            displayLink = nil
            scrollView?.panGestureRecognizer.isEnabled = true
        }
    }
}
