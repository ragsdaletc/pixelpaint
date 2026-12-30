import Foundation
import simd

/// The material shaders that come with the app.
enum ShaderStarters {
    static let all: [NodePreset] = [rimGlow(), pulse(), dissolve(), waves(), driftingLight()]

    /// The first graph every material gets, with room for what's added in the middle.
    private struct Builder {
        var graph = NodeGraph(nodes: [], links: [], images: [:])
        let prefix: String
        let layers: UUID
        let out: UUID

        /// `own` are the pins that don't come straight from the layers.
        init(_ number: Int, own: Set<String>, right: Float = 1300) {
            prefix = String(format: "C%07d", number)
            layers = Self.uuid(prefix, 1)
            out = Self.uuid(prefix, 2)
            graph.nodes = [GraphNode(id: layers, kind: .shaderLayers, position: SIMD2(0, 0), params: [:], exposed: []),
                           GraphNode(id: out, kind: .materialOutput, position: SIMD2(right, 0), params: [:], exposed: [])]
            for pin in NodeCatalog.layerPins where NodeCatalog.materialPins.contains(pin) && !own.contains(pin) { link(layers, pin, out, pin) }
        }

        private static func uuid(_ prefix: String, _ n: Int) -> UUID {
            UUID(uuidString: "\(prefix)-0000-0000-0000-\(String(format: "%012d", n))")!
        }

        /// `typed`: values in sockets nothing is connected to. `stars`: what shows in the Material tab.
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
            NodePreset(id: Self.uuid(prefix, 0), name: name, graph: graph.adapted(to: .material), builtIn: true)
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
        b.link(b.layers, "Emissive", sum, "A")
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
        b.link(b.layers, "Emissive", light, "A")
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
        b.link(b.layers, "Opacity", solid, "A")
        b.link(holes, "Value", solid, "B")
        b.link(solid, "Value", b.out, "Opacity")
        b.link(left, "Value", near, "Value")
        b.link(near, "Value", edge, "A")
        b.link(color, "Color", light, "A")
        b.link(edge, "Value", light, "Amount")
        b.link(b.layers, "Emissive", sum, "A")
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
        b.link(b.layers, "Emissive", sum, "A")
        b.link(code, "Result", sum, "B")
        b.link(sum, "Vector", b.out, "Emissive")
        return b.preset("Drifting light")
    }
}
