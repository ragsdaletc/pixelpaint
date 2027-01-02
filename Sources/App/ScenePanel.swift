import SwiftUI

struct ScenePanel: View {
    static let panelWidth: CGFloat = 320
    @ObservedObject var edit: ModelEdit
    @Bindable var doc: PaintDocument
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
    @State private var rename: UUID?
    @State private var title = ""
    @State private var deleting: UUID?

    private var items: [SceneItem] { doc.mesh.objects }
    private var selectedMesh: Int? {
        guard edit.mode == .object, edit.selection.count == 1, let i = edit.selection.first,
              items.indices.contains(i), !items[i].group else { return nil }
        return i
    }

    var body: some View {
        let _ = doc.changes
        PropertyDock("model",tabs:[.object,.modifiers,.data,.material],doc:doc,object:inspected,paint:paint) {
            hierarchy.padding(.horizontal,10)
        } lower: { tab in
            switch tab {
            case .modifiers:
                if let i = selectedMesh {
                    ModifierPanel(edit:edit,doc:doc,index:i,subject:items[i]).id(items[i].id).disabled(edit.busy || edit.drawing != nil)
                } else { Text("Select a mesh or curve in Object mode.").foregroundStyle(Theme.dim) }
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
                Text("Objects").font(.panelTitle)
                Spacer()
                Menu {
                    Section("Mesh") {
                        ForEach(PrimitiveShape.allCases) { shape in
                            Button(shape.rawValue) { edit.addPrimitive(shape, size: 1, segments: 24, options: ShapeOptions(rings: 12)) }
                        }
                    }
                    Section("Curve") {
                        Button("Draw curve",icon:"curve") { edit.beginCurve() }
                        ForEach(CurvePreset.allCases, id: \.self) { preset in
                            Button(preset.rawValue) { edit.beginCurve(preset:preset) }
                        }
                        Button("Curve defaults…",icon:"sliders") { curveDefaults = true }
                        Button("Lathe",icon:"lathe") { edit.beginCurve(lathe:true) }
                    }
                    Button("Group selection",icon:"foldernew") {
                        let ids = edit.selection
                        edit.sceneChange { $0.group(ids) }
                        edit.selection = [items.count-1]
                    }.disabled(edit.mode != .object || edit.selection.isEmpty)
                } label: {
                    Icon("plus").foregroundStyle(Theme.accent).frame(width:44,height:44).contentShape(Rectangle())
                }.disabled(edit.mode != .object || edit.busy || edit.drawing != nil).accessibilityLabel("Add to scene")
                Button { edit.expandedObjects = false } label: {
                    Icon("close").foregroundStyle(Theme.dim).frame(width: 44,height: 44)
                }.accessibilityLabel("Close panels")
            }
            if edit.isolated != nil {
                Button("Exit isolation") { edit.endIsolation() }.disabled(edit.busy)
            }
            ObjectList(edit:edit,doc:doc,duplicate:duplicate,delete:{ deleting = $0 }) { row($0) }
                .disabled(edit.busy || edit.drawing != nil)
        }
        .sheet(isPresented: $curveDefaults) { CurveDefaultsPanel(unit: doc.unit) }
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
            Text("Transform").font(.section)
            if edit.mode == .object, edit.selection.count == 1, let i = edit.selection.first,
               items.indices.contains(i) {
                let target = items[i]
                let values = edit.objectDetails(i)
                Text(target.name).lineLimit(1).foregroundStyle(Theme.dim)
                Grid(horizontalSpacing: 5, verticalSpacing: 12) {
                    GridRow {
                        Color.clear.frame(width: 74, height: 1)
                        Text("X").foregroundStyle(Theme.color(0xff7a7a))
                        Text("Y").foregroundStyle(Theme.color(0x8fdd7f))
                        Text("Z").foregroundStyle(Theme.color(0x8fb0ff))
                    }.bold()
                    components(target.id, .move, "Position", values.position, doc.unit.suffix)
                    components(target.id, .rotate, "Rotation", values.degrees, "°")
                    components(target.id, .scale, "Scale", values.scale, "")
                }.font(.note.monospacedDigit())
                transformButtons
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
                                    Label(["X","Y","Z"][axis],icon:locked ? "lock" : "unlock")
                                        .font(.note).foregroundStyle(locked ? Theme.accent : Theme.dim)
                                        .frame(width:46,height:44)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Divider().padding(.top, 6)
                if !target.group {
                    ObjectDimensions(edit:edit,doc:doc,index:i,objectID:target.id).id(target.id)
                    Button("Set origin…") { origin = true }.frame(minHeight:44)
                        .popover(isPresented:$origin) { OriginPanel(edit:edit) { origin = false }.popoverStyle() }
                }
                DisclosureGroup("Relations") {
                    Menu("Parent · " + (items.first(where:{ $0.id == target.parent })?.name ?? "None")) {
                        parentOptions(target.id)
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
                Text("Select one object to view its transforms.").foregroundStyle(Theme.dim)
                if edit.mode == .object, !edit.selection.isEmpty { transformButtons }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var transformButtons: some View {
        HStack {
            Button("Apply") { edit.performMesh { try edit.objectTransforms(reset: false) } }.accessibilityLabel("Apply transforms")
            Button("Reset") { edit.performMesh { try edit.objectTransforms(reset: true) } }.accessibilityLabel("Reset transforms")
        }.buttonStyle(.panel)
    }

    private func components(_ id: UUID, _ action: MeshAction, _ name: String, _ vector: SIMD3<Float>, _ unit: String) -> some View {
        GridRow {
            HStack(spacing:2) {
                Text(name)
                if action == .scale {
                    Button { proportional.toggle() } label: {
                        Icon(proportional ? "lock" : "unlock",size:16).frame(width:32,height:44)
                    }.accessibilityLabel("Proportional scale")
                }
            }.gridColumnAlignment(.leading)
            ForEach(0..<3, id: \.self) { axis in
                // Positions are shown and typed in the scene's unit.
                let unitFor: SceneUnit = action == .move ? doc.unit : .m
                let number = unitFor.shown(vector[axis])
                let value: Float = abs(number) < 0.0005 ? 0 : number
                let key = DetailField(id: id, action: action, axis: axis)
                Button {
                    entry = KeypadEntry(value: number, integer: false, precise: true)
                    field = key
                } label: {
                    Text(value.formatted(.number.precision(.fractionLength(0...3))) + unit)
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .wellStyle()
                }
                .buttonStyle(.plain)
                .highPriorityGesture(DragGesture(minimumDistance:5).onChanged { drag in
                    if scrubStart == nil {
                        edit.releaseIdle()
                        scrubStart = vector[axis]
                        scrubScene = SceneState(doc)
                    }
                    let delta = Float(drag.translation.width) * (action == .rotate ? 0.5 : 0.01)
                    let next = (scrubStart ?? vector[axis])+delta
                    edit.setDetail(id,action,axis:axis,value:action == .scale ? max(0.001,next) : next,uniform:proportional,interactive:true)
                }.onEnded { _ in
                    if let before = scrubScene, before.mesh.objects != doc.mesh.objects {
                        doc.undo.pushScene(before, selection: edit.selectionForUndo)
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
                        if !entry.fresh, let typed = entry.result(range: nil, clamp: false) {
                            edit.setDetail(id, action, axis: axis, value: unitFor.meters(typed), uniform:proportional)
                        }
                    }
                }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let item = items[i]
        let selected = edit.mode == .object ? edit.selection.contains(i) : edit.canEdit(i)
        return HierarchyRow(item:item,depth:doc.mesh.ancestors(i).count,
                            hasChildren:items.contains { $0.parent == item.id },collapsed:doc.collapsedObjects.contains(item.id),
                            selected:selected,active:edit.selectionOrder.last == i,visible:edit.visible(i),
                            canSelect:edit.mode == .object && edit.visible(i) && item.selectionLocked != true,
                            canHide:edit.isolated == nil,showsActions:edit.mode == .object,
                            collapse:{ doc.toggleCollapsed(item.id) },
                            select:{ withItem(item.id, edit.selectHierarchyItem) },
                            focus:{ withItem(item.id, edit.focusObject) },
                            hide:{ withItem(item.id, edit.toggleVisibility) }) { actions(item) }
    }

    private func withItem(_ id: UUID, _ perform: (Int) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { perform(i) }
    }

    private func duplicate(_ i:Int) {
        let old = items.count
        let index = doc.mesh.branch([i]).sorted().firstIndex(of: i) ?? 0
        edit.sceneChange { $0.duplicate(i) }
        if items.indices.contains(old+index) { edit.selection = [old+index] }
    }

    @ViewBuilder private func parentOptions(_ id: UUID) -> some View {
        if let i = items.firstIndex(where: { $0.id == id }) {
            let branch = doc.mesh.branch([i])
            Button("None") { withItem(id) { index in doc.changeScene { $0.parent(index,to:nil) } } }
            ForEach(items.indices.filter { !branch.contains($0) }.map { items[$0] }) { candidate in
                Button(candidate.name) {
                    withItem(id) { child in
                        withItem(candidate.id) { parent in
                            doc.changeScene { $0.parent(child,to:parent) }
                        }
                    }
                }
            }
        }
    }

    /// Lock, Duplicate and Delete are behind the row: swipe it left.
    @ViewBuilder private func actions(_ item: SceneItem) -> some View {
        Button("Rename", icon: "pencil") { title = item.name; rename = item.id }
        Button("Isolate", icon: "isolate") {
            withItem(item.id) { i in edit.isolate(edit.selection.contains(i) ? edit.selection : [i]) }
        }
        Menu("Parent") { parentOptions(item.id) }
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
                Text(shape.rawValue).font(.panelTitle)
                Spacer()
                Button { edit.creation = nil } label: {
                    Icon("close").foregroundStyle(Theme.dim).frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Close object settings")
            }
            Bar(length: shape.round ? "Diameter" : "Size", $settings.size, 0.001...10000, in: edit.doc.unit)
            if depth { Bar(length: "Height", $settings.height, 0.001...10000, in: edit.doc.unit) }
            if shape == .plane { Bar("Divisions", $settings.divisions, 1...64) }
            if shape == .sphere || shape == .torus { Bar("Rings", $settings.rings, 3...64) }
            if shape == .torus { Bar("Tube", $settings.tube, 0.02...0.48) }
            if shape == .cone || shape == .cylinder { Toggle("Caps", isOn: $settings.caps).font(.item) }
            if shape.round { Bar("Segments", $settings.segments, 3...128) }
        }
        .padding(.horizontal,16).padding(.bottom,12).frame(width:320)
        .panelStyle()
        .onChange(of:settings) { _, value in
            let options = ShapeOptions(height: depth ? value.height : nil, rings: value.rings,
                                       tube: value.tube, caps: value.caps, divisions: value.divisions)
            edit.adjustPrimitive(id:id, size:value.size, segments:value.segments, options:options)
        }
    }
}
