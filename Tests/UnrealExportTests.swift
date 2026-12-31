import simd
import XCTest
@testable import PixelPaint

/// The nodes that get pasted into an Unreal material.
final class UnrealExportTests: XCTestCase {
    private typealias Build = ShaderTests.Build

    private func setup(_ name: String, strength: Float = 1) -> ShaderExport.Setup {
        ShaderExport.Setup(name: name, prefix: "Test", emissiveStrength: strength)
    }

    /// Both ways, by what their files end with.
    private func pastes(_ name: String, _ graph: NodeGraph, palette: [SIMD4<Float>] = [], strength: Float = 1) -> [(String, UnrealPaste)] {
        let code = ShaderCode(graph, for: graph.isPost ? .post : .material, palette: palette), setup = setup(name, strength: strength)
        return [("node", UnrealPaste(ShaderExport(code, setup))), ("nodes", UnrealGraph.paste(graph, code, setup, palette: palette))]
    }

    private static let picked = UUID(uuidString: "6C0E1B6A-52E5-4D0B-9A0C-2F6B1D1E7A01")!

    /// What the examples of every node leave out: all operations, stars, groups, pictures, and numbers that are wired or typed.
    private static func operations() throws -> [(name: String, graph: NodeGraph)] {
        var out: [(name: String, graph: NodeGraph)] = []
        let pins = ["Roughness", "Metallic", "AO", "Opacity", "Specular", "Emissive"]
        /// Two numbers that go from -2 to 2, one along each side of the picture.
        func ramps(_ b: inout Build) throws -> (uv: UUID, across: UUID, down: UUID) {
            let uv = b.add(.uv), split = b.add(.splitVector)
            try b.wire(uv, "Vector", split, "Vector")
            var ends: [UUID] = []
            for socket in ["X", "Y"] {
                let wide = b.add(.math, ["op": .option("multiply")], typed: ["B": .float(4)])
                let low = b.add(.math, ["op": .option("subtract")], typed: ["B": .float(2)])
                try b.wire(split, socket, wide, "A")
                try b.wire(wide, "Value", low, "A")
                ends.append(low)
            }
            return (uv, ends[0], ends[1])
        }
        func takesB(_ b: Build, _ id: UUID) -> Bool { NodeSockets.visibleInputs(b.graph.node(id)!).contains { $0.name == "B" } }
        for (part, start) in stride(from: 0, to: NodeCatalog.mathOps.count, by: pins.count).enumerated() {
            for wired in [false, true] {
                var b = Build.shader()
                let (_, across, down) = try ramps(&b)
                for (op, pin) in zip(NodeCatalog.mathOps[start...], pins) {
                    let node = b.add(.math, ["op": .option(op)], typed: ["B": .float(0.75), "Factor": .float(0.3)])
                    try b.wire(across, "Value", node, "A")
                    if wired, takesB(b, node) { try b.wire(down, "Value", node, "B") }
                    try b.wire(node, "Value", b.out, pin)
                }
                out.append(("math \(part) \(wired ? "wired" : "typed")", b.graph))
            }
        }
        for (part, start) in stride(from: 0, to: NodeCatalog.vectorOps.count, by: 2).enumerated() {
            var b = Build.shader()
            let (uv, across, down) = try ramps(&b)
            let first = b.add(.combineVector, typed: ["Z": .float(0.6)])
            try b.wire(across, "Value", first, "X")
            try b.wire(down, "Value", first, "Y")
            for (op, ends) in zip(NodeCatalog.vectorOps[start...], [("Base color", "Roughness"), ("Emissive", "Metallic")]) {
                let node = b.add(.vectorMath, ["op": .option(op)], typed: ["B": .vector(SIMD3(0.5, -1.5, 2)), "Amount": .float(35)])
                try b.wire(first, "Vector", node, "A")
                if ends.0 == "Emissive", takesB(b, node) { try b.wire(uv, "Vector", node, "B") }
                try b.wire(node, "Vector", b.out, ends.0)
                try b.wire(node, "Value", b.out, ends.1)
            }
            out.append(("vectors \(part)", b.graph))
        }
        for clamped in [false, true] {
            var b = Build.shader()
            let (uv, across, down) = try ramps(&b)
            for (type, pin) in [("value", "Roughness"), ("vector", "Base color"), ("color", "Emissive")] {
                let mix = b.add(.colorLerp, ["mixType": .option(type), "clampFactor": .bool(clamped)],
                                typed: type == "color" ? ["B": .color(SIMD4(0.9, 0.2, 0.4, 0.25))] : [:])
                try b.wire(across, "Value", mix, "Factor")
                switch type {
                case "value": try b.wire(down, "Value", mix, "A")
                case "vector": try b.wire(uv, "Vector", mix, "A")
                default: try b.wire(b.layers, "Base color", mix, "A")
                }
                try b.wire(mix, "Color", b.out, pin)
                guard type == "color" else { continue }
                let split = b.add(.splitColor)
                try b.wire(mix, "Color", split, "Color")
                try b.wire(split, "A", b.out, "Metallic")
                try b.wire(split, "G", b.out, "AO")
            }
            out.append(("mix " + (clamped ? "clamped" : "open"), b.graph))
        }

        var stars = Build.shader()
        let (uv, across, down) = try ramps(&stars)
        func star(_ node: UUID, _ params: String...) {
            for p in params { stars.graph = GraphEditing.toggleExposed(stars.graph, node: node, param: p) }
        }
        let number = stars.add(.value, ["value": .float(0.4)]), whole = stars.add(.value, ["value": .float(2.6), "integer": .bool(true)])
        let color = stars.add(.color, ["color": .color(SIMD4(0.8, 0.3, 0.1, 0.5))])
        let sum = stars.add(.math, typed: ["B": .float(0.35)]), product = stars.add(.math, ["op": .option("multiply")])
        let push = stars.add(.vectorMath, typed: ["B": .vector(SIMD3(0.1, 0.2, 0.3))]), tint = stars.add(.blend, typed: ["B": .color(SIMD4(0.2, 0.9, 0.4, 0.5))])
        let rim = stars.add(.fresnel, typed: ["Width": .float(0.8)]), limit = stars.add(.clamp, ["min": .float(-0.5), "max": .float(0.7)])
        let above = stars.add(.threshold, ["threshold": .float(0.2)]), clock = stars.add(.shaderTime, typed: ["Speed": .float(0.3)])
        let pan = stars.add(.pan, ["speedU": .float(0.2)]), noise = stars.add(.noise)
        star(number, "value")
        star(whole, "value")
        star(color, "color")
        star(sum, "in:B")
        star(push, "in:B")
        star(tint, "in:B", "factor")
        star(rim, "in:Width")
        star(limit, "min", "max")
        star(above, "threshold")
        star(clock, "in:Speed")
        star(pan, "speedU")
        star(noise, "scale")
        try stars.wire(number, "Value", sum, "A")
        try stars.wire(sum, "Value", product, "A")
        try stars.wire(whole, "Value", product, "B")
        try stars.wire(product, "Value", stars.out, "Roughness")
        try stars.wire(uv, "Vector", push, "A")
        try stars.wire(push, "Vector", stars.out, "Base color")
        try stars.wire(color, "Color", tint, "A")
        try stars.wire(tint, "Color", stars.out, "Emissive")
        try stars.wire(rim, "Value", stars.out, "Metallic")
        try stars.wire(across, "Value", limit, "Value")
        try stars.wire(limit, "Value", stars.out, "AO")
        try stars.wire(down, "Value", above, "Value")
        try stars.wire(above, "Value", stars.out, "Opacity")
        try stars.wire(clock, "Seconds", pan, "Time")
        try stars.wire(pan, "Coords", noise, "Coords")
        try stars.wire(noise, "Value", stars.out, "Specular")
        out.append(("stars", stars.graph))

        // One group in another, with a star inside.
        var grouped = Build.shader()
        let ends = try ramps(&grouped)
        let bumps = grouped.add(.noise), more = grouped.add(.math, ["op": .option("max")], typed: ["B": .float(0.25)]), last = grouped.add(.invert)
        for (i, id) in [ends.uv, ends.across, bumps, more, last].enumerated() { grouped.edit(id) { $0.position = SIMD2(Float(i) * 260, 0) } }
        grouped.graph = GraphEditing.toggleExposed(grouped.graph, node: more, param: "in:B")
        try grouped.wire(ends.uv, "Vector", bumps, "Coords")
        try grouped.wire(bumps, "Value", more, "A")
        try grouped.wire(more, "Value", last, "Color")
        try grouped.wire(last, "Color", grouped.out, "Base color")
        try grouped.wire(more, "Value", grouped.out, "Roughness")
        let inner = try XCTUnwrap(GraphEditing.group([bumps, more], in: grouped.graph))
        out.append(("group in a group", try XCTUnwrap(GraphEditing.group([inner.group, last], in: inner.graph)).graph))

        // Pictures where the model's UV puts them, moved, clamped, as numbers, and in what moves the model.
        let id = picked
        var pictures = Build.shader()
        pictures.graph.images[id] = Data()
        let plain = pictures.add(.image, ["image": .image(id)]), turned = pictures.add(.image, ["image": .image(id), "angle": .float(30), "tileU": .float(2)])
        let slide = pictures.add(.pan, ["speedU": .float(0.3), "speedV": .float(-0.2)])
        let read = pictures.add(.textureRead, ["image": .image(id), "data": .bool(true)])
        let edge = pictures.add(.textureRead, ["image": .image(id), "wrap": .option("Clamp")])
        let raise = pictures.add(.positionOffset)
        try pictures.wire(plain, "Color", pictures.out, "Base color")
        try pictures.wire(plain, "Alpha", pictures.out, "Metallic")
        try pictures.wire(turned, "Color", pictures.out, "Emissive")
        try pictures.wire(slide, "Coords", read, "Coords")
        try pictures.wire(read, "Color", pictures.out, "Roughness")
        try pictures.wire(read, "Alpha", pictures.out, "Opacity")
        try pictures.wire(slide, "Coords", edge, "Coords")
        try pictures.wire(edge, "Color", pictures.out, "AO")
        try pictures.wire(plain, "Alpha", raise, "Amount")
        try pictures.wire(raise, "Offset", pictures.out, "Position offset")
        out.append(("pictures", pictures.graph))

        // The painted normal at another place, and the rim it gives.
        var tilted = Build.shader()
        let bent = tilted.add(.textureRead, ["source": .option("Normal")]), move = tilted.add(.pan), seen = tilted.add(.fresnel), pushed = tilted.add(.fresnel)
        try tilted.wire(move, "Coords", bent, "Coords")
        try tilted.wire(bent, "Color", tilted.out, "Normal")
        try tilted.wire(tilted.layers, "Normal", seen, "Normal")
        try tilted.wire(tilted.layers, "Roughness", seen, "Width")
        try tilted.wire(seen, "Value", tilted.out, "Emissive")
        try tilted.wire(pushed, "Value", tilted.out, "Position offset")
        out.append(("tilted", tilted.graph))
        return out
    }

    /// The same in a post process, where stars, groups and pictures go a different way.
    private static func postOperations() throws -> [(name: String, graph: NodeGraph)] {
        var b = Build.post()
        let split = b.add(.splitColor), sum = b.add(.math, typed: ["B": .float(0.2)]), clock = b.add(.shaderTime, typed: ["Speed": .float(2)])
        let wave = b.add(.math, ["op": .option("sin")]), join = b.add(.combineColor), soft = b.add(.blur, ["radius": .float(3)])
        b.graph = GraphEditing.toggleExposed(b.graph, node: sum, param: "in:B")
        b.graph = GraphEditing.toggleExposed(b.graph, node: soft, param: "radius")
        try b.wire(b.scene, "Color", split, "Color")
        try b.wire(split, "R", sum, "A")
        try b.wire(clock, "Seconds", wave, "A")
        try b.wire(sum, "Value", join, "R")
        try b.wire(wave, "Value", join, "G")
        try b.wire(split, "B", join, "B")
        try b.wire(join, "Color", soft, "Color")
        try b.wire(soft, "Color", b.out, "Color")
        let grouped = try XCTUnwrap(GraphEditing.group([split, sum, join], in: b.graph)).graph

        let id = picked
        var p = Build.post()
        p.graph.images[id] = Data()
        let uv = p.add(.uv), wide = p.add(.vectorMath, ["op": .option("scale")], typed: ["Amount": .float(3)])
        let read = p.add(.textureRead, ["image": .image(id)]), own = p.add(.textureRead, ["image": .image(id)])
        let mix = p.add(.blend, ["mode": .option("multiply")]), over = p.add(.blend, ["factor": .float(0.5)])
        try p.wire(uv, "Vector", wide, "A")
        try p.wire(wide, "Vector", read, "Coords")
        try p.wire(p.scene, "Color", mix, "A")
        try p.wire(read, "Color", mix, "B")
        try p.wire(mix, "Color", over, "A")
        try p.wire(own, "Color", over, "B")
        try p.wire(over, "Color", p.out, "Color")
        return [("post stars in a group", grouped), ("post pictures", p.graph)]
    }

    private static let properties = ["Base color": "BaseColor", "AO": "AmbientOcclusion", "Emissive": "EmissiveColor", "Color": "EmissiveColor",
                                     "Position offset": "WorldPositionOffset"]

    /// Also puts them where the build can pick them up, to paste them into Unreal.
    func testEveryNodeAndExample() throws {
        var records: [[String: Any]] = []
        let operations = try Self.operations(), strong = Set(operations.map(\.name))
        let all = try ShaderTests.examples() + ShaderTests.postExamples() + operations + Self.postOperations()
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        for (name, graph) in all {
            let colors = name.hasSuffix("snapToPalette") ? [SIMD4<Float>(0.1, 0.1, 0.3, 1), SIMD4(0.9, 0.5, 0.2, 1), SIMD4(0.5, 0.8, 0.6, 1)] : []
            for (form, paste) in pastes(name, graph, palette: colors, strength: strong.contains(name) ? 2.5 : 1) {
                let title = name + ", " + form
                check(paste, title)
                let ends = paste.nodes.ends.map { end -> String in
                    paste.nodes.nodes[end.wire.node].comment + ":\(end.wire.output)|" + (Self.properties[end.pin] ?? end.pin)
                }
                records.append(["name": name, "form": form, "text": paste.text, "post": graph.isPost, "ends": ends])
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PixelPaint-HLSL")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("pastes.json"))
    }

    private func check(_ paste: UnrealPaste, _ name: String) {
        let nodes = paste.nodes.nodes
        XCTAssertFalse(paste.text.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) }, name + " has a mark left in it")
        XCTAssertFalse(paste.text.contains("Asked"), name + " has a stand-in left in it")
        for (i, node) in nodes.enumerated() {
            XCTAssertEqual(Set(node.inputs.map { $0.name.lowercased() }).count, node.inputs.count, "\(name): two inputs of \(node.type) share a name")
            for input in node.inputs {
                guard let wire = input.wire else { continue }
                XCTAssertTrue(nodes.indices.contains(wire.node) && wire.node != i, name)
                if nodes.indices.contains(wire.node) { XCTAssertLessThan(wire.output, nodes[wire.node].outputs, "\(name): \(node.type) \(input.name)") }
            }
        }
        // Everything leads to the material.
        var reached = Set(paste.nodes.ends.map(\.wire.node)), stack = Array(reached)
        while let i = stack.popLast() {
            for wire in nodes[i].inputs.compactMap(\.wire) where reached.insert(wire.node).inserted { stack.append(wire.node) }
        }
        let loose = nodes.indices.filter { !reached.contains($0) }.map { nodes[$0].type }
        XCTAssertEqual(loose, [], name + " has nodes that lead nowhere")
        // No node lies on another.
        for i in nodes.indices {
            for j in nodes.indices where j > i {
                let a = nodes[i].position, b = nodes[j].position, sa = UnrealNodes.size(nodes[i]), sb = UnrealNodes.size(nodes[j])
                let apart = a.x >= b.x + sb.x || b.x >= a.x + sa.x || a.y >= b.y + sb.y || b.y >= a.y + sa.y
                XCTAssertTrue(apart, "\(name): \(nodes[i].type) lies on \(nodes[j].type)")
            }
        }
    }

    /// The text that was pasted into Unreal and compiled there. A change on purpose needs that again.
    func testPastesStayTheSame() throws {
        for s in ShaderStarters.all {
            for (form, paste) in pastes(s.name, s.graph) {
                let title = s.name + " " + form
                let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: title, withExtension: "txt"), title)
                let checked = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
                XCTAssertEqual(paste.text, checked, title)
            }
        }
    }

    func testWiresAreListedAtBothEnds() throws {
        var nodes = UnrealNodes()
        let time = nodes.add(UnrealNodes.Node(type: "Time"))
        nodes.add(UnrealNodes.Node(type: "Sine", inputs: [UnrealNodes.Input(name: "Input", wire: UnrealNodes.Wire(node: time))]))
        let text = nodes.text("Test")
        let ids = text.components(separatedBy: "PinId=").dropFirst().map { String($0.prefix(32)) }
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertTrue(text.contains("LinkedTo=(PixelPaint_0 \(ids[0]),)"), text)
        XCTAssertTrue(text.contains("LinkedTo=(PixelPaint_1 \(ids[1]),)"), text)
        XCTAssertEqual(text, nodes.text("Test"))
        XCTAssertEqual(UnrealNodes.quoted("a \"b\" \\ c\r\nd"), "\"a \\\"b\\\" \\\\ c\\nd\"")
    }

    /// Unreal's own nodes where it has them, and code for the rest.
    func testUnrealsOwnNodes() throws {
        var b = ShaderTests.Build.shader()
        let time = b.add(.shaderTime), wave = b.add(.math, ["op": .option("sin")])
        let rim = b.add(.fresnel), product = b.add(.math, ["op": .option("multiply")])
        try b.wire(time, "Seconds", wave, "A")
        try b.wire(wave, "Value", product, "A")
        try b.wire(rim, "Value", product, "B")
        try b.wire(product, "Value", b.out, "Emissive")
        let code = ShaderCode(b.graph)
        let nodes = UnrealGraph.paste(b.graph, code, setup("Test")).nodes.nodes
        XCTAssertFalse(nodes.contains { $0.type == "Custom" })
        XCTAssertTrue(["Time", "Sine", "Fresnel", "Multiply"].allSatisfy { type in nodes.contains { $0.type == type } })
        let noise = b.add(.noise)
        try b.wire(noise, "Value", product, "B")
        let mixed = UnrealGraph.paste(b.graph, ShaderCode(b.graph), setup("Test")).nodes.nodes
        XCTAssertEqual(mixed.filter { $0.type == "Custom" }.count, 1)

        // Where Unreal's node gives something else: a cosine without a period, and an exponent that can go below 0.
        b.edit(wave) { $0.params["op"] = .option("cos") }
        b.edit(product) { $0.params["op"] = .option("power"); $0.inputValues["B"] = .float(2) }
        b.graph.disconnect(to: product, socket: "B")
        let typed = UnrealGraph.paste(b.graph, ShaderCode(b.graph), setup("Test")).nodes.nodes
        XCTAssertEqual(typed.first { $0.type == "Cosine" }?.settings.first, "Period=6.283185")
        XCTAssertTrue(typed.contains { $0.type == "Power" })
        try b.wire(rim, "Value", product, "B")
        XCTAssertFalse(UnrealGraph.paste(b.graph, ShaderCode(b.graph), setup("Test")).nodes.nodes.contains { $0.type == "Power" })
    }

    func testExportedShaders() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        XCTAssertTrue(doc.exportedShaders().isEmpty)
        doc.setShader(ShaderGraph(graph: ShaderStarters.all[0].graph), for: m)
        let shader = try XCTUnwrap(doc.exportedShaders().first)
        XCTAssertNil(shader.problem)
        XCTAssertEqual(shader.id, m.id.uuidString)
        XCTAssertEqual(shader.names(.nodes), [shader.file + " nodes.txt"])
        for form in ShaderForm.allCases { XCTAssertEqual(shader.files(form).map(\.name), shader.names(form)) }
        XCTAssertEqual(shader.names(.hlsl).last, shader.file + " node.txt")
        doc.autosaveWork?.cancel()
        doc.autosaveWork = nil
    }

    /// Height isn't in the Unreal preset, so a shader that reads it brings it along.
    func testMapsOfItsOwn() throws {
        var b = ShaderTests.Build.shader()
        try b.wire(b.layers, "Height", b.out, "Roughness")
        XCTAssertEqual(ShaderExport.ownMaps(ShaderCode(b.graph)), ["Height"])
        XCTAssertEqual(ShaderExport.ownMaps(ShaderCode(ShaderTests.Build.shader().graph)), [])
    }
}
