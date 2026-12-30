import Foundation

enum LibraryTab: String, CaseIterable, Identifiable {
    case brushes, palettes, materials, graphs, nodes, shaders
    var id: Self { self }
    var title: String {
        switch self {
        case .brushes: return "Brushes"
        case .palettes: return "Palettes"
        case .materials: return "Materials"
        case .graphs: return "Graphs"
        case .nodes: return "My nodes"
        case .shaders: return "Shaders"
        }
    }
}

/// Anything the Library keeps.
enum LibraryItem: Identifiable {
    case brush(BrushMaterial), palette(Palette), material(SmartMaterial), graph(NodePreset), node(CustomNode)
    /// A material's shader, or a post process.
    case shader(NodePreset)

    var name: String {
        switch self {
        case .brush(let b): return b.name
        case .palette(let p): return p.name
        case .material(let m): return m.name
        case .graph(let g): return g.name
        case .node(let n): return n.name
        case .shader(let s): return s.name
        }
    }

    /// Came with the app: it can't be renamed or deleted.
    var builtIn: Bool {
        switch self {
        case .brush(let b): return BrushMaterial.builtIn.contains { $0.id == b.id }
        case .palette(let p): return p.builtIn
        case .material(let m): return m.builtIn
        case .graph(let g), .shader(let g): return g.builtIn
        case .node: return false
        }
    }

    var id: String {
        // What comes with the app is made anew each time it opens, so its name is what lasts.
        if builtIn, case .material = self {} else if builtIn { return tab.rawValue + ".builtin." + name }
        switch self {
        case .brush(let b): return "brush." + b.id.uuidString
        case .palette(let p): return "palette." + p.id.uuidString
        case .material(let m): return "material." + m.key
        case .graph(let g): return "graph." + g.id.uuidString
        case .node(let n): return "custom." + n.id.uuidString
        case .shader(let s): return "shader." + s.id.uuidString
        }
    }

    var tab: LibraryTab {
        switch self {
        case .brush: return .brushes
        case .palette: return .palettes
        case .material: return .materials
        case .graph: return .graphs
        case .node: return .nodes
        case .shader: return .shaders
        }
    }

    /// The kinds of node in a graph or a node of yours, in the order they were added.
    var kinds: [NodeKind] {
        let nodes: [GraphNode]
        switch self {
        case .graph(let g), .shader(let g): nodes = g.graph.flattenedNodes()
        case .node(let n): nodes = n.node.subgraph?.flattenedNodes() ?? []
        default: return []
        }
        var out = [NodeKind]()
        for kind in nodes.map(\.kind) where !out.contains(kind) && !kind.isOutput && kind != .frame { out.append(kind) }
        return out
    }
}

/// Starred things, wherever they are listed.
enum LibraryFavorites {
    static let key = "library.favorites"
    /// The node search keeps its own list, which includes the app's nodes.
    static let nodeKey = "nodes.favorites.v1"
    static var store = UserDefaults.standard

    private static func names(_ key: String) -> Set<String> {
        Set((store.string(forKey: key) ?? "").split(separator: "|").map(String.init))
    }

    static func contains(_ item: LibraryItem) -> Bool {
        switch item {
        case .material(let m): return m.favorite
        case .brush(let b) where !item.builtIn: return b.favorite == true
        case .node: return names(nodeKey).contains(item.id)
        default: return names(key).contains(item.id)
        }
    }

    static func set(_ item: LibraryItem, _ on: Bool) {
        let list: String
        if case .node = item { list = nodeKey } else { list = key }
        var all = names(list)
        if on { all.insert(item.id) } else { all.remove(item.id) }
        store.set(all.sorted().joined(separator: "|"), forKey: list)
    }
}

/// Asks for the Library to be shown.
struct LibraryRequest: Identifiable {
    let id = UUID()
    var tab: LibraryTab
    /// Puts one of your nodes into the open graph.
    var place: ((CustomNode) -> Void)?
}

extension PaintDocument {
    /// Shows the Library once the popover that asked for it has gone: only one can be up at a time.
    func openLibrary(_ tab: LibraryTab) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.library = LibraryRequest(tab: tab) }
    }

    /// Everything in one tab: favorites first, then your own, then what came with the app.
    func libraryItems(_ tab: LibraryTab) throws -> [LibraryItem] {
        let all: [LibraryItem]
        switch tab {
        case .brushes: all = (savedPresets + BrushMaterial.builtIn).map { .brush($0) }
        case .palettes: all = (userPalettes + Palette.builtIns).map { .palette($0) }
        case .materials: all = (try SmartMaterial.list() + SmartMaterial.starters(self)).map { .material($0) }
        case .graphs: all = Self.ownFirst(NodePresetStore.load()).map { .graph($0) }
        case .shaders: all = Self.ownFirst(NodePresetStore.load(.shader)).map { .shader($0) }
        case .nodes: all = customNodes.map { .node($0) }
        }
        let starred = all.map { LibraryFavorites.contains($0) }
        return zip(all, starred).filter { $0.1 }.map { $0.0 } + zip(all, starred).filter { !$0.1 }.map { $0.0 }
    }

    private static func ownFirst(_ presets: [NodePreset]) -> [NodePreset] {
        presets.filter { !$0.builtIn } + presets.filter { $0.builtIn }
    }

    func setFavorite(_ item: LibraryItem, _ on: Bool) {
        switch item {
        case .brush(let b) where !item.builtIn:
            if (savedPresets.first { $0.id == b.id }?.favorite == true) != on { toggleBrushFavorite(b.id) }
        case .material(let m): m.favorite = on
        default: LibraryFavorites.set(item, on)
        }
    }

    func rename(_ item: LibraryItem, to name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !item.builtIn else { return }
        switch item {
        case .brush(let b): renamePreset(b.id, to: title)
        case .palette(let p):
            guard let i = userPalettes.firstIndex(where: { $0.id == p.id }) else { return }
            userPalettes[i].name = title
            PaletteStore.save(userPalettes)
        case .material(let m): try m.rename(to: title)
        case .graph(var g):
            g.name = title
            try NodePresetStore.save(g)
        case .shader(var s):
            s.name = title
            try NodePresetStore.save(s, .shader)
        case .node(let n): renameCustomNode(n.id, to: title)
        }
    }

    func delete(_ item: LibraryItem) throws {
        guard !item.builtIn else { return }
        setFavorite(item, false)
        switch item {
        case .brush(let b): deletePreset(b.id)
        case .palette(let p):
            userPalettes.removeAll { $0.id == p.id }
            if activePaletteID == p.id { activePaletteID = nil }
            PaletteStore.save(userPalettes)
        case .material(let m): try FileManager.default.removeItem(at: m.id)
        case .graph(let g): NodePresetStore.delete(g.id)
        case .shader(let s): NodePresetStore.delete(s.id, .shader)
        case .node(let n): deleteCustomNode(n.id)
        }
    }

    /// Why a tap on this can't do anything now, if it can't.
    func libraryBlock(_ item: LibraryItem, placing: Bool) -> String? {
        switch item {
        case .brush, .palette: return nil
        case .material, .graph: return editingNodes == nil ? nil : "Close the node graph to add this as a layer."
        case .shader(let s):
            return editingNodes == nil ? nil : s.graph.isPost ? "Close the node graph to use another post process."
                : "Close the node graph to give this shader to a material."
        case .node: return placing ? nil : "Open a node layer's graph to place your nodes."
        }
    }

    /// Paints with it, or adds it to the layers.
    func use(_ item: LibraryItem) throws {
        switch item {
        case .brush(let b):
            applyPreset(b)
            if ![.brush, .eraser].contains(tool) { tool = .brush }
            flash("Brush: \(b.name).")
        case .palette(let p):
            activePaletteID = p.id
            flash("Palette: \(p.name).")
        case .material(let m):
            try applySmartMaterial(m)
            flash("Added \(m.name).")
        case .graph(let g): addNodeLayer(from: g)
        case .shader(let s) where s.graph.isPost:
            setPost(ShaderGraph(graph: s.graph.withFreshIDs()))
            flash("The post process is \(s.name). It's in the View menu, under Shaders.")
        case .shader(let s):
            let m = activeMaterialObject
            setShader(ShaderGraph(graph: s.graph.withFreshIDs()), for: m)
            flash("\(m.name) has the shader \(s.name).")
        case .node: break
        }
    }
}

extension SmartMaterial {
    /// The name is part of the file's name, so its star and category move along.
    func rename(to name: String) throws {
        let title = name.replacingOccurrences(of: "/", with: "-")
        guard !title.isEmpty, title.utf8.count <= 200 else { throw CocoaError(.fileWriteInvalidFileName) }
        let target = id.deletingLastPathComponent().appendingPathComponent(String(id.lastPathComponent.prefix(36)) + "-" + title + ".ppmat")
        guard target != id else { return }
        let star = favorite, group = category
        try FileManager.default.moveItem(at: id, to: target)
        favorite = false
        UserDefaults.standard.removeObject(forKey: "category." + key)
        let moved = SmartMaterial(id: target)
        moved.favorite = star
        moved.category = group
    }
}
