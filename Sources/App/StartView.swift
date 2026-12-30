import SwiftUI

/// What the app opens with: the last session, projects used before, and the ways to begin another.
struct StartView: View {
    static let key = "start.show"

    @Bindable var doc: PaintDocument
    /// Shows the file picker for a project or a model.
    let pick: (ImportMode) -> Void
    /// Opens a project from the list.
    let open: (RecentProject) -> Void
    let new: () -> Void
    let close: () -> Void

    @AppStorage(StartView.key) private var atLaunch = true
    @State private var recents = [RecentProject]()
    @State private var current: UIImage?
    @State private var search = ""
    @State private var waiting: Next?

    private enum Next: Identifiable {
        case new, pick(ImportMode), open(RecentProject)
        var id: String {
            switch self {
            case .new: return "new"
            case .pick(let mode): return "pick\(mode)"
            case .open(let item): return item.id.uuidString
            }
        }
    }

    private var shown: [RecentProject] {
        recents.filter { $0.id != doc.projectID && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        HStack(spacing: 0) {
            side
            Theme.line.frame(width: 1)
            projects
        }
        .background(Theme.panel.ignoresSafeArea())
        .onAppear { recents = RecentProjects.load() }
        .task { await drawCurrent() }
        .alert("Replace unsaved changes?", isPresented: Binding(get: { waiting != nil }, set: { if !$0 { waiting = nil } }),
               presenting: waiting) { next in
            Button("Cancel", role: .cancel) {}
            Button("Continue", role: .destructive) { go(next) }
        } message: { _ in
            Text("\(doc.modelName) has changes that aren't saved to a file. Go back to it and save first to keep them.")
        }
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PixelPaint").font(.title.bold()).padding(.bottom, 14)
            choice("New", "newlayer") { ask(.new) }
            choice("Open…", "folder") { ask(.pick(.project)) }
            choice("Import model…", "cube") { ask(.pick(.model)) }
            Spacer()
            Toggle("Show when the app opens", isOn: $atLaunch).font(.item)
        }
        .padding(24)
        .frame(width: 290)
        .frame(maxHeight: .infinity)
        .background(Theme.bar.ignoresSafeArea())
    }

    private func choice(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Icon(icon)
                Text(title).font(.panelTitle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: 52)
            .background(Theme.well, in: Stepped(.medium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var projects: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Continue").font(.panelTitle)
                Button(action: close) {
                    HStack(spacing: 18) {
                        picture(current).frame(width: 208, height: 156)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(doc.modelName).font(.title3.bold()).lineLimit(2)
                            Text(status).font(.item).foregroundStyle(Theme.dim)
                        }
                        Spacer(minLength: 0)
                        Icon("right").padding(.trailing, 8)
                    }
                    .padding(12)
                    .background(Theme.well, in: Stepped(.large))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue \(doc.modelName)")
                HStack {
                    Text("Recent projects").font(.panelTitle)
                    Spacer()
                    if recents.count > 8 { SearchField(prompt: "Search", text: $search).frame(width: 240) }
                }
                .padding(.top, 12)
                if shown.isEmpty {
                    Text(recents.isEmpty || search.isEmpty ? "Projects you open or save appear here." : "No matching projects.")
                        .font(.item).foregroundStyle(Theme.dim)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                    ForEach(shown) { card($0) }
                }
            }
            .padding(28)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var status: String {
        if doc.unsaved { return doc.projectURL == nil ? "Not saved to a file yet" : "Has unsaved changes" }
        return doc.projectURL == nil ? "Last session" : "Saved"
    }

    private func card(_ item: RecentProject) -> some View {
        Button { ask(.open(item)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                RecentPicture(id: item.id).aspectRatio(4 / 3, contentMode: .fit)
                Text(item.name).font(.section).lineLimit(1)
                Text(item.opened.formatted(.relative(presentation: .named))).font(.note).foregroundStyle(Theme.dim)
            }
            .padding(10)
            .background(Theme.well, in: Stepped(.large))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Take off this list", icon: "minus") {
                RecentProjects.forget(item.id)
                recents = RecentProjects.load()
            }
        }
    }

    private func picture(_ image: UIImage?) -> some View {
        ZStack {
            Theme.canvas
            if let image { Image(uiImage: image).resizable().interpolation(.medium).scaledToFit() } else { Icon("cube").foregroundStyle(Theme.dim) }
        }
        .clipShape(Stepped(.medium))
    }

    private func ask(_ next: Next) {
        if doc.unsaved { waiting = next } else { go(next) }
    }

    private func go(_ next: Next) {
        switch next {
        case .new: new()
        case .pick(let mode): pick(mode)
        case .open(let item): open(item)
        }
    }

    private func drawCurrent() async {
        let mesh = doc.paintMesh
        let spots = await Task.detached(priority: .userInitiated) { ProjectPicture.trace(mesh) }.value
        guard !Task.isCancelled, !mesh.indices.isEmpty else { return }
        current = ProjectPicture.image(ProjectPicture.bytes(spots, materials: doc.materials))
    }
}

private struct RecentPicture: View {
    let id: UUID
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.canvas
            if let image { Image(uiImage: image).resizable().interpolation(.medium).scaledToFit() } else { Icon("cube").foregroundStyle(Theme.dim) }
        }
        .clipShape(Stepped(.medium))
        .task(id: id) {
            let file = RecentProjects.picture(id)
            image = await Task.detached { UIImage(contentsOfFile: file.path) }.value
        }
    }
}

/// A field that filters a list.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Icon("search", size: 16).foregroundStyle(Theme.dim)
            TextField(prompt, text: $text).textFieldStyle(.plain).autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Icon("close", size: 16).foregroundStyle(Theme.dim).frame(width: 28, height: 36) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.item).padding(.horizontal, 10).frame(height: 36).wellStyle()
    }
}
