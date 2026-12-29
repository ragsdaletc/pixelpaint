import SwiftUI

// Use a direct input-to-output group so existing evaluation, cycle checks,
// cloning and serialization work without introducing another GPU pass.
enum RouteRole: String { case junction, declaration, reference }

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
        return route
    }
}

extension NodeGraph {
    var declarations: [GraphNode] { nodes.filter { $0.routeRole == .declaration } }

    // The declaration-to-reference link stays in the graph. Only its drawing
    // and hit target are suppressed. Names can change without losing a link.
    mutating func syncRoutes() {
        guard nodes.contains(where: { $0.routeRole != nil }) else { return }
        var names = [String]()
        for i in nodes.indices where nodes[i].routeRole == .declaration {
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
            if role == .reference && src.routeRole == .declaration { graph.nodes[i].name = src.name }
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
    func addRoute(_ role: RouteRole, at point: CGPoint, source: SocketRef? = nil, replacing link: NodeLink? = nil) {
        var g = graph
        let origin = source.flatMap { g.node($0.node) }
        if role == .reference && origin?.routeRole != .declaration { return }
        let name = role == .junction ? "Reroute" : (role == .reference ? origin?.name ?? "Signal" : "Signal")
        let type = source.flatMap { NodeGeometry.socketType($0, in: g) } ?? .value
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
        } catch { flash(GraphEditing.loopMessage); return }
        wheel = nil
        pinMenu = nil
        menu = nil
        apply(g, changed: [])
        boxSelection = []
        selection = route.id
    }

    func nameRoute(_ id: UUID, _ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = graph.nodes.firstIndex(where: { $0.id == id }),
              let role = graph.nodes[i].routeRole, role != .reference else { return }
        guard !graph.declarations.contains(where: { $0.id != id && $0.name == name }) else {
            flash("That reroute name is already in use.")
            return
        }
        var g = graph
        g.nodes[i].params["routeRole"] = .option(RouteRole.declaration.rawValue)
        g.nodes[i].name = name
        apply(g, changed: [])
    }

    func bindRoute(_ id: UUID, to source: UUID) {
        guard graph.node(id)?.routeRole == .reference, graph.node(source)?.routeRole == .declaration else { return }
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
                Text("Drag from the right socket to branch the signal. Give it a name to use it elsewhere in this graph.")
                TextField("Signal name", text: $name)
                    .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                    .onSubmit { model.nameRoute(node.id, name) }
                Button(node.routeRole == .junction ? "Make Named Reroute" : "Rename") {
                    model.nameRoute(node.id, name)
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if node.routeRole == .declaration {
                    Text("Open Inputs on the radial menu and choose this name under Named reroutes.")
                    Button("Add reference here") {
                        model.addRoute(.reference, at: CGPoint(x: CGFloat(node.position.x)+90, y: CGFloat(node.position.y)+100),
                                       source: SocketRef(node: node.id, socket: "Out", isInput: false))
                    }.frame(minHeight: 44)
                }
            }
        }
        .onAppear { name = node.routeRole == .declaration ? node.name ?? "" : "" }
    }
}
