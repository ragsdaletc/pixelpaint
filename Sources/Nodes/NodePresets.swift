import Foundation

struct NodePreset: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var graph: NodeGraph
    var builtIn: Bool
}

extension NodePreset {
    /// A copy of the graph for a new layer: fresh node ids, layer inputs unassigned, images kept.
    func graphForNewLayer() -> NodeGraph {
        var g = graph.withFreshIDs()
        for i in g.nodes.indices {
            for (key, value) in g.nodes[i].params {
                if case .layer = value { g.nodes[i].params[key] = .layer(nil) }
            }
        }
        return g
    }
}

/// App-wide presets, one JSON file per preset. Built-ins are never written or deleted.
enum NodePresetStore {
    /// Tests point this at a temporary folder.
    static var directoryOverride: URL?

    static var directory: URL {
        if let d = directoryOverride { return d }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NodePresets")
    }

    private static func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private static func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".json")
    }

    /// Built-in starters first, then the user's presets sorted by name.
    static func load() -> [NodePreset] {
        var mine: [NodePreset] = []
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let p = try? JSONDecoder().decode(NodePreset.self, from: data),
                  !p.builtIn else { continue }
            mine.append(p)
        }
        mine.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return NodeStarters.all + mine
    }

    static func save(_ p: NodePreset) throws {
        if p.builtIn { return }
        try ensureDirectory()
        let data = try JSONEncoder().encode(p)
        try data.write(to: fileURL(p.id), options: .atomic)
    }

    static func delete(_ id: UUID) {
        if NodeStarters.all.contains(where: { $0.id == id }) { return }
        try? FileManager.default.removeItem(at: fileURL(id))
    }
}
