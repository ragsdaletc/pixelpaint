import simd
import XCTest
@testable import PixelPaint

/// The nodes that get pasted into an Unreal material.
final class UnrealExportTests: XCTestCase {
    private func setup(_ name: String) -> ShaderExport.Setup { ShaderExport.Setup(name: name, prefix: "Test") }

    /// Both ways, by what their files end with.
    private func pastes(_ name: String, _ graph: NodeGraph) -> [(String, UnrealPaste)] {
        let code = ShaderCode(graph, for: graph.isPost ? .post : .material)
        return [("node", UnrealPaste(ShaderExport(code, setup(name)))), ("nodes", UnrealGraph.paste(graph, code, setup(name)))]
    }

    private static let properties = ["Base color": "BaseColor", "AO": "AmbientOcclusion", "Emissive": "EmissiveColor", "Color": "EmissiveColor",
                                     "Position offset": "WorldPositionOffset"]

    /// Also puts them where the build can pick them up, to paste them into Unreal.
    func testEveryNodeAndExample() throws {
        var records: [[String: Any]] = []
        for (name, graph) in try ShaderTests.examples() + PostProcessTests.postExamples() {
            for (form, paste) in pastes(name, graph) {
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
