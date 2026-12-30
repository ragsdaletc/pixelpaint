import SwiftUI

/// Chooses what sits in each of the wheel's eight places, for every mode.
struct RadialEditor: View {
    enum Group: String, CaseIterable { case object = "Object", edit = "Edit", uv = "UV", paint = "Paint" }

    @Environment(\.dismiss) private var dismiss
    @State private var group: Group
    @State private var edit: RingSet
    @State private var uv: RingSet

    /// Opens on the wheel being used; nil is Paint.
    init(page: RingSet?) {
        _group = State(initialValue:page.map { $0.isUV ? .uv : $0 == .object ? .object : .edit } ?? .paint)
        _edit = State(initialValue:page.flatMap { $0.isUV || $0 == .object ? nil : $0 } ?? .vertex)
        _uv = State(initialValue:page.flatMap { $0.isUV ? $0 : nil } ?? .island)
    }

    /// The wheel a workspace is showing now.
    static func page(_ workspace: WorkspaceMode, _ doc: PaintDocument) -> RingSet? {
        switch workspace {
        case .paint: return nil
        case .model: return RingSet(doc.currentEditor?.mode ?? .object)
        case .uv: return RingSet(doc.currentEditor?.uvEditor?.mode ?? .island)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Segments("Mode",selection:$group,Group.allCases.map { ($0,$0.rawValue) })
                    .listRowBackground(Color.clear)
                switch group {
                case .object: ring(.object)
                case .edit:
                    components(RingSet.vertex.modes,$edit)
                    ring(edit)
                case .uv:
                    components(RingSet.uv,$uv)
                    ring(uv)
                case .paint:
                    WheelEditor(key:RadialAction.storageKey,defaults:RadialAction.defaults,
                                choices:RadialAction.allCases,children:\.children)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .sheetStyle()
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Radial menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func components(_ pages: [RingSet], _ choice: Binding<RingSet>) -> some View {
        Segments("Selection",selection:choice,pages.map { ($0,$0.title) }).listRowBackground(Color.clear)
    }

    private func ring(_ page: RingSet) -> some View {
        WheelEditor(key:page.key,defaults:page.defaults,choices:page.choices,children:page.children).id(page)
    }
}

private struct WheelEditor<Action: WheelAction>: View {
    private struct Row: Identifiable {
        let id: String
        let place: Int
        let action: Action?
    }
    let defaults: [Action]
    let choices: [Action]
    let children: (Action) -> [Action]
    @AppStorage private var raw: String

    init(key: String, defaults: [Action], choices: [Action], children: @escaping (Action) -> [Action]) {
        self.defaults = defaults
        self.choices = choices
        self.children = children
        _raw = AppStorage(wrappedValue:"",key)
    }

    private var slots: [Action?] { Wheel.decode(raw,defaults:defaults,choices:choices) }

    var body: some View {
        let slots = self.slots
        let rows = slots.enumerated().map { Row(id:$1?.rawValue ?? "empty \($0)",place:$0,action:$1) }
        let spare = choices.filter { !slots.contains($0) }
        let full = !slots.contains(nil)
        Group {
        Section {
            ForEach(rows) { row in
                HStack {
                    Text(Wheel.positions[row.place]).foregroundStyle(Theme.dim).frame(width:110,alignment:.leading)
                    if let action = row.action { label(action) } else { Text("Empty").foregroundStyle(Theme.dim) }
                }.deleteDisabled(row.action == nil)
            }
            .onMove { from,to in
                var next = slots
                next.move(fromOffsets:from,toOffset:to)
                raw = Wheel.encode(next)
            }
            .onDelete { places in
                var next = slots
                for i in places { next[i] = nil }
                raw = Wheel.encode(next)
            }
        } header: { Text("On the wheel") } footer: {
            Text("Drag to reorder. Removing a tool leaves its place empty. "
                 + "Squeeze the Pencil or press and hold a finger to open the wheel, then tap a tool.")
        }
        Section {
            ForEach(spare,id:\.self) { action in
                Button { raw = Wheel.encode(Wheel.adding(action,to:slots)) } label: { label(action) }.disabled(full)
            }
        } header: { Text("Add") } footer: {
            Text(full ? "The wheel is full. Remove a tool to make room." : "Goes in the first empty place.")
        }
        Section {
            Button("Reset to defaults") { raw = "" }.disabled(raw.isEmpty)
        }
        }.listRowBackground(Theme.well)
    }

    private func label(_ action: Action) -> some View {
        let inside = children(action)
        return Label {
            VStack(alignment:.leading,spacing:2) {
                Text(action.title)
                if !inside.isEmpty {
                    Text(inside.map(\.title).joined(separator:", ")).font(.note).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        } icon: { Icon(action.icon) }
    }
}
