import SwiftUI

/// The five slices of the add-node wheel.
enum WheelSlice: CaseIterable {
    case inputs, generators, math, adjust, myNodes

    var title: String {
        switch self {
        case .inputs: return "Inputs"
        case .generators: return "Generators"
        case .math: return "Math"
        case .adjust: return "Adjust"
        case .myNodes: return "My nodes"
        }
    }

    var category: NodeCategory? {
        switch self {
        case .inputs: return .inputs
        case .generators: return .generators
        case .math: return .math
        case .adjust: return .adjust
        case .myNodes: return nil
        }
    }
}

enum WheelItem: Equatable {
    case kind(NodeKind)
    case custom(CustomNode)

    var title: String {
        switch self {
        case .kind(let k): return k.spec.label
        case .custom(let c): return c.name
        }
    }
}

/// A wire let go on empty canvas: the socket it came from and that socket's type.
struct WireDrop: Equatable {
    let source: SocketRef
    let type: SocketType
}

/// Where the wheel is open: screen point, graph point, and the wire being dropped, if any.
struct WheelState: Equatable {
    let screen: CGPoint
    let graph: CGPoint
    let wire: WireDrop?
}

enum NodeWheel {
    /// Items of a slice, in catalog order (custom nodes by name). Output only when the graph
    /// has none, at the end of Inputs. While dropping a wire, only items with a socket on the
    /// side the wire needs.
    static func items(_ slice: WheelSlice, hasOutput: Bool, blocked: Set<NodeKind>,
                      custom: [CustomNode], wire: WireDrop?) -> [WheelItem] {
        func fits(_ node: GraphNode) -> Bool {
            guard let wire else { return true }
            return wire.source.isInput
                ? GraphEditing.firstCompatibleOutput(of: node, for: wire.type) != nil
                : GraphEditing.firstCompatibleInput(of: node, for: wire.type) != nil
        }
        if slice == .myNodes {
            return custom
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                .filter { fits($0.node) }
                .map { .custom($0) }
        }
        guard let cat = slice.category else { return [] }
        var kinds = NodeKind.allCases.filter { $0.spec.listed && $0.spec.category == cat }
        if slice == .inputs, !hasOutput { kinds.append(.output) }
        return kinds.filter { kind in
            var g = NodeGraph(nodes: [], links: [], images: [:])
            let id = g.add(kind, at: .zero)
            return g.node(id).map(fits) ?? false
        }.map { .kind($0) }
    }

    /// Long lists open beside the wheel instead of as a ring.
    static func opensAsList(_ slice: WheelSlice, count: Int) -> Bool {
        slice == .generators || slice == .adjust || count > 8
    }
}

/// The add-node wheel: five slices around a centre; a slice opens its items.
struct NodeWheelView: View {
    let state: WheelState
    let size: CGSize
    let hasOutput: Bool
    let blocked: Set<NodeKind>
    let custom: [CustomNode]
    let onPick: (WheelItem) -> Void
    let onDismiss: () -> Void
    let onSearch: () -> Void
    let onRename: (CustomNode, String) -> Void
    let onDelete: (CustomNode) -> Void

    @State private var slice: WheelSlice?
    @State private var renaming: CustomNode?
    @State private var newName = ""

    var body: some View {
        let layout = RadialLayout(center: state.screen, count: WheelSlice.allCases.count,
                                  bounds: CGRect(origin: .zero, size: size))
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
            Circle().fill(.regularMaterial)
                .frame(width: (layout.radius + layout.slot / 2 + 8) * 2, height: (layout.radius + layout.slot / 2 + 8) * 2)
                .position(layout.center)
                .allowsHitTesting(false)
            ForEach(Array(WheelSlice.allCases.enumerated()), id: \.offset) { i, s in
                Button { slice = s } label: {
                    Text(s.title)
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .frame(width: layout.slot + 8, height: layout.slot)
                        .background(slice == s ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18),
                                    in: Capsule())
                        .foregroundStyle(Color.primary)
                }
                .position(layout.slotCenters[i])
            }
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass")
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("Search nodes")
            .position(layout.center)
            if let s = slice { itemsView(for: s, layout: layout) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .alert("Rename node", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let c = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty { onRename(c, newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder
    private func itemsView(for s: WheelSlice, layout: RadialLayout) -> some View {
        let items = NodeWheel.items(s, hasOutput: hasOutput, blocked: blocked, custom: custom, wire: state.wire)
        if items.isEmpty {
            Text(s == .myNodes ? "No saved nodes yet" : "Nothing fits here")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(10).background(.regularMaterial, in: Capsule())
                .position(x: layout.center.x, y: layout.center.y + layout.radius + 60)
        } else if NodeWheel.opensAsList(s, count: items.count) {
            let onRight = layout.center.x + layout.radius + 190 < size.width
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in itemButton(item) }
                }
                .padding(8)
            }
            .frame(width: 200, height: min(CGFloat(items.count) * 48 + 16, max(120, size.height - 24)))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .position(x: onRight ? layout.center.x + layout.radius + 110 : layout.center.x - layout.radius - 110,
                      y: min(max(layout.center.y, 60 + 0), size.height - 80))
        } else {
            let ring = RadialLayout(center: layout.center, count: items.count,
                                    bounds: CGRect(origin: .zero, size: size), radius: 170, slot: 52)
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                itemButton(item)
                    .frame(width: 110)
                    .position(ring.slotCenters[i])
            }
        }
    }

    private func itemButton(_ item: WheelItem) -> some View {
        var isBlocked = false
        if case .kind(let k) = item { isBlocked = blocked.contains(k) }
        return Button { onPick(item) } label: {
            Text(item.title)
                .font(.callout)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.secondary.opacity(0.18), in: Capsule())
                .foregroundStyle(Color.primary)
        }
        .disabled(isBlocked)
        .opacity(isBlocked ? 0.4 : 1)
        .contextMenu {
            if case .custom(let c) = item {
                Button("Rename", systemImage: "pencil") { newName = c.name; renaming = c }
                Button("Delete", systemImage: "trash", role: .destructive) { onDelete(c) }
            }
        }
    }
}
