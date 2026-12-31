import Foundation
import simd

/// Nodes of an Unreal material, written as the text Unreal's own Copy makes, so they can be pasted into one.
/// Unreal builds a node's pins itself and takes the wires from the text: inputs by name, outputs by their order.
struct UnrealNodes {
    /// One of a node's outputs.
    struct Wire: Hashable {
        var node: Int
        var output = 0
    }

    struct Input {
        var name: String
        var wire: Wire?
    }

    struct Node {
        /// What comes after MaterialExpression in Unreal's name for it.
        var type: String
        var inputs: [Input] = []
        var outputs = 1
        /// What a Custom node calls its outputs.
        var names: [String] = []
        /// Lines such as `ConstB=1.500000`.
        var settings: [String] = []
        var position = SIMD2<Float>.zero
        /// Shows in a bubble above the node.
        var comment = ""
    }

    private(set) var nodes: [Node] = []
    /// The painted textures and pictures to pick, by the name of the parameter.
    private(set) var textures: [(name: String, file: String)] = []
    /// What's to be connected to the material by hand, which pasting can't do.
    private(set) var ends: [(pin: String, wire: Wire)] = []

    @discardableResult
    mutating func add(_ node: Node) -> Int {
        nodes.append(node)
        return nodes.count - 1
    }

    /// Adds to what the bubble says.
    mutating func say(_ text: String, on node: Int) {
        nodes[node].comment += nodes[node].comment.isEmpty ? text : ", " + text
    }

    private mutating func pick(_ name: String, _ file: String) {
        if !textures.contains(where: { $0.name == name }) { textures.append((name, file)) }
    }

    /// Leaves out nodes that lead nowhere.
    mutating func prune() {
        var reached = Set(ends.map(\.wire.node))
        var stack = Array(reached)
        while let i = stack.popLast() {
            for wire in nodes[i].inputs.compactMap(\.wire) where reached.insert(wire.node).inserted { stack.append(wire.node) }
        }
        guard reached.count < nodes.count else { return }
        var index: [Int: Int] = [:]
        var kept: [Node] = []
        for i in nodes.indices where reached.contains(i) {
            index[i] = kept.count
            kept.append(nodes[i])
        }
        func moved(_ wire: Wire) -> Wire { Wire(node: index[wire.node] ?? 0, output: wire.output) }
        for i in kept.indices {
            for k in kept[i].inputs.indices { kept[i].inputs[k].wire = kept[i].inputs[k].wire.map(moved) }
        }
        nodes = kept
        ends = ends.map { ($0.pin, moved($0.wire)) }
        textures = textures.filter { texture in kept.contains { $0.settings.contains("ParameterName=\"\(texture.name)\"") } }
    }

    // MARK: Making room

    /// About as large as Unreal draws it.
    static func size(_ node: Node) -> SIMD2<Float> {
        let rows = Float(max(node.inputs.count, node.outputs, 1))
        let bubble: Float = node.comment.isEmpty ? 0 : 40
        switch node.type {
        case "TextureSampleParameter2D": return SIMD2(260, 250 + bubble)
        case "TextureObjectParameter": return SIMD2(260, 220 + bubble)
        case "VectorParameter", "Constant3Vector", "Constant4Vector": return SIMD2(220, 200 + bubble)
        case "Custom": return SIMD2(300, 90 + 26 * rows + bubble)
        case "SceneTexture": return SIMD2(260, 140 + bubble)
        case "ScalarParameter": return SIMD2(220, 90 + bubble)
        default: return SIMD2(190, 60 + 26 * rows + bubble)
        }
    }

    /// Moves nodes down until none lies on another.
    mutating func spread() {
        let gap: Float = 24
        var placed: [(low: SIMD2<Float>, high: SIMD2<Float>)] = []
        let order = nodes.indices.sorted {
            let a = nodes[$0].position, b = nodes[$1].position
            return a.y != b.y ? a.y < b.y : a.x != b.x ? a.x < b.x : $0 < $1
        }
        for i in order {
            let size = Self.size(nodes[i])
            var low = nodes[i].position
            var moved = true
            while moved {
                moved = false
                for other in placed where low.x < other.high.x + gap && low.x + size.x + gap > other.low.x
                    && low.y < other.high.y + gap && low.y + size.y + gap > other.low.y {
                    low.y = other.high.y + gap
                    moved = true
                }
            }
            nodes[i].position = low
            placed.append((low, low + size))
        }
    }

    /// Says above the node that this output goes to the material's pin.
    mutating func say(_ pin: String, from wire: Wire) {
        ends.append((pin, wire))
        let node = nodes[wire.node]
        let to = ShaderExport.unreal(pin)
        guard node.outputs > 1 else { return say(to, on: wire.node) }
        let title: String
        switch node.type {
        case "TextureSampleParameter2D": title = ["RGB", "R", "G", "B", "A", "RGBA"][min(wire.output, 5)]
        case "VectorParameter", "Constant3Vector", "Constant4Vector": title = ["Color", "R", "G", "B", "A"][min(wire.output, 4)]
        case "SceneTexture": title = "Color"
        default: title = wire.output == 0 ? "return" : node.names.indices.contains(wire.output) ? node.names[wire.output] : "Output \(wire.output + 1)"
        }
        say(title + " to " + to, on: wire.node)
    }

    // MARK: Text

    /// `name` makes the ids, so the same nodes always give the same text.
    func text(_ name: String) -> String {
        var readers: [Wire: [(node: Int, input: Int)]] = [:]
        for (i, node) in nodes.enumerated() {
            for (k, input) in node.inputs.enumerated() {
                if let wire = input.wire { readers[wire, default: []].append((i, k)) }
            }
        }
        func pin(_ node: Int, _ index: Int, out: Bool) -> String { Self.id("\(name)/\(node)/\(out ? "out" : "in")\(index)") }
        var lines: [String] = []
        for (i, node) in nodes.enumerated() {
            let type = "/Script/Engine.MaterialExpression" + node.type
            let own = "PixelPaint\(node.type)_\(i)"
            let comment = Self.quoted(node.comment)
            lines.append("Begin Object Class=/Script/UnrealEd.MaterialGraphNode\(node.type == "Custom" ? "_Custom" : "") Name=\"PixelPaint_\(i)\"")
            lines.append("   Begin Object Class=\(type) Name=\"\(own)\"")
            lines.append("   End Object")
            lines.append("   Begin Object Name=\"\(own)\"")
            lines += node.settings.map { "      " + $0 }
            if !node.comment.isEmpty { lines += ["      Desc=\(comment)", "      bCommentBubbleVisible=True"] }
            lines.append("   End Object")
            lines.append("   MaterialExpression=\"\(type)'\(own)'\"")
            lines.append("   NodePosX=\(Self.grid(node.position.x))")
            lines.append("   NodePosY=\(Self.grid(node.position.y))")
            if !node.comment.isEmpty {
                lines += ["   bCommentBubblePinned=True", "   bCommentBubbleVisible=True", "   NodeComment=\(comment)"]
            }
            for (k, input) in node.inputs.enumerated() {
                let to = input.wire.map { ",LinkedTo=(PixelPaint_\($0.node) \(pin($0.node, $0.output, out: true)),)" } ?? ""
                lines.append("   CustomProperties Pin (PinId=\(pin(i, k, out: false)),PinName=\(Self.quoted(input.name))\(to),)")
            }
            for k in 0..<node.outputs {
                let list = (readers[Wire(node: i, output: k)] ?? []).map { "PixelPaint_\($0.node) \(pin($0.node, $0.input, out: false))," }
                let to = list.isEmpty ? "" : ",LinkedTo=(\(list.joined()))"
                let title = k == 0 ? "Output" : "Output\(k + 1)"
                lines.append("   CustomProperties Pin (PinId=\(pin(i, k, out: true)),PinName=\"\(title)\",Direction=\"EGPD_Output\"\(to),)")
            }
            lines.append("End Object")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Unreal keeps its nodes on a grid of 16.
    private static func grid(_ x: Float) -> Int { x.isFinite ? Int((max(-1e6, min(1e6, x)) / 16).rounded()) * 16 : 0 }

    /// The way Unreal writes text between quotes.
    static func quoted(_ text: String) -> String {
        var out = "\""
        for c in text.replacingOccurrences(of: "\r\n", with: "\n") {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n", "\r": out += "\\n"
            case "\t": out += "\\t"
            default: out.append(c)
            }
        }
        return out + "\""
    }

    static func number(_ x: Float) -> String { String(format: "%.6f", x.isFinite ? Double(x) : 0) }

    static func color(_ c: SIMD4<Float>) -> String {
        "(R=\(number(c.x)),G=\(number(c.y)),B=\(number(c.z)),A=\(number(c.w)))"
    }

    /// 32 digits that follow from the text.
    private static func id(_ text: String) -> String {
        func hash(_ start: UInt64) -> UInt64 { text.utf8.reduce(start) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 } }
        return String(format: "%016llX%016llX", hash(0xCBF2_9CE4_8422_2325), hash(0x9AE1_6A3B_2F90_404F))
    }
}

// MARK: - The nodes an export needs

extension UnrealNodes {
    /// The kinds of numbers, as a Custom node calls them.
    static func type(_ kind: ShaderCode.Kind) -> String { "CMOT_Float\(kind.rawValue)" }

    /// A Custom node with the code. Its inputs are connected already.
    mutating func custom(_ title: String, _ code: String, _ inputs: [(name: String, wire: Wire)], _ outputs: [ShaderExport.Output],
                         at position: SIMD2<Float>) -> Int {
        var settings = ["Code=" + Self.quoted(code), "OutputType=" + Self.type(outputs.first?.kind ?? .float), "Description=" + Self.quoted(title)]
        for (i, input) in inputs.enumerated() { settings.append("Inputs(\(i))=(InputName=\"\(input.name)\")") }
        for (i, output) in outputs.dropFirst().enumerated() {
            settings.append("AdditionalOutputs(\(i))=(OutputName=\"\(output.name)\",OutputType=\(Self.type(output.kind)))")
        }
        if outputs.count > 1 {
            settings.append("bShowOutputNameOnPin=True")
            settings.append("Outputs(0)=(OutputName=\"return\")")
            for (i, output) in outputs.dropFirst().enumerated() { settings.append("Outputs(\(i + 1))=(OutputName=\"\(output.name)\")") }
        }
        return add(Node(type: "Custom", inputs: inputs.map { Input(name: $0.name, wire: $0.wire) }, outputs: max(outputs.count, 1),
                        names: outputs.map(\.name), settings: settings, position: position))
    }

    /// A number or color that can be changed in Unreal without opening the material.
    mutating func scalar(_ name: String, _ x: Float, at position: SIMD2<Float>) -> Wire {
        Wire(node: add(Node(type: "ScalarParameter", settings: ["DefaultValue=" + Self.number(x), "ParameterName=\"\(name)\""], position: position)))
    }

    /// Output 0 has red, green and blue, output 4 has alpha.
    mutating func vector(_ name: String, _ c: SIMD4<Float>, at position: SIMD2<Float>) -> Wire {
        Wire(node: add(Node(type: "VectorParameter", outputs: 5, settings: ["DefaultValue=" + Self.color(c), "ParameterName=\"\(name)\""],
                            position: position)))
    }

    /// Until the painted texture is picked, a normal map stands in with a flat one of Unreal's.
    private static func picked(_ name: String, normal: Bool) -> [String] {
        ["ParameterName=\"\(name)\""] + (normal ? ["Texture=\"/Script/Engine.Texture2D'/Engine/EngineMaterials/DefaultNormal.DefaultNormal'\"",
                                                   "SamplerType=SAMPLERTYPE_Normal"] : [])
    }

    /// A texture that's read by code.
    mutating func textureObject(_ name: String, _ file: String, normal: Bool, at position: SIMD2<Float>) -> Wire {
        pick(name, file)
        return Wire(node: add(Node(type: "TextureObjectParameter", settings: Self.picked(name, normal: normal), position: position)))
    }

    /// A texture that Unreal reads. Its outputs are RGB, R, G, B, A and RGBA. `whole` reads it at full size, for
    /// what moves the model.
    mutating func textureSample(_ name: String, _ file: String, normal: Bool, uv: Wire? = nil, whole: Bool = false,
                                at position: SIMD2<Float>) -> Int {
        pick(name, file)
        let size = whole ? ["MipValueMode=TMVM_MipLevel", "ConstMipValue=0"] : []
        return add(Node(type: "TextureSampleParameter2D", inputs: [Input(name: "UVs", wire: uv)], outputs: 6,
                        settings: Self.picked(name, normal: normal) + size, position: position))
    }

    /// The texture that has one of the painted layers' maps, and which of its outputs that is.
    mutating func layer(_ pin: String, _ setup: ShaderExport.Setup, _ known: inout [String: Int], whole: Bool = false,
                        uv: Wire? = nil, at position: SIMD2<Float>) -> Wire {
        let name = ShaderExport.texture(pin).map
        let output = ["AO": 1, "Roughness": 2, "Metallic": 3, "Opacity": 1, "Height": 1][pin] ?? 0
        if let i = known[name] { return Wire(node: i, output: output) }
        guard case .texture(let file, let settings, let normal) = ShaderExport.source(pin, setup) else { return Wire(node: 0) }
        let i = textureSample(name, file + settings, normal: normal, uv: uv, whole: whole, at: position)
        known[name] = i
        return Wire(node: i, output: output)
    }

    /// What an exported input says to connect to it. `known` holds the nodes that are there already.
    mutating func source(_ input: ShaderExport.Input, _ known: inout [String: Int], at position: SIMD2<Float>) -> Wire {
        func shared(_ key: String, _ make: (inout UnrealNodes) -> Int) -> Int {
            if let i = known[key] { return i }
            let i = make(&self)
            known[key] = i
            return i
        }
        func plain(_ type: String) -> Wire { Wire(node: shared(type) { $0.add(Node(type: type, position: position)) }) }
        switch input.from {
        case .uv: return plain("TextureCoordinate")
        case .time: return plain("Time")
        case .cameraPosition: return plain("CameraPositionWS")
        case .cameraVector: return plain("CameraVectorWS")
        case .vertexNormal: return plain("VertexNormalWS")
        case .pixelNormal: return plain("PixelNormalWS")
        case .worldPosition, .localPosition:
            let local = input.from == .localPosition
            let world = shared("WorldPosition") {
                $0.add(Node(type: "WorldPosition", outputs: 3, settings: ["WorldPositionShaderOffset=WPT_ExcludeAllShaderOffsets"],
                            position: position - SIMD2(local ? 260 : 0, 0)))
            }
            guard local else { return Wire(node: world) }
            return Wire(node: shared("TransformPosition") {
                $0.add(Node(type: "TransformPosition", inputs: [Input(name: "Input", wire: Wire(node: world))],
                            settings: ["TransformSourceType=TRANSFORMPOSSOURCE_World", "TransformType=TRANSFORMPOSSOURCE_Local"],
                            position: position))
            })
        case .bounds(let far):
            return Wire(node: shared("ObjectLocalBounds") { $0.add(Node(type: "ObjectLocalBounds", outputs: 4, position: position)) },
                        output: far ? 3 : 2)
        case .number(let x, _):
            return Wire(node: shared("= " + input.name) { $0.scalar(input.name, x, at: position).node })
        case .color(let c):
            return Wire(node: shared("= " + input.name) { $0.vector(input.name, c, at: position).node })
        case .alpha(let name, let c):
            return Wire(node: shared("= " + name) { $0.vector(name, c, at: position).node }, output: 4)
        case .texture(let file, let settings, let normal):
            return Wire(node: shared("= " + input.name) {
                $0.textureObject(input.name, file + settings, normal: normal, at: position).node
            })
        case .scene(let id):
            return Wire(node: shared(id) {
                $0.add(Node(type: "SceneTexture", inputs: [Input(name: "UVs")], outputs: 3, settings: ["SceneTextureId=PPI_" + id], position: position))
            })
        }
    }
}
