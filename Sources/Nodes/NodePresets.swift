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
        graph.withFreshIDs().unassigningLayers()
    }
}

extension NodeGraph {
    /// Layer params cleared at every depth.
    func unassigningLayers() -> NodeGraph { remappingLayers([:]) }

    func remappingLayers(_ ids: [UUID: UUID]) -> NodeGraph {
        var g = self
        for i in g.nodes.indices {
            for (key, value) in g.nodes[i].params {
                if case .layer(let id) = value { g.nodes[i].params[key] = .layer(id.flatMap { ids[$0] }) }
            }
            if let sub = g.nodes[i].subgraph { g.nodes[i].subgraph = sub.remappingLayers(ids) }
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

    private static var loggedOldFormat = false

    /// False for a preset whose graph was saved before the current format.
    private static func hasCurrentFormat(_ data: Data) -> Bool {
        struct Probe: Decodable {
            struct G: Decodable { let format: Int? }
            let graph: G?
        }
        let f = (try? JSONDecoder().decode(Probe.self, from: data))?.graph?.format ?? 0
        return f >= NodeGraph.formatVersion
    }

    /// Built-in starters first, then the user's presets sorted by name.
    static func load() -> [NodePreset] {
        var mine: [NodePreset] = []
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url) else { continue }
            guard hasCurrentFormat(data) else {
                if !loggedOldFormat {
                    loggedOldFormat = true
                    NSLog("NodePresetStore: skipping presets saved before graph format %d", NodeGraph.formatVersion)
                }
                continue
            }
            guard let p = try? JSONDecoder().decode(NodePreset.self, from: data),
                  !p.builtIn else { continue }
            mine.append(p)
        }
        mine.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return NodeStarters.all + mine
    }

    /// What "save as `name`" writes: a user preset with that name (any case) is replaced
    /// (its id kept); a starter's name gets " 2", " 3"… first, as starters can't be overwritten.
    static func preset(named name: String, graph: NodeGraph, existing: [NodePreset]) -> NodePreset {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        let starters = existing.filter { $0.builtIn }.map { $0.name }
        var chosen = name
        var k = 2
        while starters.contains(where: { same($0, chosen) }) {
            chosen = "\(name) \(k)"
            k += 1
        }
        let id = existing.first { !$0.builtIn && same($0.name, chosen) }?.id ?? UUID()
        return NodePreset(id: id, name: chosen, graph: graph, builtIn: false)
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
