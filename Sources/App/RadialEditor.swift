import SwiftUI

/// Choose and order the radial menu's slots.
struct RadialEditor: View {
    @AppStorage(RadialAction.storageKey) private var itemsRaw = RadialAction.encode(RadialAction.defaults)
    @Environment(\.dismiss) private var dismiss

    private var items: [RadialAction] { RadialAction.decode(itemsRaw) }

    var body: some View {
        NavigationStack {
            List {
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
