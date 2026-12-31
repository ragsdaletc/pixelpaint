import SwiftUI

enum BrowserMode: String, Identifiable {
    case add, find
    var id: String { rawValue }
}

struct NodeLocation: Identifiable {
    let path: [UUID]
    let node: UUID
    let title: String
    let trail: String
    let missing: Bool
    let keywords: String
    var id: UUID { NodeGraph.flatID(node, path: path) }

    static func index(_ root: NodeGraph, layers: [LayerNode], reader: UUID) -> [NodeLocation] {
        var results: [NodeLocation] = []
        func visit(_ graph: NodeGraph, _ path: [UUID], _ names: [String]) {
            // Resolve only this level. Group children get their own result rows.
            var local = graph
            local.images = root.images
            local.nodes.removeAll { $0.kind == .group }
            let issues = Set(NodeDependencies.unresolvedInputs(local, in: layers, layer: reader))
            var counts: [String: Int] = [:]
            for n in graph.nodes {
                let label = n.spec.label
                counts[label, default: 0] += 1
                let number = counts[label] ?? 1
                let title = number == 1 ? label : label + " · " + String(number)
                var terms = [title, n.kind.rawValue] + names
                if n.kind == .layerInput || n.kind == .anchorInput, case .layer(let id?) = n.value("layer"), let target = layers.find(id) {
                    terms.append(target.name)
                }
                results.append(NodeLocation(path: path, node: n.id, title: title,
                    trail: names.joined(separator: " › "), missing: issues.contains(n.id),
                    keywords: terms.joined(separator: " ")))
                if let child = n.subgraph { visit(child, path + [n.id], names + [title]) }
            }
        }
        visit(root, [], [])
        return results
    }

    static func matches(_ query: String, in terms: String) -> Bool {
        query.split(whereSeparator: { $0.isWhitespace }).allSatisfy {
            terms.localizedCaseInsensitiveContains(String($0))
        }
    }
}

extension WheelItem {
    var browserKey: String {
        switch self {
        case .kind(let k): return "kind." + k.rawValue
        case .custom(let c): return "custom." + c.id.uuidString
        case .anchor(let a): return "anchor." + a.ref.layer.uuidString + "." + a.ref.anchor
        }
    }
    var searchTerms: String {
        switch self {
        case .kind(let k): return ([title, k == .blend ? "Mix Lerp" : k == .partMask ? "Object Material Vertex group" : k == .switcher ? "Switch Choose" : k == .frame ? "Comment Label" : k == .image ? "Picture Project Projection" : k.shaderWords, k.rawValue, k.spec.category.rawValue] + k.spec.params.map { $0.label }).joined(separator: " ")
        case .custom: return title + " My nodes"
        case .anchor(let a): return title + " Anchor " + a.layerName
        }
    }
}

enum NodeLibrary {
    static let recentKey = "nodes.recent.v1"
    static func recording(_ key: String, in previous: [String]) -> [String] {
        [key] + Array(previous.filter { $0 != key }.prefix(7))
    }
    static func record(_ item: WheelItem) {
        let store = UserDefaults.standard
        store.set(recording(item.browserKey, in: store.stringArray(forKey: recentKey) ?? []), forKey: recentKey)
    }

    static func items(hasOutput: Bool, blocked: Set<NodeKind>, custom: [CustomNode], wire: WireDrop?,
                      use: GraphUse = .layer, anchors: [AnchorChoice] = []) -> [WheelItem] {
        WheelSlice.slices(for: use).flatMap {
            NodeWheel.items($0, hasOutput: hasOutput, blocked: blocked, custom: custom, wire: wire, use: use, anchors: anchors)
        }.filter { item in
            guard item.unusable(in: use) == nil else { return false }
            switch item {
            case .kind(let k): return !blocked.contains(k)
            case .anchor(let a): return !a.loops
            case .custom(let c): return !(c.node.subgraph?.flattenedNodes().contains { blocked.contains($0.kind) } ?? false)
            }
        }
    }
}

struct NodeBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nodes.favorites.v1") private var favorites = ""
    @State private var query = ""
    @State private var filter = 0
    @State private var issuesOnly = false
    let mode: BrowserMode
    let model: NodeWorkspaceModel
    let size: CGSize
    let items: [WheelItem]
    let locations: [NodeLocation]

    init(mode: BrowserMode, model: NodeWorkspaceModel, custom: [CustomNode], size: CGSize) {
        self.mode = mode
        self.model = model
        self.size = size
        items = mode == .add ? NodeLibrary.items(hasOutput: model.graph.outputNode != nil || !model.path.isEmpty,
            blocked: model.blockedKinds, custom: custom, wire: model.wheel?.wire, use: model.use, anchors: model.anchorChoices) : []
        locations = mode == .find ? model.locations : []
    }

    private var stars: Set<String> { Set(favorites.split(separator: "|").map(String.init)) }
    private var visible: [WheelItem] {
        let matches = items.filter { NodeLocation.matches(query, in: $0.searchTerms) }
        if filter == 2 {
            let recent = UserDefaults.standard.stringArray(forKey: NodeLibrary.recentKey) ?? []
            return recent.compactMap { key in matches.first { $0.browserKey == key } }
        }
        let keys = stars
        return matches.filter { item in
            if filter == 0 && query.isEmpty && item == .kind(.directionalBlur) { return false }
            return filter == 0 || keys.contains(item.browserKey)
        }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Group {
                if mode == .add { catalog } else { finder }
            }
            .sheetStyle()
            .navigationTitle(mode == .add ? "Add node" : "Find in graph")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: mode == .add ? "Node, category or parameter" : "Node, group or layer")
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }

    private var catalog: some View {
        let rows = visible
        return List {
            Segments("Show", selection: $filter, [(0, "All"), (1, "Favorites"), (2, "Recent")])
                .listRowBackground(Color.clear)
            if model.wheel?.wire != nil { Text("Compatible with this wire").font(.note) }
            if rows.isEmpty { Text("No matching nodes").foregroundStyle(Theme.dim) }
            ForEach(rows, id: \.browserKey) { item in
                HStack {
                    Button {
                        let drop = model.wheel
                        model.wheel = nil
                        model.add(item, at: drop?.graph ?? model.centerPoint(in: size), wire: drop?.wire)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Icon(item.icon).foregroundStyle(Theme.accent)
                            Text(item.title)
                            Spacer()
                            Text(category(item)).font(.note).foregroundStyle(Theme.dim)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button {
                        var keys = stars
                        if !keys.insert(item.browserKey).inserted { keys.remove(item.browserKey) }
                        favorites = keys.sorted().joined(separator: "|")
                    } label: {
                        Icon(stars.contains(item.browserKey) ? "starfull" : "star")
                            .frame(width: 44, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("Toggle favorite for " + item.title)
                }.listRowBackground(Theme.well)
            }
        }
    }

    private func category(_ item: WheelItem) -> String {
        switch item {
        case .kind(let k): return k.spec.category.rawValue.capitalized
        case .anchor(let a): return "Anchor in " + a.layerName
        case .custom: return "My nodes"
        }
    }

    private var finder: some View {
        let rows = locations.filter { (!issuesOnly || $0.missing) && NodeLocation.matches(query, in: $0.keywords) }
        return List {
            Toggle("Unresolved inputs only", isOn: $issuesOnly)
            if rows.isEmpty { Text("No matching nodes").foregroundStyle(Theme.dim) }
            ForEach(rows) { row in
                Button {
                    model.reveal(row, in: size)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(row.title)
                            Text(row.trail.isEmpty ? model.layerName : row.trail)
                                .font(.note).foregroundStyle(Theme.dim)
                        }
                        Spacer()
                        if row.missing { Icon("warning").foregroundStyle(Theme.warning) }
                        Icon("aim")
                    }
                }.listRowBackground(Theme.well)
            }
        }
    }
}
