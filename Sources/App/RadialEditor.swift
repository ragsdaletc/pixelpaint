import SwiftUI

/// Choose and order the radial menu's slots.
struct RadialEditor: View {
    @AppStorage(RadialAction.storageKey) private var itemsRaw = RadialAction.encode(RadialAction.defaults)
    @Environment(\.dismiss) private var dismiss

    private var items: [RadialAction] { RadialAction.decode(itemsRaw) }

    @ViewBuilder private var paintOrder: some View {
        Section {
            ForEach(items) { a in
                Label(a.label, systemImage: a.icon)
            }
            .onMove { from, to in
                var list = items
                list.move(fromOffsets: from, toOffset: to)
                itemsRaw = RadialAction.encode(list)
            }
            .onDelete { offsets in
                var list = items
                list.remove(atOffsets: offsets)
                itemsRaw = RadialAction.encode(list)
            }
        } header: {
            Text("In the menu (\(items.count) of \(RadialAction.maxSlots))")
        } footer: {
            Text("The first one sits at the top; the rest go clockwise. Drag to reorder; swipe to remove. "
                 + "Squeeze the Pencil or press and hold a finger on the canvas to open the menu.")
        }
        Section("Add") {
            ForEach(RadialAction.allCases.filter { !items.contains($0) }) { a in
                Button {
                    itemsRaw = RadialAction.encode(items + [a])
                } label: {
                    Label(a.label, systemImage: a.icon)
                }
                .disabled(items.count >= RadialAction.maxSlots)
            }
        }
        Section {
            Button("Reset to defaults") { itemsRaw = RadialAction.encode(RadialAction.defaults) }
        }
    }

    @State private var workspace: String
    @State private var model = RingSet.object
    @State private var uv = RingSet.island
    @AppStorage("ring.nodes") private var order = ""

    init(start:String = "Paint") { _workspace = State(initialValue:start) }

    @ViewBuilder private var nodeOrder: some View {
        let slices = WheelSlice.ordered(order)
        Section("Categories clockwise from the top") {
            ForEach(slices,id:\.self) { slice in Label(slice.title,systemImage:slice.icon) }
                .onMove { from,to in
                    var changed = slices
                    changed.move(fromOffsets:from,toOffset:to)
                    order = changed.map(\.rawValue).joined(separator:",")
                }
            Button("Reset to defaults") { order = "" }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Workspace",selection:$workspace) {
                    ForEach(["Paint","Nodes","Model","UV"],id:\.self) { Text($0) }
                }.pickerStyle(.segmented)
                if workspace == "Nodes" { nodeOrder }
                else if workspace == "Paint" { paintOrder }
                else {
                    let page = workspace == "Model" ? model : uv
                    Picker("Selection",selection:workspace == "Model" ? $model : $uv) {
                        ForEach(page.modes,id:\.self) { Text($0.title) }
                    }.pickerStyle(.segmented)
                    RingSlots(page:page).id(page)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Radial menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct RingSlots: View {
    let page: RingSet
    @AppStorage private var order: String
    init(page:RingSet) {
        self.page = page
        _order = AppStorage(wrappedValue:"",page.key)
    }
    var body: some View {
        let items = page.decode(order)
        Section {
            ForEach(items.indices,id:\.self) { i in
                Picker(selection:Binding(get:{ items[i] },set:{ order = page.replacing(items,at:i,with:$0) })) {
                    ForEach(page.choices,id:\.self) { action in
                        Label(action.rawValue,systemImage:action.icon).tag(action)
                    }
                } label: {
                    Text(["Top","Top right","Right","Bottom right","Bottom","Bottom left","Left","Top left"][i])
                }.pickerStyle(.menu)
            }
            Button("Reset this mode") { order = "" }
        } header: { Text("Outer ring") } footer: {
            Text("Choosing a tool already on the ring swaps positions. Tap the center for Selection and again to go back.")
        }
    }
}
