import SwiftUI
import Combine

// A hold starts in UIKit before SwiftUI mounts the overlay. Keep following the
// original recognizer until it releases, even when the ring moves away from an edge.
final class RingInput {
    enum Event { case move(CGPoint), finish(CGPoint?), cancel }
    let events = PassthroughSubject<Event,Never>()
    private(set) var start: CGPoint?
    private(set) var squeezing = false
    func begin(_ p: CGPoint, pencil: Bool = false) {
        start = p
        squeezing = pencil
    }
    func reset() { start = nil; squeezing = false }
    func send(_ event: Event) {
        guard start != nil else { return }
        events.send(event)
        if case .move = event { return }
        reset()
    }
    func hold(_ state: UIGestureRecognizer.State, point: CGPoint, open: () -> Void) {
        switch state {
        case .began: begin(point); open()
        case .changed: send(.move(point))
        case .ended: send(.finish(point))
        case .cancelled, .failed: send(.cancel)
        default: break
        }
    }

    // Decide once at squeeze-down. Dismissing removes the overlay and resets
    // tracking before squeeze-up, so an unpaired release must never reopen it.
    func beginSqueeze(at point: CGPoint, isOpen: Bool, open: (CGPoint) -> Void, dismiss: () -> Void) {
        reset()
        if isOpen { dismiss(); return }
        begin(point,pencil:true)
        open(point)
    }

    func endSqueeze(at point: CGPoint?) {
        if squeezing { send(.finish(point)) }
    }

    @available(iOS 17.5, *)
    func squeeze(_ event: UIPencilInteraction.Squeeze, location: CGPoint?, fallback: CGPoint,
                 isOpen: Bool, dismiss: () -> Void, open:(CGPoint)->Void) {
        guard UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        switch event.phase {
        case .began: beginSqueeze(at:location ?? fallback,isOpen:isOpen,open:open,dismiss:dismiss)
        case .ended: endSqueeze(at:location)
        case .cancelled: send(.cancel)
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
    @State private var hover: CGPoint?

    private var radius: CGFloat { layout.radius + layout.slot/2 + 8 }
    private var inner: RadialLayout {
        RadialLayout(center:layout.center,count:modes.count,bounds:.zero,radius:54,slot:44)
    }
    private var caption: String { highlight ?? center.title }

    // Avoid carrying the previous ring's tool name into a new selection mode.
    private func invoke(_ item: RingButton, at point: CGPoint) {
        highlight = nil
        hover = nil
        if swaps && (item.submenu || item.back) {
            source = point
            stage += 1
        }
        item.run()
    }

    func target(_ point: CGPoint) -> RingButton? { spot(point)?.item }

    private func spot(_ point: CGPoint) -> (item: RingButton, at: CGPoint)? {
        let p = RadialLayout.localCenter(windowPoint:point,overlayFrameInWindow:CGRect(origin:offset,size:.zero))
        switch layout.ringHit(p, modeCount: modes.count) {
        case .outer(let i) where items.indices.contains(i): return items[i].map { ($0, layout.slotCenters[i]) }
        case .mode(let i) where modes.indices.contains(i): return (modes[i], inner.slotCenters[i])
        default: return nil
        }
    }

    private func track(_ event: RingInput.Event) {
        switch event {
        case .cancel: dismiss()
        case .move(let p):
            guard let start = input.start, hypot(p.x-start.x,p.y-start.y) > 12 else {
                highlight = nil
                return
            }
            highlight = target(p)?.title
        case .finish(let point):
            defer { highlight = nil; hover = nil }
            guard let p = point ?? hover, let start = input.start,
                  hypot(p.x-start.x,p.y-start.y) > 12,
                  let choice = spot(p), choice.item.enabled else { return }
            invoke(choice.item, at: choice.at)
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
        .onReceive(input.events) { track($0) }
        .onContinuousHover { phase in
            switch phase {
            case .active(let local):
                let p = CGPoint(x:local.x+offset.x,y:local.y+offset.y)
                if input.squeezing { hover = p; track(.move(p)) }
                else { highlight = target(p)?.title }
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
