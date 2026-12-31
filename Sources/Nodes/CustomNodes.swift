import Foundation

/// A group saved for reuse ("My nodes"). Carries the images its Image nodes point at.
struct CustomNode: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    /// A `.group` node.
    var node: GraphNode
    var images: [UUID: Data]

    /// Stores `group` under `name`, with the images it references at any depth (read from `graph`).
    static func make(name: String, group: GraphNode, from graph: NodeGraph) -> CustomNode {
        var node = group
        node.name = name
        let inner = NodeGraph(nodes: [node], links: [], images: [:])
        var images: [UUID: Data] = [:]
        for n in inner.flattenedNodes() {
            for value in n.params.values {
                if case .image(let id?) = value, let data = graph.images[id] { images[id] = data }
            }
        }
        return CustomNode(id: UUID(), name: name, node: node, images: images)
    }
}

/// App-wide custom nodes, one JSON file per node.
enum CustomNodeStore {
    /// Tests point this at a temporary folder.
    static var directoryOverride: URL?

    static var directory: URL {
        if let d = directoryOverride { return d }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CustomNodes")
    }

    private static func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".json")
    }

    /// Sorted by name, case-insensitive. Unreadable files are skipped.
    static func load() -> [CustomNode] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var out: [CustomNode] = []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let c = try? JSONDecoder().decode(CustomNode.self, from: data) else { continue }
            out.append(c)
        }
        out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return out
    }

    static func save(_ c: CustomNode) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(c)
        try data.write(to: fileURL(c.id), options: .atomic)
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    static func rename(_ id: UUID, to name: String) throws {
        guard let data = try? Data(contentsOf: fileURL(id)),
              var c = try? JSONDecoder().decode(CustomNode.self, from: data) else { return }
        c.name = name
        c.node.name = name
        try save(c)
    }
}

extension NodeGraph {
    /// Adds an independent copy of `c` at `position`: fresh ids at every depth, layer inputs
    /// unassigned. The node's images are merged in (existing keys kept).
    func inserting(_ c: CustomNode, at position: SIMD2<Float>) -> (graph: NodeGraph, id: UUID) {
        var wrapper = NodeGraph(nodes: [c.node], links: [], images: [:])
        wrapper = wrapper.withFreshIDs().unassigningLayers()
        var node = wrapper.nodes[0]
        node.position = position
        node.renewAnchors()
        var g = self
        g.nodes.append(node)
        for (k, v) in c.images where g.images[k] == nil { g.images[k] = v }
        return (g, node.id)
    }
}
