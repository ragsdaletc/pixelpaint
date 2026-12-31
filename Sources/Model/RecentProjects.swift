import SwiftUI

/// A project file opened or saved before.
struct RecentProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var opened: Date
    var path: String
    /// Finds the file again, also after it was moved, and carries the right to open it.
    var bookmark: Data
}

/// The project files the start screen lists, newest first, with a small picture of each.
enum RecentProjects {
    static let limit = 40
    /// Tests point this at a temporary folder.
    static var directoryOverride: URL?

    static var directory: URL {
        directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecentProjects", isDirectory: true)
    }

    private static let lock = NSLock()
    private static var list: URL { directory.appendingPathComponent("list.json") }
    static func picture(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".png") }

    static func load() -> [RecentProject] {
        guard let data = try? Data(contentsOf: list) else { return [] }
        return (try? JSONDecoder().decode([RecentProject].self, from: data)) ?? []
    }

    private static func save(_ items: [RecentProject]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: list, options: .atomic) }
    }

    /// Puts a file at the top of the list. Nil when the system gives no lasting access to it.
    @discardableResult
    static func note(_ url: URL, at date: Date = Date()) -> UUID? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData() else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var items = load()
        let path = url.standardizedFileURL.path
        var item = RecentProject(name: url.deletingPathExtension().lastPathComponent, opened: date, path: path, bookmark: bookmark)
        if let old = items.firstIndex(where: { $0.path == path }) { item.id = items.remove(at: old).id }
        items.insert(item, at: 0)
        for old in items.dropFirst(limit) { try? FileManager.default.removeItem(at: picture(old.id)) }
        save(Array(items.prefix(limit)))
        return item.id
    }

    static func url(_ item: RecentProject) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: item.bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    /// Takes it off the list. The project file itself stays where it is.
    static func forget(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        save(load().filter { $0.id != id })
        try? FileManager.default.removeItem(at: picture(id))
    }
}

extension PaintDocument {
    /// After the project was opened from or written to `url`.
    func projectSettled(at url: URL, id: UUID?) {
        belongs(to: url, id: id)
        if let id { storePicture(id) }
    }

    /// The project takes its file's name.
    private func belongs(to url: URL, id: UUID?) {
        projectURL = url
        projectID = id
        let name = url.deletingPathExtension().lastPathComponent
        if !name.isEmpty { modelName = name }
    }

    /// Redraws the start screen's picture of this project.
    private func storePicture(_ id: UUID) {
        let mesh = paintMesh
        DispatchQueue.global(qos: .utility).async {
            let spots = ProjectPicture.trace(mesh)
            DispatchQueue.main.async {
                guard self.projectID == id else { return }
                let bytes = ProjectPicture.bytes(spots, materials: self.materials)
                DispatchQueue.global(qos: .utility).async {
                    try? ProjectPicture.image(bytes)?.pngData()?.write(to: RecentProjects.picture(id), options: .atomic)
                }
            }
        }
    }

    func openRecent(_ item: RecentProject) {
        guard let url = RecentProjects.url(item) else {
            errorMessage = "\u{201C}\(item.name)\u{201D} can't be found. It may have been moved or deleted."
            return
        }
        openProject(url: url)
    }

    /// Goes back to the file the autosaved session belongs to.
    func resume(_ session: ProjectFile.SessionRec) {
        if let id = session.project, let item = RecentProjects.load().first(where: { $0.id == id }),
           let url = RecentProjects.url(item) {
            belongs(to: url, id: id)
        }
        unsaved = session.unsaved
    }
}
