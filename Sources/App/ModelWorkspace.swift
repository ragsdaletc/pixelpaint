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
    @State private var entry = ""
    @FocusState private var typing: Bool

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
                Button("Undo", systemImage: "arrow.uturn.backward") { doc.performUndo() }
                    .disabled(!doc.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { doc.performRedo() }
                    .disabled(!doc.canRedo)
            }
            .disabled(edit.action != nil)
            .padding()
            GeometryReader { geo in
                ZStack {
                    ModelViewport(edit: edit)
                    if let p = edit.wheel {
                        wheel.position(x: max(116,min(geo.size.width-116,p.x)),
                                       y: max(100,min(geo.size.height-100,p.y)))
                    }
                    if let action = edit.action {
                        controls(action)
                            .position(x: max(140,min(geo.size.width-140,geo.size.width-158+offset.width+dragging.width)),
                                      y: max(148,min(geo.size.height-148,geo.size.height/2+offset.height+dragging.height)))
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
                Text(edit.action != nil ? "Pencil drag to adjust" : edit.selection.isEmpty ? "Tap to select" : "\(edit.selection.count) selected · Hold for tools")
                    .font(.callout)
                Button("Clear") { edit.select(nil) }.disabled(edit.selection.isEmpty)
            }.padding().disabled(edit.action != nil)
        }
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
        .onChange(of: edit.value) { _, _ in if !typing { syncEntry() } }
    }

    private var wheel: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 180,height: 180)
            ForEach(Array(MeshAction.allCases.enumerated()), id: \.offset) { i, op in
                Button(op.rawValue) {
                    edit.start(op)
                    syncEntry()
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .offset(x: i == 0 ? 0 : i == 1 ? -64 : 64, y: i == 0 ? -66 : 42)
            }
            Button("Close", systemImage: "xmark.circle.fill") { edit.wheel = nil }
                .labelStyle(.iconOnly).font(.title)
        }.frame(width: 220,height: 188)
    }

    private func syncEntry() { entry = String(edit.value * edit.factor) }
    private var number: Float? {
        guard let x = Float(entry.replacingOccurrences(of: ",", with: ".")),
              x.isFinite, abs(x / edit.factor) <= 1_000_000,
              edit.action != .scale || x >= 0.001 else { return nil }
        return x / edit.factor
    }

    private func controls(_ op: MeshAction) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(op.rawValue).bold()
                Spacer()
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($dragging) { v, state, _ in state = v.translation }
                    .onEnded { v in
                        offset.width += v.translation.width
                        offset.height += v.translation.height
                    })
            Picker("Axis", selection: Binding(get: { edit.axis }, set: { axis in
                edit.axis = axis
                edit.update(edit.value, snap: false)
            })) {
                Text("X").tag(0)
                Text("Y").tag(1)
                Text("Z").tag(2)
            }.pickerStyle(.segmented)
            HStack {
                TextField("Value", text: $entry)
                    .keyboardType(.numbersAndPunctuation).focused($typing)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: entry) { _, _ in
                        if typing, let number { edit.update(number, snap: false) }
                    }
                    .onSubmit { typing = false }
                if op == .move {
                    Picker("Unit", selection: $edit.units) {
                        Text("m").tag(Float(1))
                        Text("cm").tag(Float(100))
                        Text("mm").tag(Float(1000))
                        Text("in").tag(Float(39.37008))
                        Text("ft").tag(Float(3.28084))
                    }.labelsHidden().onChange(of: edit.units) { _, _ in typing = false; syncEntry() }
                } else { Text(op == .rotate ? "°" : "×") }
            }
            Slider(value: Binding(get: { min(edit.range.upperBound,max(edit.range.lowerBound,edit.value)) },
                                  set: { typing = false; edit.update($0); syncEntry() }), in: edit.range)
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
            HStack {
                Button("Cancel") { typing = false; edit.finish(false) }
                Spacer()
                Button("Apply") {
                    typing = false
                    if let number { edit.update(number, snap: false) }
                    edit.finish(true)
                }.buttonStyle(.borderedProminent).disabled(number == nil)
            }
        }.padding().frame(width: 266).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func increments(_ op: MeshAction) -> [Float] {
        switch op {
        case .move: return [0.001,0.01,0.1,1]
        case .rotate: return [1,5,15,45,90]
        case .scale: return [0.01,0.1,0.25]
        }
    }
}
