import SwiftUI

/// The five slices of the add-node wheel.
enum WheelSlice: String, CaseIterable {
    var icon:String {
        switch self {
        case .inputs: return "arrow.right.to.line"
        case .generators: return "wand.and.stars"
        case .math: return "plus.forwardslash.minus"
        case .adjust: return "slider.horizontal.3"
        case .myNodes: return "square.stack.3d.up"
        }
    }
    static func ordered(_ raw:String) -> [WheelSlice] {
        var result = [WheelSlice]()
        for item in raw.split(separator:",").compactMap({ WheelSlice(rawValue:String($0)) }) + allCases {
            if !result.contains(item) { result.append(item) }
        }
        return result
    }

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
        slice == .math || slice == .generators || slice == .adjust || count > 8
    }
}

/// The add-node wheel: five slices around a centre; a slice opens its items.
struct NodeWheelView: View {
    @AppStorage("ring.nodes") private var order = ""
    let input: RingInput
    let state: WheelState
    let size: CGSize
    let hasOutput: Bool
    let blocked: Set<NodeKind>
    let custom: [CustomNode]
    let routes: [GraphNode]
    let onRoute: (RouteRole, SocketRef?) -> Void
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
            let categories = WheelSlice.ordered(order).map { category in
                RingButton(title:category.title,icon:category.icon,active:slice == category,submenu:true) {
                    slice = category
                }
            }
            CompactRing(input:input,layout:layout,items:categories,
                        center:RingButton(title:slice == nil ? "Search" : "Back",
                                          icon:slice == nil ? "magnifyingglass" : "chevron.left") {
                if slice == nil { onSearch() } else { slice = nil }
            },dismiss:onDismiss)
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
            .filter { $0 != .kind(.directionalBlur) }
        if items.isEmpty {
            Text(s == .myNodes ? "No saved nodes yet" : "Nothing fits here")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(10).background(.regularMaterial, in: Capsule())
                .position(x: layout.center.x, y: layout.center.y + layout.radius + 60)
        } else if s == .inputs || NodeWheel.opensAsList(s, count: items.count) {
            let onRight = layout.center.x < size.width/2
            let height = min(CGFloat(items.count + (s == .inputs ? 2 + (state.wire == nil ? routes.count : 0) : 0))*48+16,max(120,size.height-24))
            let x = onRight ? layout.center.x+layout.radius+136 : layout.center.x-layout.radius-136
            ScrollView {
                VStack(spacing: 4) {
                    if s == .inputs {
                        Button("Reroute") { onRoute(.junction, state.wire?.source) }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        Button("Named reroute") { onRoute(.declaration, state.wire?.source) }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        if state.wire == nil && !routes.isEmpty {
                            Text("Named reroutes").font(.caption.bold())
                            ForEach(routes) { route in
                                Button(route.name ?? "Signal") {
                                    onRoute(.reference, SocketRef(node: route.id, socket: "Out", isInput: false))
                                }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                        Divider()
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in itemButton(item) }
                }
                .padding(8)
            }
            .frame(width:200,height:height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .position(x:min(max(x,106),size.width-106), y:min(max(layout.center.y,height/2+8),size.height-height/2-8))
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
