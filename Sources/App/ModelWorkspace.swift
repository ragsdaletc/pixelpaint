import SwiftUI

struct ModelViewport: View {
    @ObservedObject var edit: ModelEdit

    var body: some View {
        ModelViewportSurface(edit: edit)
            .overlay(alignment: .topTrailing) {
                Button { edit.rotationLocked.toggle() } label: {
                    Icon(edit.rotationLocked ? "lock" : "unlock")
                        .foregroundStyle(edit.rotationLocked ? Theme.onAccent : Theme.ink)
                        .frame(width: 40, height: 40)
                        .chipStyle(on: edit.rotationLocked)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(edit.rotationLocked ? "Unlock view rotation" : "Lock view rotation")
                .padding(.top, 136)
                .padding(.trailing, 50)
            }
            .overlay(alignment: .topLeading) { DisplayChip(doc: edit.doc).padding(12) }
    }
}

private struct ModelViewportSurface: UIViewRepresentable {
    @ObservedObject var edit: ModelEdit
    func makeUIView(context: Context) -> ViewportView {
        let view = ViewportView(doc: edit.doc, preview: true)
        view.configureEditor(edit)
        return view
    }
    func updateUIView(_ view: ViewportView, context: Context) { view.setNeedsDisplay() }
}

struct ModelWorkspace: View {
    let ribbon: ToolbarView
    @Bindable var doc: PaintDocument
    @StateObject private var edit: ModelEdit
    @State private var offset = CGSize.zero
    @GestureState private var dragging = CGSize.zero
    @State private var entry = KeypadEntry(value: 0, integer: false)
    @State private var originPanel = false
    @State private var keypad = false

    init(doc: PaintDocument, ribbon: ToolbarView) {
        self.ribbon = ribbon
        self.doc = doc
        _edit = StateObject(wrappedValue: ModelEdit(doc, restoring:true))
    }

    /// Narrow windows get menus in place of the wide choices, so the bar never needs to scroll.
    private func selectionBar(compact: Bool) -> some View {
        HStack(spacing: 4) {
            BarChoice(label: "Mode", selection: Binding(get: { edit.mode != .object }, set: { value in
                if value != (edit.mode != .object) { switchMode() }
            }), items: [(false, "Object"), (true, "Edit")], width: 130, compact: compact).disabled(!canSwitch)
            if edit.mode != .object {
                BarChoice(label: "Component", selection: Binding(get: { edit.mode }, set: changeMode),
                          items: MeshMode.allCases.dropFirst().map { ($0, $0.rawValue) }, width: 190, compact: compact)
                    .disabled(edit.busy)
            }
            selectMenu
            SelectionHeader(edit: edit)
            BarDivider()
            ToggleIcon(on: edit.armed, systemImage: "gizmo", label: "Gizmo") { ringPerform(.gizmo) }
        }
    }

    private var selectMenu: some View {
        SelectMenu(methods: [("Tap", "tap"), ("Box", "box"), ("Brush", "brushselect"), ("Lasso", "lasso")],
                   method: edit.regionTool.rawValue, choose: { name in
            guard let method = RegionTool(rawValue: name) else { return }
            edit.releaseIdle()
            edit.armed = false
            edit.knife = false
            edit.regionTool = method
        }) {
            Section { commands([.all, .none, .invert]) }
            if edit.mode != .object { Section { commands([.grow, .shrink, .linked]) } }
            if edit.mode == .edge {
                Section {
                    Button("Edge loop") { expandEdges(false) }.disabled(edit.selection.count != 1)
                    Button("Edge ring") { expandEdges(true) }.disabled(edit.selection.count != 1)
                    commands([.boundary, .sharp, .seams])
                }
            }
            Section { commands(edit.mode == .face ? [.direction, .material] : [.material]) }
        }
    }

    private func commands(_ list: [SelectionCommand]) -> some View {
        ForEach(list, id: \.self) { command in
            Button(command == .none ? "Deselect" : command.rawValue) { edit.selectUsing(command) }
                .disabled(!command.available(edit.mode, empty: edit.selection.isEmpty))
        }
    }

    /// The tool in use, for the badge.
    private var badge: (icon: String, title: String) {
        if let tool = edit.surfaceTool {
            return (RingAction(rawValue: tool.rawValue)?.icon ?? "cube", tool.rawValue)
        }
        if edit.knife { return (RingAction.knife.icon, "Knife") }
        if edit.armed { return (RingAction.gizmo.icon, edit.action?.rawValue ?? "Gizmo") }
        let method = RingAction(rawValue: edit.regionTool.rawValue) ?? .tap
        return (method.icon, edit.regionTool == .tap ? "Select" : method.title + " select")
    }

    private func count(_ n: Int) -> String {
        guard n > 0 else { return "Nothing selected" }
        let one: String
        switch edit.mode {
        case .object: one = n == 1 ? "object" : "objects"
        case .vertex: one = n == 1 ? "vertex" : "vertices"
        case .edge: one = n == 1 ? "edge" : "edges"
        case .face: one = n == 1 ? "face" : "faces"
        }
        return "\(n) " + one
    }

    /// The main tools, for a keyboard.
    private var keys: [ToolKeys.Key] {
        func key(_ k: KeyEquivalent, _ action: RingAction, _ modifiers: EventModifiers = []) -> ToolKeys.Key {
            ToolKeys.Key(key: k, modifiers: modifiers) {
                if ringPage.choices.contains(action) { ringPerform(action) }
            }
        }
        return [key("g", .gizmo), key("e", .extrude), key("b", .bevel), key("i", .inset), key("k", .knife),
                key("c", .cut), key("m", .merge), key("s", .slide), key("d", .duplicate, .command),
                key("a", .all, .command), key("a", .deselect, [.command, .shift]), key("i", .invert, .command),
                key(.delete, .delete),
                .init(key: "1") { changeMode(.vertex) }, .init(key: "2") { changeMode(.edge) },
                .init(key: "3") { changeMode(.face) },
                .init(key: "o") { if canSwitch { switchMode() } }, .init(key: "f") { doc.requestFrame() }]
    }

    var body: some View {
        let _ = doc.changes
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ribbon.duringCurve(edit.drawing != nil || edit.busy).fixedSize(horizontal: true, vertical: false)
                if let draft = edit.drawing {
                    Text(draft.recipe.lathe ? "Lathe" : "Curve").font(.panelTitle)
                        .frame(minHeight:44)
                    Spacer()
                } else {
                ViewThatFits(in: .horizontal) {
                    selectionBar(compact: false)
                    selectionBar(compact: true)
                }.frame(maxWidth: .infinity, alignment: .leading).disabled(edit.busy)
                PanelsButton(on: Binding(get: { edit.expandedObjects }, set: { edit.releaseIdle(); edit.expandedObjects = $0 }))
                    .padding(.trailing,8).disabled(edit.busy)
                }
            }.background(Theme.bar)
            Theme.line.frame(height: 1)
            HStack(spacing:0) {
            GeometryReader { geo in
                ZStack {
                    ModelViewport(edit: edit)
                        .overlay(alignment: .bottomLeading) {
                            CanvasName(text: edit.curveIssue ?? (doc.modelName + (doc.unsaved ? " •" : "")))
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if edit.drawing == nil {
                                ToolBadge(doc: doc, icon: badge.icon, title: badge.title, detail: count(edit.selection.count),
                                          enabled: !edit.busy)
                            }
                        }
                    if let draft = edit.drawing {
                        CurveTools(edit:edit,draft:draft)
                            .padding(10).padding(.top, 48)
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    }
                    if let creation = edit.creation, edit.drawing == nil {
                        PrimitivePanel(edit:edit,shape:creation.shape,id:creation.id)
                            .id(creation.id).padding(10).padding(.bottom, 16)
                            .frame(maxHeight:.infinity,alignment:.bottom)
                    }
                    if let action = edit.action {
                        controls(action)
                            .position(x: max(140,min(geo.size.width-140,geo.size.width-158+offset.width+dragging.width)),
                                      y: max(192,min(geo.size.height-192,geo.size.height/2+offset.height+dragging.height)))
                    }
                    if originPanel, edit.selection.count == 1 {
                        OptionCard(title: "Object origin", width: 320, close: { originPanel = false }) {
                            OriginPanel(edit: edit) { originPanel = false }
                        }
                        .id(edit.selection)
                        .position(x: max(170, geo.size.width - 180), y: geo.size.height / 2)
                    }
                }
            }
            SidePanel(open: edit.expandedObjects) {
                ScenePanel(edit:edit,doc:doc,paint:{ doc.showLayers = true; ribbon.modeling = .paint })
            }
            }
            .modifier(Arrive())
        }
        .overlay {
            EditingRing(doc:doc,page:ringPage,change:{ page in
                if let mode = MeshMode(rawValue:page.title) { changeMode(mode) }
            },enabled:ringEnabled,active:ringActive,perform:ringPerform,switchMode:switchMode,canSwitch:canSwitch)
        }
        .background { if edit.drawing == nil, doc.editingNodeLayer == nil { ToolKeys(keys: keys) } }
        .onChange(of: doc.faceVisibility.showHidden) { _, showing in
            if !showing { edit.retainVisibleSelection() }
        }
        .onChange(of: edit.selection) { _, _ in edit.retarget() }
        .onChange(of: edit.armed && edit.action == nil) { _, ready in
            if ready { edit.retarget() }
        }
        .onAppear {
            doc.currentEditor = edit
            if let id = doc.curveToEdit {
                doc.curveToEdit = nil
                if let i = doc.mesh.objects.firstIndex(where:{ $0.id == id }) { edit.beginCurve(index:i) }
            }
        }
        .onChange(of:doc.geometryRevision) { _,revision in
            if let creation = edit.creation,creation.revision != revision { edit.creation = nil }
        }
        .onDisappear { edit.discardSelectionHistory() }
    }

    private var ringPage: RingSet { RingSet(edit.mode) }

    private var canSwitch:Bool {
        !edit.busy && (edit.mode != .object || edit.selectedCurve != nil || !edit.editableIDs.isEmpty)
    }

    private func switchMode() {
        if edit.mode == .object, let i = edit.selectedCurve { edit.beginCurve(index:i) }
        else { edit.switchEditing() }
    }

    private func changeMode(_ mode: MeshMode) { edit.changeComponents(mode) }

    private func ringEnabled(_ action: RingAction) -> Bool {
        let count = edit.selection.count
        switch action {
        case .merge,.bridge,.join: return count > 1
        case .fill: return count >= 3
        case .origin:
            guard count == 1, let i = edit.selection.first, doc.mesh.objects.indices.contains(i) else { return false }
            return !doc.mesh.objects[i].group
        case .isolate: return edit.isolated != nil || count == 1
        case .duplicate,.slide,.cut,.loop,.ring: return count == 1
        case .quad: return edit.joinPair != nil
        case .points,.toMesh: return edit.selectedCurve != nil
        case .unhide: return !edit.faceVisibility.isEmpty
        case .triangulate: return edit.canSplit
        case .extrude,.bevel,.sharp,.soften,.inset,.subdivide,.separate,.group,.dissolve,
             .delete,.hideFaces,.recalculate,.flip,.flat3D,.smooth,.deselect,.linked,.grow,.shrink,.byNormal: return count > 0
        default: return true
        }
    }

    private func ringActive(_ action: RingAction) -> Bool {
        switch action {
        case .gizmo: return edit.armed
        case .knife: return edit.knife
        case .isolate: return edit.isolated != nil
        default: return !edit.armed && !edit.knife && edit.regionTool.rawValue == action.rawValue
        }
    }

    private func ringPerform(_ action: RingAction) {
        guard !edit.busy, edit.drawing == nil, ringEnabled(action) else { return }
        edit.releaseIdle()
        if action != .gizmo { edit.creation = nil }
        if action != .knife { edit.knife = false }
        if let shape = PrimitiveShape(rawValue:action.rawValue) {
            edit.addPrimitive(shape,size:1,segments:24,options:ShapeOptions(rings:12))
            return
        }
        if let region = RegionTool(rawValue:action.rawValue) {
            edit.armed = false
            edit.regionTool = region
            return
        }
        if let tool = SurfaceTool(rawValue:action.rawValue) {
            edit.armed = false
            edit.regionTool = .tap
            edit.beginSurface(tool)
            return
        }
        if let command = SelectionCommand(rawValue:action.rawValue) {
            edit.selectUsing(command)
            return
        }
        switch action {
        case .gizmo: edit.regionTool = .tap; edit.armed.toggle()
        case .knife: edit.armed = false; edit.regionTool = .tap; edit.knife.toggle()
        case .curve,.lathe: edit.beginCurve(lathe:action == .lathe)
        case .origin: originPanel = true
        case .duplicate:
            guard let i = edit.selection.first else { return }
            let old = doc.mesh.objects.count
            let index = doc.mesh.branch([i]).sorted().firstIndex(of:i) ?? 0
            edit.sceneChange { $0.duplicate(i) }
            if doc.mesh.objects.indices.contains(old+index) { edit.selection = [old+index] }
        case .group:
            let ids = edit.selection
            edit.sceneChange { $0.group(ids) }
            edit.selection = [doc.mesh.objects.count-1]
        case .isolate:
            if edit.isolated != nil { edit.isolated = nil }
            else if let i = edit.selection.first { edit.isolated = doc.mesh.objects[i].id; edit.select(nil) }
        case .join: edit.performMesh { try edit.joinObjects() }
        case .delete:
            if edit.mode == .object { edit.deleteObjects(edit.selection) }
            else { edit.performMesh { try edit.deleteComponents() } }
        case .points: if let i = edit.selectedCurve { edit.beginCurve(index:i) }
        case .toMesh: edit.convertCurve()
        case .hideFaces: edit.hideSelectedFaces()
        case .unhide: edit.unhideAllFaces()
        case .recalculate: edit.performMesh { try edit.shade(.recalculate) }
        case .flip: edit.performMesh { try edit.shade(.flip) }
        case .flat3D: edit.performMesh { try edit.shade(.flat) }
        case .smooth: edit.performMesh { try edit.shade(.smooth) }
        case .loop,.ring: expandEdges(action == .ring)
        case .sharp,.soften: edit.performMesh { try edit.shade(action == .sharp ? .sharp : .soften) }
        case .subdivide: edit.performMesh { try edit.subdivide() }
        case .separate: edit.performMesh { try edit.separateFaces() }
        case .fill: edit.performMesh { try edit.fillLoop() }
        case .quad,.triangulate: edit.changeFaces()
        default: break
        }
    }

    private func expandEdges(_ ring: Bool) {
        guard let edge = edit.selection.first else { return }
        edit.changingSelection { edit.selection = ring ? edit.topology.ring(edge) : edit.topology.loop(edge) }
    }

    private func surfaceSetting<T>(_ key: ReferenceWritableKeyPath<ModelEdit,T>, continuous: Bool = false) -> Binding<T> {
        Binding(get:{ edit[keyPath:key] },set:{ value in
            edit[keyPath:key] = value
            edit.refreshSurface()
            if !continuous { edit.endAdjustment() }
        })
    }

    private func controls(_ op: MeshAction) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(edit.surfaceTool?.rawValue ?? "Gizmo").font(.panelTitle)
                Spacer()
                Icon("grip").foregroundStyle(Theme.dim)
            }.contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($dragging) { v, state, _ in state = v.translation }
                    .onEnded { v in
                        offset.width += v.translation.width
                        offset.height += v.translation.height
                    })
            if edit.surfaceTool != nil {
                if edit.mode == .face {
                    Segments("Faces", selection: surfaceSetting(\.individual), [(false, "Region"), (true, "Individual")])
                }
                if edit.surfaceTool == .merge {
                    Picker("Merge", selection: $edit.mergeTarget) {
                        ForEach(MergeTarget.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.onChange(of: edit.mergeTarget) { _,_ in edit.refreshSurface() }
                    if edit.mergeTarget == .distance {
                        NumberField(value: $edit.mergeDistance, range: 0...10000, clamp: true, integer: false)
                            .onChange(of: edit.mergeDistance) { _,_ in edit.refreshSurface() }
                    }
                }
                if edit.surfaceTool == .bevel {
                    Bar("Segments", surfaceSetting(\.segments), 1...12)
                    if edit.segments > 1 {
                        Bar("Profile", surfaceSetting(\.profile, continuous: true), 0.05...0.8, onEnd: { edit.endAdjustment() })
                    }
                }
                if edit.surfaceTool == .slide {
                    Button("Next direction") { edit.slideDirection += 1; edit.refreshSurface(); edit.endAdjustment() }.buttonStyle(.panel)
                }
                if edit.surfaceTool == .cut {
                    Bar("Cuts", surfaceSetting(\.cutCount), 1...16)
                }
                if edit.surfaceTool == .extrude {
                Button("Extrude in Place") { edit.extrudeInPlace() }.buttonStyle(.panel)
                Segments("Direction", selection: surfaceSetting(\.surfaceAxis), [(-1, "Normal"), (0, "X"), (1, "Y"), (2, "Z")])
                }
                if let issue = edit.issue { Text(issue).font(.note).foregroundStyle(Theme.warning) }
            } else {
            HStack {
            Segments("Transform", selection: Binding(get: { op }, set: { edit.chooseTransform($0) }),
                     MeshAction.allCases.map { ($0, $0.rawValue) })
            Button { edit.switchSpace() } label: {
                Icon(edit.local ? "cube" : "sphere").frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(edit.local ? "Local axes" : "World axes")
            }
            HStack {
                Text("Pivot")
                Spacer()
                Picker("Pivot", selection: $edit.pivotMode) {
                    ForEach(ModelEdit.Pivot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().onChange(of: edit.pivotMode) { _, _ in edit.retarget() }
            }
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { axis in
                    let enabled = edit.axes.contains(axis)
                    Button {
                        edit.toggleAxis(axis)
                    } label: {
                        Text(["X","Y","Z"][axis]).bold()
                            .foregroundStyle(enabled ? Theme.onAccent : Theme.ink)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .wellStyle(on: enabled)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(enabled ? "On" : "Off")
                    .accessibilityAddTraits(enabled ? .isSelected : [])
                }
            }
            }
            if edit.surfaceTool?.immediate == true {
                if edit.issue == nil {
                    Text("Inspect the preview before applying.")
                        .font(.item)
                }
            } else {
            HStack {
                // A button has no text input responder for iPadOS Scribble to target.
                Button {
                    entry = KeypadEntry(value: edit.value * edit.factor, integer: false, precise: true)
                    keypad = true
                } label: {
                    Text(edit.value * edit.factor, format: .number.precision(.fractionLength(0...7)))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .wellStyle()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Enter transform value")
                .popover(isPresented: $keypad) {
                    NumberKeypad(entry: $entry, integer: false) {
                        if !entry.fresh, let x = entry.result(range: nil, clamp: false) {
                            let value = x / edit.factor
                            if op != .scale || value >= 0.001 { edit.update(value, snap: false); edit.endAdjustment() }
                        }
                        keypad = false
                    }
                }
                if edit.surfaceTool == .cut || edit.surfaceTool == .slide { Text("Slide %") } else if op == .move {
                    Picker("Unit", selection: $edit.units) {
                        Text("m").tag(Float(1))
                        Text("cm").tag(Float(100))
                        Text("mm").tag(Float(1000))
                        Text("in").tag(Float(39.37008))
                        Text("ft").tag(Float(3.28084))
                    }.labelsHidden()
                } else { Text(op == .rotate ? "°" : "×") }
            }
            Slider(value: Binding(get: { min(edit.range.upperBound,max(edit.range.lowerBound,edit.value)) },
                                  set: { edit.update($0) }), in: edit.range, onEditingChanged: { active in
                if !active { edit.endAdjustment() }
            })
            HStack {
                Text("Steps")
                Spacer()
                Picker("Steps", selection: $edit.step) {
                    Text("Off").tag(Float(0))
                    ForEach(increments(op), id: \.self) { n in
                        Text(n * edit.factor, format: .number.precision(.fractionLength(0...4))).tag(n)
                    }
                }.labelsHidden()
            }
            if edit.surfaceTool == nil && op == .move { landing }
            if edit.surfaceTool == nil && edit.mode != .object { softness }
            }
            if let tool = edit.surfaceTool {
                if tool.immediate {
                    HStack {
                        Button("Cancel") { edit.finish(false) }.buttonStyle(.panel)
                        Spacer()
                        Button("Apply") { edit.finish(true) }.buttonStyle(.main)
                            .disabled(edit.surfaceResult == nil)
                    }
                } else {
                    Button("Done") { edit.finish(true) }.buttonStyle(.main)
                }
            }
        }.padding().frame(width: 266).foregroundStyle(Theme.ink).panelStyle()
    }

    private var landing: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Snap to")
            Segments("Snap to", selection: Binding(get: { edit.doc.snapTarget }, set: { edit.doc.snapTarget = $0 }),
                     SnapTarget.allCases.map { ($0, $0.rawValue) })
        }
    }

    @ViewBuilder
    private var softness: some View {
        Toggle("Soft selection", isOn: Binding(get: { edit.softSelection.on }, set: { edit.softSelection.on = $0 }))
        if edit.softSelection.on {
            Bar("Radius", Binding(get: { (edit.softSelection.radius ?? edit.span) * edit.units },
                                  set: { edit.softSelection.radius = $0 / edit.units }),
                0...(edit.span * edit.units), limits: 0...(edit.span * edit.units * 20))
            Segments("Falloff", selection: Binding(get: { edit.softSelection.shape }, set: { edit.softSelection.shape = $0 }),
                     SoftSelection.Shape.allCases.map { ($0, $0.rawValue) })
        }
    }

    private func increments(_ op: MeshAction) -> [Float] {
        if edit.surfaceTool == .cut || edit.surfaceTool == .slide { return [0.01,0.05,0.1,0.25] }
        switch op {
        case .move: return [0.001,0.01,0.1,1]
        case .rotate: return [1,5,15,45,90]
        case .scale: return [0.01,0.1,0.25]
        }
    }
}
