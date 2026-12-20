import SwiftUI

struct ScenePanel: View {
    @ObservedObject var edit: ModelEdit
    @ObservedObject var doc: PaintDocument
    @State private var showingStack = false
    @State private var creating: PrimitiveShape?
    @State private var collapsed: Set<UUID> = []
    @State private var rename: UUID?
    @State private var title = ""
    @State private var deleting: UUID?

    private var items: [SceneItem] { doc.mesh.objects }
    private var selectedMesh: Int? {
        guard edit.mode == .object, edit.selection.count == 1, let i = edit.selection.first,
              items.indices.contains(i), !items[i].group, items[i].liveCurve != true else { return nil }
        return i
    }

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
                Menu {
                    Section("Mesh") {
                        ForEach(PrimitiveShape.allCases) { shape in
                            Button(shape.rawValue) { creating = shape }
                        }
                    }
                    Section("Curve") {
                        Button("Draw curve",systemImage:"scribble") { edit.beginCurve() }
                        Button("Lathe",systemImage:"rotate.3d") { edit.beginCurve(lathe:true) }
                    }
                    Button("Group selection",systemImage:"folder.badge.plus") {
                        let ids = edit.selection
                        edit.sceneChange { $0.group(ids) }
                        edit.selection = [items.count-1]
                    }.disabled(edit.mode != .object || edit.selection.isEmpty)
                } label: {
                    Image(systemName:"plus").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Add to scene")
                 .popover(item:$creating) { shape in PrimitivePanel(edit:edit,shape:shape) }
                Button("Close", systemImage: "xmark") { edit.expandedObjects = false }
                    .labelStyle(.iconOnly).frame(width: 36,height: 40)
            }
            if let i = selectedMesh {
                Button(showingStack ? "Back to objects" : "Modifiers (\(items[i].modifiers?.count ?? 0))") {
                    showingStack.toggle()
                }.frame(minHeight: 44)
            }
            if showingStack, let i = selectedMesh {
                ModifierPanel(edit: edit, doc: doc, index: i).id(items[i].id)
            } else {
                if let i = edit.selectedCurve {
                    HStack {
                        Button("Edit points") { edit.beginCurve(index:i) }
                        Button("Convert to mesh") { edit.convertCurve() }
                    }.frame(minHeight:44)
                }
                if edit.mode == .object && !edit.selection.isEmpty {
                    Menu("Object transforms") {
                        Button("Apply transforms") { edit.performMesh { try edit.objectTransforms(reset: false) } }
                        Button("Reset transforms") { edit.performMesh { try edit.objectTransforms(reset: true) } }
                    }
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
        .alert("Delete this item?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { id in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let i = items.firstIndex(where: { $0.id == id }) {
                    edit.sceneChange { $0.remove(i) }
                    doc.requestFrame()
                }
            }
        } message: { _ in Text("Children and paint materials will be kept.") }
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
                Label(item.name, systemImage: item.group ? "folder" : (item.liveCurve == true ? "scribble" : "cube"))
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
    }
}

struct PrimitivePanel: View {
    @ObservedObject var edit: ModelEdit
    @Environment(\.dismiss) private var dismiss
    let shape: PrimitiveShape
    @State private var size: Float = 1
    @State private var segments = 24
    @State private var height: Float = 1
    @State private var rings = 12
    @State private var tube: Float = 0.28
    @State private var caps = true
    @State private var divisions = 1
    private var depth: Bool { shape == .cube || shape == .cylinder || shape == .cone }
    private var options: ShapeOptions {
        ShapeOptions(height: depth ? height : nil, rings: rings, tube: tube, caps: caps, divisions: divisions)
    }
    private var preview: some View {
        let mesh = shape.mesh(size: size, segments: segments, options: options)
        return Canvas { context, bounds in
            let scale = Float(bounds.height) * 0.6 / max(size,options.height ?? size)
            let points = mesh.vertices.map { v -> CGPoint in
                let p = v.position * scale
                return CGPoint(x: bounds.width/2 + CGFloat(0.8*p.x-0.6*p.z),
                               y: bounds.height/2 + CGFloat(0.3*p.x+0.4*p.z-0.86*p.y))
            }
            var path = Path()
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                path.move(to: points[Int(mesh.indices[i])])
                path.addLine(to: points[Int(mesh.indices[i+1])])
                path.addLine(to: points[Int(mesh.indices[i+2])])
                path.closeSubpath()
            }
            context.stroke(path, with: .color(.orange), lineWidth: 0.55)
        }.frame(height: 140)
    }
    var body: some View {
        VStack(spacing: 16) {
            Text(shape.rawValue).font(.headline)
            HStack {
                Text(shape.round ? "Diameter (m)" : "Size (m)")
                Spacer()
                NumberField(value: $size, range: 0.001...10000, clamp: true, integer: false)
                    .frame(width: 125)
            }
            preview
            if depth {
                HStack {
                    Text("Height (m)")
                    Spacer()
                    NumberField(value: $height, range: 0.001...10000, clamp: true, integer: false).frame(width: 125)
                }
            }
            if shape == .plane { Stepper("Divisions  \(divisions)", value: $divisions, in: 1...64) }
            if shape == .sphere || shape == .torus { Stepper("Rings  \(rings)", value: $rings, in: 3...64) }
            if shape == .torus { HStack { Text("Tube"); Slider(value: $tube, in: 0.02...0.48) } }
            if shape == .cone || shape == .cylinder { Toggle("Caps", isOn: $caps) }
            if shape.round { Stepper("Segments  \(segments)", value: $segments, in: 3...128) }
            Text(edit.doc.mesh.indices.isEmpty ? "Creates the first object at the origin." : "Adds a separate object beside the model with a new paint material.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Add \(shape.rawValue)") {
                edit.addPrimitive(shape, size: size, segments: segments, options: options)
                dismiss()
            }.buttonStyle(.borderedProminent)
        }.padding().frame(width: 300)
    }
}
