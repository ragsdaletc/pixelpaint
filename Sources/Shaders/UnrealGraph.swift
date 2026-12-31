import Foundation
import simd

/// A shader graph as separate Unreal nodes, in about the same arrangement. What Unreal has a node for that gives the
/// same numbers becomes that node. Everything else becomes a small Custom node with the code of just that node.
final class UnrealGraph {
    typealias Wire = UnrealNodes.Wire
    typealias Kind = ShaderCode.Kind

    enum Number {
        case fixed(Float)
        case wire(Wire)
    }

    /// What comes out of a node. A color is either one wire with four numbers, or three with the fourth in `alpha`.
    struct Term {
        var wire: Wire
        var kind: Kind
        var alpha: Number?
    }

    private struct Key: Hashable {
        var ref: OutputRef
        /// Set for what isn't the same in every part of an Unreal material.
        var stage: ShaderCode.Stage?
    }

    private struct Mask: Hashable {
        var wire: Wire
        var parts: String
    }

    private let graph: NodeGraph
    private let code: ShaderCode
    private let setup: ShaderExport.Setup
    private let writer: ShaderWriter
    private let byID: [UUID: GraphNode]
    private var places: [UUID: SIMD2<Float>] = [:]

    private var nodes = UnrealNodes()
    private var known: [String: Int] = [:]
    private var made: [Key: Term] = [:]
    private var masks: [Mask: Wire] = [:]
    private var varying: [UUID: Bool] = [:]
    private var busy: Set<UUID> = []
    private var stage = ShaderCode.Stage.surface
    /// Where the node that's being made goes, and how many helpers it has beside it.
    private var here = SIMD2<Float>.zero
    private var helpers = 0

    static func paste(_ graph: NodeGraph, _ code: ShaderCode, _ setup: ShaderExport.Setup, palette: [SIMD4<Float>] = []) -> UnrealPaste {
        let made = UnrealGraph(graph, code, setup, palette)
        made.build()
        return UnrealPaste(made.nodes, setup, isPost: code.use == .post)
    }

    private init(_ graph: NodeGraph, _ code: ShaderCode, _ setup: ShaderExport.Setup, _ palette: [SIMD4<Float>]) {
        let expanded = graph.expandedForEvaluation()
        self.graph = expanded.graph
        self.code = code
        self.setup = setup
        writer = ShaderWriter(expanded.graph, for: code.use, labels: ShaderCode.labels(graph), linear: code.linear, palette: palette)
        byID = Dictionary(expanded.graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        place(graph, [], .zero)
        for n in expanded.graph.nodes where places[n.id] == nil {
            places[n.id] = expanded.owner[n.id].flatMap { places[$0] } ?? n.position
        }
    }

    /// The nodes of a group go around the place where the group is.
    private func place(_ g: NodeGraph, _ path: [UUID], _ origin: SIMD2<Float>) {
        for n in g.nodes {
            let at = origin + n.position
            places[NodeGraph.flatID(n.id, path: path)] = at
            guard n.kind == .group, let inner = n.subgraph, !inner.nodes.isEmpty else { continue }
            var sum = SIMD2<Float>.zero
            for m in inner.nodes { sum += m.position }
            place(inner, path + [n.id], at - sum / Float(inner.nodes.count))
        }
    }

    // MARK: The whole graph

    private func build() {
        guard let out = graph.outputNode else { return }
        let isPost = code.use == .post
        let all = isPost ? ["Color"] : NodeCatalog.materialPins
        let changed = all.filter { code.pins[$0] == .changed }
        let stages: [ShaderCode.Stage] = isPost ? [.post] : [.offset, .normal, .surface]
        func pins(_ s: ShaderCode.Stage) -> [String] { isPost ? changed : changed.filter { ShaderCode.stage(of: $0) == s } }
        // Once in one piece, like the code for the view, so pictures get the same names here.
        for s in stages where !pins(s).isEmpty { _ = writer.write(s, out, pins(s)) }
        writer.reach(out, changed)
        for s in stages {
            stage = s
            for pin in pins(s) { connect(pin, out) }
        }
        guard !isPost else { return }
        here = place(graph.nodes.first { $0.kind == .shaderLayers } ?? out)
        for pin in all where code.pins[pin] == .layer { nodes.say(pin, from: layer(pin).wire) }
    }

    private func connect(_ pin: String, _ out: GraphNode) {
        here = place(out)
        var wire: Wire
        if ShaderCode.kind(of: pin) == .float { wire = self.wire(number(out, pin)) } else { wire = vector(out, pin) }
        if pin == "Position offset" {
            // Into Unreal's directions and centimeters.
            var piece = ShaderCode.Piece()
            piece.results = [ShaderCode.Result(pin: pin, text: "Offset", kind: .float3)]
            wire = custom("Position offset", piece, [("Offset", wire)], ShaderExport.Tables(values: [], pictures: []), pushes: true)[0].wire
        }
        nodes.say(pin, from: wire)
    }

    private func place(_ n: GraphNode) -> SIMD2<Float> { (places[n.id] ?? n.position) * SIMD2(1.7, 1.5) }

    /// The next free place left of the node that's being made.
    private func beside() -> SIMD2<Float> {
        helpers += 1
        return here + SIMD2(-240, Float(helpers - 1) * 80)
    }

    // MARK: One node

    private func result(_ ref: OutputRef) -> Term {
        let key = Key(ref: ref, stage: varies(ref.node) ? stage : nil)
        if let term = made[key] { return term }
        guard let n = byID[ref.node], busy.insert(n.id).inserted else { return Term(wire: wire(.fixed(0)), kind: .float) }
        let before = (here, helpers)
        here = place(n)
        helpers = 0
        let terms = own(n) ?? typed(n)
        for (socket, term) in terms { made[Key(ref: OutputRef(node: n.id, socket: socket), stage: key.stage)] = term }
        let term = terms[ref.socket] ?? Term(wire: wire(.fixed(0)), kind: .float)
        (here, helpers) = before
        busy.remove(n.id)
        return term
    }

    /// Whether Unreal gives this node or one before it something else where it moves the model or bends the light.
    private func varies(_ id: UUID) -> Bool {
        if let known = varying[id] { return known }
        varying[id] = false
        let kinds: Set<NodeKind> = [.shaderLayers, .image, .textureRead, .surfaceDirection, .cameraDirection, .fresnel, .hlsl]
        let own = byID[id].map { kinds.contains($0.kind) } ?? false
        let all = own || graph.links.contains { $0.to == id && varies($0.from) }
        varying[id] = all
        return all
    }

    /// The node's code in a Custom node.
    private func typed(_ n: GraphNode) -> [String: Term] {
        let writer = self.writer
        let sockets = n.spec.outputs.map(\.name).filter { writer.isWanted(n, $0) }
        guard !sockets.isEmpty else { return [:] }
        // Once to find what it reads. Those nodes use the same writer, so they're made before it's written for good.
        var asked: [OutputRef] = []
        writer.outside = { ref, _ in
            asked.append(ref)
            return ShaderWriter.Term(text: "Asked", kind: .float3)
        }
        _ = writer.write(alone: n, stage, sockets)
        writer.outside = nil
        var terms: [OutputRef: Term] = [:]
        for ref in asked where terms[ref] == nil { terms[ref] = result(ref) }

        var inputs: [(name: String, wire: Wire)] = []
        writer.outside = { ref, socket in
            guard let term = terms[ref] else { return nil }
            let name = writer.newName(socket.isEmpty ? "Input" : socket)
            inputs.append((name, term.wire))
            guard term.kind == .float4, let alpha = term.alpha else { return ShaderWriter.Term(text: name, kind: term.kind) }
            let last: String
            switch alpha {
            case .fixed(let x): last = ShaderExport.literal(x)
            case .wire(let wire):
                last = writer.newName(name + " alpha")
                inputs.append((last, wire))
            }
            return ShaderWriter.Term(text: "float4(\(name), \(last))", kind: .float4, isName: false)
        }
        let piece = writer.write(alone: n, stage, sockets)
        writer.outside = nil
        let tables = ShaderExport.Tables(values: writer.values, pictures: writer.pictures)
        let out = custom(ShaderWriter.title(n), piece, inputs, tables, pushes: false)
        return Dictionary(zip(sockets, out), uniquingKeysWith: { a, _ in a })
    }

    private func custom(_ title: String, _ piece: ShaderCode.Piece, _ wired: [(name: String, wire: Wire)],
                        _ tables: ShaderExport.Tables, pushes: Bool) -> [Term] {
        let body = ShaderExport.body(stage, piece, tables, setup, pushes: pushes)
        var inputs = wired
        for input in body.inputs { inputs.append((input.name, nodes.source(input, &known, at: beside()))) }
        let node = nodes.custom(title, body.text, inputs, body.outputs, at: here)
        return body.outputs.enumerated().map { Term(wire: Wire(node: node, output: $0.offset), kind: $0.element.kind) }
    }

    // MARK: Unreal's own nodes

    /// Nil when Unreal has nothing that gives the same numbers.
    private func own(_ n: GraphNode) -> [String: Term]? {
        switch n.kind {
        case .value: return ["Value": value(n)]
        case .color: return ["Color": color(n)]
        case .uv: return code.use == .post ? nil : ["Vector": Term(wire: given("UV", .uv), kind: .float2)]
        case .shaderTime: return ["Seconds": seconds(n)]
        case .math: return math(n).map { ["Value": Term(wire: $0, kind: .float)] }
        case .vectorMath: return vectorMath(n)
        case .colorLerp: return ["Color": mix(n)]
        case .clamp:
            let list: [(String, String, Number)] = [("Input", "", number(n, "Value")), ("Min", "MinDefault", setting(n, "min")),
                                                    ("Max", "MaxDefault", setting(n, "max"))]
            return ["Value": Term(wire: node("Clamp", list), kind: .float)]
        case .threshold:
            return ["Value": Term(wire: node("Step", [("Y", "ConstY", setting(n, "threshold")), ("X", "ConstX", number(n, "Value"))]), kind: .float)]
        case .invert:
            let c = color(n, "Color")
            return ["Color": Term(wire: node("OneMinus", [("Input", "", .wire(c.wire))]), kind: .float4, alpha: c.alpha)]
        case .switcher:
            let chosen = writer.option(n, "choice")
            return ["Color": color(n, chosen.isEmpty ? "A" : chosen)]
        case .splitColor:
            let c = color(n, "Color")
            var out = split(c.wire, ["R", "G", "B"], n)
            if writer.isWanted(n, "A") { out["A"] = Term(wire: wire(c.alpha ?? .fixed(1)), kind: .float) }
            return out
        case .splitVector: return split(vector(n, "Vector"), ["X", "Y", "Z"], n)
        case .combineColor: return ["Color": Term(wire: combined(n, ["R", "G", "B"]), kind: .float4, alpha: number(n, "A"))]
        case .combineVector: return ["Vector": Term(wire: combined(n, ["X", "Y", "Z"]), kind: .float3)]
        case .shaderLayers:
            let pins = NodeCatalog.layerPins.filter { writer.isWanted(n, $0) }
            return Dictionary(uniqueKeysWithValues: pins.map { ($0, layer($0)) })
        case .image: return image(n)
        case .textureRead: return texture(n)
        case .fresnel: return fresnel(n).map { ["Value": Term(wire: $0, kind: .float)] }
        case .pan: return pan(n).map { ["Coords": Term(wire: $0, kind: .float2)] }
        case .sceneRead:
            let others = n.spec.outputs.contains { $0.name != "Color" && writer.isWanted(n, $0.name) }
            guard writer.link(n, "Coords") == nil, !others else { return nil }
            let scene = given("ColorNode", .scene("PostProcessInput0"))
            return ["Color": Term(wire: mask(scene, "RGB"), kind: .float4, alpha: .fixed(1))]
        default: return nil
        }
    }

    private func value(_ n: GraphNode) -> Term {
        let whole = writer.flag(n, "integer")
        guard writer.isStarred(n, "value") else {
            return Term(wire: constant(NodeMath.valueOutput(n), at: here), kind: .float)
        }
        let star = setting(n, "value")
        guard whole else { return Term(wire: wire(star), kind: .float) }
        let half = node("Add", [("A", "ConstA", star), ("B", "ConstB", .fixed(0.5))], at: beside())
        return Term(wire: node("Floor", [("Input", "", .wire(half))]), kind: .float)
    }

    private func color(_ n: GraphNode) -> Term {
        var c = SIMD4<Float>(0, 0, 0, 1)
        if case .color(let picked) = n.value("color") { c = picked }
        c = writer.screenToGraph(c)
        if let name = writer.starName(n, "color") { return parameter(name, c, .float4) }
        return Term(wire: constant(SIMD3(c.x, c.y, c.z), at: here), kind: .float4, alpha: .fixed(c.w))
    }

    private func seconds(_ n: GraphNode) -> Term {
        let time = given("Time", .time), speed = number(n, "Speed")
        if case .fixed(1) = speed { return Term(wire: time, kind: .float) }
        return Term(wire: node("Multiply", [("A", "ConstA", .wire(time)), ("B", "ConstB", speed)]), kind: .float)
    }

    private func math(_ n: GraphNode) -> Wire? {
        func a() -> Number { number(n, "A") }
        func b() -> Number { number(n, "B") }
        func one(_ type: String, _ settings: [String] = []) -> Wire { node(type, [("Input", "", a())], settings) }
        func two(_ type: String) -> Wire { node(type, [("A", "ConstA", a()), ("B", "ConstB", b())]) }
        switch writer.option(n, "op") {
        case "add": return two("Add")
        case "subtract": return two("Subtract")
        case "multiply": return two("Multiply")
        case "min": return two("Min")
        case "max": return two("Max")
        case "power":
            // Below 0 Unreal always gives 0, and with an exponent that isn't above 0 the app doesn't.
            guard case .fixed(let exponent) = b(), exponent > 0 else { return nil }
            return node("Power", [("Base", "", a()), ("Exp", "ConstExponent", .fixed(exponent))])
        case "step": return node("Step", [("Y", "ConstY", b()), ("X", "ConstX", a())])
        case "lerp": return node("LinearInterpolate", [("A", "ConstA", a()), ("B", "ConstB", b()), ("Alpha", "ConstAlpha", number(n, "Factor"))])
        case "abs": return one("Abs")
        case "floor": return one("Floor")
        case "fraction": return one("Frac")
        case "sign": return one("Sign")
        case "clamp": return one("Saturate")
        // Without a period Sine takes the number as it is. Cosine always divides by it.
        case "sin": return one("Sine", ["Period=0.000000"])
        case "cos": return one("Cosine", ["Period=6.283185"])
        case "negate": return node("Multiply", [("A", "ConstA", a()), ("B", "ConstB", .fixed(-1))])
        default: return nil
        }
    }

    private func vectorMath(_ n: GraphNode) -> [String: Term]? {
        func pair(_ type: String) -> Wire { node(type, [("A", "", .wire(vector(n, "A"))), ("B", "", .wire(vector(n, "B")))]) }
        let v: Wire
        switch writer.option(n, "op") {
        case "add": v = pair("Add")
        case "subtract": v = pair("Subtract")
        case "multiply": v = pair("Multiply")
        case "cross": v = pair("CrossProduct")
        case "scale": v = node("Multiply", [("A", "", .wire(vector(n, "A"))), ("B", "ConstB", number(n, "Amount"))])
        case "dot": return both(n, pair("DotProduct"))
        case "distance": return both(n, pair("Distance"))
        case "length": return both(n, node("Length", [("Input", "", .wire(vector(n, "A")))]))
        default: return nil
        }
        var out = ["Vector": Term(wire: v, kind: .float3)]
        if writer.isWanted(n, "Value") {
            out["Value"] = Term(wire: node("Length", [("Input", "", .wire(v))], at: here + SIMD2(0, 110)), kind: .float)
        }
        return out
    }

    /// A number, and a vector with that number three times.
    private func both(_ n: GraphNode, _ wire: Wire) -> [String: Term] {
        let number = Term(wire: wire, kind: .float)
        var out = ["Value": number]
        if writer.isWanted(n, "Vector") { out["Vector"] = Term(wire: vector(number), kind: .float3) }
        return out
    }

    private func mix(_ n: GraphNode) -> Term {
        var factor = number(n, "Factor")
        if writer.flag(n, "clampFactor") {
            switch factor {
            case .fixed(let x): factor = .fixed(max(0, min(1, x)))
            case .wire: factor = .wire(node("Saturate", [("Input", "", factor)], at: beside()))
            }
        }
        func mixed(_ a: Number, _ b: Number, at position: SIMD2<Float>) -> Wire {
            node("LinearInterpolate", [("A", "ConstA", a), ("B", "ConstB", b), ("Alpha", "ConstAlpha", factor)], at: position)
        }
        switch n.mixType {
        case .value: return Term(wire: mixed(number(n, "A"), number(n, "B"), at: here), kind: .float)
        case .vector: return Term(wire: mixed(.wire(vector(n, "A")), .wire(vector(n, "B")), at: here), kind: .float3)
        default:
            let a = color(n, "A"), b = color(n, "B")
            let rgb = mixed(.wire(a.wire), .wire(b.wire), at: here)
            let first = a.alpha ?? .fixed(1), second = b.alpha ?? .fixed(1)
            if case .fixed(let x) = first, case .fixed(let y) = second, x == y { return Term(wire: rgb, kind: .float4, alpha: first) }
            return Term(wire: rgb, kind: .float4, alpha: .wire(mixed(first, second, at: here + SIMD2(0, 160))))
        }
    }

    private func split(_ wire: Wire, _ names: [String], _ n: GraphNode) -> [String: Term] {
        var out: [String: Term] = [:]
        for (name, part) in zip(names, ["R", "G", "B"]) where writer.isWanted(n, name) {
            out[name] = Term(wire: mask(wire, part), kind: .float)
        }
        return out
    }

    private func combined(_ n: GraphNode, _ sockets: [String]) -> Wire {
        let parts = sockets.map { number(n, $0) }
        if case .fixed(let x) = parts[0], case .fixed(let y) = parts[1], case .fixed(let z) = parts[2] {
            return constant(SIMD3(x, y, z), at: here)
        }
        let first = node("AppendVector", [("A", "", parts[0]), ("B", "", parts[1])], at: beside())
        return node("AppendVector", [("A", "", .wire(first)), ("B", "", parts[2])])
    }

    // MARK: Textures

    private func layer(_ pin: String) -> Term {
        // What moves the model has no size on screen to go by, so it has a texture node of its own.
        let whole = stage == .offset
        var apart: [String: Int] = [:]
        for (key, i) in known where key.hasSuffix(" whole") { apart[String(key.dropLast(6))] = i }
        var wire: Wire
        if whole {
            wire = nodes.layer(pin, setup, &apart, whole: true, at: here)
            for (key, i) in apart { known[key + " whole"] = i }
        } else {
            wire = nodes.layer(pin, setup, &known, at: here)
        }
        if pin == "Emissive", setup.emissiveStrength != 1 {
            let key = Mask(wire: wire, parts: "stronger")
            wire = masks[key] ?? nodes.stronger(wire, setup.emissiveStrength, at: here + SIMD2(290, 0))
            masks[key] = wire
        }
        switch pin {
        case "Base color", "Emissive": return Term(wire: wire, kind: .float4, alpha: .fixed(1))
        case "Normal": return Term(wire: wire, kind: .float3)
        default: return Term(wire: wire, kind: .float)
        }
    }

    /// Where a texture is read. Nil is the model's own UV.
    private func coords(_ n: GraphNode) -> Wire? {
        guard let l = writer.link(n, "Coords") else { return nil }
        let term = result(OutputRef(node: l.from, socket: l.fromSocket))
        return term.kind == .float2 ? term.wire : mask(vector(term), "RG")
    }

    private func picture(_ n: GraphNode, data: Bool, label: String) -> [String: Term]? {
        // Unreal's own UV isn't the one of the view.
        guard code.use != .post || writer.link(n, "Coords") != nil, case .image(let id?) = n.value("image") else { return nil }
        let words = writer.picture(.image(id), data: data, label: label)
        guard let name = words.components(separatedBy: ",").first,
              let picture = writer.pictures.first(where: { $0.name == name }) else { return nil }
        let settings = ", sRGB " + (data || code.use == .post ? "off" : "on")
        let i = nodes.textureSample(name, ShaderExport.file(picture, setup) + settings, normal: false, uv: coords(n),
                                    whole: stage == .offset, at: here)
        let alpha = Wire(node: i, output: 4)
        return ["Color": Term(wire: Wire(node: i), kind: .float4, alpha: .wire(alpha)), "Alpha": Term(wire: alpha, kind: .float)]
    }

    private func image(_ n: GraphNode) -> [String: Term]? {
        guard writer.link(n, "Color") == nil else { return nil }
        let plain: [(String, Float)] = [("tileU", 1), ("tileV", 1), ("angle", 0), ("offsetU", 0), ("offsetV", 0)]
        let moved = plain.contains { writer.isStarred(n, $0.0) || ShaderWriter.number(n.value($0.0)) != $0.1 }
        guard writer.option(n, "projection") == "UV", writer.option(n, "wrap") == "Repeat", !moved else { return nil }
        return picture(n, data: false, label: "Image")
    }

    private func texture(_ n: GraphNode) -> [String: Term]? {
        guard writer.option(n, "wrap") == "Repeat" else { return nil }
        let from = writer.option(n, "source")
        guard NodeCatalog.layerPins.contains(from) else { return picture(n, data: writer.flag(n, "data"), label: "Texture") }
        // The strength is part of what the layers give, not of the texture.
        guard code.use != .post, from != "Emissive" || writer.link(n, "Coords") != nil || setup.emissiveStrength == 1 else { return nil }
        var term: Term
        if let uv = coords(n) {
            var none: [String: Int] = [:]
            let first = nodes.layer(from, setup, &none, whole: stage == .offset, uv: uv, at: here)
            term = Term(wire: first, kind: ["Base color", "Emissive", "Normal"].contains(from) ? .float3 : .float)
        } else {
            term = layer(from)
        }
        guard term.kind != .float else {
            return ["Color": Term(wire: vector(term), kind: .float4, alpha: .fixed(1)), "Alpha": Term(wire: wire(.fixed(1)), kind: .float)]
        }
        let alpha: Number = from == "Normal" ? .fixed(1) : .wire(Wire(node: term.wire.node, output: 4))
        term.kind = .float4
        term.alpha = alpha
        var out = ["Color": term]
        if writer.isWanted(n, "Alpha") { out["Alpha"] = Term(wire: wire(alpha), kind: .float) }
        return out
    }

    // MARK: Shader nodes

    private func fresnel(_ n: GraphNode) -> Wire? {
        // The painted normal wired straight in is what Unreal uses anyway.
        let painted = writer.link(n, "Normal").map { byID[$0.from]?.kind == .shaderLayers && $0.fromSocket == "Normal" } ?? true
        guard painted, stage != .offset else { return nil }
        var inputs: [(String, String, Number)] = []
        switch number(n, "Width") {
        case .fixed(let x): inputs.append(("ExponentIn", "Exponent", .fixed(7 - 6 * max(0, min(1, x)))))
        case .wire(let width):
            let part = node("Saturate", [("Input", "", .wire(width))], at: beside())
            let power = node("LinearInterpolate", [("A", "ConstA", .fixed(7)), ("B", "ConstB", .fixed(1)), ("Alpha", "ConstAlpha", .wire(part))],
                             at: beside())
            inputs.append(("ExponentIn", "Exponent", .wire(power)))
        }
        inputs.append(("BaseReflectFractionIn", "BaseReflectFraction", .fixed(0)))
        // The painted normal isn't known yet while it's being made.
        if stage == .normal { inputs.append(("Normal", "", .wire(given("WorldNormal", .vertexNormal)))) }
        return node("Fresnel", inputs)
    }

    private func pan(_ n: GraphNode) -> Wire? {
        guard code.use != .post, !writer.isStarred(n, "speedU"), !writer.isStarred(n, "speedV") else { return nil }
        var uv = given("UV", .uv)
        if let l = writer.link(n, "Coords") {
            let term = result(OutputRef(node: l.from, socket: l.fromSocket))
            // Unreal's Panner only gives two numbers.
            guard term.kind == .float2 else { return nil }
            uv = term.wire
        }
        let time = writer.link(n, "Time") == nil ? Number.wire(given("Time", .time)) : number(n, "Time")
        let speed = ["speedU", "speedV"].map { UnrealNodes.number(ShaderWriter.number(n.value($0))) }
        return node("Panner", [("Coordinate", "", .wire(uv)), ("Time", "", time)], ["SpeedX=" + speed[0], "SpeedY=" + speed[1]])
    }

    // MARK: Making nodes

    /// `inputs`: the pin, the setting that stands in for it when it only has a number, and what goes in.
    private func node(_ type: String, _ inputs: [(String, String, Number)], _ settings: [String] = [], at position: SIMD2<Float>? = nil) -> Wire {
        var made = UnrealNodes.Node(type: type, settings: settings, position: position ?? here)
        for (pin, setting, number) in inputs {
            if case .fixed(let x) = number, !setting.isEmpty {
                made.settings.append(setting + "=" + UnrealNodes.number(x))
                made.inputs.append(UnrealNodes.Input(name: pin))
            } else {
                made.inputs.append(UnrealNodes.Input(name: pin, wire: wire(number)))
            }
        }
        return Wire(node: nodes.add(made))
    }

    private func constant(_ x: Float, at position: SIMD2<Float>) -> Wire {
        Wire(node: nodes.add(UnrealNodes.Node(type: "Constant", settings: ["R=" + UnrealNodes.number(x)], position: position)))
    }

    private func constant(_ v: SIMD3<Float>, at position: SIMD2<Float>) -> Wire {
        let setting = "Constant=" + UnrealNodes.color(SIMD4(v, 1))
        return Wire(node: nodes.add(UnrealNodes.Node(type: "Constant3Vector", outputs: 4, settings: [setting], position: position)))
    }

    private func wire(_ number: Number) -> Wire {
        switch number {
        case .fixed(let x): return constant(x, at: beside())
        case .wire(let wire): return wire
        }
    }

    private func given(_ name: String, _ source: ShaderExport.Source) -> Wire {
        nodes.source(ShaderExport.Input(name: name, from: source), &known, at: beside())
    }

    /// A starred value, which the code nodes may read too.
    private func parameter(_ name: String, _ v: SIMD4<Float>, _ kind: Kind) -> Term {
        if kind == .float { return Term(wire: given(name, .number(v.x, whole: false)), kind: .float) }
        let wire = given(name, .color(v))
        return Term(wire: wire, kind: kind, alpha: kind == .float4 ? .wire(Wire(node: wire.node, output: 4)) : nil)
    }

    /// Some of a wire's numbers. Nodes that have them as outputs don't need another one for that.
    private func mask(_ wire: Wire, _ parts: String) -> Wire {
        let apart = ["VectorParameter", "Constant3Vector", "TextureSampleParameter2D"]
        if parts.count == 1, wire.output == 0, apart.contains(nodes.nodes[wire.node].type),
           let i = ["R", "G", "B"].firstIndex(of: parts) {
            return Wire(node: wire.node, output: i + 1)
        }
        let key = Mask(wire: wire, parts: parts)
        if let made = masks[key] { return made }
        let settings = ["R", "G", "B", "A"].map { $0 + "=" + (parts.contains($0) ? "True" : "False") }
        let made = node("ComponentMask", [("Input", "", .wire(wire))], settings, at: beside())
        masks[key] = made
        return made
    }

    // MARK: Reading

    private enum Reading {
        case term(Term)
        /// Typed in, and the kind of socket it's typed into.
        case typed(SIMD4<Float>, SocketType)
    }

    private func reading(_ n: GraphNode, _ socket: String) -> Reading {
        if let l = writer.link(n, socket) { return .term(result(OutputRef(node: l.from, socket: l.fromSocket))) }
        let type = n.spec.inputs.first { $0.name == socket }?.type ?? .value
        let typed = n.inputDefault(socket)
        let number = type == .color ? writer.screenToGraph(typed) : typed
        guard let name = writer.starName(n, "in:" + socket) else { return .typed(number, type) }
        return .term(parameter(name, number, type == .value ? .float : type == .vector ? .float3 : .float4))
    }

    private func number(_ n: GraphNode, _ socket: String) -> Number {
        switch reading(n, socket) {
        case .term(let term): return .wire(number(term))
        case .typed(let v, let type): return .fixed(ShaderWriter.convert(v, from: type, to: .float).x)
        }
    }

    private func vector(_ n: GraphNode, _ socket: String) -> Wire {
        switch reading(n, socket) {
        case .term(let term): return vector(term)
        case .typed(let v, let type):
            let c = ShaderWriter.convert(v, from: type, to: .float3)
            return constant(SIMD3(c.x, c.y, c.z), at: beside())
        }
    }

    /// Always with the fourth number apart.
    private func color(_ n: GraphNode, _ socket: String) -> Term {
        switch reading(n, socket) {
        case .term(let term):
            guard term.kind == .float4 else { return Term(wire: vector(term), kind: .float4, alpha: .fixed(1)) }
            return Term(wire: vector(term), kind: .float4, alpha: term.alpha ?? .wire(mask(term.wire, "A")))
        case .typed(let v, let type):
            let c = ShaderWriter.convert(v, from: type, to: .float4)
            return Term(wire: constant(SIMD3(c.x, c.y, c.z), at: beside()), kind: .float4, alpha: .fixed(c.w))
        }
    }

    /// A setting of the node, which is a parameter when it's starred.
    private func setting(_ n: GraphNode, _ param: String) -> Number {
        let x = ShaderWriter.number(n.value(param))
        guard let name = writer.starName(n, param) else { return .fixed(x) }
        return .wire(parameter(name, SIMD4(x, 0, 0, 0), .float).wire)
    }

    // The same as ShaderWriter.convert.

    private func number(_ term: Term) -> Wire {
        let weights: SIMD3<Float>
        switch term.kind {
        case .float: return term.wire
        case .float4: weights = SIMD3(0.2126, 0.7152, 0.0722)
        default: weights = SIMD3(repeating: 1 / 3)
        }
        let by = constant(weights, at: beside())
        return node("DotProduct", [("A", "", .wire(vector(term))), ("B", "", .wire(by))], at: beside())
    }

    private func vector(_ term: Term) -> Wire {
        switch term.kind {
        case .float3: return term.wire
        case .float4: return term.alpha == nil ? mask(term.wire, "RGB") : term.wire
        case .float2: return node("AppendVector", [("A", "", .wire(term.wire)), ("B", "", .fixed(0))], at: beside())
        case .float:
            let ones = constant(SIMD3(repeating: 1), at: beside())
            return node("Multiply", [("A", "", .wire(term.wire)), ("B", "", .wire(ones))], at: beside())
        }
    }
}
