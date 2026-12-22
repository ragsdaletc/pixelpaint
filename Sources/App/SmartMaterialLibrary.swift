import SwiftUI
import UniformTypeIdentifiers

struct SmartMaterialLibrary: View {
    let doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var items: [SmartMaterial] = []
    @State private var search = ""
    @State private var category = "All"
    @State private var favorites = false
    @State private var importing = false
    @State private var failure = ""
    @State private var deleting: SmartMaterial?

    private func reload() {
        do { items = try SmartMaterial.starters(doc) + SmartMaterial.list() }
        catch { failure = error.localizedDescription }
    }

    private var filtered: [SmartMaterial] {
        items.filter { item in
            (!favorites || item.favorite) && (category == "All" || item.category == category)
                && (search.isEmpty || item.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                if filtered.isEmpty {
                    ContentUnavailableView("No matching materials", systemImage: "square.stack.3d.up",
                        description: Text("Change filters or save a layer from its … menu."))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 14)], spacing: 14) {
                    ForEach(filtered) { item in card(item) }
                }.padding()
                Text("Tap a sphere to add an editable group. Surface effects adapt to your model.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Smart materials")
            .searchable(text: $search)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Picker("Category", selection: $category) {
                        ForEach(["All"] + SmartMaterial.categories, id: \.self) { Text($0) }
                    }.pickerStyle(.menu)
                    Button { favorites.toggle() } label: {
                        Image(systemName: favorites ? "star.fill" : "star")
                    }.accessibilityLabel("Favorites only")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Import", systemImage: "square.and.arrow.down") { importing = true }
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { reload() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try SmartMaterial.importFile(url)
                    category = "All"
                    favorites = false
                    search = ""
                    failure = ""
                    reload()
                } catch { failure = error.localizedDescription }
            }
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

    private func card(_ item: SmartMaterial) -> some View {
        VStack(spacing: 6) {
            HStack {
                Button { item.favorite.toggle(); reload() } label: {
                    Image(systemName: item.favorite ? "star.fill" : "star")
                }.accessibilityLabel(item.favorite ? "Unfavorite" : "Favorite")
                Spacer()
                Menu {
                    Picker("Category", selection: Binding(get: { item.category },
                        set: { item.category = $0; reload() })) {
                        ForEach(SmartMaterial.categories, id: \.self) { Text($0) }
                    }
                    ShareLink(item: item.id) { Label("Export material", systemImage: "square.and.arrow.up") }
                    if !item.builtIn {
                        Button("Delete", role: .destructive) { deleting = item }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }.font(.title3)
            Button {
                do { try doc.applySmartMaterial(item); dismiss() }
                catch { failure = error.localizedDescription }
            } label: {
                VStack {
                    MaterialSphere(item: item).frame(width: 108, height: 108)
                    Text(item.name).font(.headline).lineLimit(2)
                    Text(item.category + (item.builtIn ? " · Starter" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain)
        }
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct MaterialSphere: View {
    let item: SmartMaterial
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() }
            else if failed { Image(systemName: "exclamationmark.triangle") }
            else { ProgressView() }
        }
        .task(id: item.id) {
            let preset = item
            let result: UIImage? = await withCheckedContinuation { continuation in
                MaterialPreview.queue.async { continuation.resume(returning: MaterialPreview.image(preset)) }
            }
            if !Task.isCancelled { image = result; failed = result == nil }
        }
    }
}
