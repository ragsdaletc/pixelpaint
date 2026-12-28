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
    var dimmed = false
    var submenu = false
    let run: () -> Void
}

struct CompactRing: View {
    let input: RingInput
    let layout: RadialLayout
    var offset = CGPoint.zero
    /// Nil is an empty place.
    let items: [RingButton?]
    var modes: [RingButton] = []
    var centerColor: Color?
    let center: RingButton
    let dismiss: () -> Void
    @State private var highlight: String?
    @State private var hover: CGPoint?

    private var radius: CGFloat { layout.radius + layout.slot/2 + 8 }
    private var inner: RadialLayout {
        RadialLayout(center:layout.center,count:modes.count,bounds:.zero,radius:54,slot:44)
    }
    private var caption: String { highlight ?? center.title }

    // Avoid carrying the previous ring's tool name into a new selection mode.
    private func invoke(_ item: RingButton) {
        highlight = nil
        hover = nil
        item.run()
    }

    func target(_ point: CGPoint) -> RingButton? {
        let p = RadialLayout.localCenter(windowPoint:point,overlayFrameInWindow:CGRect(origin:offset,size:.zero))
        switch layout.ringHit(p, modeCount: modes.count) {
        case .outer(let i) where items.indices.contains(i): return items[i]
        case .mode(let i) where modes.indices.contains(i): return modes[i]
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
                  let choice = target(p), choice.enabled else { return }
            choice.run()
        }
    }

    private func button(_ item: RingButton, at point: CGPoint) -> some View {
        let lit = highlight == item.title || item.active
        return Button(action:{ invoke(item) }) {
            Image(systemName:item.icon)
                .font(.system(size:20,weight:.medium))
                .foregroundStyle(lit ? Color.black : Color.white)
                .frame(width:44,height:44)
                .background(lit ? Color.orange : Color.clear,in:Circle())
                .overlay(alignment:.bottomTrailing) {
                    if item.submenu {
                        Image(systemName:"chevron.right").font(.system(size:9,weight:.bold))
                            .foregroundStyle(.orange).padding(3).background(.black,in:Circle())
                    }
                }.contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(!item.enabled).opacity(item.enabled && !item.dimmed ? 1 : 0.32)
        .accessibilityLabel(item.title).accessibilityAddTraits(item.active ? .isSelected : [])
        .position(point)
    }

    var body: some View {
        ZStack(alignment:.topLeading) {
            Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { dismiss() }
            Circle().fill(Color(white:0.09).opacity(0.96))
                .overlay(Circle().stroke(.white.opacity(0.25)))
                .frame(width:radius*2,height:radius*2).shadow(radius:9,y:4).position(layout.center)
            if !modes.isEmpty {
                Circle().fill(.white.opacity(0.10)).frame(width:154,height:154).position(layout.center)
            }
            ForEach(items.indices,id:\.self) { i in
                if let item = items[i] { button(item,at:layout.slotCenters[i]) }
                else { Circle().fill(.white.opacity(0.12)).frame(width:6,height:6).position(layout.slotCenters[i]) }
            }
            ForEach(modes.indices,id:\.self) { i in button(modes[i],at:inner.slotCenters[i]) }
            Button(action:{ invoke(center) }) {
                VStack(spacing:3) {
                    if highlight == nil {
                        if let color = centerColor {
                            Circle().fill(color).overlay(Circle().stroke(.white.opacity(0.6))).frame(width:36,height:36)
                        } else if !center.icon.isEmpty {
                            Image(systemName:center.icon).font(.system(size:15))
                        }
                    }
                    Text(caption).font(.system(size:12,weight:.semibold))
                        .lineLimit(2).minimumScaleFactor(0.65).multilineTextAlignment(.center)
                }.padding(4).frame(width:modes.isEmpty ? 88 : 60,height:modes.isEmpty ? 88 : 60)
                    .foregroundStyle(.orange).background(Color(white:0.14),in:Circle())
                    .overlay(Circle().stroke(.white.opacity(0.18))).contentShape(Circle())
            }.buttonStyle(.plain).disabled(!center.enabled).opacity(center.enabled ? 1 : 0.4).accessibilityLabel(center.title).position(layout.center)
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
}
