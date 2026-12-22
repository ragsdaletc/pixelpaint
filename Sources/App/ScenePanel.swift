import SwiftUI
import UniformTypeIdentifiers

struct ScenePanel: View {
    static let panelWidth: CGFloat = 320
    @ObservedObject var edit: ModelEdit
    @ObservedObject var doc: PaintDocument
    @State private var lifted = Set<Int>()
    @State private var hint:HierarchyHint?
    @State private var proportional = false
    @State private var scrubStart:Float?
    @State private var scrubScene:SceneState?
    @State private var field: DetailField?
    @State private var entry = KeypadEntry(value: 0, integer: false)
    private struct DetailField: Hashable {
        let id: UUID
        let action: MeshAction
        let axis: Int
    }
    @State private var curveDefaults = false
    var paint: () -> Void = {}
    @State private var origin = false
    @State private var lastObject:UUID?
    private var inspected:Int? {
        if let i = edit.propertyObject { return i }
        guard edit.mode != .object else { return nil }
        return items.indices.first { items[$0].id == lastObject && edit.canEdit($0) } ?? items.indices.first(where:edit.canEdit)
    }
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
            for i in items.indices.sorted(by:{ (items[$0].hierarchyRank ?? $0) < (items[$1].hierarchyRank ?? $1) }) where items[i].parent == parent {
                result.append(i)
                if !collapsed.contains(items[i].id) { children(items[i].id) }
            }
        }
        children(nil)
        return result
    }

    var body: some View {
        PropertyDock("model",tabs:[.object,.modifiers,.data,.material]) {
            hierarchy.padding(.horizontal,10)
        } lower: { tab in
            switch tab {
            case .modifiers:
                if let i = selectedMesh {
                    ModifierPanel(edit:edit,doc:doc,index:i,subject:items[i]).id(items[i].id).disabled(edit.busy || edit.drawing != nil)
                } else { Text("Select a mesh in Object mode.").foregroundStyle(.secondary) }
            case .data:
                ObjectDataPanel(doc:doc,edit:edit,index:inspected)
            case .material:
                MaterialProperties(doc:doc,edit:edit,object:inspected,paint:paint)
                    .id(inspected.map { items[$0].id })
                    .disabled(edit.busy || edit.drawing != nil)
            default: ScrollView { details }.disabled(edit.busy || edit.drawing != nil)
            }
        }
        .onChange(of:edit.propertyObject,initial:true) { _,i in
            if let i, items.indices.contains(i) { lastObject = items[i].id }
        }
    }

    private var hierarchy:some View {
        VStack(spacing: 6) {
            HStack {
                Text("Objects").font(.headline)
                Spacer()
                Menu {
                    Section("Mesh") {
                        ForEach(PrimitiveShape.allCases) { shape in
                            Button(shape.rawValue) { edit.addPrimitive(shape, size: 1, segments: 24, options: ShapeOptions(rings: 12)) }
                        }
                    }
                    Section("Curve") {
                        Button("Draw curve",systemImage:"scribble") { edit.beginCurve() }
                        ForEach(CurvePreset.allCases, id: \.self) { preset in
                            Button(preset.rawValue) { edit.beginCurve(preset:preset) }
                        }
                        Button("Curve defaults…",systemImage:"slider.horizontal.3") { curveDefaults = true }
                        Button("Lathe",systemImage:"rotate.3d") { edit.beginCurve(lathe:true) }
                    }
                    Button("Group selection",systemImage:"folder.badge.plus") {
                        let ids = edit.selection
                        edit.sceneChange { $0.group(ids) }
                        edit.selection = [items.count-1]
                    }.disabled(edit.mode != .object || edit.selection.isEmpty)
                } label: {
                    Image(systemName:"plus").frame(width:44,height:44).contentShape(Rectangle())
                }.disabled(edit.mode != .object || edit.busy || edit.drawing != nil).accessibilityLabel("Add to scene")
                Button("Close", systemImage: "xmark") { edit.expandedObjects = false }
                    .labelStyle(.iconOnly).frame(width: 36,height: 40)
            }
            if edit.isolated != nil {
                Button("Exit isolation") { edit.releaseIdle(); edit.isolated = nil; edit.select(nil) }.disabled(edit.busy)
            }
            ScrollView {
                LazyVStack(spacing:2) {
                    ForEach(order.map { items[$0] }) { item in
                        if let i = items.firstIndex(where:{ $0.id == item.id }) {
                            row(i).overlay {
                                if let hint,hint.target == i {
                                    if hint.zone == 0 { RoundedRectangle(cornerRadius:8).stroke(Color.accentColor,lineWidth:2) }
                                    else { Rectangle().fill(Color.accentColor).frame(height:3).frame(maxHeight:.infinity,alignment:hint.zone < 0 ? .top : .bottom) }
                                }
                            }.onDrop(of:[UTType.text],delegate:HierarchyDrop(edit:edit,target:i,lifted:$lifted,hint:$hint))
                        }
                    }
                }
            }.disabled(edit.busy || edit.drawing != nil)
        }
        .sheet(isPresented: $curveDefaults) { CurveDefaultsPanel() }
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
                if items.contains(where: { $0.id == id }) {
                    edit.deleteObject(id)
                    doc.requestFrame()
                }
            }
        } message: { _ in Text("Children and paint materials will be kept.") }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transform").font(.subheadline.bold())
                Spacer()
                if edit.mode == .object && !edit.selection.isEmpty {
                    Menu {
                        Button("Apply transforms") { edit.performMesh { try edit.objectTransforms(reset: false) } }
                        Button("Reset transforms") { edit.performMesh { try edit.objectTransforms(reset: true) } }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Object transforms")
                }
            }
            if edit.mode == .object, edit.selection.count == 1, let i = edit.selection.first,
               items.indices.contains(i) {
                let target = items[i]
                let values = edit.objectDetails(i)
                Text(items[i].name).lineLimit(1).foregroundStyle(.secondary)
                Grid(horizontalSpacing: 5, verticalSpacing: 12) {
                    GridRow {
                        Color.clear.frame(width: 74, height: 1)
                        Text("X").foregroundStyle(.red)
                        Text("Y").foregroundStyle(.green)
                        Text("Z").foregroundStyle(.blue)
                    }.bold()
                    components(items[i].id, .move, "Position", values.position, "m")
                    components(items[i].id, .rotate, "Rotation", values.degrees, "°")
                    components(items[i].id, .scale, "Scale", values.scale, "")
                }.font(.caption.monospacedDigit())
                DisclosureGroup("Axis locks") {
                    ForEach([MeshAction.move,.rotate,.scale],id:\.self) { op in
                        HStack {
                            Text(op.rawValue)
                            Spacer()
                            ForEach(0..<3,id:\.self) { axis in
                                let locked = target.axisLocks?[op.rawValue]?.contains(axis) == true
                                Button {
                                    guard let i = items.firstIndex(where:{ $0.id == target.id }) else { return }
                                    edit.releaseIdle()
                                    var locks = items[i].axisLocks ?? [:]
                                    if locked { locks[op.rawValue]?.remove(axis) }
                                    else { locks[op.rawValue,default:[]].insert(axis) }
                                    doc.changeScene { $0.mesh.objects[i].axisLocks = locks }
                                    edit.retarget()
                                } label: {
                                    Label(["X","Y","Z"][axis],systemImage:locked ? "lock.fill" : "lock.open")
                                        .font(.caption).frame(width:46,height:44)
                                }.foregroundStyle(locked ? Color.orange : Color.secondary)
                            }
                        }
                    }
                }
                Divider().padding(.top, 6)
                if !items[i].group {
                    ObjectDimensions(edit:edit,doc:doc,index:i,objectID:target.id).id(items[i].id)
                    Button("Set origin…") { origin = true }.frame(minHeight:44)
                        .popover(isPresented:$origin) { OriginPanel(edit:edit) }
                }
                DisclosureGroup("Relations") {
                    Menu("Parent · " + (items.first(where:{ $0.id == items[i].parent })?.name ?? "None")) {
                        parentOptions(i)
                    }.frame(minHeight:44)
                }
                DisclosureGroup("Visibility") {
                    Toggle("Selectable in viewport",isOn:Binding(get:{ target.selectionLocked != true },set:{ value in
                        if let k = items.firstIndex(where:{ $0.id == target.id }) { doc.changeScene { $0.mesh.objects[k].selectionLocked = !value } }
                    }))
                    Toggle("Include in export",isOn:Binding(get:{ target.excludeFromExport != true },set:{ value in
                        if let k = items.firstIndex(where:{ $0.id == target.id }) { doc.changeScene { $0.mesh.objects[k].excludeFromExport = !value } }
                    }))

                }
            } else {
                Text("Select one object to view its transforms.").foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func components(_ id: UUID, _ action: MeshAction, _ name: String, _ vector: SIMD3<Float>, _ unit: String) -> some View {
        GridRow {
            HStack(spacing:2) {
                Text(name)
                if action == .scale {
                    Button { proportional.toggle() } label: {
                        Image(systemName:proportional ? "lock.fill" : "lock.open").frame(width:32,height:40)
                    }.accessibilityLabel("Proportional scale")
                }
            }.gridColumnAlignment(.leading)
            ForEach(0..<3, id: \.self) { axis in
                let value: Float = abs(vector[axis]) < 0.0005 ? 0 : vector[axis]
                let key = DetailField(id: id, action: action, axis: axis)
                Button {
                    entry = KeypadEntry(value: vector[axis], integer: false, precise: true)
                    field = key
                } label: {
                    Text(value.formatted(.number.precision(.fractionLength(0...3))) + unit)
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .highPriorityGesture(DragGesture(minimumDistance:5).onChanged { drag in
                    if scrubStart == nil {
                        edit.releaseIdle()
                        scrubStart = vector[axis]
                        scrubScene = SceneState(doc)
                    }
                    let delta = Float(drag.translation.width) * (action == .rotate ? 0.5 : 0.01)
                    let next = (scrubStart ?? value)+delta
                    edit.setDetail(id,action,axis:axis,value:action == .scale ? max(0.001,next) : next,uniform:proportional,interactive:true)
                }.onEnded { _ in
                    if let before = scrubScene, before.mesh.objects != doc.mesh.objects {
                        doc.undo.pushScene(before)
                        doc.refreshUndoState()
                    }
                    scrubScene = nil
                    scrubStart = nil
                })
                .disabled(edit.lockedAxes(action).contains(axis))
                .accessibilityLabel(name + " " + ["X","Y","Z"][axis])
                .popover(isPresented: Binding(get: { field == key }, set: { if !$0 { field = nil } })) {
                    NumberKeypad(entry: $entry, integer: false) {
                        field = nil
                        if !entry.fresh, let number = entry.result(range: nil, clamp: false) {
                            edit.setDetail(id, action, axis: axis, value: number, uniform:proportional)
                        }
                    }.presentationCompactAdaptation(.popover)
                }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let item = items[i]
        let selected = edit.mode == .object ? edit.selection.contains(i) : edit.canEdit(i)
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
                edit.selectHierarchyItem(i)
            } label: {
                Label(item.name, systemImage: item.group ? "folder" : (item.liveCurve == true ? "scribble" : "cube"))
                    .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.disabled(edit.mode != .object || !edit.visible(i) || item.selectionLocked == true)
                .onDrag {
                    guard edit.mode == .object,!edit.busy else { return NSItemProvider() }
                    if !edit.selection.contains(i) { edit.changingSelection { edit.selection = [i] } }
                    lifted = edit.selection
                    return NSItemProvider(object:item.id.uuidString as NSString)
                }
                .simultaneousGesture(TapGesture(count:2).onEnded { edit.focusObject(i) })
            Button {
                edit.toggleVisibility(i)
            } label: {
                Image(systemName: edit.visible(i) ? "eye" : "eye.slash").frame(width: 40,height: 44)
            }.disabled(edit.isolated != nil).accessibilityLabel("Toggle visibility")
            Menu { actions(i, item) } label: {
                Image(systemName: "ellipsis").frame(width: 40,height: 44).contentShape(Rectangle())
            }.disabled(edit.mode != .object)
        }
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(min(4,doc.mesh.ancestors(i).count))*12)
        .background(selected ? (edit.selectionOrder.last == i ? Color.orange.opacity(0.65) : Color.orange.opacity(0.27)) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func parentOptions(_ i:Int) -> some View {
        Button("None") { doc.changeScene { $0.parent(i,to:nil) } }
        ForEach(items.indices.filter { !doc.mesh.branch([i]).contains($0) }.map { items[$0] }) { candidate in
            Button(candidate.name) {
                if let j = items.firstIndex(where:{ $0.id == candidate.id }), items.indices.contains(i) {
                    doc.changeScene { $0.parent(i,to:j) }
                }
            }
        }
    }

    @ViewBuilder private func actions(_ i: Int, _ item: SceneItem) -> some View {
        Button("Rename", systemImage: "pencil") { title = item.name; rename = item.id }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            let old = items.count
            let index = doc.mesh.branch([i]).sorted().firstIndex(of: i) ?? 0
            edit.sceneChange { $0.duplicate(i) }
            if items.indices.contains(old+index) { edit.selection = [old+index] }
        }
        Button("Isolate", systemImage: "scope") { edit.select(nil); edit.isolated = item.id }
        Menu("Parent") { parentOptions(i) }
        Button("Delete", role: .destructive) { deleting = item.id }
    }
}

struct PrimitivePanel: View {
    @ObservedObject var edit: ModelEdit
    let shape: PrimitiveShape
    let id: UUID
    private struct Settings: Equatable {
        var size: Float = 1
        var segments = 24
        var height: Float = 1
        var rings = 12
        var tube: Float = 0.28
        var caps = true
        var divisions = 1
    }
    @State private var settings = Settings()
    private var depth: Bool { shape == .cube || shape == .cylinder || shape == .cone }
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(shape.rawValue).font(.headline)
                Spacer()
                Button { edit.creation = nil } label: {
                    Image(systemName:"xmark").frame(width:44,height:44)
                }.accessibilityLabel("Close object settings")
            }
            HStack {
                Text(shape.round ? "Diameter (m)" : "Size (m)")
                Spacer()
                NumberField(value: $settings.size, range: 0.001...10000, clamp: true, integer: false)
                    .frame(width: 125)
            }
            if depth {
                HStack {
                    Text("Height (m)")
                    Spacer()
                    NumberField(value: $settings.height, range: 0.001...10000, clamp: true, integer: false).frame(width: 125)
                }
            }
            if shape == .plane { Stepper("Divisions  \(settings.divisions)", value: $settings.divisions, in: 1...64) }
            if shape == .sphere || shape == .torus { Stepper("Rings  \(settings.rings)", value: $settings.rings, in: 3...64) }
            if shape == .torus { HStack { Text("Tube"); Slider(value: $settings.tube, in: 0.02...0.48) } }
            if shape == .cone || shape == .cylinder { Toggle("Caps", isOn: $settings.caps) }
            if shape.round { Stepper("Segments  \(settings.segments)", value: $settings.segments, in: 3...128) }
        }
        .padding(.horizontal,16).padding(.bottom,12).frame(width:320)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
        .onChange(of:settings) { _, value in
            let options = ShapeOptions(height: depth ? value.height : nil, rings: value.rings,
                                       tube: value.tube, caps: value.caps, divisions: value.divisions)
            edit.adjustPrimitive(id:id, size:value.size, segments:value.segments, options:options)
        }
    }
}

private struct HierarchyHint {
    var target:Int
    var zone:Int
}

private struct HierarchyDrop:DropDelegate {
    let edit:ModelEdit
    let target:Int
    @Binding var lifted:Set<Int>
    @Binding var hint:HierarchyHint?
    func validateDrop(info:DropInfo)->Bool {
        edit.mode == .object && !edit.busy && !lifted.isEmpty && !edit.doc.mesh.branch(lifted).contains(target)
    }
    func dropUpdated(info:DropInfo)->DropProposal? {
        let y = info.location.y
        hint = HierarchyHint(target:target,zone:y < 12 ? -1 : (y > 32 ? 1 : 0))
        return DropProposal(operation:.move)
    }
    func dropExited(info:DropInfo) { if hint?.target == target { hint = nil } }
    func performDrop(info:DropInfo)->Bool {
        defer { hint = nil; lifted = [] }
        guard validateDrop(info:info) else { return false }
        let zone = hint?.zone ?? 0
        edit.releaseIdle()
        edit.doc.changeScene { $0.mesh.placeObjects(lifted,by:target,zone:zone) }
        edit.retarget()
        return true
    }
}
