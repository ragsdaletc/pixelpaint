import SwiftUI

private struct ModelViewport: UIViewRepresentable {
    @ObservedObject var edit: ModelEdit
    func makeUIView(context: Context) -> ViewportView {
        let view = ViewportView(doc: edit.doc, preview: true)
        view.configureEditor(edit)
        return view
    }
    func updateUIView(_ view: ViewportView, context: Context) { view.setNeedsDisplay() }
}

struct ModelWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var doc: PaintDocument
    @StateObject private var edit: ModelEdit
    @State private var offset = CGSize.zero
    @GestureState private var dragging = CGSize.zero
    @State private var entry = KeypadEntry(value: 0, integer: false)
    @State private var creating = false
    @State private var keypad = false

    init(doc: PaintDocument) {
        self.doc = doc
        _edit = StateObject(wrappedValue: ModelEdit(doc))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button("Paint", systemImage: "chevron.left") { dismiss() }
                Text("Model").bold()
                Text(doc.modelName).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Add", systemImage: "plus") { creating = true }
                    .popover(isPresented: $creating) { PrimitivePanel(edit: edit) }
                Button("Objects", systemImage: "square.stack.3d.up") { edit.expandedObjects.toggle() }
                Button("Undo", systemImage: "arrow.uturn.backward") { doc.performUndo(); edit.rebuildScene() }
                    .disabled(!doc.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { doc.performRedo(); edit.rebuildScene() }
                    .disabled(!doc.canRedo)
            }
            .disabled(edit.action != nil)
            .padding()
            GeometryReader { geo in
                ZStack {
                    ModelViewport(edit: edit)
                    if edit.expandedObjects && edit.action == nil && edit.wheel == nil {
                        ScenePanel(edit: edit, doc: doc)
                            .padding(10).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if let p = edit.wheel {
                        wheel.position(x: max(162,min(geo.size.width-162,p.x)),
                                       y: max(135,min(geo.size.height-135,p.y)))
                    }
                    if let action = edit.action {
                        controls(action)
                            .position(x: max(140,min(geo.size.width-140,geo.size.width-158+offset.width+dragging.width)),
                                      y: max(192,min(geo.size.height-192,geo.size.height/2+offset.height+dragging.height)))
                    }
                }
            }
            HStack {
                Picker("Selection", selection: Binding(get: { edit.mode }, set: { mode in
                    edit.select(nil)
                    edit.mode = mode
                })) {
                    ForEach(MeshMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 380)
                Spacer()
                Text(edit.action != nil ? (edit.surfaceTool?.immediate == true ? "Preview" : "Pencil drag to adjust") : edit.selection.isEmpty ? "Tap to select" : "\(edit.selection.count) selected · Hold for tools")
                    .font(.callout)
                Button("Clear") { edit.select(nil) }.disabled(edit.selection.isEmpty)
            }.padding().disabled(edit.action != nil)
        }
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)

    }

    private var wheel: some View {
        let edge = edit.mode == .edge
        let face = edit.mode == .face
        return ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 240,height: 240)
            radial("Move", 0) { edit.start(.move) }
            radial("Rotate", 1) { edit.start(.rotate) }
            radial("Scale", 7) { edit.start(.scale) }
            if face || edge {
                radial("Extrude",2) { edit.beginSurface(.extrude) }
            }
            if edit.mode == .vertex && edit.selection.count > 1 {
                radial("Merge",4) { edit.beginSurface(.merge) }
            }
            if edge {
                radial("Bevel",6) { edit.beginSurface(.bevel) }
                if edit.selection.count == 1 {
                    radial("Loop",5) { expandEdges(false) }
                    radial("Ring",3) { expandEdges(true) }
                    radial("Loop cut",4) { edit.beginSurface(.cut) }
                    radial("Dissolve",8) { edit.beginSurface(.dissolve) }
                } else {
                    radial("Dissolve",5) { edit.beginSurface(.dissolve) }
                    radial("Bridge",3) { edit.beginSurface(.bridge) }
                }
            }
            if face {
                radial("Inset",6) { edit.beginSurface(.inset) }
                if edit.canSplit || edit.joinPair != nil {
                    radial(edit.canSplit ? "Triangulate" : "Join quad",4) { edit.changeFaces() }
                }
            }
            Button("Close", systemImage: "xmark.circle.fill") { edit.wheel = nil }
                .labelStyle(.iconOnly).font(.title).frame(width: 44,height: 44)
        }.frame(width: 320,height: 260)
    }

    private func radial(_ label: String, _ slot: Int, _ run: @escaping () -> Void) -> some View {
        let x: [CGFloat] = [0,91,112,91,0,-91,-112,-91,0]
        let y: [CGFloat] = [-106,-62,0,62,106,62,0,-62,-50]
        return Button(action: run) {
            Text(label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 84,height: 44).background(Color.accentColor,in: Capsule()).foregroundStyle(.white)
        }.buttonStyle(.plain).offset(x:x[slot],y:y[slot])
    }

    private func expandEdges(_ ring: Bool) {
        guard let edge = edit.selection.first else { return }
        edit.selection = ring ? edit.topology.ring(edge) : edit.topology.loop(edge)
        edit.wheel = nil
    }

    private func controls(_ op: MeshAction) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(edit.surfaceTool?.rawValue ?? op.rawValue).bold()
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
                    Picker("Faces", selection: $edit.individual) {
                        Text("Region").tag(false)
                        Text("Individual").tag(true)
                    }.pickerStyle(.segmented).onChange(of: edit.individual) { _, _ in edit.refreshSurface() }
                }
                if edit.surfaceTool == .bevel {
                    Stepper("Segments  \(edit.segments)", value: $edit.segments, in: 1...12)
                        .onChange(of: edit.segments) { _, _ in edit.refreshSurface() }
                    if edit.segments > 1 {
                        HStack {
                            Text("Profile")
                            Slider(value: $edit.profile,in: 0.05...0.8)
                                .onChange(of: edit.profile) { _, _ in edit.refreshSurface() }
                        }
                    }
                }
                if edit.surfaceTool == .cut {
                    Stepper("Cuts  \(edit.cutCount)", value: $edit.cutCount, in: 1...16)
                        .onChange(of: edit.cutCount) { _, _ in edit.refreshSurface() }
                }
                if edit.surfaceTool == .extrude {
                Picker("Direction", selection: $edit.surfaceAxis) {
                    Text("Normal").tag(-1)
                    Text("X").tag(0)
                    Text("Y").tag(1)
                    Text("Z").tag(2)
                }.pickerStyle(.segmented).onChange(of: edit.surfaceAxis) { _, _ in edit.refreshSurface() }
                }
                if let issue = edit.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            } else {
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
                    Text(edit.surfaceTool == .merge ? "Merge at the selection center" : "Inspect the preview before applying.")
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
                            if op != .scale || value >= 0.001 { edit.update(value, snap: false) }
                        }
                        keypad = false
                    }
                    .presentationCompactAdaptation(.popover)
                }
                if edit.surfaceTool == .cut { Text("Slide %") } else if op == .move {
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
                                  set: { edit.update($0) }), in: edit.range)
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
            HStack {
                Button("Cancel") { edit.finish(false) }
                Spacer()
                Button("Apply") { edit.finish(true) }.buttonStyle(.borderedProminent)
                    .disabled(edit.surfaceTool != nil && edit.surfaceResult == nil)
            }
        }.padding().frame(width: 266).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func increments(_ op: MeshAction) -> [Float] {
        if edit.surfaceTool == .cut { return [0.01,0.05,0.1,0.25] }
        switch op {
        case .move: return [0.001,0.01,0.1,1]
        case .rotate: return [1,5,15,45,90]
        case .scale: return [0.01,0.1,0.25]
        }
    }
}
