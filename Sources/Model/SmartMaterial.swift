import Foundation

struct SmartMaterial: Identifiable {
    let id: URL
    var name: String { String(id.deletingPathExtension().lastPathComponent.dropFirst(37)) }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartMaterials", isDirectory: true)
    }

    static func list(in folder: URL = directory) throws -> [SmartMaterial] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "ppmat" }
            .map { SmartMaterial(id: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func save(_ snapshot: ProjectFile.Snapshot, named name: String, in folder: URL = directory) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !title.isEmpty, title.utf8.count <= 200 else { throw CocoaError(.fileWriteInvalidFileName) }
        let file = folder.appendingPathComponent(UUID().uuidString + "-" + title + ".ppmat")
        try ProjectFile.encode(snapshot).write(to: file, options: .atomic)
    }

    func read() throws -> PaintMaterial {
        let decoded = try ProjectFile.decode(Data(contentsOf: id))
        guard let material = decoded.materials.first, material.layers.count == 1 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return material
    }
}

extension PaintDocument {
    /// The decoded tree belongs exclusively to this insertion. Assign all new
    /// layer IDs before visiting graphs so forward references also work.
    func applySmartMaterial(_ preset: SmartMaterial) throws {
        let source = try preset.read()
        let m = activeMaterialObject
        var root = source.layers[0]
        if source.width != m.width || source.height != m.height {
            root = root.resized(width: m.width, height: m.height, smooth: m.smooth)
        }
        let protected = LayerNode.rawGraphInputs(in: [root])
        root.upgradeGraphs(width: m.width, height: m.height, preserving: protected)
        var ids: [UUID: UUID] = [:]
        func allocate(_ layer: inout LayerNode) {
            let fresh = UUID()
            ids[layer.id] = fresh
            layer.id = fresh
            for i in layer.children.indices { allocate(&layer.children[i]) }
        }
        allocate(&root)
        var graphs: [UUID: Set<UUID>] = [:]
        func prepare(_ layer: inout LayerNode) throws {
            if let graph = layer.nodeGraph {
                let copy = graph.withFreshIDs().remappingLayers(ids)
                layer.nodeGraph = copy
                graphs[layer.id] = Set(copy.nodes.map { $0.id })
            }
            if !layer.sources.isEmpty {
                guard refreshSources(&layer, all: true) else { throw SmartMaterialError.projection }
            } else if let originals = layer.mappingSource {
                let map = layer.mapping.projection == .uv ? nil : positionMap(for: activeMaterial)
                if let map, !map.covered.contains(true) { throw SmartMaterialError.projection }
                let bounds = mesh.bounds()
                let size = bounds.max - bounds.min
                layer.images = layer.mapping.render(originals, width: m.width, height: m.height,
                    map: map, center: (bounds.min + bounds.max) / 2, extent: max(size.x, size.y, size.z), smooth: m.smooth)
            }
            for i in layer.children.indices { try prepare(&layer.children[i]) }
        }
        try prepare(&root)
        if !root.isGroup { root = .group(name: preset.name, children: [root]) }
        root.name = preset.name
        root.isExpanded = true
        let old = m.layers
        m.insertAboveActive(root)
        let candidate = m.layers
        m.layers = old
        guard !NodeDependencies.introducesCycle(from: old, to: candidate) else { throw SmartMaterialError.cycle }
        editLayers { material in
            material.layers = candidate
            material.activeLayerID = root.id
            material.editingMask = false
            material.maskView = false
        }
        for (layer, changed) in graphs { nodes.markGraphChanged(layer: layer, nodes: changed) }
    }
}

enum SmartMaterialError: LocalizedError {
    case projection, cycle
    var errorDescription: String? {
        switch self {
        case .projection: return "Model projection requires UV coverage."
        case .cycle: return NodeDependencies.selfReadMessage
        }
    }
}
