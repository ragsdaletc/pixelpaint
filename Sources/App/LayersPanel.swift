import SwiftUI
import QuartzCore

/// Layer stack for the active material: rows (press and hold to move, swipe left for
/// actions), the pinned Base row, action buttons, and the selected layer's settings.
struct LayersPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var properties = false
    @State private var renamingID: UUID?
    @State private var smartLibrary = false
    @State private var pickingNodePreset = false
    /// The row swiped open to show Lock / Duplicate / Delete (one at a time).
    @State private var openRowID: UUID?
    /// The row lifted by press-and-hold, if any.
    @State private var lift: LiftState?
    /// The panel in window coordinates (releasing a lifted row outside it cancels).
    @State private var panelFrame: CGRect = .zero

    /// Space opened between rows to show where a lifted row will land.
    private static let slotGap: CGFloat = 14

    /// Where a lifted row will land.
    private struct Slot: Equatable {
        let target: UUID
        let pos: DropPosition
    }

    /// A row being moved by press-and-hold.
    private struct LiftState: Equatable {
        let id: UUID
        /// Finger y minus the row's top when it was lifted.
        let grabOffset: CGFloat
        var viewportY: CGFloat
        var insidePanel: Bool
        /// The group whose middle third is under the finger, and since when.
        var hoverGroup: UUID?
        var hoverStart: CFTimeInterval
        var slot: Slot?
    }

    var body: some View {
        let m = doc.activeMaterialObject
        let rows = m.layers.flattened()
        let channel = doc.viewMode.thumbnailChannel
        VStack(spacing: 0) {
            HStack {
                Button { properties.toggle() } label: {
                    Label(properties ? "Layers" : "Properties",
                          systemImage: properties ? "chevron.left" : "slider.horizontal.3")
                }
                .disabled(!properties && !m.baseSelected && m.activeLayer == nil)
                Spacer()
                Text(properties ? (m.baseSelected ? "Base" : m.activeLayer?.name ?? "") : m.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()

            if properties {
                ScrollView {
                    if m.baseSelected {
                        BaseSettings(doc: doc).padding(12)
                    } else if let layer = m.activeLayer {
                        LayerSettings(doc: doc, layer: layer, locked: m.layers.isLocked(layer.id))
                            .id(layer.id).padding(12)
                    }
                }
            } else {
                let lifted = lift.map { LayerDrop.excluded(rows: Self.dropRows(rows), dragged: $0.id) }
                let boundary = slotBoundary(rows)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            swipeRow(row, m, channel)
                                .opacity(lifted?.contains(i) == true ? 0.3 : 1)
                                .overlay { groupHighlight(row.id) }
                                .offset(y: boundary.map { i >= $0.index ? Self.slotGap : 0 } ?? 0)
                                .animation(.easeOut(duration: 0.18), value: lift?.slot)
                        }
                        if rows.isEmpty {
                            Text("No layers. Tap + to add one.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                    }
                    .overlay(alignment: .topLeading) { slotIndicator(boundary) }
                    .background(
                        LayerLiftHost(panelFrame: panelFrame,
                                      canLift: { liftableRow($0) != nil },
                                      onLift: { beginLift($0) },
                                      onMove: { updateLift($0) },
                                      onDrop: { endLift($0) },
                                      onCancel: { cancelLift() })
                    )
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .top) { liftedRow(rows, m, channel) }

                BaseRow(doc: doc, channel: channel, selected: m.baseSelected)

                Divider()
                HStack(spacing: 22) {
                    Button { doc.addLayer() } label: { Image(systemName: "plus") }
                    Button { doc.addGroup() } label: { Image(systemName: "folder.badge.plus") }
                    Menu {
                        Button("Smart materials…", systemImage: "square.stack.3d.up") { smartLibrary = true }
                        Button("Texture fill layer", systemImage: "photo") {
                            doc.addTextureFill()
                            properties = true
                        }
                        Button("Fill layer (current brush)", systemImage: "drop.halffull") { doc.addFillLayer() }
                        Button("Hue / saturation", systemImage: "paintpalette") { doc.addAdjustment(.hueSaturation) }
                        Button("Levels", systemImage: "chart.bar") { doc.addAdjustment(.levels) }
                        Button("Node layer\u{2026}", systemImage: "point.3.connected.trianglepath.dotted") {
                            pickingNodePreset = true
                        }
                    } label: {
                        Image(systemName: "square.stack.3d.down.right")
                    }
                    Button { doc.duplicateActive() } label: { Image(systemName: "plus.square.on.square") }
                        .disabled(m.activeLayer == nil || m.baseSelected)
                    Button(role: .destructive) { doc.deleteActive() } label: { Image(systemName: "trash") }
                        .disabled(m.activeLayer == nil || m.baseSelected
                                  || m.activeLayerID.map { m.layers.isLocked($0) } == true)
                }
                .padding(.vertical, 10)

            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .background(GeometryReader { g in
            Color.clear
                .onAppear { panelFrame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in panelFrame = f }
        })
        .onChange(of: rows.map(\.node.id)) { _, _ in openRowID = nil }
        .sheet(isPresented: $smartLibrary) { SmartMaterialLibrary(doc: doc) }
        .sheet(isPresented: $pickingNodePreset) {
            NodePresetPicker { preset in doc.addNodeLayer(from: preset) }
        }
    }

    /// A layer row over its swipe actions.
    private func swipeRow(_ row: LayerRowItem, _ m: PaintMaterial, _ channel: Channel) -> some View {
        let id = row.node.id
        let isActive = !m.baseSelected && id == m.activeLayerID
        let d = doc
        return LayerSwipeRow(isOpen: openRowID == id, anyOpen: openRowID != nil,
                             ownLock: row.node.locked,
                             swipeEnabled: renamingID != id,
                             setOpen: { open in openRowID = open ? id : nil },
                             onLock: { d.toggleLock(id) },
                             onDuplicate: { d.duplicateLayer(id) },
                             onDelete: { d.deleteLayer(id) }) {
            LayerRow(doc: d, node: row.node, depth: row.depth, channel: channel,
                     selected: isActive, maskEditing: m.editingMask && isActive,
                     badge: LayerThumbnail.nodeBadge(for: row.node, in: m.layers),
                     locked: m.layers.isLocked(id),
                     renamingID: $renamingID)
        }
    }

    // MARK: - Press-and-hold moves

    /// The list as the drop resolver sees it: every row is `LayerRow.height` tall.
    private static func dropRows(_ rows: [LayerRowItem]) -> [LayerDropRow] {
        rows.enumerated().map { i, r in
            LayerDropRow(id: r.id, isGroup: r.node.isGroup, minY: CGFloat(i) * LayerRow.height,
                         height: LayerRow.height, depth: r.depth)
        }
    }

    /// The row a hold at `p` would lift, or nil if it can't (off the rows, renaming, or
    /// locked, which says so).
    private func liftableRow(_ p: LayerLiftPoint) -> (index: Int, id: UUID)? {
        let m = doc.activeMaterialObject
        let rows = m.layers.flattened()
        let i = Int((p.contentY / LayerRow.height).rounded(.down))
        guard rows.indices.contains(i) else { return nil }
        let id = rows[i].id
        if renamingID == id { return nil }
        if m.layers.isLocked(id) {
            doc.flash(PaintDocument.lockedMessage)
            return nil
        }
        return (i, id)
    }

    /// The hold completed: lift the row under the finger unless it's locked or being renamed.
    private func beginLift(_ p: LayerLiftPoint) -> Bool {
        guard let row = liftableRow(p) else { return false }
        let i = row.index, id = row.id
        if openRowID != nil {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { openRowID = nil }
        }
        let grab = p.contentY - CGFloat(i) * LayerRow.height
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            lift = LiftState(id: id, grabOffset: grab, viewportY: p.viewportY, insidePanel: p.insidePanel,
                             hoverGroup: nil, hoverStart: CACurrentMediaTime(), slot: nil)
        }
        updateLift(p)
        return true
    }

    /// Follows the finger: position, group hover time, and the resolved drop slot.
    private func updateLift(_ p: LayerLiftPoint) {
        guard let old = lift else { return }
        var l = old
        let drs = Self.dropRows(doc.activeMaterialObject.layers.flattened())
        let now = CACurrentMediaTime()
        let g = LayerDrop.hoveredGroup(rows: drs, y: p.contentY, dragged: l.id)
        if g != l.hoverGroup {
            l.hoverGroup = g
            l.hoverStart = now
        }
        let hover = g == nil ? 0 : now - l.hoverStart
        l.viewportY = p.viewportY
        l.insidePanel = p.insidePanel
        l.slot = nil
        if p.insidePanel, let r = LayerDrop.resolve(rows: drs, y: p.contentY, dragged: l.id, hoverOnGroup: hover) {
            l.slot = Slot(target: r.target, pos: r.pos)
        }
        if l != old { lift = l }
    }

    /// Released: one move (one undo step) unless it's outside the panel or changes nothing.
    private func endLift(_ p: LayerLiftPoint) {
        updateLift(p)
        let ended = lift
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { lift = nil }
        guard let l = ended, p.insidePanel, let slot = l.slot else { return }
        let layers = doc.activeMaterialObject.layers
        guard !LayerDrop.isNoOp(layers, moving: l.id, to: slot.target, slot.pos) else { return }
        withAnimation(.easeOut(duration: 0.2)) { doc.moveLayer(l.id, to: slot.target, slot.pos) }
    }

    private func cancelLift() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { lift = nil }
    }

    /// Rows from `index` on shift down to open the slot; `depth` indents the indicator.
    private func slotBoundary(_ rows: [LayerRowItem]) -> (index: Int, depth: Int)? {
        guard let slot = lift?.slot, slot.pos != .inside,
              let t = rows.firstIndex(where: { $0.id == slot.target }) else { return nil }
        if slot.pos == .above { return (t, rows[t].depth) }
        var b = t + 1
        while b < rows.count && rows[b].depth > rows[t].depth { b += 1 }
        return (b, rows[t].depth)
    }

    /// An accent line in the opened slot.
    @ViewBuilder private func slotIndicator(_ boundary: (index: Int, depth: Int)?) -> some View {
        if let b = boundary {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 3)
                .padding(.leading, 40 + CGFloat(b.depth) * 14)
                .padding(.trailing, 10)
                .offset(y: CGFloat(b.index) * LayerRow.height + Self.slotGap / 2 - 1.5)
                .animation(.easeOut(duration: 0.18), value: lift?.slot)
                .allowsHitTesting(false)
        }
    }

    /// A group row about to take the lifted row inside it.
    @ViewBuilder private func groupHighlight(_ id: UUID) -> some View {
        if let slot = lift?.slot, slot.pos == .inside, slot.target == id {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.accentColor.opacity(0.15))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2))
                .allowsHitTesting(false)
        }
    }

    /// The lifted row, scaled up with a shadow, following the finger over the list.
    @ViewBuilder private func liftedRow(_ rows: [LayerRowItem], _ m: PaintMaterial, _ channel: Channel) -> some View {
        if let l = lift, let row = rows.first(where: { $0.id == l.id }) {
            let isActive = !m.baseSelected && row.id == m.activeLayerID
            LayerRow(doc: doc, node: row.node, depth: row.depth, channel: channel,
                     selected: isActive, maskEditing: m.editingMask && isActive,
                     badge: LayerThumbnail.nodeBadge(for: row.node, in: m.layers),
                     locked: false, renamingID: .constant(nil))
                .background(Color(uiColor: .systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                .scaleEffect(1.04)
                .opacity(l.insidePanel ? 1 : 0.6)
                .offset(y: l.viewportY - l.grabOffset)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

enum LayerRowMenu {
    static func maskItems(hasMask: Bool, isGroup: Bool) -> [String] {
        if isGroup { return [] }
        return hasMask ? ["Invert mask", "Remove mask"] : ["Add white mask", "Add black mask"]
    }
}

/// Thumbnail square for a row.
private struct ThumbView: View {
    let node: LayerNode
    let channel: Channel
    var badge: LayerThumbnail.NodeBadge = .hidden
    var mask: PixelImage? = nil

    var body: some View {
        let s = CGFloat(LayerThumbnail.size)
        ZStack {
            if let mask, let img = LayerThumbnail.image(mask, keyPrefix: "mask-\(node.id)") {
                Image(uiImage: img).interpolation(.none).resizable()
            } else if node.isGroup {
                Image(systemName: "folder").foregroundStyle(.secondary)
            } else if node.isAdjustment {
                Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
            } else if let fill = node.fillMaterial, node.sources.isEmpty {
                let c = fill.sourceColor(fill.channels.contains(channel) ? channel : (fill.channels.first ?? channel))
                LayerThumbnail.swatch(SIMD4<Float>(Float(c.x), Float(c.y), Float(c.z), 255) / 255)
            } else {
                Checker()
                if let img = LayerThumbnail.image(for: node, channel: channel) {
                    Image(uiImage: img).interpolation(.none).resizable()
                }
            }
        }
        .frame(width: s, height: s)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.4), lineWidth: 0.5))
        .overlay(alignment: .bottomTrailing) { badgeView }
    }

    @ViewBuilder private var badgeView: some View {
        switch badge {
        case .hidden:
            EmptyView()
        case .node:
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .padding(2)
                .background(Color.accentColor, in: Circle())
                .offset(x: 4, y: 4)
                .accessibilityLabel("Node layer")
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(2)
                .background(Color.orange, in: Circle())
                .offset(x: 4, y: 4)
                .accessibilityLabel("Node layer: an input needs a layer")
        }
    }
}

private struct LayerRow: View {
    @ObservedObject var doc: PaintDocument
    let node: LayerNode
    let depth: Int
    let channel: Channel
    let selected: Bool
    let maskEditing: Bool
    let badge: LayerThumbnail.NodeBadge
    /// Locked itself or by a group it's in.
    let locked: Bool
    @Binding var renamingID: UUID?
    @State private var draft = ""
    @State private var savingSmart = false
    @State private var savingPreset = false
    @State private var pickingMask = false
    @State private var presetName = ""
    @FocusState private var nameFocused: Bool

    static let height: CGFloat = 46

    var body: some View {
        HStack(spacing: 8) {
            Menu { menuItems } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: Self.height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Layer actions")
            Color.clear.frame(width: CGFloat(depth) * 14, height: 1)
            if node.isGroup {
                Button { doc.toggleExpanded(node.id) } label: {
                    Image(systemName: node.isExpanded ? "chevron.down" : "chevron.right")
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
            }
            Button { doc.setLayerVisible(node.id, !node.visible) } label: {
                Image(systemName: node.visible ? "eye" : "eye.slash")
                    .foregroundStyle(node.visible ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            thumb
                .overlay(outline(selected && !maskEditing))
                .onTapGesture { doc.paintLayer(node.id) }
            if let mask = node.resolvedMask {
                ThumbView(node: node, channel: channel, mask: mask)
                    .overlay(outline(maskEditing))
                    .overlay(alignment: .bottomTrailing) {
                        if selected && doc.activeMaterialObject.maskView {
                            Image(systemName: "eye.fill").font(.caption2)
                                .foregroundStyle(.white).padding(2).background(.black, in: Circle())
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if node.procedural != nil {
                            Image(systemName: "sparkles").font(.system(size: 9)).foregroundStyle(.white)
                                .padding(2).background(Color.accentColor, in: Circle()).offset(x: -4, y: -4)
                        }
                    }
                    .accessibilityLabel(node.procedural == nil ? "Mask" : "Procedural mask")
                    .highPriorityGesture(
                        TapGesture(count: 2).onEnded { doc.toggleMaskView(node.id) }
                            .exclusively(before: TapGesture().onEnded { doc.paintMask(node.id) })
                    )
            }
            if renamingID == node.id {
                TextField("Name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit { commitRename() }
                    .onChange(of: nameFocused) { _, focused in if !focused { commitRename() } }
                    .onAppear { draft = node.name; nameFocused = true }
            } else {
                Text(node.name)
                    .lineLimit(1)
                    .foregroundStyle(node.visible ? Color.primary : Color.secondary)
                    .highPriorityGesture(TapGesture(count: 2).onEnded { startRename() })
            }
            Spacer(minLength: 4)
            if node.opacity < 1 {
                Text("\(Int((node.opacity * 100).rounded()))%").font(.caption2).foregroundStyle(.secondary)
            }
            if node.channelBlend.values.contains(where: { !$0.isDefault }) {
                Image(systemName: "circle.lefthalf.striped.horizontal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Custom blending")
            }
            if node.lockAlpha {
                Image(systemName: "checkerboard.rectangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Transparent pixels locked")
            }
            if node.locked {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(Color.primary)
                    .accessibilityLabel("Locked")
            }

        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { doc.selectLayer(node.id) }
        .sheet(isPresented: $pickingMask) {
            NodePresetPicker(maskOnly: true) { preset in
                doc.attachMaskGraph(preset?.maskGraph() ?? .empty(), to: node.id)
                if preset == nil { doc.openNodeWorkspace(node.id) }
            }
        }
        .alert("Save as smart material", isPresented: $savingSmart) {
            TextField("Name", text: $presetName)
            Button("Save") {
                let title = presetName
                let snapshot = ProjectFile.snapshot(doc, preset: node)
                let document = doc
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try SmartMaterial.save(snapshot, named: title)
                        DispatchQueue.main.async { document.flash("Smart material saved.") }
                    } catch {
                        DispatchQueue.main.async { document.flash(error.localizedDescription) }
                    }
                }
            }.disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved on this iPad. Layer inputs outside the selection will be unassigned when applied.")
        }
        .alert("Save as node preset", isPresented: $savingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") {
                if let graph = node.nodeGraph { doc.saveNodePreset(named: presetName, graph: graph) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Presets are kept on this iPad and can be added to any project.")
        }
    }

    /// The row's actions, behind the "…" button (press-and-hold on a row now moves it, so
    /// these no longer live in a long-press context menu).
    @ViewBuilder private var menuItems: some View {
        Button("Save as smart material…", systemImage: "square.stack.3d.up") {
            presetName = node.name
            savingSmart = true
        }
        if node.hasGraph {
            Button(node.procedural == nil ? "Edit nodes" : "Edit mask graph", systemImage: "point.3.connected.trianglepath.dotted") {
                doc.openNodeWorkspace(node.id)
            }
            .disabled(locked)
            Button("Save as node preset\u{2026}", systemImage: "square.and.arrow.down") {
                presetName = node.name
                savingPreset = true
            }
        }
        if node.locked {
            Button("Unlock", systemImage: "lock.open") { doc.toggleLock(node.id) }
        } else {
            Button("Lock", systemImage: "lock") { doc.toggleLock(node.id) }
                .disabled(locked) // locked by its group: unlock the group
        }
        if node.isPaintLayer {
            Toggle("Lock transparent pixels", isOn: Binding(get: { node.lockAlpha }, set: { on in
                doc.selectLayer(node.id)
                doc.setLayerLockAlpha(on)
            }))
            .disabled(locked)
        }
        Button("Rename", systemImage: "pencil") { renamingID = node.id }
            .disabled(locked)
        Button("Duplicate", systemImage: "plus.square.on.square") {
            doc.duplicateLayer(node.id)
        }
        Group {
            if node.isGroup {
                Button("Ungroup", systemImage: "folder.badge.minus") { doc.ungroup(node.id) }
            } else {
                Button("Put in a group", systemImage: "folder") { doc.groupLayer(node.id) }
            }
            if !node.isGroup && !node.isNodeLayer {
                Button(node.procedural == nil ? "Add procedural mask…" : "Replace mask graph…",
                       systemImage: "sparkles") { pickingMask = true }
            }
            ForEach(LayerRowMenu.maskItems(hasMask: node.mask != nil, isGroup: node.isGroup), id: \.self) { title in
                Button(title) {
                    doc.selectLayer(node.id)
                    switch title {
                    case "Add white mask": doc.addMask(white: true)
                    case "Add black mask": doc.addMask(white: false)
                    case "Invert mask": doc.invertMask()
                    case "Remove mask": doc.removeMask()
                    default: break
                    }
                }
            }
        }
        .disabled(locked)
        Button("Delete", systemImage: "trash", role: .destructive) {
            doc.deleteLayer(node.id)
        }
        .disabled(locked)
    }

    /// The thumbnail; double-tapping a node layer's opens its workspace.
    @ViewBuilder private var thumb: some View {
        if node.isNodeLayer {
            ThumbView(node: node, channel: channel, badge: badge)
                .highPriorityGesture(TapGesture(count: 2).onEnded { doc.openNodeWorkspace(node.id) })
        } else {
            ThumbView(node: node, channel: channel, badge: badge)
        }
    }

    private func outline(_ active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3).stroke(active ? Color.accentColor : Color.clear, lineWidth: 2)
    }

    private func startRename() {
        if locked { doc.flash(PaintDocument.lockedMessage) } else { renamingID = node.id }
    }

    private func commitRename() {
        guard renamingID == node.id else { return }
        doc.renameLayer(node.id, draft)
        renamingID = nil
    }
}

/// The material's base values, pinned under the layers. Can't be moved, hidden or deleted.
private struct BaseRow: View {
    @ObservedObject var doc: PaintDocument
    let channel: Channel
    let selected: Bool

    var body: some View {
        let s = CGFloat(LayerThumbnail.size)
        HStack(spacing: 8) {
            Color.clear.frame(width: 14, height: 1)
            Image(systemName: "eye").hidden()
            LayerThumbnail.swatch(doc.activeMaterialObject.fillValue(channel))
                .frame(width: s, height: s)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.4), lineWidth: 0.5))
            Text("Base")
            Spacer()
            Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .frame(height: LayerRow.height)
        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { doc.selectBase() }
        .overlay(alignment: .top) { Divider() }
    }
}

private struct LayerSettings: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    /// Locked itself or by a group it's in: the settings are read-only.
    let locked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if locked { lockedBanner }
            settings.disabled(locked)
        }
    }

    /// Says the layer is locked; the unlock button is only there when the layer itself is
    /// locked (a group's lock is undone on the group).
    private var lockedBanner: some View {
        HStack {
            Label(layer.locked ? "Locked" : "Locked by its group", systemImage: "lock.fill")
                .font(.subheadline)
            Spacer()
            if layer.locked {
                Button("Unlock") { doc.toggleLock(layer.id) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            if layer.procedural != nil {
                Text("Procedural mask").font(.headline)
                Text("Output → Mask controls coverage. Paint black to hide or white to reveal. Clear corrections to follow the graph again.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Paint mask") { doc.paintMask(layer.id) }
                    Button("View mask") { doc.toggleMaskView(layer.id) }
                }.buttonStyle(.bordered)
                Button("Clear painted corrections") { doc.clearMaskCorrections(layer.id) }
                Button("Flatten mask") { doc.flattenMask(layer.id) }
            }
            if let graph = layer.nodeGraph {
                nodeControls(graph, owner: layer)
            } else if layer.isGroup {
                ForEach(layer.parameterLayers) { child in
                    if let graph = child.nodeGraph {
                        DisclosureGroup(child.name) {
                            nodeControls(graph, owner: child)
                                .disabled(doc.activeMaterialObject.layers.isLocked(child.id))
                        }
                    }
                }
            }
            HStack {
                Text("Opacity")
                Spacer()
                Text("\(Int((layer.opacity * 100).rounded()))%").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(layer.opacity) },
                                  set: { doc.setLayerOpacity(Float($0)) }),
                   in: 0...1,
                   onEditingChanged: { editing in if editing { doc.beginLayerPropertyEdit() } })

            if layer.isFill || !layer.sources.isEmpty {
                SourceControls(doc: doc, layer: layer)
            }
            if layer.canMapTexture {
                TextureMappingControls(doc: doc, layer: layer).id(layer.id)
            }
            ChannelChips(doc: doc, layer: layer)
            Text(layer.isAdjustment ? "Tap a channel to choose what this adjusts."
                                    : "Tap a channel to use it; press and hold to set its blend.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let fill = layer.fillMaterial {
                FillLayerSettings(doc: doc, fill: fill)
            } else if let adj = layer.adjustment {
                AdjustmentSettings(doc: doc, adjustment: adj)
                Divider()
                Text("White reveals the adjustment. Black hides it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Everywhere") { doc.setMaskEverywhere(show: true) }
                    Button("Nowhere") { doc.setMaskEverywhere(show: false) }
                }
                .buttonStyle(.bordered)
            }

            if !layer.isGroup && layer.mask != nil {
                Divider()
                Button("Remove mask", role: .destructive) { doc.removeMask() }
            }
        }
    }

    /// "Edit nodes" and the exposed parameters, above opacity.
    private func nodeControls(_ graph: NodeGraph, owner: LayerNode) -> some View {
        let m = doc.activeMaterialObject
        let layerID = owner.id
        let d = doc
        return VStack(alignment: .leading, spacing: 10) {
            Button(owner.procedural == nil ? "Edit nodes" : "Edit mask graph", systemImage: "point.3.connected.trianglepath.dotted") {
                d.openNodeWorkspace(layerID)
            }
            .buttonStyle(.bordered)
            ExposedParamsView(graph: graph,
                              layerRows: NodeWorkspaceModel.allRows(m.layers, depth: 0),
                              readable: NodeDependencies.readable(for: layerID, in: m.layers),
                              palettes: d.allPalettes,
                              activePaletteID: d.activePaletteID) { e in
                ParamActions(set: { value, record in
                                 d.setExposedParam(layer: layerID, path: e.path, node: e.node, param: e.param, value, live: !record)
                             },
                             commit: { d.endExposedParamDrag() },
                             commitSoon: { d.endExposedParamDragSoon() })
            }
            Divider()
        }
        // A drag with no end event (color wells) must not outlive the settings.
        .onDisappear { d.endExposedParamDrag() }
    }

}

private struct FillLayerSettings: View {
    @ObservedObject var doc: PaintDocument
    let fill: BrushMaterial

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Fill material").font(.subheadline)
            Button("Use the current brush material", systemImage: "paintbrush") { doc.setFillFromBrush() }
            Text("White reveals this material. Black hides it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Show everywhere") { doc.setMaskEverywhere(show: true) }
                Button("Hide everywhere") { doc.setMaskEverywhere(show: false) }
            }
            .buttonStyle(.bordered)
        }
    }
}

private struct AdjustmentSettings: View {
    @ObservedObject var doc: PaintDocument
    let adjustment: Adjustment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if adjustment.kind == .hueSaturation {
                row("Hue", \.hue, -180...180, "%.0f°")
                row("Saturation", \.saturation, -1...1, "%.2f")
                row("Lightness", \.lightness, -1...1, "%.2f")
            } else {
                row("Input black", \.inBlack, 0...1, "%.2f")
                row("Input white", \.inWhite, 0...1, "%.2f")
                row("Gamma", \.gamma, 0.1...4, "%.2f")
                row("Output black", \.outBlack, 0...1, "%.2f")
                row("Output white", \.outWhite, 0...1, "%.2f")
            }
            Button("Reset") {
                doc.beginLayerPropertyEdit()
                doc.setAdjustment(Adjustment(kind: adjustment.kind))
            }
        }
    }

    private func row(_ label: String, _ key: WritableKeyPath<Adjustment, Float>,
                     _ range: ClosedRange<Float>, _ format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: format, adjustment[keyPath: key])).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { adjustment[keyPath: key] },
                                  set: { v in
                                      var a = adjustment
                                      a[keyPath: key] = v
                                      doc.setAdjustment(a)
                                  }),
                   in: range,
                   onEditingChanged: { editing in if editing { doc.beginLayerPropertyEdit() } })
        }
    }
}
