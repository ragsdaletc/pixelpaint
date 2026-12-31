import Foundation
import simd

/// Writes the code of a flattened graph, a node at a time, each after what it reads.
/// What each kind of node becomes is in ShaderWriter+Nodes.swift.
final class ShaderWriter {
    typealias Kind = ShaderCode.Kind
    typealias Given = ShaderCode.Given

    /// Something that can stand in an expression.
    struct Term {
        var text: String
        var kind: Kind
        /// A name, or part of one, so it can be repeated or taken apart.
        var isName = true
    }

    private struct Pin: Hashable { let node: UUID; let socket: String }
    private struct Slot: Hashable { let node: UUID; let param: String; let form: ShaderCode.Value.Form }

    /// Where the code reads: its own pixel, or for a node that needs its neighbors, one of those.
    private struct Scope {
        /// The name that holds the place.
        var place = Given.uv.rawValue
        var made: [OutputRef: Term] = [:]
    }

    let graph: NodeGraph
    let use: GraphUse
    let linear: Bool
    /// The colors of the active palette, for nodes that don't hold a copy of one.
    let palette: [SIMD4<Float>]
    private let nodes: [UUID: GraphNode]
    private let links: [Pin: NodeLink]
    private let labels: [UUID: [String: String]]
    private var starNames: [UUID: [String: String]] = [:]

    private(set) var values: [ShaderCode.Value] = []
    private(set) var pictures: [ShaderCode.Picture] = []
    private(set) var problems: [ShaderCode.Problem] = []
    private var slots: [Slot: Int] = [:]
    private var pictureNames: Set<String>
    /// Nodes that have no picture yet, by the node and what it calls it.
    private var emptyPictures: [String: Int] = [:]
    private var starred: Set<String> = []
    /// Typed code by node. Stages can share it, so its names are settled once.
    private var methods: [UUID: ShaderCode.Typed] = [:]
    private var methodNames: Set<String> = []

    // One stage at a time.
    private(set) var stage = ShaderCode.Stage.surface
    private(set) var piece = ShaderCode.Piece()
    private var scopes = [Scope()]
    private var indent = ""
    private var needs: [UUID: Set<Given>] = [:]
    private var working: [UUID] = []
    private var gathering: [Set<Given>] = []
    private var names: Set<String> = []
    private var wanted: Set<OutputRef>?
    /// Set while the nodes are written one by one: what stands for the result of another node, and the socket that asks.
    var outside: ((OutputRef, String) -> Term?)?
    /// Nodes that give the same everywhere, found while all of them were written.
    private var still: Set<UUID> = []
    /// Nodes that the painted layers lead into. What the layers give is only ready-made for the pixel itself.
    private lazy var layered: Set<UUID> = graph.affectedNodes(Set(graph.nodes.filter { $0.kind == .shaderLayers }.map { $0.id }))
    private var rows: [UUID: Int] = [:]
    /// More than this many lines is a graph that no graphics chip gets through in time.
    private static let lineLimit = 6000

    init(_ graph: NodeGraph, for use: GraphUse, labels: [UUID: [String: String]], linear: Bool, palette: [SIMD4<Float>]) {
        self.graph = graph
        self.use = use
        self.linear = linear
        self.palette = palette
        self.labels = labels
        nodes = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        links = Dictionary(graph.links.map { (Pin(node: $0.to, socket: $0.toSocket), $0) }, uniquingKeysWith: { a, _ in a })
        pictureNames = Set(NodeCatalog.layerPins.map(Self.mapName) + ["ORMMap"])
        // Names the code around these uses, here and in Unreal.
        starred = Self.taken
        // Names go out in the order of the graph, so the same graph always gives the same code.
        for n in graph.nodes {
            for (param, name) in (labels[n.id] ?? [:]).sorted(by: { $0.key < $1.key }) {
                starNames[n.id, default: [:]][param] = ShaderText.unique(name, in: &starred)
            }
        }
    }

    private static let taken = Set(Given.allCases.map(\.rawValue) + NodeCatalog.materialPins.map(ShaderText.identifier)
                                   + NodeCatalog.layerPins.map(layerName)
                                   + ["LocalPosition", "BoundsMin", "BoundsMax", "BoundsSize", "PushSize", "CameraPosition",
                                      "ObjectTurn", "Parameters", "Scene", "ColorNode", "DepthNode", "NormalNode"]
                                   + ShaderLibrary.scene)

    // MARK: Stages

    /// Whether the output node's pin has what the graph starts from, nothing, or something of its own.
    func state(_ pin: String, of out: GraphNode) -> ShaderCode.Pin {
        if let l = links[Pin(node: out.id, socket: pin)] {
            if use == .post {
                guard let scene = nodes[l.from], scene.kind == .sceneRead, l.fromSocket == "Color" else { return .changed }
                return link(scene, "Coords") == nil ? .layer : .changed
            }
            return nodes[l.from]?.kind == .shaderLayers && l.fromSocket == pin ? .layer : .changed
        }
        guard let socket = out.spec.inputs.first(where: { $0.name == pin }), socket.editable else { return .empty }
        if starNames[out.id]?["in:" + pin] != nil { return .changed }
        return out.inputDefault(pin) == socket.defaultValue || out.inputValues[pin] == nil ? .empty : .changed
    }

    func write(_ stage: ShaderCode.Stage, _ out: GraphNode, _ pins: [String]) -> ShaderCode.Piece {
        begin(stage)
        reach(out, pins)
        for pin in pins {
            let kind = ShaderCode.kind(of: pin)
            working = [out.id]
            piece.results.append(ShaderCode.Result(pin: pin, text: read(out, pin, kind), kind: kind))
        }
        still.formUnion(needs.filter { !$0.value.contains(.uv) }.keys)
        return piece
    }

    /// One node by itself, with a result for each of `sockets` in the kind it comes in. What it reads from other nodes
    /// comes from `outside`, except at other places than its own. The results' names are new ones.
    func write(alone n: GraphNode, _ stage: ShaderCode.Stage, _ sockets: [String]) -> ShaderCode.Piece {
        begin(stage)
        let pins = sockets.enumerated().map { $0.offset == 0 ? $0.element : newName($0.element) }
        for (socket, pin) in zip(sockets, pins) {
            let term = output(OutputRef(node: n.id, socket: socket))
            piece.results.append(ShaderCode.Result(pin: pin, text: term.text, kind: term.kind))
        }
        return piece
    }

    /// Finds the outputs that these pins of the output node lead back to.
    func reach(_ out: GraphNode, _ pins: [String]) {
        var reached: Set<OutputRef> = []
        var stack = pins.compactMap { links[Pin(node: out.id, socket: $0)] }
        var seen: Set<UUID> = []
        while let l = stack.popLast() {
            reached.insert(OutputRef(node: l.from, socket: l.fromSocket))
            if seen.insert(l.from).inserted { stack += graph.links.filter { $0.to == l.from } }
        }
        wanted = reached
    }

    /// Every output of every node, in the order of the graph.
    func writeAll() -> ShaderCode.Piece {
        begin(.nodes)
        wanted = nil
        for n in graph.nodes where !n.kind.isOutput && n.kind != .frame && n.unusable(in: use) == nil {
            for socket in n.spec.outputs {
                let ref = OutputRef(node: n.id, socket: socket.name)
                let term = output(ref)
                let kind: Kind = socket.type == .value ? .float : socket.type == .vector ? .float3 : .float4
                piece.results.append(ShaderCode.Result(pin: socket.name, text: convert(term, to: kind), kind: kind))
                piece.outputs.append(ShaderCode.NodeOutput(ref: ref, type: socket.type, needs: needs[n.id] ?? []))
            }
        }
        return piece
    }

    private func begin(_ stage: ShaderCode.Stage) {
        self.stage = stage
        piece = ShaderCode.Piece()
        scopes = [Scope()]
        indent = ""
        needs = [:]
        working = []
        gathering = []
        // The pins' own names belong to the extra outputs of an Unreal node.
        names = starred
    }

    // MARK: Reading

    /// The wire into a socket.
    func link(_ n: GraphNode, _ socket: String) -> NodeLink? { links[Pin(node: n.id, socket: socket)] }

    func isWanted(_ n: GraphNode, _ socket: String) -> Bool { wanted?.contains(OutputRef(node: n.id, socket: socket)) ?? true }

    func output(_ ref: OutputRef, into socket: String = "") -> Term {
        if let term = known(ref) {
            note(needs[ref.node] ?? [])
            return term
        }
        let isStill = still.contains(ref.node) && !layered.contains(ref.node)
        if let outside, !working.isEmpty, scopes.count == 1 || isStill, let term = outside(ref, socket) {
            scopes[0].made[ref] = term
            needs[ref.node] = still.contains(ref.node) ? [] : [.uv]
            return term
        }
        let nothing = Term(text: "0.0", kind: .float, isName: false)
        guard let n = nodes[ref.node], !working.contains(n.id) else { return nothing }
        guard piece.lines.count < Self.lineLimit else {
            problem(n, "The graph is too large here. Nodes that read other places repeat everything that’s wired into them.")
            return nothing
        }
        if n.kind == .shaderLayers, use == .material, isElsewhere {
            working.append(n.id)
            defer { working.removeLast() }
            let term = layerMap(ref.socket)
            scopes[scopes.count - 1].made[ref] = term
            return term
        }
        working.append(n.id)
        gathering.append([])
        let results = write(n)
        let used = gathering.removeLast()
        needs[n.id] = used
        note(used)
        working.removeLast()
        for (socket, term) in results { scopes[scopes.count - 1].made[OutputRef(node: n.id, socket: socket)] = term }
        return results[ref.socket] ?? nothing
    }

    /// What was written before. At another place, only what's the same everywhere can be used again.
    private func known(_ ref: OutputRef) -> Term? {
        if let term = scopes.last?.made[ref] { return term }
        guard needs[ref.node]?.contains(.uv) == false, !layered.contains(ref.node) else { return nil }
        for scope in scopes.dropLast().reversed() { if let term = scope.made[ref] { return term } }
        return nil
    }

    private func note(_ used: Set<Given>) {
        if let i = gathering.indices.last { gathering[i].formUnion(used) }
    }

    func given(_ g: Given) -> Term {
        piece.given.insert(g)
        note([g])
        return Term(text: g == .uv ? scopes.last?.place ?? g.rawValue : g.rawValue, kind: g.kind)
    }

    /// What reaches a socket, as the kind asked for: the wire, or the value typed in.
    func read(_ n: GraphNode, _ socket: String, _ kind: Kind) -> String {
        if let l = link(n, socket) { return convert(output(OutputRef(node: l.from, socket: l.fromSocket), into: socket), to: kind) }
        let type = n.spec.inputs.first { $0.name == socket }?.type ?? .value
        let typed = n.inputDefault(socket)
        let number = type == .color ? screenToGraph(typed) : typed
        let own: Kind = type == .value ? .float : type == .vector ? .float3 : .float4
        if starNames[n.id]?["in:" + socket] != nil {
            return convert(Term(text: value(n, "in:" + socket, number, form(own)), kind: own), to: kind)
        }
        return value(n, "in:" + socket, Self.convert(number, from: type, to: kind), form(kind))
    }

    /// The same, as something that can be repeated or taken apart.
    func readName(_ n: GraphNode, _ socket: String, _ kind: Kind) -> String {
        if let l = link(n, socket) {
            let term = output(OutputRef(node: l.from, socket: l.fromSocket), into: socket)
            if term.kind == kind, term.isName { return term.text }
        }
        return bind(kind, Self.title(n) + " " + socket, read(n, socket, kind)).text
    }

    /// Where a pattern is read. The mesh's UV unless something is wired in.
    func coords(_ n: GraphNode) -> Term {
        guard let l = link(n, "Coords") else { return given(.uv) }
        let term = output(OutputRef(node: l.from, socket: l.fromSocket), into: "Coords")
        return term.kind == .float2 || term.kind == .float3 ? named(term) : named(Term(text: convert(term, to: .float3), kind: .float3, isName: false))
    }

    func flat(_ t: Term) -> String { t.kind == .float2 ? t.text : t.text + ".xy" }
    func deep(_ t: Term) -> String { t.kind == .float2 ? "float3(\(t.text), 0.0)" : t.text }

    // MARK: Values

    /// A typed color as the graph sees it: material shaders work in linear light.
    func screenToGraph(_ c: SIMD4<Float>) -> SIMD4<Float> { linear ? Self.toLinear(c) : c }

    static func toLinear(_ c: SIMD4<Float>) -> SIMD4<Float> {
        func f(_ x: Float) -> Float { powf(max(x, 0), 2.2) }
        return SIMD4(f(c.x), f(c.y), f(c.z), c.w)
    }

    private func form(_ k: Kind) -> ShaderCode.Value.Form {
        switch k {
        case .float: return .float
        case .float2: return .float2
        case .float3: return .float3
        case .float4: return .float4
        }
    }

    func value(_ n: GraphNode, _ param: String, _ number: SIMD4<Float>, _ form: ShaderCode.Value.Form) -> String {
        let key = Slot(node: n.id, param: param, form: form)
        let i: Int
        if let known = slots[key] {
            i = known
        } else {
            i = values.count
            values.append(ShaderCode.Value(number: number, form: form, name: starNames[n.id]?[param]))
            slots[key] = i
        }
        piece.values.insert(i)
        return ShaderCode.mark(i)
    }

    func isStarred(_ n: GraphNode, _ param: String) -> Bool { starName(n, param) != nil }

    /// What a starred setting is called in exported code.
    func starName(_ n: GraphNode, _ param: String) -> String? { starNames[n.id]?[param] }

    static func number(_ v: NodeValue) -> Float {
        switch v {
        case .float(let x): return x
        case .int(let x): return Float(x)
        case .bool(let b): return b ? 1 : 0
        default: return 0
        }
    }

    func number(_ n: GraphNode, _ param: String) -> String {
        let x = Self.number(n.value(param))
        return value(n, param, SIMD4(x, 0, 0, 0), .float)
    }

    /// A whole number.
    func count(_ n: GraphNode, _ param: String) -> String {
        let x = max(-1_000_000, min(1_000_000, Self.number(n.value(param)))).rounded()
        return value(n, param, SIMD4(x, 0, 0, 0), .int)
    }

    func seed(_ n: GraphNode) -> String {
        value(n, "seed", SIMD4(max(0, min(1_000_000, Self.number(n.value("seed")))).rounded(), 0, 0, 0), .uint)
    }

    func vector(_ n: GraphNode, _ param: String) -> String {
        var x = SIMD3<Float>.zero
        if case .vector(let v) = n.value(param) { x = v }
        return value(n, param, SIMD4(x, 0), .float3)
    }

    /// The first two numbers of a vector setting.
    func pair(_ n: GraphNode, _ param: String) -> String {
        if isStarred(n, param) { return vector(n, param) + ".xy" }
        var x = SIMD3<Float>.zero
        if case .vector(let v) = n.value(param) { x = v }
        return value(n, param, SIMD4(x, 0), .float2)
    }

    func option(_ n: GraphNode, _ param: String) -> String {
        if case .option(let o) = n.value(param) { return o }
        return ""
    }

    func flag(_ n: GraphNode, _ param: String) -> Bool { n.value(param) == .bool(true) }

    // MARK: Conversions

    /// Follows SocketConvert. Two numbers are Coords without depth.
    static func convert(_ v: SIMD4<Float>, from type: SocketType, to kind: Kind) -> SIMD4<Float> {
        switch kind {
        case .float: return SocketConvert.convert(v, from: type, to: .value)
        case .float2, .float3: return SocketConvert.convert(v, from: type, to: .vector)
        case .float4: return SocketConvert.convert(v, from: type, to: .color)
        }
    }

    func convert(_ term: Term, to kind: Kind) -> String {
        guard term.kind != kind else { return term.text }
        let t = named(term).text
        switch (term.kind, kind) {
        case (.float, .float2): return "float2(\(t), \(t))"
        case (.float, .float3): return "float3(\(t), \(t), \(t))"
        case (.float, .float4): return "float4(\(t), \(t), \(t), 1.0)"
        case (.float2, .float): return "((\(t).x + \(t).y) / 3.0)"
        case (.float2, .float3): return "float3(\(t), 0.0)"
        case (.float2, .float4): return "float4(\(t), 0.0, 1.0)"
        case (.float3, .float): return "((\(t).x + \(t).y + \(t).z) / 3.0)"
        case (.float3, .float4): return "float4(\(t), 1.0)"
        case (.float4, .float): return "dot(\(t).rgb, float3(0.2126, 0.7152, 0.0722))"
        case (.float4, .float3): return t + ".rgb"
        default: return t + ".xy"
        }
    }

    /// The term itself when it's a name, else a new variable that holds it.
    func named(_ term: Term) -> Term {
        term.isName ? term : bind(term.kind, "Mixed", term.text)
    }

    // MARK: Lines

    /// Puts an expression in a variable named after the node.
    func bind(_ kind: Kind, _ label: String, _ text: String) -> Term {
        let name = newName(label)
        add("\(kind.text) \(name) = \(text);")
        return Term(text: name, kind: kind)
    }

    func newName(_ label: String) -> String {
        var base = ShaderText.identifier(label)
        if base.hasSuffix("Map") || base.hasSuffix("MapSampler") { base += "Value" }
        return ShaderText.unique(base, in: &names)
    }

    func add(_ line: String) { piece.lines.append(ShaderCode.Line(text: indent + line, node: working.last)) }

    // MARK: Other places

    /// Writes something that reads at `place` instead of the pixel the code runs for.
    func reading<T>(at place: String, _ body: () -> T) -> T {
        scopes.append(Scope(place: place))
        defer { scopes.removeLast() }
        return body()
    }

    /// Whether this is a place some other node asked for.
    var isElsewhere: Bool { scopes.count > 1 }
    /// Whether some other node reads this at many places.
    var isInLoop: Bool { !indent.isEmpty }

    /// Repeats what `body` writes. It gets the name of the number that counts.
    func loop(_ times: String, _ body: (String) -> Void) {
        let i = ShaderText.unique("i", in: &names)
        add("for (int \(i) = 0; \(i) < \(times); \(i)++)")
        add("{")
        indent += "    "
        body(i)
        indent.removeLast(4)
        add("}")
    }

    /// A whole number in a variable of its own.
    func whole(_ label: String, _ text: String) -> String {
        let name = ShaderText.unique(ShaderText.identifier(label), in: &names)
        add("int \(name) = \(text);")
        return name
    }

    /// How many nodes in a row need their neighbors, up to and including this one.
    func row(_ id: UUID) -> Int {
        if let done = rows[id] { return done }
        rows[id] = 0
        let before = graph.links.filter { $0.to == id }.map { row($0.from) }.max() ?? 0
        let own = nodes[id].map { $0.kind.readsNeighbors && !($0.kind == .pixelate && option($0, "pick") != "average") } ?? false
        rows[id] = before + (own ? 1 : 0)
        return before + (own ? 1 : 0)
    }

    func needsFunction(_ name: String) { piece.functions.insert(name) }

    /// Calls one of the shared functions.
    func call(_ function: String, _ arguments: String...) -> String {
        needsFunction(function)
        return "Paint.\(function)(\(arguments.joined(separator: ", ")))"
    }

    func problem(_ n: GraphNode, _ message: String, line: Int? = nil) {
        let p = ShaderCode.Problem(node: n.id, line: line, message: message)
        if !problems.contains(p) { problems.append(p) }
    }

    static func title(_ n: GraphNode) -> String { n.spec.label }

    // MARK: Pictures and typed code

    static func mapName(_ pin: String) -> String { ShaderText.identifier(pin) + "Map" }

    /// The two words that name a picture and how it's read.
    func picture(_ source: ShaderCode.Picture.Source, data: Bool, label: String, whole: Bool = false) -> String {
        if case .map(let pin) = source {
            if whole { piece.wholeMaps.insert(pin) } else { piece.maps.insert(pin) }
            return ShaderCode.mark(map: pin, whole: whole)
        }
        if let i = pictures.firstIndex(where: { $0.source == source && $0.data == data }), source != .none {
            piece.pictures.insert(i)
            return pictures[i].name + ", " + pictures[i].name + "Sampler"
        }
        let key = (working.last?.uuidString ?? "") + label
        if source == .none, let i = emptyPictures[key] {
            piece.pictures.insert(i)
            return pictures[i].name + ", " + pictures[i].name + "Sampler"
        }
        if source == .none { emptyPictures[key] = pictures.count }
        let name = ShaderText.unique(ShaderText.identifier(label) + "Map", in: &pictureNames)
        pictures.append(ShaderCode.Picture(source: source, data: data, name: name))
        piece.pictures.insert(pictures.count - 1)
        return name + ", " + name + "Sampler"
    }

    /// Reads a picture. Where the model is moved, or where a loop reads, there's no size on screen to go by, so that
    /// says which size to use.
    func sample(_ picture: String, _ uv: String) -> String {
        stage == .offset || isElsewhere ? "Texture2DSampleLevel(\(picture), \(uv), 0.0)" : "Texture2DSample(\(picture), \(uv))"
    }

    func layer(_ pin: String) -> Term {
        piece.layers.insert(pin)
        let kind: Kind = pin == "Base color" || pin == "Emissive" ? .float4 : pin == "Normal" ? .float3 : .float
        return Term(text: Self.layerName(pin), kind: kind)
    }

    static func layerName(_ pin: String) -> String { "Layer" + (pin == "Base color" ? "Color" : ShaderText.identifier(pin)) }

    /// The name of the function that holds a node's typed code.
    func typed(_ n: GraphNode, header: (String) -> String, body: String) -> String {
        if methods[n.id] == nil {
            let name = ShaderText.unique(ShaderText.identifier(Self.title(n)) + "Code", in: &methodNames)
            methods[n.id] = ShaderCode.Typed(node: n.id, name: name, header: header(name), body: body)
        }
        guard let method = methods[n.id] else { return "" }
        if !piece.typed.contains(where: { $0.node == n.id }) { piece.typed.append(method) }
        return method.name
    }
}
