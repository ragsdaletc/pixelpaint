import SwiftUI

struct SmartMaterialLibrary: View {
    let doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var items: [SmartMaterial] = []
    @State private var search = ""
    @State private var failure = ""
    @State private var deleting: SmartMaterial?

    private func reload() {
        do { items = try SmartMaterial.list() }
        catch { failure = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            List {
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                if items.isEmpty {
                    ContentUnavailableView("No smart materials", systemImage: "square.stack.3d.up",
                        description: Text("Open the … menu on a layer or group and choose Save as smart material."))
                } else {
                    Section {
                        ForEach(items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                            Button {
                                do {
                                    try doc.applySmartMaterial(item)
                                    dismiss()
                                } catch { failure = error.localizedDescription }
                            } label: {
                                Label(item.name, systemImage: "folder.badge.plus")
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) { deleting = item }
                            }
                        }
                    } footer: {
                        Text("Tap to add an editable group. Changes here won’t affect the saved material. Swipe to delete a saved copy.")
                    }
                }
            }
            .navigationTitle("Smart materials")
            .searchable(text: $search)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { reload() }
            .alert("Delete saved material?", isPresented: Binding(get: { deleting != nil },
                set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("Delete", role: .destructive) {
                    do { try FileManager.default.removeItem(at: item.id); reload() }
                    catch { failure = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in Text("Existing copies of “\(item.name)” in projects will be kept.") }
        }
    }
}
