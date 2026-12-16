import SwiftUI

/// Layer stack for the active material: rows (drag to reorder), the pinned Base row,
/// action buttons, and the selected layer's settings.
struct LayersPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var renamingID: UUID?
    @State private var pickingNodePreset = false
    /// The row swiped open to show Lock / Duplicate / Delete (one at a time).
    @State private var openRowID: UUID?

    var body: some View {
        let m = doc.activeMaterialObject
        let rows = m.layers.flattened()
        let channel = doc.viewMode.thumbnailChannel
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Text(m.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        swipeRow(row, m, channel)
                    }
                    if rows.isEmpty {
                        Text("No layers. Tap + to add one.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                }
            }

            BaseRow(doc: doc, channel: channel, selected: m.baseSelected)

            Divider()
            HStack(spacing: 22) {
                Button { doc.addLayer() } label: { Image(systemName: "plus") }
                Button { doc.addGroup() } label: { Image(systemName: "folder.badge.plus") }
                Menu {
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

            if m.baseSelected {
                Divider()
                ScrollView {
                    BaseSettings(doc: doc).padding(12)
                }
                .frame(maxHeight: 420)
            } else if let layer = m.activeLayer {
                Divider()
                ScrollView {
                    LayerSettings(doc: doc, layer: layer, editingMask: m.editingMask,
                                  locked: m.layers.isLocked(layer.id))
                        .padding(12)
                }
                .frame(maxHeight: 420)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .onChange(of: rows.map(\.node.id)) { _, _ in openRowID = nil }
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
}

/// Thumbnail square for a row.
private struct ThumbView: View {
    let node: LayerNode
    let channel: Channel
    var badge: LayerThumbnail.NodeBadge = .hidden

    var body: some View {
        let s = CGFloat(LayerThumbnail.size)
        ZStack {
            if node.isGroup {
                Image(systemName: "folder").foregroundStyle(.secondary)
            } else if node.isAdjustment {
                Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
            } else if let fill = node.fillMaterial {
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
    @State private var dropTargeted = false
    @State private var savingPreset = false
    @State private var presetName = ""
    @FocusState private var nameFocused: Bool

    static let height: CGFloat = 46

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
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
            if node.mask != nil {
                Text("M")
                    .font(.caption.bold())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(maskEditing ? Color.accentColor : Color.gray.opacity(0.3),
                                in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(maskEditing ? Color.white : Color.primary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: dropTargeted ? 2 : 0))
        .contentShape(Rectangle())
        .onTapGesture { doc.selectLayer(node.id) }
        .draggable(node.id.uuidString) {
            HStack {
                ThumbView(node: node, channel: channel)
                Text(node.name)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
        .dropDestination(for: String.self) { items, location in
            guard let s = items.first, let id = UUID(uuidString: s) else { return false }
            let pos = DropPosition.from(fraction: location.y / Self.height, targetIsGroup: node.isGroup)
            doc.moveLayer(id, to: node.id, pos)
            return true
        } isTargeted: { dropTargeted = $0 }
        .contextMenu {
            if node.isNodeLayer {
                Button("Edit nodes", systemImage: "point.3.connected.trianglepath.dotted") {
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
                if node.mask == nil {
                    Button("Add mask", systemImage: "circle.lefthalf.filled") {
                        doc.selectLayer(node.id)
                        doc.addMask()
                    }
                } else {
                    Button("Remove mask", systemImage: "circle.slash") {
                        doc.selectLayer(node.id)
                        doc.removeMask()
                    }
                }
                if !node.isGroup && !node.isAdjustment {
                    Button("Outline layer", systemImage: "square.dashed") {
                        doc.selectLayer(node.id)
                        doc.outlineActiveLayer()
                    }
                }
            }
            .disabled(locked)
            Button("Bake quick AO", systemImage: "circle.lefthalf.filled.inverse") {
                doc.selectLayer(node.id)
                doc.bakeQuickAO()
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                doc.deleteLayer(node.id)
            }
            .disabled(locked)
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

    /// The thumbnail; double-tapping a node layer's opens its workspace.
    @ViewBuilder private var thumb: some View {
        if node.isNodeLayer {
            ThumbView(node: node, channel: channel, badge: badge)
                .highPriorityGesture(TapGesture(count: 2).onEnded { doc.openNodeWorkspace(node.id) })
        } else {
            ThumbView(node: node, channel: channel, badge: badge)
        }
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
    let editingMask: Bool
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
            if layer.isNodeLayer, let graph = layer.nodeGraph {
                nodeControls(graph)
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
                Text("The brush hides the adjustment; the eraser brings it back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Everywhere") { doc.setMaskEverywhere(show: true) }
                    Button("Nowhere") { doc.setMaskEverywhere(show: false) }
                }
                .buttonStyle(.bordered)
            } else if !layer.isGroup && !layer.isNodeLayer {
                Toggle("Lock transparent pixels", isOn: Binding(get: { layer.lockAlpha },
                                                                set: { doc.setLayerLockAlpha($0) }))
            }

            if !layer.isFill && !layer.isAdjustment {
                maskControls
            }
        }
    }

    /// "Edit nodes" and the exposed parameters, above opacity.
    private func nodeControls(_ graph: NodeGraph) -> some View {
        let m = doc.activeMaterialObject
        let layerID = layer.id
        let d = doc
        return VStack(alignment: .leading, spacing: 10) {
            Button("Edit nodes", systemImage: "point.3.connected.trianglepath.dotted") {
                d.openNodeWorkspace(layerID)
            }
            .buttonStyle(.bordered)
            ExposedParamsView(graph: graph,
                              layerRows: NodeWorkspaceModel.allRows(m.layers, depth: 0),
                              readable: NodeDependencies.readable(for: layerID, in: m.layers),
                              palettes: d.allPalettes) { e in
                ParamActions(set: { value, record in
                                 d.setExposedParam(layer: layerID, node: e.node, param: e.param, value, live: !record)
                             },
                             commit: { d.endExposedParamDrag() },
                             commitSoon: { d.endExposedParamDragSoon() })
            }
            Divider()
        }
        // A drag with no end event (color wells) must not outlive the settings.
        .onDisappear { d.endExposedParamDrag() }
    }

    @ViewBuilder
    private var maskControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            if layer.mask != nil {
                Toggle("Paint on mask", isOn: Binding(get: { editingMask }, set: { doc.setEditingMask($0) }))
                Text("On the mask, the brush hides and the eraser reveals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Remove mask", role: .destructive) { doc.removeMask() }
            } else {
                Button("Add mask") { doc.addMask() }
            }
        }
    }
}

private struct FillLayerSettings: View {
    @ObservedObject var doc: PaintDocument
    let fill: BrushMaterial

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Fill material").font(.subheadline)
            Text(Channel.allCases.filter { fill.channels.contains($0) }.map(\.label).joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Use the current brush material", systemImage: "paintbrush") { doc.setFillFromBrush() }
            Text("Paint to reveal this material; erase to hide it.")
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
