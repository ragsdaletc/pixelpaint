import Foundation
import SwiftUI

/// Exposed parameters: node values starred in the workspace, shown in the layer settings.
/// Keys are "<node UUID>/<param name>" and live in each node's `exposed` set.
enum ExposedParams {
    struct Entry: Identifiable, Equatable {
        /// The group nodes from the root down to the level the node lives in (empty at the root).
        let path: [UUID]
        let key: String
        let node: UUID
        let param: String
        /// "<node label> · <param label>".
        let label: String
        let value: NodeValue
        var id: String { (path.map(\.uuidString) + ["|" + key]).joined(separator: "/") }
    }

    /// The node id and parameter name in a key, or nil if it isn't one.
    static func parseKey(_ key: String) -> (node: UUID, param: String)? {
        guard let slash = key.firstIndex(of: "/"),
              let id = UUID(uuidString: String(key[key.startIndex..<slash])) else { return nil }
        let name = String(key[key.index(after: slash)...])
        return name.isEmpty ? nil : (id, name)
    }

    /// One entry per exposed key, in graph order, then the node's parameter order, then its
    /// typed-in inputs in socket order. Skipped: keys whose node, parameter or input no longer
    /// exists, params hidden by their node's type, and inputs that are wired, not editable or
    /// not currently visible.
    static func entries(_ graph: NodeGraph) -> [Entry] {
        entries(graph, path: [], prefix: "")
    }

    /// Entries of the level at `path`, then (for each group, in graph order) its inner levels.
    /// Labels get "<group name> › " for each enclosing group.
    private static func entries(_ graph: NodeGraph, path: [UUID], prefix: String) -> [Entry] {
        var out: [Entry] = []
        for node in graph.nodes {
            if !node.exposed.isEmpty {
                out += levelEntries(node, in: graph, path: path, prefix: prefix)
            }
            if node.kind == .group, let sub = node.subgraph {
                out += entries(sub, path: path + [node.id], prefix: prefix + node.spec.label + " \u{203A} ")
            }
        }
        return out
    }

    private static func levelEntries(_ node: GraphNode, in graph: NodeGraph, path: [UUID], prefix: String) -> [Entry] {
        var out: [Entry] = []
        let spec = node.spec
        do {
            for p in spec.params where p.isVisible(in: node) && !(p.name == "image" && graph.projectsWire(node)) {
                let key = GraphEditing.exposedKey(node: node.id, param: p.name)
                guard node.exposed.contains(key) else { continue }
                out.append(Entry(path: path, key: key, node: node.id, param: p.name,
                                 label: prefix + spec.label + " \u{00B7} " + p.label, value: node.value(p.name)))
            }
            let inPrefix = node.id.uuidString + "/in:"
            let names = node.exposed.filter { $0.hasPrefix(inPrefix) }
                .map { String($0.dropFirst(inPrefix.count)) }
                .sorted { a, b in
                    let ia = inputIndex(a, spec), ib = inputIndex(b, spec)
                    return ia != ib ? ia < ib : a < b
                }
            for socket in names where isEditableInput(socket, of: node, in: graph) {
                out.append(Entry(path: path, key: GraphEditing.exposedKey(node: node.id, param: "in:" + socket),
                                 node: node.id, param: "in:" + socket,
                                 label: prefix + spec.label + " \u{00B7} " + socket, value: node.value("in:" + socket)))
            }
        }
        return out
    }

    /// The pin a socket name belongs to: "Vector.x" is part of "Vector".
    private static func pinName(_ socket: String) -> String {
        socket.split(separator: ".", maxSplits: 1).first.map(String.init) ?? socket
    }

    private static func inputIndex(_ socket: String, _ spec: NodeSpec) -> Int {
        let pin = pinName(socket)
        return spec.inputs.firstIndex { $0.name == pin } ?? Int.max
    }

    /// True while the typed-in input is one of the node's visible inputs (split pins show
    /// their components instead), editable and unwired.
    static func isEditableInput(_ socket: String, of node: GraphNode, in graph: NodeGraph) -> Bool {
        guard let spec = NodeSockets.visibleInputs(node).first(where: { $0.name == socket }),
              spec.editable else { return false }
        return graph.link(into: node.id, socket: socket) == nil
    }

    /// The entry's parameter spec with the combined label (so the shared controls show it).
    /// Typed-in inputs get a synthesized spec: no range, no clamping.
    static func spec(for entry: Entry, in graph: NodeGraph) -> ParamSpec? {
        guard let node = graph.subgraph(at: entry.path)?.node(entry.node) else { return nil }
        if entry.param.hasPrefix("in:") {
            let socket = String(entry.param.dropFirst(3))
            guard let pin = node.spec.inputs.first(where: { $0.name == pinName(socket) }) else { return nil }
            let def: NodeValue
            if socket != pin.name {
                var bare = node
                bare.inputValues = [:]
                def = .float(bare.inputDefault(socket).x)
            } else {
                let d = pin.defaultValue
                switch pin.type {
                case .color: def = .color(d)
                case .vector: def = .vector(SIMD3<Float>(d.x, d.y, d.z))
                default: def = .float(d.x)
                }
            }
            return ParamSpec(name: entry.param, label: entry.label, defaultValue: def,
                             range: nil, options: [], clamp: false)
        }
        guard let p = node.spec.params.first(where: { $0.name == entry.param }) else { return nil }
        return ParamSpec(name: p.name, label: entry.label, defaultValue: p.defaultValue,
                         range: p.range, options: p.options, clamp: p.clamp, limits: p.limits)
    }
}

/// The node layer's exposed parameters in the layer settings, above opacity. Gets values and
/// closures only; edits go through `PaintDocument.setExposedParam` (one undo step per drag).
struct ExposedParamsView: View {
    let graph: NodeGraph
    let layerRows: [LayerRowItem]
    let readable: Set<UUID>
    let palettes: [Palette]
    var activePaletteID: UUID?
    /// A material's shader or the post process instead of a node layer.
    var inShader = false
    let actions: (ExposedParams.Entry) -> ParamActions

    var body: some View {
        let entries = ExposedParams.entries(graph)
        VStack(alignment: .leading, spacing: 10) {
            if entries.isEmpty {
                Text(inShader ? "Star a setting in the graph to show it here." : "Star a node setting in the workspace to show it here.")
                    .font(.note)
                    .foregroundStyle(Theme.dim)
            }
            ForEach(entries) { e in
                if let spec = ExposedParams.spec(for: e, in: graph) {
                    control(e, spec)
                }
            }
        }
        .environment(\.nodePalettes, NodePaletteSet(palettes: palettes, activeID: activePaletteID))
    }

    @ViewBuilder
    private func control(_ e: ExposedParams.Entry, _ spec: ParamSpec) -> some View {
        let act = actions(e)
        let v = e.value
        switch spec.defaultValue {
        case .float:
            FloatControl(spec: spec, value: NodeCard.float(v), actions: act,
                         integer: graph.subgraph(at: e.path)?.node(e.node).map { NodeCard.isInteger($0, param: e.param) } ?? false)
        case .int:
            IntControl(spec: spec, value: NodeCard.int(v), actions: act)
        case .bool:
            BoolControl(spec: spec, value: NodeCard.bool(v), actions: act)
        case .option:
            OptionControl(spec: spec, value: NodeCard.option(v, spec), actions: act)
        case .color:
            ColorControl(spec: spec, value: NodeCard.color(v), actions: act)
        case .vector:
            VectorControl(spec: spec, value: NodeCard.vector(v), actions: act)
        case .ramp:
            RampControl(spec: spec, stops: NodeCard.ramp(v), actions: act)
        case .layer:
            LayerControl(spec: spec, value: NodeCard.layer(v), rows: layerRows, readable: readable, actions: act)
        case .palette:
            PaletteControl(spec: spec, value: NodeCard.palette(v), palettes: palettes, actions: act)
        case .image:
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.label)
                Text("Change the picture in the node workspace.")
                    .font(.note)
                    .foregroundStyle(Theme.dim)
            }
        }
    }
}
