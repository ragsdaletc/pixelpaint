import QuartzCore
import SwiftUI

/// The objects of the scene in Model. Works like the layer list: swipe a row left for its actions, hold one to move it.
struct ObjectList<Row: View>: View {
    @ObservedObject var edit: ModelEdit
    @Bindable var doc: PaintDocument
    let duplicate: (Int) -> Void
    let delete: (UUID) -> Void
    @ViewBuilder let row: (Int) -> Row
    /// The row swiped open, one at a time.
    @State private var openRow: UUID?
    @State private var lift: Lift?
    @State private var frame = CGRect.zero

    /// Where the lifted row lands.
    private struct Slot: Equatable {
        let target: UUID
        let pos: DropPosition
    }

    private struct Lift: Equatable {
        let id: UUID
        /// Everything that moves: the row, or the whole selection when the row is part of it.
        let ids: Set<UUID>
        /// Finger y minus the row's top when it was lifted.
        let grab: CGFloat
        var y: CGFloat
        var inside: Bool
        /// The object whose middle is under the finger, and since when.
        var over: UUID?
        var since: CFTimeInterval
        var slot: Slot?
    }

    private var height: CGFloat { 46 }
    private var items: [SceneItem] { doc.mesh.objects }
    private var order: [Int] { doc.mesh.hierarchyOrder(collapsed: doc.collapsedObjects) }

    private func indices(_ ids: Set<UUID>) -> Set<Int> { Set(items.indices.filter { ids.contains(items[$0].id) }) }

    var body: some View {
        let _ = doc.changes
        let moving = lift.map { doc.mesh.branch(indices($0.ids)) } ?? []
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(order.map { items[$0] }) { item in
                    if let i = items.firstIndex(where: { $0.id == item.id }) {
                        swipeRow(item)
                            .opacity(moving.contains(i) ? 0.3 : 1)
                            .overlay { mark(item.id) }
                    }
                }
            }
            .background(LayerLiftHost(panelFrame: frame, canLift: { liftable($0) != nil }, onLift: { begin($0) },
                                      onMove: { update($0) }, onDrop: { drop($0) }, onCancel: { cancel() }))
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .top) { lifted }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { frame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in frame = f }
        })
        .onChange(of: items.map(\.id)) { _, _ in openRow = nil }
    }

    // SwiftUI can retain a swipe row while a deletion or reorder is animating.
    // Resolve its identity when content or actions run, never when they are captured.
    func swipeRow(_ item: SceneItem) -> LayerSwipeRow<Row?> {
        LayerSwipeRow(isOpen: openRow == item.id, anyOpen: openRow != nil, ownLock: item.selectionLocked == true,
                      swipeEnabled: edit.mode == .object, setOpen: { openRow = $0 ? item.id : nil },
                      onLock: { lock(item.id) }, onDuplicate: {
                          if let i = items.firstIndex(where: { $0.id == item.id }) { duplicate(i) }
                      }, onDelete: { delete(item.id) }) {
            if let i = items.firstIndex(where: { $0.id == item.id }) { row(i) }
        }
    }

    /// A locked object can't be picked, here or on the model.
    private func lock(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        edit.releaseIdle()
        let locked = items[i].selectionLocked == true
        doc.changeScene { $0.mesh.objects[i].selectionLocked = !locked }
        edit.retarget()
    }

    // MARK: Hold to move

    /// The rows it can land on. Any object can hold others.
    private func rows(without ids: Set<UUID>) -> [LayerDropRow] {
        let moving = doc.mesh.branch(indices(ids))
        return order.enumerated().filter { !moving.contains($0.element) }.map { k, i in
            LayerDropRow(id: items[i].id, isGroup: true, minY: CGFloat(k) * height, height: height,
                         depth: doc.mesh.ancestors(i).count)
        }
    }

    private func liftable(_ p: LayerLiftPoint) -> (row: Int, index: Int)? {
        let shown = order
        let k = Int((p.contentY / height).rounded(.down))
        guard shown.indices.contains(k) else { return nil }
        if let reason = Self.refusal(edit, items[shown[k]]) {
            doc.flash(reason)
            return nil
        }
        return (k, shown[k])
    }

    /// Why a row can't be picked up now, or nil when it can.
    static func refusal(_ edit: ModelEdit, _ item: SceneItem) -> String? {
        if edit.drawing != nil { return "Finish the curve before moving objects in the list." }
        if edit.busy { return "Finish or cancel the current change before moving objects in the list." }
        if edit.mode != .object { return "Switch to Object mode to move objects in the list." }
        if item.selectionLocked == true { return "This object is locked. Unlock it to move it." }
        return nil
    }

    private func begin(_ p: LayerLiftPoint) -> Bool {
        guard let hit = liftable(p) else { return false }
        openRow = nil
        if !edit.selection.contains(hit.index) { edit.changingSelection { edit.selection = [hit.index] } }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            lift = Lift(id: items[hit.index].id, ids: Set(edit.selection.map { items[$0].id }),
                        grab: p.contentY - CGFloat(hit.row) * height, y: p.viewportY, inside: p.insidePanel,
                        over: nil, since: CACurrentMediaTime(), slot: nil)
        }
        update(p)
        return true
    }

    private func update(_ p: LayerLiftPoint) {
        guard let old = lift else { return }
        var next = old
        let targets = rows(without: old.ids)
        let now = CACurrentMediaTime()
        let over = LayerDrop.hoveredGroup(rows: targets, y: p.contentY, dragged: old.id, into: .objects)
        if over != next.over {
            next.over = over
            next.since = now
        }
        next.y = p.viewportY
        next.inside = p.insidePanel
        next.slot = nil
        if p.insidePanel, let r = LayerDrop.resolve(rows: targets, y: p.contentY, dragged: old.id,
                                                    hoverOnGroup: over == nil ? 0 : now - next.since, into: .objects) {
            next.slot = Slot(target: r.target, pos: r.pos)
        }
        if next != old { lift = next }
    }

    private func drop(_ p: LayerLiftPoint) {
        update(p)
        let ended = lift
        cancel()
        guard let l = ended, p.insidePanel, let slot = l.slot,
              let target = items.firstIndex(where: { $0.id == slot.target }) else { return }
        let moving = indices(l.ids)
        let zone = slot.pos == .inside ? 0 : (slot.pos == .above ? -1 : 1)
        var next = doc.mesh
        next.placeObjects(moving, by: target, zone: zone)
        // Back where it was: no undo step.
        guard next.objects.map(\.parent) != items.map(\.parent) ||
                next.hierarchyOrder(collapsed: []) != doc.mesh.hierarchyOrder(collapsed: []) else { return }
        edit.releaseIdle()
        doc.changeScene { $0.mesh.placeObjects(moving, by: target, zone: zone) }
        edit.retarget()
    }

    private func cancel() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { lift = nil }
    }

    /// Shows where the lifted row will land.
    @ViewBuilder private func mark(_ id: UUID) -> some View {
        if let slot = lift?.slot, slot.target == id {
            if slot.pos == .inside {
                Stepped(.small).strokeBorder(Theme.accent, lineWidth: 2).allowsHitTesting(false)
            } else {
                Theme.accent.frame(height: 3)
                    .frame(maxHeight: .infinity, alignment: slot.pos == .above ? .top : .bottom)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var lifted: some View {
        if let l = lift, let i = items.firstIndex(where: { $0.id == l.id }) {
            row(i)
                .overlay(alignment: .topTrailing) {
                    if l.ids.count > 1 {
                        Text("\(l.ids.count)").font(.note.bold()).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent, in: Stepped(.small))
                    }
                }
                .background(Theme.well, in: Stepped(.small))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                .scaleEffect(1.04)
                .opacity(l.inside ? 1 : 0.6)
                .offset(y: l.y - l.grab)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}
