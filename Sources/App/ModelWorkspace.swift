import SwiftUI

struct ModelViewport: View {
    @ObservedObject var edit: ModelEdit

    var body: some View {
        ModelViewportSurface(edit: edit)
            .overlay(alignment: .topTrailing) {
                Button { edit.rotationLocked.toggle() } label: {
                    Image(systemName: edit.rotationLocked ? "lock.fill" : "lock.open")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(edit.rotationLocked ? Color.orange : Color.white)
                        .frame(width: 44, height: 44)
                        .background(.regularMaterial, in: Circle())
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(edit.rotationLocked ? "Unlock view rotation" : "Lock view rotation")
                .padding(.top, 136)
                .padding(.trailing, 50)
            }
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
    @ObservedObject var doc: PaintDocument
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

    /// Narrow windows get menus in place of the wide pickers, so the bar never needs to scroll.
    private func selectionBar(compact: Bool) -> some View {
        HStack(spacing: 4) {
            Picker("Mode",selection:Binding(get:{ edit.mode != .object },set:{ value in if value != (edit.mode != .object) { switchMode() } })) {
                Text("Object").tag(false)
                Text("Edit").tag(true)
            }.barPicker(width: 145, compact: compact).disabled(!canSwitch)
            if edit.mode != .object {
                Picker("Selection", selection: Binding(get: { edit.mode }, set: changeMode)) {
                    ForEach(MeshMode.allCases.dropFirst(), id: \.self) { Text($0.rawValue).tag($0) }
                }.barPicker(width: 205, compact: compact).disabled(edit.busy)
            }
            Picker("Selection method", selection: Binding(get: { edit.regionTool }, set: { method in
                edit.releaseIdle()
                edit.armed = false
                edit.knife = false
                edit.regionTool = method
            })) {
                ForEach(RegionTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu).fixedSize()
            SelectionHeader(edit:edit)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ribbon.duringCurve(edit.drawing != nil).fixedSize(horizontal: true, vertical: false)
                if let draft = edit.drawing {
                    Text(draft.recipe.lathe ? "Lathe" : "Curve").font(.headline)
                        .frame(minHeight:44)
                    Spacer()
                } else {
                ViewThatFits(in: .horizontal) {
                    selectionBar(compact: false)
                    selectionBar(compact: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                headerButton("Objects", "square.stack.3d.up") { edit.expandedObjects.toggle() }
                    .padding(.trailing,8)
                }
            }.disabled(edit.busy)
            Divider()
            HStack(spacing:0) {
            GeometryReader { geo in
                ZStack {
                    ModelViewport(edit: edit)
                        .overlay(alignment: .bottomLeading) {
                            Text(edit.curveIssue ?? (doc.modelName + (doc.unsaved ? " •" : "")))
                                .font(.callout.weight(.medium)).lineLimit(1)
                                .foregroundStyle(.white).shadow(color: .black, radius: 2)
                                .padding(.leading, 96).padding(.bottom, 26)
                                .allowsHitTesting(false)
                        }
                    if let draft = edit.drawing {
                        CurveTools(edit:edit,draft:draft)
                            .padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    } else {
                    toolRail
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(10)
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
                }
            }
            if edit.expandedObjects {
                ScenePanel(edit:edit,doc:doc,paint:{ doc.showLayers = true; ribbon.modeling = .paint })
            }
            }
        }
        .overlay {
            EditingRing(doc:doc,page:ringPage,change:{ page in
                if let mode = MeshMode(rawValue:page.title) { changeMode(mode) }
            },enabled:ringEnabled,active:ringActive,perform:ringPerform,switchMode:switchMode,canSwitch:canSwitch)
        }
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
        .preferredColorScheme(.dark)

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

    private func headerButton(_ name: String, _ icon: String, run: @escaping () -> Void) -> some View {
        Button { edit.releaseIdle(); run() } label: {
            Image(systemName: icon).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(Text(name))
    }

    private var toolRail: some View {
        let count = edit.selection.count
        let edge = edit.mode == .edge && count > 0
        let face = edit.mode == .face && count > 0
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                Menu {
                    if edit.mode == .edge {
                        Button("Edge Loop") { expandEdges(false) }.disabled(count != 1)
                        Button("Edge Ring") { expandEdges(true) }.disabled(count != 1)
                        Divider()
                    }
                    ForEach(SelectionCommand.allCases.filter { $0.supports(edit.mode) }, id: \.self) { command in
                        Button(command.rawValue) { edit.selectUsing(command) }
                            .disabled(!command.available(edit.mode, empty: edit.selection.isEmpty))
                    }
                } label: {
                    VStack {
                        Image(systemName: "rectangle.dashed")
                        Text("Select").font(.caption)
                    }.frame(width: 72, height: 46)
                }.disabled(edit.busy).accessibilityLabel("Selection tool")
                tool("Gizmo", "move.3d", true, active: edit.armed) {
                    edit.regionTool = .tap
                    edit.armed.toggle()
                }
                if edit.mode == .face {
                    tool("Hide faces", "eye.slash", face) { edit.hideSelectedFaces() }
                }
                if !edit.faceVisibility.isEmpty {
                    tool("Unhide all", "eye", true) { edit.unhideAllFaces() }
                }
                if edit.mode == .edge || edit.mode == .face {
                    Menu {
                        ForEach(NormalEdit.allCases.filter { ($0 == .sharp || $0 == .soften) == (edit.mode == .edge) }, id: \.self) { op in
                            Button(op.rawValue) { edit.performMesh { try edit.shade(op) } }
                        }
                    } label: {
                        VStack {
                            Image(systemName: "circle.lefthalf.filled")
                            Text(edit.mode == .edge ? "Sharp" : "Normals").font(.caption)
                        }.frame(width: 72, height: 46)
                    }.disabled(edit.busy || count == 0)
                }
                if edit.mode == .edge || edit.mode == .face {
                    surface(.extrude, "cube", face || edge)
                    tool("Subdivide", "square.grid.2x2", edge || face) {
                        edit.performMesh { try edit.subdivide() }
                    }
                }
                if edit.mode == .edge || edit.mode == .vertex {
                    surface(.slide, "arrow.left.and.right", count == 1)
                }
                switch edit.mode {
                case .object:
                    if let i = edit.selectedCurve {
                        tool("Points","point.topleft.down.to.point.bottomright.curvepath",true) { edit.beginCurve(index:i) }
                        tool(doc.mesh.objects[i].isPath ? "Sweep mesh" : "To mesh","cube",true) { edit.convertCurve() }
                    }
                    tool("Origin", "scope", count == 1 && edit.selection.allSatisfy { doc.mesh.objects.indices.contains($0) && !doc.mesh.objects[$0].group }) {
                        originPanel = true
                    }.popover(isPresented: $originPanel) { OriginPanel(edit: edit) }
                    tool("Join", "square.stack.3d.up", count > 1) { edit.performMesh { try edit.joinObjects() } }
                case .vertex:
                    surface(.merge, "arrow.triangle.merge", count > 1)
                case .edge:
                    surface(.bevel, "square.dashed", edge)
                    surface(.cut, "scissors", count == 1)
                    surface(.dissolve, "eraser", edge)
                    surface(.bridge, "rectangle.split.3x1", count > 1)
                    tool("Fill", "square.fill", count >= 3) { edit.performMesh { try edit.fillLoop() } }
                case .face:
                    surface(.inset, "square.inset.filled", face)
                    tool("Knife", "pencil.tip", true, active: edit.knife) {
                        edit.armed = false
                        edit.regionTool = .tap
                        edit.knife.toggle()
                    }
                    tool("Separate", "square.on.square", face) { edit.performMesh { try edit.separateFaces() } }
                    tool("Triangulate", "triangle", edit.canSplit) { edit.changeFaces() }
                    tool("Join quad", "square", edit.joinPair != nil) { edit.changeFaces() }
                }
                if edit.mode != .object {
                    tool("Delete", "trash", count > 0) { edit.performMesh { try edit.deleteComponents() } }
                }
            }.padding(5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .frame(width: 82)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func surface(_ operation: SurfaceTool, _ icon: String, _ enabled: Bool) -> some View {
        tool(operation.rawValue, icon, enabled, active: edit.surfaceTool == operation) {
            edit.armed = false
            edit.regionTool = .tap
            edit.beginSurface(operation)
        }
    }

    private func tool(_ title: String, _ icon: String, _ enabled: Bool, active: Bool = false,
                      run: @escaping () -> Void) -> some View {
        let available = enabled && !edit.busy
        return Button { edit.releaseIdle(); if title != "Knife" { edit.knife = false }; run() } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 72, height: 46)
            .foregroundStyle(active ? Color.black : Color.white)
            .background(active ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(!available)
        .opacity(available || active ? 1 : 0.32)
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
                Text(edit.surfaceTool?.rawValue ?? "Gizmo").bold()
                Spacer()
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($dragging) { v, state, _ in state = v.translation }
                    .onEnded { v in
                        offset.width += v.translation.width
                        offset.height += v.translation.height
                    })
            if edit.surfaceTool != nil {
                if edit.mode == .face {
                    Picker("Faces", selection: surfaceSetting(\.individual)) {
                        Text("Region").tag(false)
                        Text("Individual").tag(true)
                    }.pickerStyle(.segmented)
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
                    Stepper("Segments  \(edit.segments)", value: surfaceSetting(\.segments), in: 1...12)
                    if edit.segments > 1 {
                        HStack {
                            Text("Profile")
                            Slider(value: surfaceSetting(\.profile, continuous:true),in: 0.05...0.8,onEditingChanged:{ active in
                                if !active { edit.endAdjustment() }
                            })
                        }
                    }
                }
                if edit.surfaceTool == .slide {
                    Button("Next direction") { edit.slideDirection += 1; edit.refreshSurface(); edit.endAdjustment() }
                }
                if edit.surfaceTool == .cut {
                    Stepper("Cuts  \(edit.cutCount)", value: surfaceSetting(\.cutCount), in: 1...16)
                }
                if edit.surfaceTool == .extrude {
                Button("Extrude in Place") { edit.extrudeInPlace() }
                    .buttonStyle(.bordered).frame(minHeight:44)
                Picker("Direction", selection: surfaceSetting(\.surfaceAxis)) {
                    Text("Normal").tag(-1)
                    Text("X").tag(0)
                    Text("Y").tag(1)
                    Text("Z").tag(2)
                }.pickerStyle(.segmented)
                }
                if let issue = edit.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            } else {
            HStack {
            Picker("Transform", selection: Binding(get: { op }, set: { edit.chooseTransform($0) })) {
                ForEach(MeshAction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Button { edit.switchSpace() } label: {
                Image(systemName: edit.local ? "cube" : "globe").frame(width: 44, height: 44)
            }.accessibilityLabel(edit.local ? "Local axes" : "World axes")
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
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(enabled ? Color.accentColor : Color.secondary.opacity(0.2),
                                        in: RoundedRectangle(cornerRadius: 9))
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
                        .font(.callout)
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
                        .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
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
                    .presentationCompactAdaptation(.popover)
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
                Text("Snap")
                Spacer()
                Picker("Snap", selection: $edit.step) {
                    Text("Off").tag(Float(0))
                    ForEach(increments(op), id: \.self) { n in
                        Text(n * edit.factor, format: .number.precision(.fractionLength(0...4))).tag(n)
                    }
                }.labelsHidden()
            }
            }
            if let tool = edit.surfaceTool {
                if tool.immediate {
                    HStack {
                        Button("Cancel") { edit.finish(false) }
                        Spacer()
                        Button("Apply") { edit.finish(true) }.buttonStyle(.borderedProminent)
                            .disabled(edit.surfaceResult == nil)
                    }
                } else {
                    Button("Done") { edit.finish(true) }.frame(minHeight:44)
                }
            }
        }.padding().frame(width: 266).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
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
