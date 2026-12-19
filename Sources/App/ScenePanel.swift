import SwiftUI

struct ScenePanel: View {
    @ObservedObject var edit: ModelEdit
    @ObservedObject var doc: PaintDocument
    @State private var collapsed: Set<UUID> = []
    @State private var rename: UUID?
    @State private var title = ""
    @State private var deleting: UUID?

    private var items: [SceneItem] { doc.mesh.objects }
    private var order: [Int] {
        var result: [Int] = []
        func children(_ parent: UUID?) {
            for i in items.indices where items[i].parent == parent {
                result.append(i)
                if !collapsed.contains(items[i].id) { children(items[i].id) }
            }
        }
        children(nil)
        return result
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Objects").font(.headline)
                Spacer()
                Button("Group", systemImage: "folder.badge.plus") {
                    let ids = edit.selection
                    edit.sceneChange { $0.group(ids) }
                    edit.selection = [items.count-1]
                }.disabled(edit.mode != .object || edit.selection.isEmpty)
                Button("Close", systemImage: "xmark") { edit.expandedObjects = false }
                    .labelStyle(.iconOnly).frame(width: 36,height: 40)
            }
            if edit.isolated != nil {
                Button("Exit isolation") { edit.isolated = nil; edit.select(nil) }
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(order, id: \.self) { i in
                        if items.indices.contains(i) { row(i) }
                    }
                }
            }
            Text("Visibility applies in Model. Duplicates share paint until you assign a new material.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(width: 320).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .alert("Rename", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if let i = items.firstIndex(where: { $0.id == rename }), !name.isEmpty {
                    edit.sceneChange { $0.mesh.objects[i].name = name }
                }
            }
        }
        .alert("Delete this item?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let i = items.firstIndex(where: { $0.id == deleting }) {
                    edit.sceneChange { $0.remove(i) }
                    doc.requestFrame()
                }
            }
        } message: { Text("Children and paint materials will be kept.") }
    }

    private func row(_ i: Int) -> some View {
        let item = items[i]
        let selected = edit.mode == .object && edit.selection.contains(i)
        return HStack(spacing: 2) {
            if items.contains(where: { $0.parent == item.id }) {
                Button {
                    if !collapsed.insert(item.id).inserted { collapsed.remove(item.id) }
                } label: {
                    Image(systemName: collapsed.contains(item.id) ? "chevron.right" : "chevron.down")
                        .frame(width: 28,height: 44)
                }
            }
            Button {
                if edit.mode != .object { edit.select(nil); edit.mode = .object }
                edit.select(i)
            } label: {
                Label(item.name, systemImage: item.group ? "folder" : "cube")
                    .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.disabled(!edit.visible(i))
            Button {
                edit.sceneChange { $0.mesh.objects[i].hidden.toggle() }
            } label: {
                Image(systemName: edit.visible(i) ? "eye" : "eye.slash").frame(width: 40,height: 44)
            }.disabled(edit.isolated != nil).accessibilityLabel("Toggle visibility")
            Menu { actions(i, item) } label: {
                Image(systemName: "ellipsis").frame(width: 40,height: 44).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(min(4,doc.mesh.ancestors(i).count))*12)
        .background(selected ? Color.accentColor.opacity(0.45) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func actions(_ i: Int, _ item: SceneItem) -> some View {
        Button("Rename", systemImage: "pencil") { title = item.name; rename = item.id }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            let old = items.count
            let index = doc.mesh.branch([i]).sorted().firstIndex(of: i) ?? 0
            edit.sceneChange { $0.duplicate(i) }
            edit.selection = [old+index]
            doc.requestFrame()
        }
        Button("Isolate", systemImage: "scope") { edit.select(nil); edit.isolated = item.id }
        Menu("Parent") {
            Button("None") { edit.sceneChange { $0.parent(i, to: nil) } }
            ForEach(items.indices.filter { !doc.mesh.branch([i]).contains($0) }, id: \.self) { j in
                Button(items[j].name) { edit.sceneChange { $0.parent(i, to: j) } }
            }
        }
        if !item.group {
            Menu("Assign material") {
                Button("New blank material") {
                    edit.sceneChange { state in
                        let slot = state.newMaterial(item.name)
                        state.assign(i, slot: slot)
                    }
                }
                ForEach(doc.materials.indices, id: \.self) { slot in
                    Button {
                        edit.sceneChange { $0.assign(i, slot: slot) }
                    } label: {
                        if doc.mesh.submeshes.contains(where: { item.indices.contains($0.indexStart) && $0.materialIndex == slot }) {
                            Label(doc.materials[slot].name, systemImage: "checkmark")
                        } else { Text(doc.materials[slot].name) }
                    }
                }
            }
        }
        Button("Delete", role: .destructive) { deleting = item.id }
            .disabled(!item.group && items.filter { !$0.group }.count == 1)
    }
}

struct PrimitivePanel: View {
    @ObservedObject var edit: ModelEdit
    @Environment(\.dismiss) private var dismiss
    @State private var shape = PrimitiveShape.cube
    @State private var size: Float = 1
    @State private var segments = 24
    var body: some View {
        VStack(spacing: 16) {
            Picker("Shape", selection: $shape) {
                ForEach(PrimitiveShape.allCases) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.menu)
            HStack {
                Text("Size (m)")
                Spacer()
                NumberField(value: $size, range: 0.001...10000, clamp: true, integer: false)
                    .frame(width: 125)
            }
            if shape.round { Stepper("Segments  \(segments)", value: $segments, in: 3...128) }
            Text("Adds a separate object beside the model with a new paint material.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Add \(shape.rawValue)") {
                edit.addPrimitive(shape, size: size, segments: segments)
                dismiss()
            }.buttonStyle(.borderedProminent)
        }.padding().frame(width: 300)
    }
}
