import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A layer row that slides left (swipe right-to-left, finger or Pencil) to reveal Lock,
/// Duplicate and Delete. Nothing happens until a button is tapped; tapping any row,
/// scrolling the list or swiping another row closes it.
struct LayerSwipeRow<Content: View>: View {
    /// This row is the open one.
    let isOpen: Bool
    /// Some row in the list is open (tapping a row then only closes it).
    let anyOpen: Bool
    /// The row's own lock (the Lock button reads "Unlock").
    let ownLock: Bool
    /// False while the row's name is being edited: the swipe doesn't begin.
    let swipeEnabled: Bool
    /// `true` opens this row (and closes any other); `false` closes whatever is open.
    let setOpen: (Bool) -> Void
    let onLock: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    /// Horizontal translation of the swipe in progress; nil when not swiping.
    @State private var dragX: CGFloat?
    @State private var dragStartOpen = false

    private var offset: CGFloat {
        if let dx = dragX { return LayerSwipe.offset(dragX: dx, startOpen: dragStartOpen) }
        return isOpen ? -LayerSwipe.revealWidth : 0
    }

    var body: some View {
        let off = offset
        // The buttons sit behind the row, sized from it, so they always match its height.
        content()
            .background(Color(uiColor: .secondarySystemBackground))
            .overlay { closeCatcher }
            .offset(x: off)
            .background(alignment: .trailing) {
                actions
                    .opacity(off < 0 ? 1 : 0)
                    .allowsHitTesting(isOpen && dragX == nil)
            }
            .clipped()
            .background(
                SwipeGestureHost(enabled: swipeEnabled, onBegan: began, onChanged: changed, onEnded: ended,
                                 onScroll: { if anyOpen { close() } })
            )
    }

    /// While a row is open, a tap anywhere on a row closes it instead of acting.
    @ViewBuilder private var closeCatcher: some View {
        if anyOpen {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { close() }
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            actionButton(ownLock ? "Unlock" : "Lock", ownLock ? "lock.open.fill" : "lock.fill", .gray) {
                onLock()
            }
            actionButton("Duplicate", "plus.square.on.square", .blue) { onDuplicate() }
            actionButton("Delete", "trash.fill", .red) { onDelete() }
        }
        .frame(width: LayerSwipe.revealWidth)
    }

    private func actionButton(_ title: String, _ icon: String, _ tint: Color,
                              _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            close()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.caption2)
            }
            .foregroundStyle(.white)
            .frame(width: LayerSwipe.buttonWidth)
            .frame(maxHeight: .infinity)
            .background(tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func close() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { setOpen(false) }
    }

    private func began() {
        dragStartOpen = isOpen
        if anyOpen && !isOpen { close() } // opening another row closes the open one
        dragX = 0
    }

    private func changed(_ dx: CGFloat) {
        if dragX == nil { began() }
        dragX = dx
    }

    private func ended(_ dx: CGFloat, _ velocityX: CGFloat) {
        let target = LayerSwipe.settle(offset: LayerSwipe.offset(dragX: dx, startOpen: dragStartOpen),
                                       velocityX: velocityX)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            dragX = nil
            setOpen(target < 0)
        }
    }
}

// MARK: - UIKit gesture host

/// Sits behind a row and installs a `HorizontalSwipeRecognizer` on the enclosing scroll
/// view, limited to touches that start on the row. The scroll view's pan waits for it to
/// fail (delegate `shouldBeRequiredToFailBy`), and it fails as soon as a movement isn't clearly sideways, so vertical drags
/// (even slow ones) stay scrolls. It also reports when the list starts scrolling.
private struct SwipeGestureHost: UIViewRepresentable {
    let enabled: Bool
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onScroll: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HostView {
        let v = HostView()
        v.coordinator = context.coordinator
        v.isUserInteractionEnabled = false // touches go to the row; the recognizer is on the scroll view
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
        c.enabled = enabled
        c.onBegan = onBegan
        c.onChanged = onChanged
        c.onEnded = onEnded
        c.onScroll = onScroll
    }

    final class HostView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let c = coordinator else { return }
            if window == nil {
                c.detach()
            } else {
                c.attach(row: self)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true
        var onBegan: () -> Void = {}
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        var onScroll: () -> Void = {}
        private var recognizer: HorizontalSwipeRecognizer?
        private weak var scrollView: UIScrollView?

        func attach(row: UIView) {
            var sv: UIView? = row.superview
            while let s = sv, !(s is UIScrollView) { sv = s.superview }
            guard let scroll = sv as? UIScrollView else { return }
            if scrollView === scroll, recognizer != nil { recognizer?.row = row; return }
            detach()
            let r = HorizontalSwipeRecognizer(target: self, action: #selector(handle(_:)))
            r.row = row
            scroll.addGestureRecognizer(r)
            r.delegate = self
            scroll.panGestureRecognizer.addTarget(self, action: #selector(scrolled(_:)))
            recognizer = r
            scrollView = scroll
        }

        func detach() {
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(scrolled(_:)))
            recognizer = nil
            scrollView = nil
        }

        @objc private func handle(_ r: HorizontalSwipeRecognizer) {
            switch r.state {
            case .began:
                onBegan()
                onChanged(r.translationX)
            case .changed:
                onChanged(r.translationX)
            case .ended:
                onEnded(r.translationX, r.velocityX)
            case .cancelled:
                onEnded(r.translationX, 0)
            default:
                break
            }
        }

        /// No swipe while the row's name is being edited.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            enabled
        }

        /// The list's scroll pan waits for the swipe to fail (it fails fast on any
        /// non-sideways movement), so the two never both run.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        @objc private func scrolled(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began { onScroll() }
        }
    }
}

/// One-touch recognizer that begins only when the movement is a horizontal swipe
/// (`LayerSwipe.isHorizontalSwipe`) and fails once it's clearly not one, or when the touch
/// starts off its row, or after a still hold (left to the press-and-hold gesture).
final class HorizontalSwipeRecognizer: UIGestureRecognizer {
    /// The row view: touches that begin outside it are ignored.
    weak var row: UIView?
    private(set) var translationX: CGFloat = 0
    private(set) var velocityX: CGFloat = 0
    private var start: CGPoint = .zero
    private var startTime: TimeInterval = 0
    /// Recent x positions for the release velocity (trimmed to `LayerSwipe.velocityWindow`).
    private var samples: [LayerSwipe.Sample] = []
    private var touch: UITouch?

    /// A still hold longer than this belongs to press-and-hold, not to a swipe.
    static let holdLimit: TimeInterval = 0.35
    /// Movement past which an undecided touch is judged not to be a swipe.
    static let decideDistance: CGFloat = 12

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touch != nil {
            for t in touches { ignore(t, for: event) } // one touch only
            return
        }
        guard let t = touches.first, let row = row, let view = view else {
            state = .failed
            return
        }
        guard row.bounds.contains(t.location(in: row)) else {
            state = .failed
            return
        }
        touch = t
        start = t.location(in: view)
        startTime = t.timestamp
        samples = [LayerSwipe.Sample(time: t.timestamp, x: start.x)]
        translationX = 0
        velocityX = 0
    }

    private func record(_ x: CGFloat, at time: TimeInterval) {
        samples.append(LayerSwipe.Sample(time: time, x: x))
        // Keep one sample older than the window so the average spans all of it.
        while samples.count > 2 && time - samples[1].time > LayerSwipe.velocityWindow {
            samples.removeFirst()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t), let view = view else { return }
        let p = t.location(in: view)
        let tr = CGSize(width: p.x - start.x, height: p.y - start.y)
        record(p.x, at: t.timestamp)
        translationX = tr.width
        switch state {
        case .possible:
            if t.timestamp - startTime > Self.holdLimit {
                state = .failed
            } else if LayerSwipe.isHorizontalSwipe(translation: tr) {
                state = .began
            } else if hypot(tr.width, tr.height) > Self.decideDistance {
                state = .failed
            }
        case .began, .changed:
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        if let view = view {
            let x = t.location(in: view).x
            translationX = x - start.x
            record(x, at: t.timestamp)
        }
        // Averaged over the last moments; a lift after a pause carries no flick.
        velocityX = LayerSwipe.releaseVelocity(samples)
        state = (state == .began || state == .changed) ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        state = (state == .began || state == .changed) ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        touch = nil
        samples = []
        translationX = 0
        velocityX = 0
    }
}
