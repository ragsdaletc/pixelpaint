import Foundation
import SwiftUI

/// Exposed parameters: node values starred in the workspace, shown in the layer settings.
/// Keys are "<node UUID>/<param name>" and live in each node's `exposed` set.
enum ExposedParams {
    struct Entry: Identifiable, Equatable {
        let key: String
        let node: UUID
        let param: String
        /// "<node label> · <param label>".
        let label: String
        let value: NodeValue
        var id: String { key }
    }

    /// The node id and parameter name in a key, or nil if it isn't one.
    static func parseKey(_ key: String) -> (node: UUID, param: String)? {
        guard let slash = key.firstIndex(of: "/"),
              let id = UUID(uuidString: String(key[key.startIndex..<slash])) else { return nil }
        let name = String(key[key.index(after: slash)...])
        return name.isEmpty ? nil : (id, name)
    }

    /// One entry per exposed key, in graph order and then the node's parameter order.
    /// Keys whose node or parameter no longer exists are skipped.
    static func entries(_ graph: NodeGraph) -> [Entry] {
        var out: [Entry] = []
        for node in graph.nodes where !node.exposed.isEmpty {
            let spec = node.kind.spec
            for p in spec.params {
                let key = GraphEditing.exposedKey(node: node.id, param: p.name)
                guard node.exposed.contains(key) else { continue }
                out.append(Entry(key: key, node: node.id, param: p.name,
                                 label: spec.label + " \u{00B7} " + p.label, value: node.value(p.name)))
            }
        }
        return out
    }

    /// The entry's parameter spec with the combined label (so the shared controls show it).
    static func spec(for entry: Entry, in graph: NodeGraph) -> ParamSpec? {
        guard let node = graph.node(entry.node),
              let p = node.kind.spec.params.first(where: { $0.name == entry.param }) else { return nil }
        return ParamSpec(name: p.name, label: entry.label, defaultValue: p.defaultValue,
                         range: p.range, options: p.options)
    }
}

/// The node layer's exposed parameters in the layer settings, above opacity. Gets values and
/// closures only; edits go through `PaintDocument.setExposedParam` (one undo step per drag).
struct ExposedParamsView: View {
    let graph: NodeGraph
    let layerRows: [LayerRowItem]
    let readable: Set<UUID>
    let palettes: [Palette]
    let actions: (ExposedParams.Entry) -> ParamActions

    var body: some View {
        let entries = ExposedParams.entries(graph)
        VStack(alignment: .leading, spacing: 10) {
            if entries.isEmpty {
                Text("Star a node setting in the workspace to show it here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                if let spec = ExposedParams.spec(for: e, in: graph) {
                    control(e, spec)
                }
            }
        }
    }

    @ViewBuilder
    private func control(_ e: ExposedParams.Entry, _ spec: ParamSpec) -> some View {
        let act = actions(e)
        let v = e.value
        switch spec.defaultValue {
        case .float:
            FloatControl(spec: spec, value: NodeCard.float(v), actions: act)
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
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
