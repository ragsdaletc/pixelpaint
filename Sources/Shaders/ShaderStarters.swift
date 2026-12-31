import Foundation
import simd

/// The material shaders and post processes that come with the app.
enum ShaderStarters {
    static let materials: [NodePreset] = [rimGlow(), pulse(), dissolve(), waves(), driftingLight()]
    static let posts: [NodePreset] = [inkOutline(), pixelScreen(), toonSteps(), softGlow(), underwater()]
    static let all = materials + posts

    /// The first graph every material or post process gets, with room for what's added in the middle.
    private struct Builder {
        var graph = NodeGraph(nodes: [], links: [], images: [:])
        let prefix: String
        let use: GraphUse
        /// The Layers node, or a post process's Scene.
        let start: UUID
        let out: UUID

        /// `own` are the pins that don't come straight from the layers.
        init(_ number: Int, own: Set<String>, right: Float = 1300) {
            self.init(String(format: "C%07d", number), .material, .shaderLayers, right)
            for pin in NodeCatalog.layerPins where NodeCatalog.materialPins.contains(pin) && !own.contains(pin) { link(start, pin, out, pin) }
        }

        init(post number: Int, right: Float) {
            self.init(String(format: "D%07d", number), .post, .sceneRead, right)
        }

        private init(_ prefix: String, _ use: GraphUse, _ first: NodeKind, _ right: Float) {
            self.prefix = prefix
            self.use = use
            start = Self.uuid(prefix, 1)
            out = Self.uuid(prefix, 2)
            graph.nodes = [GraphNode(id: start, kind: first, position: SIMD2(0, 0), params: [:], exposed: []),
                           GraphNode(id: out, kind: use.output, position: SIMD2(right, 0), params: [:], exposed: [])]
        }

        private static func uuid(_ prefix: String, _ n: Int) -> UUID {
            UUID(uuidString: "\(prefix)-0000-0000-0000-\(String(format: "%012d", n))")!
        }

        /// `typed`: values in sockets nothing is connected to. `stars`: what shows in the Material tab or the View menu.
        mutating func add(_ kind: NodeKind, _ x: Float, _ y: Float, _ params: [String: NodeValue] = [:],
                          typed: [String: NodeValue] = [:], stars: [String] = []) -> UUID {
            let id = Self.uuid(prefix, graph.nodes.count + 1)
            var node = GraphNode(id: id, kind: kind, position: SIMD2(x, y), params: params,
                                 exposed: Set(stars.map { GraphEditing.exposedKey(node: id, param: $0) }))
            node.inputValues = typed
            graph.nodes.append(node)
            return id
        }

        mutating func link(_ from: UUID, _ fromSocket: String, _ to: UUID, _ toSocket: String) {
            graph.links.append(NodeLink(from: from, fromSocket: fromSocket, to: to, toSocket: toSocket))
        }

        func preset(_ name: String) -> NodePreset {
            NodePreset(id: Self.uuid(prefix, 0), name: name, graph: graph.adapted(to: use), builtIn: true)
        }
    }

    /// Light around the edges, added to what already glows.
    private static func rimGlow() -> NodePreset {
        var b = Builder(1, own: ["Emissive"])
        let rim = b.add(.fresnel, 300, 420, typed: ["Width": .float(0.5)], stars: ["in:Width"])
        let color = b.add(.color, 300, 640, ["color": .color(SIMD4(0.35, 0.75, 1, 1))], stars: ["color"])
        let strength = b.add(.math, 540, 420, ["op": .option("multiply")], typed: ["B": .float(1.5)], stars: ["in:B"])
        let light = b.add(.vectorMath, 780, 480, ["op": .option("scale")])
        let sum = b.add(.vectorMath, 1020, 360, ["op": .option("add")])
        b.link(rim, "Value", strength, "A")
        b.link(color, "Color", light, "A")
        b.link(strength, "Value", light, "Amount")
        b.link(b.start, "Emissive", sum, "A")
        b.link(light, "Vector", sum, "B")
        b.link(sum, "Vector", b.out, "Emissive")
        return b.preset("Rim glow")
    }

    /// What's painted as glowing gets brighter and darker.
    private static func pulse() -> NodePreset {
        var b = Builder(2, own: ["Emissive"])
        let time = b.add(.shaderTime, 300, 420, typed: ["Speed": .float(3)], stars: ["in:Speed"])
        let wave = b.add(.math, 520, 420, ["op": .option("sin")])
        let range = b.add(.mapRange, 740, 420, ["fromMin": .float(-1), "fromMax": .float(1), "toMin": .float(0.25), "toMax": .float(1.5)],
                          stars: ["toMin", "toMax"])
        let light = b.add(.vectorMath, 1000, 320, ["op": .option("scale")])
        b.link(time, "Seconds", wave, "A")
        b.link(wave, "Value", range, "Value")
        b.link(b.start, "Emissive", light, "A")
        b.link(range, "Value", light, "Amount")
        b.link(light, "Vector", b.out, "Emissive")
        return b.preset("Pulse")
    }

    /// The model falls apart along a noise, with a glowing edge.
    private static func dissolve() -> NodePreset {
        var b = Builder(3, own: ["Emissive", "Opacity"])
        let place = b.add(.position, 200, 420)
        let noise = b.add(.noise, 420, 420, ["scale": .float(6)], stars: ["scale"])
        let amount = b.add(.value, 420, 700, ["value": .float(0.45)], stars: ["value"])
        let left = b.add(.math, 660, 420, ["op": .option("subtract")])
        let holes = b.add(.math, 880, 420, ["op": .option("step")], typed: ["B": .float(0)])
        let solid = b.add(.math, 1080, 420, ["op": .option("multiply")])
        let near = b.add(.mapRange, 880, 640, ["fromMin": .float(0), "fromMax": .float(0.06), "toMin": .float(1), "toMax": .float(0)])
        let edge = b.add(.math, 1080, 640, ["op": .option("clamp")])
        let color = b.add(.color, 880, 860, ["color": .color(SIMD4(1, 0.5, 0.1, 1))], stars: ["color"])
        let light = b.add(.vectorMath, 1080, 820, ["op": .option("scale")])
        let sum = b.add(.vectorMath, 1080, 180, ["op": .option("add")])
        b.link(place, "Vector", noise, "Coords")
        b.link(noise, "Value", left, "A")
        b.link(amount, "Value", left, "B")
        b.link(left, "Value", holes, "A")
        b.link(b.start, "Opacity", solid, "A")
        b.link(holes, "Value", solid, "B")
        b.link(solid, "Value", b.out, "Opacity")
        b.link(left, "Value", near, "Value")
        b.link(near, "Value", edge, "A")
        b.link(color, "Color", light, "A")
        b.link(edge, "Value", light, "Amount")
        b.link(b.start, "Emissive", sum, "A")
        b.link(light, "Vector", sum, "B")
        b.link(sum, "Vector", b.out, "Emissive")
        return b.preset("Dissolve")
    }

    /// Pushes the surface in and out, in waves from the bottom to the top.
    private static func waves() -> NodePreset {
        var b = Builder(4, own: [])
        let place = b.add(.position, 100, 420)
        let split = b.add(.splitVector, 320, 420)
        let many = b.add(.math, 540, 420, ["op": .option("multiply")], typed: ["B": .float(12)], stars: ["in:B"])
        let time = b.add(.shaderTime, 540, 620, typed: ["Speed": .float(3)], stars: ["in:Speed"])
        let moved = b.add(.math, 760, 420, ["op": .option("subtract")])
        let wave = b.add(.math, 960, 420, ["op": .option("sin")])
        let height = b.add(.math, 760, 640, ["op": .option("multiply")], typed: ["B": .float(0.02)], stars: ["in:B"])
        let push = b.add(.positionOffset, 1000, 640)
        b.link(place, "Vector", split, "Vector")
        b.link(split, "Z", many, "A")
        b.link(many, "Value", moved, "A")
        b.link(time, "Seconds", moved, "B")
        b.link(moved, "Value", wave, "A")
        b.link(wave, "Value", height, "A")
        b.link(height, "Value", push, "Amount")
        b.link(push, "Offset", b.out, "Position offset")
        return b.preset("Waves")
    }

    static let driftingCode = """
        // Bright lines that drift over the surface, as light does under water.
        float2 p = UV * Scale;
        float light = 1.0;
        for (int i = 1; i <= 3; i++)
        {
            p += 0.6 / i * sin(p.yx * i + Time * Speed + i);
            light = min(light, abs(sin(p.x + p.y)));
        }
        return Tint.rgb * pow(1.0 - light, 6.0);
        """

    /// An example of typed code.
    private static func driftingLight() -> NodePreset {
        var b = Builder(5, own: ["Emissive"])
        let code = b.add(.hlsl, 420, 480, ["code": .option(driftingCode), "result": .option(SocketType.vector.rawValue)],
                         typed: ["Scale": .float(12), "Speed": .float(0.8), "Tint": .color(SIMD4(0.45, 0.8, 0.9, 1))],
                         stars: ["in:Scale", "in:Speed", "in:Tint"])
        let i = b.graph.nodes.count - 1
        b.graph.nodes[i].name = "Drifting light"
        b.graph.nodes[i].pins = [GroupPin(name: "Scale", type: .value, defaultValue: .zero, editable: true),
                                 GroupPin(name: "Speed", type: .value, defaultValue: .zero, editable: true),
                                 GroupPin(name: "Tint", type: .color, defaultValue: SIMD4(0, 0, 0, 1), editable: true)]
        let sum = b.add(.vectorMath, 860, 360, ["op": .option("add")])
        b.link(b.start, "Emissive", sum, "A")
        b.link(code, "Result", sum, "B")
        b.link(sum, "Vector", b.out, "Emissive")
        return b.preset("Drifting light")
    }

    // MARK: Post processes

    /// Lines around everything, and along its edges.
    private static func inkOutline() -> NodePreset {
        var b = Builder(post: 1, right: 640)
        let line = b.add(.outline, 0, 300, typed: ["Width": .float(3), "Sensitivity": .float(0.5)], stars: ["in:Width", "in:Sensitivity"])
        let ink = b.add(.color, 0, 560, ["color": .color(SIMD4(0.05, 0.04, 0.08, 1))], stars: ["color"])
        let mix = b.add(.blend, 320, 120)
        b.link(b.start, "Color", mix, "A")
        b.link(ink, "Color", mix, "B")
        b.link(line, "Value", mix, "Factor")
        b.link(mix, "Color", b.out, "Color")
        return b.preset("Ink outline")
    }

    /// Large pixels, in the colors of the active palette.
    private static func pixelScreen() -> NodePreset {
        var b = Builder(post: 2, right: 960)
        let blocks = b.add(.pixelate, 320, 0, ["size": .int(12)], stars: ["size"])
        let colors = b.add(.snapToPalette, 640, 0, stars: ["palette"])
        b.link(b.start, "Color", blocks, "Color")
        b.link(blocks, "Color", colors, "Color")
        b.link(colors, "Color", b.out, "Color")
        return b.preset("Pixel screen")
    }

    /// Few shades of every color, with thin lines around them.
    private static func toonSteps() -> NodePreset {
        var b = Builder(post: 3, right: 960)
        let steps = b.add(.posterize, 320, 0, ["steps": .int(6)], stars: ["steps"])
        let line = b.add(.outline, 320, 300, typed: ["Width": .float(2), "Sensitivity": .float(0.5)], stars: ["in:Width"])
        let ink = b.add(.color, 320, 560, ["color": .color(SIMD4(0, 0, 0, 1))])
        let mix = b.add(.blend, 640, 120)
        b.link(b.start, "Color", steps, "Color")
        b.link(steps, "Color", mix, "A")
        b.link(ink, "Color", mix, "B")
        b.link(line, "Value", mix, "Factor")
        b.link(mix, "Color", b.out, "Color")
        return b.preset("Toon steps")
    }

    /// Light spreads from the bright parts.
    private static func softGlow() -> NodePreset {
        var b = Builder(post: 4, right: 1600)
        let bright = b.add(.levels, 320, 260, ["inLow": .float(0.55)], stars: ["inLow"])
        let spread = b.add(.blur, 640, 260, ["radius": .float(32)], stars: ["radius"])
        let light = b.add(.vectorMath, 960, 260, ["op": .option("scale")], typed: ["Amount": .float(0.8)], stars: ["in:Amount"])
        let sum = b.add(.vectorMath, 1280, 0, ["op": .option("add")])
        b.link(b.start, "Color", bright, "Color")
        b.link(bright, "Color", spread, "Color")
        b.link(spread, "Color", light, "A")
        b.link(b.start, "Color", sum, "A")
        b.link(light, "Vector", sum, "B")
        b.link(sum, "Vector", b.out, "Color")
        return b.preset("Soft glow")
    }

    /// The picture sways as if seen through water.
    private static func underwater() -> NodePreset {
        var b = Builder(post: 5, right: 1280)
        let drift = b.add(.pan, 0, 320, ["speedU": .float(0.04), "speedV": .float(0.08)])
        let noise = b.add(.noise, 320, 320, ["scale": .float(5)], stars: ["scale"])
        let sway = b.add(.warp, 640, 0, ["push": .option("slope"), "amount": .float(40)], stars: ["amount"])
        let water = b.add(.color, 640, 320, ["color": .color(SIMD4(0.45, 0.8, 0.95, 1))], stars: ["color"])
        let tint = b.add(.blend, 960, 60, ["mode": .option("multiply")])
        b.link(drift, "Coords", noise, "Coords")
        b.link(noise, "Value", sway, "Direction")
        b.link(b.start, "Color", sway, "Color")
        b.link(sway, "Color", tint, "A")
        b.link(water, "Color", tint, "B")
        b.link(tint, "Color", b.out, "Color")
        return b.preset("Underwater")
    }
}
