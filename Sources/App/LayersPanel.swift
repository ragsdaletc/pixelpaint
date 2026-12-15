import SwiftUI

/// Layer stack for the active material: rows, action buttons, and the selected layer's settings.
struct LayersPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var renamingID: UUID?
    @State private var renameText = ""

    var body: some View {
        let m = doc.activeMaterialObject
        let rows = m.layers.flattened()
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
                        LayerRow(doc: doc, node: row.node, depth: row.depth,
                                 selected: row.node.id == m.activeLayerID,
                                 maskEditing: m.editingMask && row.node.id == m.activeLayerID) {
                            renameText = row.node.name
                            renamingID = row.node.id
                        }
                    }
                    if rows.isEmpty {
                        Text("No layers. Tap + to add one.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                }
            }

            Divider()
            HStack(spacing: 20) {
                Button { doc.addLayer() } label: { Image(systemName: "plus") }
                Button { doc.addGroup() } label: { Image(systemName: "folder.badge.plus") }
                Button { doc.duplicateActive() } label: { Image(systemName: "plus.square.on.square") }
                    .disabled(m.activeLayer == nil)
                Button { doc.moveActive(up: true) } label: { Image(systemName: "arrow.up") }
                    .disabled(m.activeLayer == nil)
                Button { doc.moveActive(up: false) } label: { Image(systemName: "arrow.down") }
                    .disabled(m.activeLayer == nil)
                Button(role: .destructive) { doc.deleteActive() } label: { Image(systemName: "trash") }
                    .disabled(m.activeLayer == nil)
            }
            .padding(.vertical, 10)

            if let layer = m.activeLayer {
                Divider()
                LayerSettings(doc: doc, layer: layer, editingMask: m.editingMask)
                    .padding(12)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .alert("Rename layer", isPresented: Binding(get: { renamingID != nil },
                                                    set: { if !$0 { renamingID = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let id = renamingID { doc.renameLayer(id, renameText) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct LayerRow: View {
    @ObservedObject var doc: PaintDocument
    let node: LayerNode
    let depth: Int
    let selected: Bool
    let maskEditing: Bool
    let onRename: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
            if node.isGroup {
                Button { doc.toggleExpanded(node.id) } label: {
                    Image(systemName: node.isExpanded ? "chevron.down" : "chevron.right")
                        .frame(width: 16)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
            Button { doc.setLayerVisible(node.id, !node.visible) } label: {
                Image(systemName: node.visible ? "eye" : "eye.slash")
                    .foregroundStyle(node.visible ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            Image(systemName: node.isGroup ? "folder" : "square.fill")
                .foregroundStyle(.secondary)
            Text(node.name)
                .lineLimit(1)
                .foregroundStyle(node.visible ? Color.primary : Color.secondary)
            Spacer(minLength: 4)
            if node.blend != .normal {
                Text(node.blend.label).font(.caption2).foregroundStyle(.secondary)
            }
            if node.opacity < 1 {
                Text("\(Int((node.opacity * 100).rounded()))%").font(.caption2).foregroundStyle(.secondary)
            }
            if node.lockAlpha {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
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
        .padding(.vertical, 9)
        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { doc.selectLayer(node.id) }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { onRename() }
            Button("Duplicate", systemImage: "plus.square.on.square") {
                doc.selectLayer(node.id)
                doc.duplicateActive()
            }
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
            Button("Delete", systemImage: "trash", role: .destructive) {
                doc.selectLayer(node.id)
                doc.deleteActive()
            }
        }
    }
}

private struct LayerSettings: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    let editingMask: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Opacity")
                Spacer()
                Text("\(Int((layer.opacity * 100).rounded()))%").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(layer.opacity) },
                                  set: { doc.setLayerOpacity(Float($0)) }),
                   in: 0...1,
                   onEditingChanged: { editing in if editing { doc.beginLayerPropertyEdit() } })

            HStack {
                Text("Blend")
                Spacer()
                Picker("Blend", selection: Binding(get: { layer.blend }, set: { doc.setLayerBlend($0) })) {
                    ForEach(BlendMode.allCases) { mode in Text(mode.label).tag(mode) }
                }
                .labelsHidden()
            }

            if !layer.isGroup {
                Toggle("Lock transparent pixels", isOn: Binding(get: { layer.lockAlpha },
                                                                set: { doc.setLayerLockAlpha($0) }))
                ForEach(Channel.allCases) { ch in
                    Toggle(ch.label, isOn: Binding(get: { layer.enabledChannels.contains(ch) },
                                                   set: { doc.setLayerChannel(ch, $0) }))
                }
            }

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
