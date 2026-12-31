import SwiftUI

// Use a direct input-to-output group so existing evaluation, cycle checks,
// cloning and serialization work without introducing another GPU pass.
enum RouteRole: String {
    case junction, declaration, reference
    /// A declaration that other layers of the material can read too (Anchors.swift).
    case anchor

    var isDeclaration: Bool { self == .declaration || self == .anchor }
}

extension GraphNode {
    var routeRole: RouteRole? {
        guard kind == .group, case .option(let role) = params["routeRole"] else { return nil }
        return RouteRole(rawValue: role)
    }

    static func route(_ role: RouteRole, type: SocketType, name: String, position: SIMD2<Float>) -> GraphNode {
        var input = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        var output = GraphNode(id: UUID(), kind: .groupOutputs, position: [240,0], params: [:], exposed: [])
        input.pins = [GroupPin(name: "In", type: type, defaultValue: .zero, editable: false)]
        output.pins = [GroupPin(name: "Out", type: type, defaultValue: .zero, editable: false)]
        let pass = NodeLink(from: input.id, fromSocket: "In", to: output.id, toSocket: "Out")
        let sub = NodeGraph(nodes: [input,output], links: [pass], images: [:])
        var route = makeGroup(name: name, subgraph: sub, at: position)
        route.params["routeRole"] = .option(role.rawValue)
        if role == .anchor { route.params["anchor"] = .option(UUID().uuidString) }
        return route
    }
}

extension NodeGraph {
    var declarations: [GraphNode] { nodes.filter { $0.routeRole?.isDeclaration == true } }

    // The declaration-to-reference link stays in the graph. Only its drawing
    // and hit target are suppressed. Names can change without losing a link.
    mutating func syncRoutes() {
        guard nodes.contains(where: { $0.routeRole != nil }) else { return }
        var names = [String]()
        for i in nodes.indices where nodes[i].routeRole?.isDeclaration == true {
            let base = nodes[i].name ?? "Signal"
            let name = GraphEditing.uniquePinName(base, existing: names)
            names.append(name)
            nodes[i].name = name
        }
        var visited = Set<UUID>()
        func sync(_ i: Int, in graph: inout NodeGraph) {
            let n = graph.nodes[i]
            guard let role = n.routeRole, visited.insert(n.id).inserted,
                  let link = graph.link(into: n.id, socket: "In"),
                  let j = graph.nodes.firstIndex(where: { $0.id == link.from }) else { return }
            sync(j, in: &graph)
            let src = graph.nodes[j]
            if role == .reference && src.routeRole?.isDeclaration == true { graph.nodes[i].name = src.name }
            if let type = NodeSockets.visibleOutputs(src).first(where: { $0.name == link.fromSocket })?.type,
               type != n.spec.outputs.first?.type, var sub = n.subgraph {
                for k in sub.nodes.indices where !sub.nodes[k].pins.isEmpty {
                    sub.nodes[k].pins[0].type = type
                }
                graph.nodes[i].subgraph = sub
            }
        }
        for i in nodes.indices where nodes[i].routeRole != nil { sync(i, in: &self) }
    }
}

extension NodeGeometry {
    static func wirePath(_ a: CGPoint, _ b: CGPoint) -> Path {
        let bend = max(40, abs(b.x - a.x) * 0.5)
        var path = Path()
        path.move(to: a)
        path.addCurve(to: b, control1: CGPoint(x: a.x + bend, y: a.y), control2: CGPoint(x: b.x - bend, y: b.y))
        return path
    }

    static func wire(at point: CGPoint, in graph: NodeGraph, scale: CGFloat) -> NodeLink? {
        for link in graph.links.reversed() {
            guard let from = graph.node(link.from), let to = graph.node(link.to),
                  let a = socketCenter(from, socket: link.fromSocket, isInput: false),
                  let b = socketCenter(to, socket: link.toSocket, isInput: true) else { continue }
            let path = wirePath(a,b).strokedPath(StrokeStyle(lineWidth: 22 / max(0.01, scale)))
            if path.contains(point) { return link }
        }
        return nil
    }
}

extension NodeWorkspaceModel {
    /// Adds a reroute that `source` leads into. Its result goes on to `input`, or to where `link` went.
    func addRoute(_ role: RouteRole, at point: CGPoint, source: SocketRef? = nil, into input: SocketRef? = nil,
                  replacing link: NodeLink? = nil) {
        var g = graph
        let origin = source.flatMap { g.node($0.node) }
        if role == .reference && origin?.routeRole?.isDeclaration != true { return }
        let name: String
        switch role {
        case .junction: name = "Reroute"
        case .declaration: name = "Signal"
        case .reference: name = origin?.name ?? "Signal"
        case .anchor: name = Self.anchorName(origin, source?.socket)
        }
        let type = (source ?? input).flatMap { NodeGeometry.socketType($0, in: g) } ?? .value
        var route = GraphNode.route(role, type: type, name: name, position: .zero)
        let size = NodeGeometry.size(route)
        route.position = SIMD2(Float(point.x - size.width/2), Float(point.y - size.height/2))
        g.nodes.append(route)
        do {
            if let source {
                try g.connect(NodeLink(from: source.node, fromSocket: source.socket, to: route.id, toSocket: "In"))
            }
            if let link {
                try g.connect(NodeLink(from: route.id, fromSocket: "Out", to: link.to, toSocket: link.toSocket))
            }
            if let input {
                try g.connect(NodeLink(from: route.id, fromSocket: "Out", to: input.node, toSocket: input.socket))
            }
        } catch { flash(GraphEditing.loopMessage); return }
        wheel = nil
        pinMenu = nil
        menu = nil
        apply(g, changed: [])
        boxSelection = []
        selection = route.id
    }

    /// Until it gets a name, an anchor is called after the output it's on.
    static func anchorName(_ origin: GraphNode?, _ socket: String?) -> String {
        guard let origin, let socket, origin.routeRole != .junction else { return "Anchor" }
        let label = origin.spec.label
        if origin.routeRole != nil || NodeSockets.visibleOutputs(origin).count < 2 { return label }
        return label + " " + socket.replacingOccurrences(of: ".", with: " ")
    }

    /// Puts an anchor on the pin whose menu is open, just right of it.
    func addAnchor(_ m: PinMenu) {
        let source = SocketRef(node: m.node, socket: m.socket, isInput: false)
        guard let node = graph.node(m.node), let pin = NodeGeometry.socketCenter(node, socket: m.socket, isInput: false) else { return }
        addRoute(.anchor, at: CGPoint(x: pin.x + 130, y: pin.y), source: source)
    }

    /// The anchors of the material's other layers.
    var anchorChoices: [AnchorChoice] { use == .layer ? AnchorChoice.all(for: layerID, in: layers) : [] }

    /// Has an Anchor node read another one.
    func readAnchor(_ choice: AnchorChoice, with id: UUID) {
        guard let i = graph.nodes.firstIndex(where: { $0.id == id && $0.kind == .anchorInput }) else { return }
        if choice.loops { flash(GraphEditing.loopMessage); return }
        var g = graph
        g.nodes[i].read(choice.ref, name: choice.name, type: choice.type)
        apply(g, changed: [id])
    }

    func nameRoute(_ id: UUID, _ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = graph.nodes.firstIndex(where: { $0.id == id }),
              let role = graph.nodes[i].routeRole, role != .reference,
              role == .junction || graph.nodes[i].name != name else { return }
        guard !graph.declarations.contains(where: { $0.id != id && $0.name == name }) else {
            flash(role == .anchor ? "That name is already in use." : "That reroute name is already in use.")
            return
        }
        var g = graph
        if role == .junction { g.nodes[i].params["routeRole"] = .option(RouteRole.declaration.rawValue) }
        g.nodes[i].name = name
        apply(g, changed: [])
    }

    func bindRoute(_ id: UUID, to source: UUID) {
        guard graph.node(id)?.routeRole == .reference, graph.node(source)?.routeRole?.isDeclaration == true else { return }
        var g = graph
        do { try g.connect(NodeLink(from: source, fromSocket: "Out", to: id, toSocket: "In")) }
        catch { flash(GraphEditing.loopMessage); return }
        apply(g, changed: [])
    }
}

struct RouteControls: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    @State private var name = ""
    @FocusState private var naming: Bool

    /// Other than for a junction, which only becomes a named reroute with the button or Return.
    private func keepName() {
        if node.routeRole?.isDeclaration == true { model.nameRoute(node.id, name) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if node.routeRole == .reference {
                let source = model.graph.link(into: node.id, socket: "In")?.from
                Menu {
                    ForEach(model.graph.declarations) { n in
                        Button(n.name ?? "Signal") { model.bindRoute(node.id, to: n.id) }
                    }
                } label: {
                    Label(source == nil ? "Choose a source" : node.name ?? "Signal", icon: "named")
                        .frame(minHeight: 44)
                }
                if source == nil { Text("Source missing. Choose another named reroute.").foregroundStyle(Theme.warning) }
                Text("Drag from the right socket to feed one or more inputs.")
            } else {
                if node.routeRole == .anchor {
                    Text("The other layers of this material can use what reaches this anchor. In their graphs, open Inputs on the radial menu and choose this name under this layer.")
                } else {
                    Text("Drag from the right socket to branch the signal. Give it a name to use it elsewhere in this graph.")
                }
                TextField(node.routeRole == .anchor ? "Anchor name" : "Signal name", text: $name)
                    .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                    .focused($naming)
                    .submitLabel(.done)
                    .onSubmit { model.nameRoute(node.id, name) }
                    .onChange(of: naming) { _, on in if !on { keepName() } }
                    .onChange(of: node.name) { _, now in if !naming { name = now ?? "" } }
                if node.routeRole == .junction {
                    Button("Make Named Reroute") { model.nameRoute(node.id, name) }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Text(node.routeRole == .anchor ? "In this graph it’s under Named reroutes."
                         : "Open Inputs on the radial menu and choose this name under Named reroutes.")
                    Button("Add reference here") {
                        model.addRoute(.reference, at: CGPoint(x: CGFloat(node.position.x)+90, y: CGFloat(node.position.y)+100),
                                       source: SocketRef(node: node.id, socket: "Out", isInput: false))
                    }.frame(minHeight: 44)
                }
            }
        }
        .onAppear { name = node.routeRole?.isDeclaration == true ? node.name ?? "" : "" }
    }
}

/// The card of a node that reads another layer's anchor.
struct AnchorControls: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode

    private func title(_ a: AnchorChoice) -> String { a.layerName + " \u{203A} " + a.name }

    var body: some View {
        let choices = model.anchorChoices
        let current = choices.first { $0.ref == node.anchorRef }
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                ForEach(choices, id: \.ref) { a in
                    Button(title(a)) { model.readAnchor(a, with: node.id) }.disabled(a.loops)
                }
            } label: {
                Label(current.map(title) ?? "Choose an anchor", icon: "anchor").frame(minHeight: 44)
            }
            if current == nil {
                Text(choices.isEmpty ? "No other layer has an anchor. To add one, hold an output in that layer’s graph."
                     : "Its anchor is gone. Choose another one.")
                    .foregroundStyle(Theme.warning)
            } else if current?.loops == true {
                Text("That layer uses this one, so this would make a loop.").foregroundStyle(Theme.warning)
            }
            Text("This is what reaches the anchor in its layer, even while that layer is hidden.")
                .font(.note).foregroundStyle(Theme.dim)
        }
    }
}
