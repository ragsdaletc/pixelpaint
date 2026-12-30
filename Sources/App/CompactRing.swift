import SwiftUI
import Combine

/// Opens a wheel from a held finger or a Pencil squeeze. Letting go does nothing: the wheel stays
/// until something on it, or the space around it, is tapped.
final class RingInput {
    /// The system took the hold or squeeze away before it was finished.
    let cancelled = PassthroughSubject<Void,Never>()
    private(set) var pressed = false

    func reset() { pressed = false }

    func hold(_ state: UIGestureRecognizer.State, open: () -> Void) {
        switch state {
        case .began: pressed = true; open()
        case .ended: reset()
        case .cancelled, .failed: cancel()
        default: break
        }
    }

    // Decide once at squeeze-down. Dismissing removes the overlay and resets
    // tracking before squeeze-up, so an unpaired release must never reopen it.
    func beginSqueeze(isOpen: Bool, open: () -> Void, dismiss: () -> Void) {
        reset()
        if isOpen { dismiss(); return }
        pressed = true
        open()
    }

    func cancel() {
        guard pressed else { return }
        reset()
        cancelled.send()
    }

    @available(iOS 17.5, *)
    func squeeze(_ event: UIPencilInteraction.Squeeze, isOpen: Bool, dismiss: () -> Void, open: () -> Void) {
        guard UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        switch event.phase {
        case .began: beginSqueeze(isOpen:isOpen,open:open,dismiss:dismiss)
        case .ended: reset()
        case .cancelled: cancel()
        default: break
        }
    }
}

struct RingButton {
    let title: String
    let icon: String
    var active = false
    var enabled = true
    var submenu = false
    /// Goes back to the ring before.
    var back = false
    let run: () -> Void
}

struct CompactRing: View {
    let input: RingInput
    let layout: RadialLayout
    var offset = CGPoint.zero
    /// Nil is an empty place.
    let items: [RingButton?]
    var modes: [RingButton] = []
    let center: RingButton
    let dismiss: () -> Void
    /// Where the finger or Pencil opened it, if the ring had to move away from an edge.
    var opened: CGPoint? = nil
    /// A submenu takes the ring's place, rather than opening beside it.
    var swaps = true
    /// Each ring grows from where it was asked for: the finger, or the place that was tapped.
    @State private var stage = 0
    @State private var source: CGPoint?
    @State private var highlight: String?

    private var radius: CGFloat { layout.radius + layout.slot/2 + 8 }
    private var inner: RadialLayout {
        RadialLayout(center:layout.center,count:modes.count,bounds:.zero,radius:54,slot:44)
    }
    private var caption: String { highlight ?? center.title }

    // Avoid carrying the previous ring's tool name into a new selection mode.
    private func invoke(_ item: RingButton, at point: CGPoint) {
        highlight = nil
        if swaps && (item.submenu || item.back) {
            source = point
            stage += 1
        }
        item.run()
    }

    /// What the Pencil is hovering over.
    func target(_ point: CGPoint) -> RingButton? {
        let p = RadialLayout.localCenter(windowPoint:point,overlayFrameInWindow:CGRect(origin:offset,size:.zero))
        switch layout.ringHit(p, modeCount: modes.count) {
        case .outer(let i) where items.indices.contains(i): return items[i]
        case .mode(let i) where modes.indices.contains(i): return modes[i]
        default: return nil
        }
    }

    private func button(_ item: RingButton, at point: CGPoint) -> some View {
        let lit = highlight == item.title || item.active
        return Button(action:{ invoke(item, at: point) }) {
            Icon(item.icon)
                .foregroundStyle(lit ? Theme.onAccent : Theme.ink)
                .frame(width:44,height:44)
                .background(lit ? Theme.accent : Color.clear,in:Stepped(.medium))
                .overlay(alignment:.bottomTrailing) {
                    if item.submenu {
                        Icon("right",size:8).foregroundStyle(Theme.accent).padding(2).background(Theme.wheel,in:Stepped(.small))
                    }
                }.contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(!item.enabled).opacity(item.enabled ? 1 : 0.32)
        .accessibilityLabel(item.title).accessibilityAddTraits(item.active ? .isSelected : [])
        .position(inside(point))
    }

    /// A place on the overlay, measured from the ring's own corner.
    private func inside(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - layout.center.x + radius, y: p.y - layout.center.y + radius)
    }

    private var grownFrom: UnitPoint {
        let p = inside(source ?? opened ?? layout.center)
        return UnitPoint(x: p.x / (radius * 2), y: p.y / (radius * 2))
    }

    var body: some View {
        ZStack(alignment:.topLeading) {
            Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { dismiss() }
            ring.frame(width: radius * 2, height: radius * 2)
                .modifier(Arrive(origin: grownFrom, scale: 0.6))
                .id(stage)
                .position(layout.center)
        }
        .onReceive(input.cancelled) { dismiss() }
        .onContinuousHover { phase in
            switch phase {
            case .active(let local):
                highlight = target(CGPoint(x:local.x+offset.x,y:local.y+offset.y))?.title
            case .ended: highlight = nil
            }
        }
        .onDisappear { input.reset() }
    }

    private var ring: some View {
        let middle = CGPoint(x: radius, y: radius)
        return ZStack(alignment:.topLeading) {
            Circle().fill(Theme.wheel.opacity(0.97))
                .overlay(Circle().stroke(Theme.line,lineWidth:2))
                .frame(width:radius*2,height:radius*2).shadow(radius:9,y:4).position(middle)
            if !modes.isEmpty {
                Circle().fill(Theme.panel).frame(width:154,height:154).position(middle)
            }
            ForEach(items.indices,id:\.self) { i in
                if let item = items[i] { button(item,at:layout.slotCenters[i]) }
                else { Rectangle().fill(Theme.line).frame(width:6,height:6).position(inside(layout.slotCenters[i])) }
            }
            ForEach(modes.indices,id:\.self) { i in button(modes[i],at:inner.slotCenters[i]) }
            Button(action:{ invoke(center, at: layout.center) }) {
                VStack(spacing:3) {
                    if highlight == nil {
                        if !center.icon.isEmpty {
                            Icon(center.icon,size:16)
                        }
                    }
                    Text(caption).font(.system(size:12,weight:.semibold))
                        .lineLimit(2).minimumScaleFactor(0.65).multilineTextAlignment(.center)
                }.padding(4).frame(width:modes.isEmpty ? 88 : 60,height:modes.isEmpty ? 88 : 60)
                    .foregroundStyle(Theme.accent).background(Theme.well,in:Circle())
                    .overlay(Circle().stroke(Theme.line)).contentShape(Circle())
            }.buttonStyle(.plain).disabled(!center.enabled).opacity(center.enabled ? 1 : 0.4).accessibilityLabel(center.title).position(middle)
        }
    }
}
