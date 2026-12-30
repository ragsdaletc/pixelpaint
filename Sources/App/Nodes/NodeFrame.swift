import SwiftUI

/// A labelled box that sits behind nodes. Dragging its title takes the nodes inside along.
enum NodeFrame {
    static let title: CGFloat = 34
    static let padding: CGFloat = 24
    static let corner: CGFloat = 32
    static let color = SIMD4<Float>(0.45, 0.36, 0.62, 1)
    static let smallest = CGSize(width: 160, height: 100)

    static func size(_ node: GraphNode) -> CGSize {
        func side(_ key: String, _ normal: CGFloat) -> CGFloat {
            if case .float(let v)? = node.params[key], v.isFinite { return CGFloat(v) }
            return normal
        }
        return CGSize(width: max(smallest.width, side("w", 380)), height: max(smallest.height, side("h", 260)))
    }

    static func setSize(_ size: CGSize, on node: inout GraphNode) {
        node.params["w"] = .float(Float(max(smallest.width, size.width)))
        node.params["h"] = .float(Float(max(smallest.height, size.height)))
    }

    /// Where a frame can be grabbed: its title or its bottom right corner. The rest is empty canvas.
    static func grips(_ node: GraphNode, at p: CGPoint) -> Bool {
        titleRect(node).contains(p) || cornerRect(node).contains(p)
    }

    static func titleRect(_ node: GraphNode) -> CGRect {
        let r = NodeGeometry.rect(node)
        return CGRect(x: r.minX, y: r.minY, width: r.width, height: title)
    }

    static func cornerRect(_ node: GraphNode) -> CGRect {
        let r = NodeGeometry.rect(node)
        return CGRect(x: r.maxX - corner, y: r.maxY - corner, width: corner + 8, height: corner + 8)
    }

    /// The nodes whose middle is in the frame, and smaller frames that lie inside it.
    static func members(_ frame: GraphNode, in graph: NodeGraph) -> Set<UUID> {
        let r = NodeGeometry.rect(frame)
        return Set(graph.nodes.filter { n in
            guard n.id != frame.id else { return false }
            let box = NodeGeometry.rect(n)
            return n.kind == .frame ? r.contains(box) : r.contains(CGPoint(x: box.midX, y: box.midY))
        }.map(\.id))
    }

    /// The frame placed around these nodes.
    static func wrap(_ frame: inout GraphNode, around nodes: [GraphNode]) {
        let box = nodes.reduce(CGRect.null) { $0.union(NodeGeometry.rect($1)) }
        guard !box.isNull else { return }
        frame.position = SIMD2(Float(box.minX - padding), Float(box.minY - padding - title))
        setSize(CGSize(width: box.width + 2 * padding, height: box.height + 2 * padding + title), on: &frame)
    }

    /// Adds a frame around the nodes. Frames come first, so they never cover each other's nodes.
    static func add(around ids: Set<UUID>, in graph: NodeGraph) -> (graph: NodeGraph, id: UUID)? {
        let nodes = graph.nodes.filter { ids.contains($0.id) }
        guard !nodes.isEmpty else { return nil }
        var frame = GraphNode(id: UUID(), kind: .frame, position: .zero, params: [:], exposed: [])
        wrap(&frame, around: nodes)
        var g = graph
        g.nodes.insert(frame, at: 0)
        return (g, frame.id)
    }
}

extension NodeWorkspaceModel {
    func frameBoxSelection() {
        guard let r = NodeFrame.add(around: boxSelection, in: graph) else { return }
        apply(r.graph, changed: [])
        boxSelection = []
        selection = r.id
    }

    func fitFrame(_ id: UUID) {
        var g = graph
        guard let i = g.nodes.firstIndex(where: { $0.id == id }), g.nodes[i].kind == .frame else { return }
        let inside = NodeFrame.members(g.nodes[i], in: g)
        NodeFrame.wrap(&g.nodes[i], around: g.nodes.filter { inside.contains($0.id) })
        if g != graph { apply(g, changed: []) }
    }

    func resizeFrame(_ id: UUID, to size: CGSize) {
        var g = graph
        guard let i = g.nodes.firstIndex(where: { $0.id == id }), g.nodes[i].kind == .frame else { return }
        NodeFrame.setSize(size, on: &g.nodes[i])
        if g != graph { apply(g, changed: []) }
    }

    func nameFrame(_ id: UUID, _ name: String) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var g = graph
        guard !text.isEmpty, let i = g.nodes.firstIndex(where: { $0.id == id }), g.nodes[i].name != text else { return }
        g.nodes[i].name = text
        apply(g, changed: [])
    }
}

/// A frame on the canvas, drawn behind the wires.
struct NodeFrameView: View {
    let node: GraphNode
    let selected: Bool

    var body: some View {
        let size = NodeFrame.size(node)
        let c = NodeCard.color(node.value("color"))
        let color = Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
        ZStack(alignment: .topLeading) {
            Stepped(.medium).fill(color.opacity(0.16))
            Text(node.spec.label)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(width: size.width, height: NodeFrame.title, alignment: .leading)
                .background(color.opacity(0.75))
            Path { p in
                for k in 1...3 {
                    let d = CGFloat(k) * 7
                    p.move(to: CGPoint(x: size.width - 4 - d, y: size.height - 5))
                    p.addLine(to: CGPoint(x: size.width - 5, y: size.height - 4 - d))
                }
            }
            .stroke(color, lineWidth: 2)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(Stepped(.medium))
        .overlay(Stepped(.medium).stroke(selected ? Theme.accent : color, lineWidth: selected ? 3 : 1.5))
    }
}

/// A frame's settings: its name, color and size.
struct FrameControls: View {
    let model: NodeWorkspaceModel
    let node: GraphNode
    let actions: ParamActions
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $name)
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { model.nameFrame(node.id, name) }
                .onChange(of: focused) { _, on in if !on { model.nameFrame(node.id, name) } }
            ColorControl(spec: node.kind.spec.params[0], value: NodeCard.color(node.value("color")), actions: actions)
            Button { model.fitFrame(node.id) } label: {
                Label("Fit to its nodes", icon: "expand").frame(minHeight: 32)
            }
            .buttonStyle(.panel)
            Text("Drag the title to move the frame with its nodes, or the corner to change its size.")
                .font(.note).foregroundStyle(Theme.dim)
        }
        .onAppear { name = node.spec.label }
        .onChange(of: node.spec.label) { _, label in if !focused { name = label } }
    }
}

/// Chooses the object, slot or group of a Part mask node.
struct PartControl: View {
    let label: String
    let mask: PartMask
    let mesh: MeshData
    let actions: ParamActions

    var body: some View {
        let choices = PartMask.choices(mask.kind, in: mesh)
        let name = choices.first { $0.value == mask.part }?.title
        HStack {
            Text(label)
            Spacer()
            Menu {
                ForEach(choices, id: \.value) { choice in
                    Button(choice.title) { actions.set(.option(choice.value), true) }
                }
            } label: {
                Text(name ?? (choices.isEmpty ? "None on this model" : mask.part.isEmpty ? "Choose" : "Missing"))
                    .foregroundStyle(name == nil ? Theme.warning : Theme.accent)
                    .frame(minHeight: 44)
            }
            .disabled(choices.isEmpty)
        }
    }
}
