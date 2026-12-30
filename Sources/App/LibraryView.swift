import SwiftUI
import UniformTypeIdentifiers

/// Brushes, palettes, materials, graphs and your own nodes, all searched, starred, renamed and deleted the same way.
struct LibraryView: View {
    @Bindable var doc: PaintDocument
    let request: LibraryRequest
    @Environment(\.dismiss) private var dismiss
    @State private var tab: LibraryTab
    @State private var items = [LibraryItem]()
    @State private var search = ""
    @State private var starred = false
    @State private var category = "All"
    @State private var failure = ""
    @State private var importing = false
    @State private var renaming: LibraryItem?
    @State private var saving = false
    @State private var name = ""
    @State private var deleting: LibraryItem?

    init(doc: PaintDocument, request: LibraryRequest) {
        self.doc = doc
        self.request = request
        _tab = State(initialValue: request.tab)
    }

    private var shown: [LibraryItem] {
        items.filter { item in
            if starred && !LibraryFavorites.contains(item) { return false }
            if category != "All", case .material(let m) = item, m.category != category { return false }
            return search.isEmpty || item.name.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !failure.isEmpty { Text(failure).font(.item).foregroundStyle(Theme.danger) }
                    if shown.isEmpty { empty }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        ForEach(shown) { card($0) }
                    }
                }
                .padding(16)
            }
        }
        .buttonStyle(.words)
        .foregroundStyle(Theme.ink, Theme.dim, Theme.dim.opacity(0.6))
        .tint(Theme.accent)
        .background(Theme.panel.ignoresSafeArea())
        .onAppear { reload() }
        .onChange(of: tab) { _, _ in
            category = "All"
            failure = ""
            reload()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: types) { result in
            guard case .success(let url) = result else { return }
            bring(url)
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("Name", text: $name)
            Button("Rename") { attempt { try doc.rename(item, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Save the brush", isPresented: $saving) {
            TextField("Name", text: $name)
            Button("Save") { attempt { doc.savePreset(named: name) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps its tip, size, stroke settings and what it paints.")
        }
        .alert("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Delete", role: .destructive) { attempt { try doc.delete(item) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("What was already made with it in your projects stays.") }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Library").font(.panelTitle)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.main)
            }
            Segments("Library", selection: $tab, LibraryTab.allCases.map { ($0, $0.title) })
            HStack(spacing: 8) {
                SearchField(prompt: "Search \(tab.title.lowercased())", text: $search)
                ToggleIcon(on: starred, systemImage: starred ? "starfull" : "star", label: "Favorites only") { starred.toggle() }
                switch tab {
                case .brushes:
                    Button("Save brush") {
                        name = ""
                        saving = true
                    }.buttonStyle(.panel)
                case .palettes:
                    Button("New") { attempt { doc.newPalette() } }.buttonStyle(.panel)
                    Button("Import") { importing = true }.buttonStyle(.panel)
                case .materials:
                    Menu {
                        Picker("Category", selection: $category) {
                            ForEach(["All"] + SmartMaterial.categories, id: \.self) { Text($0) }
                        }
                    } label: { BarMenuLabel(text: category) }
                    .accessibilityLabel("Category")
                    Button("Import") { importing = true }.buttonStyle(.panel)
                case .graphs, .nodes, .shaders:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Icon("library")
            Text(items.isEmpty ? "Nothing here yet" : "Nothing matches").font(.panelTitle)
            Text(items.isEmpty ? hint : "Change the search or turn off favorites.")
                .font(.note).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }

    private var hint: String {
        switch tab {
        case .brushes: return "Set up a brush, then tap Save brush."
        case .palettes: return "Make a palette or import one."
        case .materials: return "Save a layer as a material from its menu."
        case .graphs: return "Open a node layer and tap Save preset."
        case .nodes: return "Group some nodes in a graph, then save the group from its menu."
        case .shaders: return "Open a material's shader or the post process and tap Save to Library."
        }
    }

    private func card(_ item: LibraryItem) -> some View {
        let block = doc.libraryBlock(item, placing: request.place != nil)
        let star = LibraryFavorites.contains(item)
        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                Button {
                    doc.setFavorite(item, !star)
                    reload()
                } label: {
                    Icon(star ? "starfull" : "star").foregroundStyle(star ? Theme.warning : Theme.dim)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(star ? "Unfavorite \(item.name)" : "Favorite \(item.name)")
                Spacer()
                if hasMenu(item) {
                    Menu { options(item) } label: {
                        Icon("more").foregroundStyle(Theme.dim).frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Options for \(item.name)")
                }
            }
            Button {
                if let block { failure = block } else { use(item) }
            } label: {
                VStack(spacing: 6) {
                    LibraryPicture(item: item).frame(height: 92)
                    Text(item.name).font(.section).lineLimit(1)
                    Text(detail(item)).font(.note).foregroundStyle(Theme.dim).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8).padding(.bottom, 12)
        .background(Theme.well, in: Stepped(.large))
        .overlay(Stepped(.large).strokeBorder(inUse(item) ? Theme.accent : .clear, lineWidth: 2).allowsHitTesting(false))
        .opacity(block == nil ? 1 : 0.75)
    }

    private func hasMenu(_ item: LibraryItem) -> Bool {
        if case .material = item { return true }
        return !item.builtIn
    }

    @ViewBuilder
    private func options(_ item: LibraryItem) -> some View {
        if !item.builtIn {
            Button("Rename", icon: "pencil") {
                name = item.name
                renaming = item
            }
        }
        if case .material(let m) = item {
            Picker("Category", selection: Binding(get: { m.category }, set: { m.category = $0; reload() })) {
                ForEach(SmartMaterial.categories, id: \.self) { Text($0) }
            }.pickerStyle(.menu)
            ShareLink(item: m.id) { Label("Export material", icon: "export") }
        }
        if !item.builtIn { Button("Delete", icon: "trash", role: .destructive) { deleting = item } }
    }

    private func detail(_ item: LibraryItem) -> String {
        let source = item.builtIn ? "Comes with the app" : "Yours"
        switch item {
        case .brush(let b):
            guard let setup = b.setup else { return b.channels.count == 1 ? b.channels.first?.label ?? source : "\(b.channels.count) channels" }
            return "\(setup.size) px, \(setup.dynamics.tip != nil ? "image tip" : setup.round ? "round" : "square")"
        case .palette(let p): return "\(p.colors.count) colors"
        case .material(let m): return m.category
        case .graph, .node: return source
        case .shader(let s): return s.graph.isPost ? "Post process" : "Material shader"
        }
    }

    private func inUse(_ item: LibraryItem) -> Bool {
        switch item {
        case .brush(let b): return doc.currentPreset?.id == b.id
        case .palette(let p): return doc.activePaletteID == p.id
        default: return false
        }
    }

    private func use(_ item: LibraryItem) {
        if case .node(let node) = item {
            request.place?(node)
            dismiss()
            return
        }
        do {
            try doc.use(item)
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    private func attempt(_ work: () throws -> Void) {
        failure = ""
        do { try work() } catch { failure = error.localizedDescription }
        reload()
    }

    private func reload() {
        do { items = try doc.libraryItems(tab) } catch {
            items = []
            failure = error.localizedDescription
        }
    }

    private var types: [UTType] { tab == .palettes ? PalettePanel.paletteTypes : [.data] }

    private func bring(_ url: URL) {
        search = ""
        starred = false
        category = "All"
        if tab == .palettes {
            attempt { doc.importPalette(url: url) }
            return
        }
        attempt {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try SmartMaterial.importFile(url)
        }
    }
}

/// What a thing in the Library looks like.
struct LibraryPicture: View {
    let item: LibraryItem

    var body: some View {
        switch item {
        case .brush(let b):
            HStack(spacing: 8) {
                BrushSwatch(preset: b)
                BrushSample(setup: b.setup ?? BrushSetup(dynamics: BrushDynamics(), size: 8, round: true,
                                                        pressure: PressureMode.size.rawValue, curve: .preset(.default)))
                    .frame(width: 112, height: 42)
            }
        case .palette(let p):
            let across = p.colors.count > 32 ? 12 : p.colors.count > 8 ? 8 : max(1, p.colors.count)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: across), spacing: 1) {
                ForEach(Array(p.colors.prefix(across * 6).enumerated()), id: \.offset) { _, c in
                    ColorPanel.color(c).frame(height: p.colors.count > 32 ? 11 : 16)
                }
            }
            .padding(.horizontal, 6)
        case .material(let m): MaterialSphere(item: m).frame(width: 88, height: 88)
        case .graph, .node, .shader:
            let kinds = item.kinds.filter { $0 != .shaderLayers && $0 != .sceneRead }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 3), spacing: 4) {
                ForEach(Array(kinds.prefix(6)), id: \.self) { kind in
                    Icon(kind.icon).foregroundStyle(Theme.ink)
                        .frame(width: 34, height: 34).background(Theme.canvas, in: Stepped(.small))
                }
            }
        }
    }
}

struct MaterialSphere: View {
    let item: SmartMaterial
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() }
            else if failed { Icon("warning") }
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
