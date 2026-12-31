import SwiftUI

/// The slices of the add-node wheel. Shader is only there for a shader graph.
enum WheelSlice: String, CaseIterable {
    var icon:String {
        switch self {
        case .inputs: return "import"
        case .generators: return "noise"
        case .shader: return "ball"
        case .math: return "math"
        case .adjust: return "sliders"
        case .myNodes: return "library"
        }
    }
    case inputs, generators, shader, math, adjust, myNodes

    static func slices(for use: GraphUse) -> [WheelSlice] { allCases.filter { $0 != .shader || use != .layer } }

    var title: String {
        switch self {
        case .inputs: return "Inputs"
        case .generators: return "Generators"
        case .shader: return "Shader"
        case .math: return "Math"
        case .adjust: return "Adjust"
        case .myNodes: return "My nodes"
        }
    }

    var category: NodeCategory? {
        switch self {
        case .inputs: return .inputs
        case .generators: return .generators
        case .shader: return .shader
        case .math: return .math
        case .adjust: return .adjust
        case .myNodes: return nil
        }
    }
}

enum WheelItem: Equatable {
    case kind(NodeKind)
    case custom(CustomNode)
    /// An anchor of another layer.
    case anchor(AnchorChoice)

    var title: String {
        switch self {
        case .kind(let k): return k.spec.label
        case .anchor(let a): return a.name
        case .custom(let c): return c.name
        }
    }

    /// Why it can't be added to a graph with this use, or nil when it can.
    func unusable(in use: GraphUse) -> String? {
        switch self {
        case .kind(let k): return k.unusable(in: use)
        case .anchor: return NodeKind.anchorInput.unusable(in: use)
        case .custom(let c): return c.node.unusable(in: use) ?? c.node.subgraph?.unusable(in: use)
        }
    }

    /// The picture beside the name.
    var icon: String {
        switch self {
        case .kind(let k): return k.icon
        case .anchor: return NodeKind.anchorInput.icon
        case .custom: return "library"
        }
    }
}

extension NodeKind {
    var icon: String {
        switch self {
        case .paint: return "brush"
        case .paintMask: return "mask"
        case .materialFill: return "ball"
        case .uv: return "uv"
        case .position: return "gizmo"
        case .texel: return "dither"
        case .normal: return "normals"
        case .curvature: return "curvature"
        case .ambientOcclusion: return "occlusion"
        case .islandID: return "island"
        case .partMask: return "part"
        case .pixelate: return "pixelate"
        case .switcher: return "switch"
        case .frame: return "frame"
        case .layerInput: return "layers"
        case .everythingBelow: return "below"
        case .anchorInput: return "anchor"
        case .value: return "value"
        case .color: return "palette"
        case .image: return "photo"
        case .noise: return "noise"
        case .gradient: return "gradient"
        case .shape: return "shape"
        case .bricks: return "bricks"
        case .hexTiles: return "polygon"
        case .checker: return "checker"
        case .stripes: return "stripes"
        case .splatter: return "splatter"
        case .uvMapping: return "uvmap"
        case .math: return "math"
        case .vectorMath: return "vector"
        case .mapRange, .clamp: return "maprange"
        case .splitColor, .splitVector: return "splitout"
        case .combineColor, .combineVector: return "combinein"
        case .blend, .colorLerp: return "blend"
        case .levels: return "levels"
        case .colorRamp: return "ramp"
        case .invert: return "invert"
        case .hsvAdjust: return "half"
        case .threshold: return "threshold"
        case .transform: return "transform"
        case .warp: return "warp"
        case .blur, .directionalBlur: return "blur"
        case .growShrink: return "growshrink"
        case .edgeDetect: return "edgedetect"
        case .posterize: return "posterize"
        case .snapToPalette: return "palette"
        case .dither: return "dither"
        case .output, .groupOutputs, .materialOutput, .postOutput: return "output"
        case .groupInputs: return "import"
        case .group: return "folder"
        case .shaderLayers: return "layers"
        case .fresnel: return "fresnel"
        case .textureRead: return "texture"
        case .surfaceDirection: return "normals"
        case .shaderTime: return "clock"
        case .cameraDirection: return "camera"
        case .cameraDistance: return "distance"
        case .pan: return "pan"
        case .spin: return "rotate"
        case .positionOffset: return "push"
        case .hlsl: return "code"
        case .sceneRead: return "photo"
        case .outline: return "edgedetect"
        }
    }
}

/// Part of a node list, under a heading.
struct NodeSection: Equatable {
    let title: String
    let items: [WheelItem]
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
    /// side the wire needs. A shader also lists what it can't use, dimmed, so it's clear that it isn't missing.
    /// The other layers' anchors are inputs too.
    static func items(_ slice: WheelSlice, hasOutput: Bool, blocked: Set<NodeKind>,
                      custom: [CustomNode], wire: WireDrop?, use: GraphUse = .layer,
                      anchors: [AnchorChoice] = []) -> [WheelItem] {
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
        if use == .layer { kinds.removeAll { NodeKind.shaderKinds.contains($0) } }
        if slice == .inputs, !hasOutput { kinds.append(use.output) }
        if slice == .adjust { kinds.append(.frame) }
        let found: [WheelItem] = kinds.filter { kind in
            var g = NodeGraph(nodes: [], links: [], images: [:])
            let id = g.add(kind, at: .zero)
            return g.node(id).map(fits) ?? false
        }.map { .kind($0) }
        guard slice == .inputs else { return found }
        return found + anchors.filter { fits($0.node(at: .zero)) }.map { .anchor($0) }
    }

    private static let headings: [(slice: WheelSlice, title: String, kinds: [NodeKind])] = [
        (.inputs, "From the model", [.position, .texel, .normal, .curvature, .ambientOcclusion, .islandID, .partMask]),
        (.inputs, fromLayers, [.layerInput, .everythingBelow]),
        (.inputs, "Fixed values", [.materialFill, .value, .color, .image]),
        (.shader, "Surface", [.shaderLayers, .fresnel, .textureRead, .surfaceDirection]),
        (.shader, "Camera and time", [.shaderTime, .cameraDirection, .cameraDistance]),
        (.shader, "Movement", [.pan, .spin, .positionOffset]),
        (.shader, "Code", [.hlsl]),
        (.shader, ofPost, [.sceneRead, .outline]),
        (.adjust, "Color", [.blend, .levels, .colorRamp, .invert, .hsvAdjust, .threshold, .posterize, .pixelate, .snapToPalette, .dither]),
        (.adjust, "Position and shape", [.uvMapping, .transform, .warp, .blur, .directionalBlur, .growShrink, .edgeDetect]),
        (.adjust, "Layout", [.frame])
    ]

    private static let fromLayers = "From layers"
    private static let ofPost = "Post process only"

    /// The items under their headings. Whatever has no heading comes last, without one. A post process starts with its
    /// own, and headings with nothing that works in `use` come after the others.
    static func sections(_ slice: WheelSlice, _ items: [WheelItem], use: GraphUse = .layer) -> [NodeSection] {
        var rest = items
        var found = [NodeSection]()
        for heading in headings where heading.slice == slice {
            let under = heading.kinds.map { WheelItem.kind($0) }.filter(rest.contains)
            rest.removeAll { under.contains($0) }
            if !under.isEmpty { found.append(NodeSection(title: heading.title, items: under)) }
            if heading.title == fromLayers { found += anchorSections(items) }
        }
        rest.removeAll { if case .anchor = $0 { return true } else { return false } }
        if !rest.isEmpty { found.append(NodeSection(title: "", items: rest)) }
        func rank(_ section: NodeSection) -> Int {
            if section.items.allSatisfy({ $0.unusable(in: use) != nil }) { return 2 }
            return use == .post && section.title == ofPost ? 0 : 1
        }
        return (0...2).flatMap { r in found.filter { rank($0) == r } }
    }

    /// Each layer's anchors under a heading of their own.
    private static func anchorSections(_ items: [WheelItem]) -> [NodeSection] {
        var sections = [(layer: UUID, title: String, items: [WheelItem])]()
        for item in items {
            guard case .anchor(let a) = item else { continue }
            if let i = sections.firstIndex(where: { $0.layer == a.ref.layer }) {
                sections[i].items.append(item)
            } else {
                sections.append((layer: a.ref.layer, title: "Anchors in " + a.layerName, items: [item]))
            }
        }
        return sections.map { NodeSection(title: $0.title, items: $0.items) }
    }

    /// Long lists open beside the wheel instead of as a ring.
    static func opensAsList(_ slice: WheelSlice, count: Int) -> Bool {
        slice == .math || slice == .generators || slice == .adjust || slice == .shader || count > 8
    }
}

/// The add-node wheel: its slices around a centre; a slice opens its items.
struct NodeWheelView: View {
    var use = GraphUse.layer
    let input: RingInput
    let state: WheelState
    let size: CGSize
    let hasOutput: Bool
    let blocked: Set<NodeKind>
    let custom: [CustomNode]
    let anchors: [AnchorChoice]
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
        let slices = WheelSlice.slices(for: use)
        let layout = RadialLayout(center: state.screen, count: slices.count,
                                  bounds: CGRect(origin: .zero, size: size))
        ZStack(alignment: .topLeading) {
            let categories = slices.map { category in
                RingButton(title:category.title,icon:category.icon,active:slice == category,submenu:true) {
                    slice = category
                }
            }
            CompactRing(input:input,layout:layout,items:categories,
                        center:RingButton(title:slice == nil ? "Search" : "Back",
                                          icon:slice == nil ? "search" : "left") {
                if slice == nil { onSearch() } else { slice = nil }
            },dismiss:onDismiss,opened:state.screen,swaps:false)
            if let s = slice, let i = slices.firstIndex(of: s) {
                let from = layout.slotCenters[i]
                ZStack(alignment: .topLeading) { itemsView(for: s, layout: layout) }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .modifier(Arrive(origin: UnitPoint(x: from.x / max(1, size.width), y: from.y / max(1, size.height)), scale: 0.7))
                    .id(s)
            }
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
        let items = NodeWheel.items(s, hasOutput: hasOutput, blocked: blocked, custom: custom, wire: state.wire, use: use, anchors: anchors)
            .filter { $0 != .kind(.directionalBlur) }
        if items.isEmpty {
            Text(s == .myNodes ? "No saved nodes yet" : "Nothing fits here")
                .font(.note).foregroundStyle(Theme.dim)
                .padding(10).chipStyle()
                .position(x: layout.center.x, y: layout.center.y + layout.radius + 60)
        } else if s == .inputs || NodeWheel.opensAsList(s, count: items.count) {
            let onRight = layout.center.x < size.width/2
            let sections = NodeWheel.sections(s, items, use: use)
            // A wire drawn from an input can come out of one that's there already.
            let named = state.wire == nil || state.wire?.source.isInput == true ? routes : []
            let wires = s == .inputs ? (use == .layer ? 3 : 2) + named.count : 0
            let titles = sections.filter { !$0.title.isEmpty }.count + (wires > 0 ? 1 : 0) + (wires > 0 && !named.isEmpty ? 1 : 0)
            let height = min(CGFloat(items.count + wires)*48 + CGFloat(titles)*30 + 16,max(120,size.height-24))
            let x = onRight ? layout.center.x+layout.radius+150 : layout.center.x-layout.radius-150
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        if !section.title.isEmpty { heading(section.title) }
                        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in itemButton(item) }
                    }
                    if s == .inputs {
                        heading("Wires")
                        routeButton("Reroute", "reroute") { onRoute(.junction, state.wire?.source) }
                        routeButton("Named reroute", "named") { onRoute(.declaration, state.wire?.source) }
                        if use == .layer { routeButton("Anchor", "anchor") { onRoute(.anchor, state.wire?.source) } }
                        if !named.isEmpty {
                            heading("Named reroutes")
                            ForEach(named) { route in
                                routeButton(route.name ?? "Signal", route.routeRole == .anchor ? "anchor" : "named") {
                                    onRoute(.reference, SocketRef(node: route.id, socket: "Out", isInput: false))
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
            .frame(width:228,height:height)
            .panelStyle()
            .position(x:min(max(x,120),size.width-120), y:min(max(layout.center.y,height/2+8),size.height-height/2-8))
        } else {
            let ring = RadialLayout(center: layout.center, count: items.count,
                                    bounds: CGRect(origin: .zero, size: size), radius: 170, slot: 52)
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                itemButton(item)
                    .frame(width: 128)
                    .position(ring.slotCenters[i])
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.section).foregroundStyle(Theme.dim).lineLimit(1).frame(height: 26, alignment: .bottomLeading).padding(.leading, 4)
    }

    private func routeButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(title, icon) }.buttonStyle(.plain)
    }

    private func rowLabel(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 8) {
            Icon(icon)
            Text(title).font(.item).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .wellStyle()
        .contentShape(Rectangle())
    }

    private func itemButton(_ item: WheelItem) -> some View {
        var isBlocked = false
        // Dimmed, but it can be tapped: that says why it isn't for shaders.
        let dimmed = item.unusable(in: use) != nil
        if case .kind(let k) = item { isBlocked = blocked.contains(k) }
        if case .anchor(let a) = item { isBlocked = a.loops }
        return Button { onPick(item) } label: { rowLabel(item.title, item.icon) }
        .buttonStyle(.plain)
        .disabled(isBlocked)
        .opacity(isBlocked || dimmed ? 0.4 : 1)
        .contextMenu {
            if case .custom(let c) = item {
                Button("Rename", icon: "pencil") { newName = c.name; renaming = c }
                Button("Delete", icon: "trash", role: .destructive) { onDelete(c) }
            }
        }
    }
}
