import XCTest
import simd
@testable import PixelPaint

final class PinSplittingTests: XCTestCase {
    private func index(_ g: NodeGraph, _ id: UUID) -> Int {
        g.nodes.firstIndex { $0.id == id }!
    }

    /// Every link endpoint exists and names a socket on that node's spec.
    private func assertLinksResolve(_ g: NodeGraph, file: StaticString = #filePath, line: UInt = #line) {
        for l in g.links {
            guard let src = g.node(l.from), let dst = g.node(l.to) else {
                return XCTFail("dangling link \(l)", file: file, line: line)
            }
            XCTAssertTrue(src.kind.spec.outputs.contains { $0.name == l.fromSocket }, "\(l)", file: file, line: line)
            XCTAssertTrue(dst.kind.spec.inputs.contains { $0.name == l.toSocket }, "\(l)", file: file, line: line)
        }
    }

    func testSplitOutputExposesComponents() throws {
        var g = NodeGraph.empty()
        let uv = g.add(.uv, at: .zero)
        g.splitPin(uv, "Vector", isInput: false)
        let n = try XCTUnwrap(g.node(uv))
        XCTAssertTrue(n.split.contains("out:Vector"))
        let outs = NodeSockets.visibleOutputs(n)
        XCTAssertEqual(outs.map { $0.name }, ["Vector.x", "Vector.y", "Vector.z"])
        XCTAssertTrue(outs.allSatisfy { $0.type == .value })
        XCTAssertEqual(NodeSockets.components(.value), [])
        XCTAssertEqual(NodeSockets.componentSocket("Color", "r"), "Color.r")
        XCTAssertEqual(NodeSockets.parent(of: "Vector.x")?.pin, "Vector")
        XCTAssertEqual(NodeSockets.parent(of: "Vector.x")?.component, "x")
        XCTAssertNil(NodeSockets.parent(of: "Vector"))
    }

    func testSplitInputKeepsTypedValueAsComponents() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        g.nodes[index(g, out)].set("in:Color", .color(SIMD4<Float>(0.2, 0.4, 0.6, 1)))
        g.splitPin(out, "Color", isInput: true)
        let n = try XCTUnwrap(g.node(out))
        XCTAssertEqual(n.inputValues["Color.g"], .float(0.4))
        XCTAssertEqual(n.inputValues["Color.a"], .float(1))
        let ins = NodeSockets.visibleInputs(n)
        XCTAssertEqual(Array(ins.prefix(5).map { $0.name }), ["Color.r", "Color.g", "Color.b", "Color.a", "Roughness"])
        XCTAssertTrue(ins.prefix(4).allSatisfy { $0.type == .value && $0.editable })
        XCTAssertEqual(ins[3].defaultValue.x, 1)
        XCTAssertEqual(ins[0].defaultValue.x, 0)

        // Value pins and pins already split are left alone.
        let before = g
        g.splitPin(out, "Roughness", isInput: true)
        XCTAssertEqual(g, before)
        g.splitPin(out, "Color", isInput: true)
        XCTAssertEqual(g, before)
    }

    func testSplitDropsWholePinLinks() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let col = g.add(.color, at: .zero)
        let uv = g.add(.uv, at: .zero)
        let warp = g.add(.warp, at: .zero)
        try g.connect(NodeLink(from: col, fromSocket: "Color", to: out, toSocket: "Color"))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector", to: warp, toSocket: "Direction"))
        try g.connect(NodeLink(from: col, fromSocket: "Color", to: warp, toSocket: "Color"))
        XCTAssertEqual(g.links.count, 3)

        g.splitPin(out, "Color", isInput: true)
        XCTAssertEqual(g.links.count, 2)
        XCTAssertNil(g.link(into: out, socket: "Color"))

        g.splitPin(uv, "Vector", isInput: false)
        XCTAssertEqual(g.links.count, 1)
        XCTAssertFalse(g.links.contains { $0.from == uv })
        assertLinksResolve(g.expandedForEvaluation().graph)
    }

    func testCombineDropsComponentLinks() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let uv = g.add(.uv, at: .zero)
        let value = g.add(.value, at: .zero)
        let math = g.add(.math, at: .zero)
        g.splitPin(uv, "Vector", isInput: false)
        g.splitPin(out, "Color", isInput: true)
        g.nodes[index(g, out)].set("in:Color.b", .float(0.6))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.x", to: out, toSocket: "Color.r"))
        try g.connect(NodeLink(from: value, fromSocket: "Value", to: out, toSocket: "Color.g"))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.y", to: math, toSocket: "A"))
        XCTAssertEqual(g.links.count, 3)

        g.combinePin(out, "Color", isInput: true)
        XCTAssertEqual(g.links.count, 1)
        let n = try XCTUnwrap(g.node(out))
        XCTAssertFalse(n.split.contains("in:Color"))
        XCTAssertEqual(n.value("in:Color"), .color(SIMD4<Float>(0, 0, 0.6, 1)))
        XCTAssertNil(n.inputValues["Color.b"])
        XCTAssertEqual(NodeSockets.visibleInputs(n).first?.name, "Color")

        g.combinePin(uv, "Vector", isInput: false)
        XCTAssertTrue(g.links.isEmpty)
        XCTAssertEqual(NodeSockets.visibleOutputs(try XCTUnwrap(g.node(uv))).map { $0.name }, ["Vector"])
    }

    func testComponentToComponentLink() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let uv = g.add(.uv, at: .zero)
        g.splitPin(uv, "Vector", isInput: false)
        g.splitPin(out, "Color", isInput: true)
        XCTAssertNoThrow(try g.connect(NodeLink(from: uv, fromSocket: "Vector.x", to: out, toSocket: "Color.r")))
        XCTAssertThrowsError(try g.connect(NodeLink(from: uv, fromSocket: "Vector.x", to: out, toSocket: "Color"))) {
            XCTAssertEqual($0 as? NodeGraphError, .unknownSocket)
        }
        XCTAssertThrowsError(try g.connect(NodeLink(from: uv, fromSocket: "Vector", to: out, toSocket: "Color.g"))) {
            XCTAssertEqual($0 as? NodeGraphError, .unknownSocket)
        }
        XCTAssertEqual(g.links.count, 1)
    }

    func testExpansionInsertsHiddenNodesWithStableIDs() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let uv = g.add(.uv, at: .zero)
        g.splitPin(uv, "Vector", isInput: false)
        g.splitPin(out, "Color", isInput: true)
        g.nodes[index(g, out)].set("in:Color.b", .float(0.6))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.x", to: out, toSocket: "Color.r"))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.y", to: out, toSocket: "Color.g"))
        let original = g

        let e1 = g.expandedForEvaluation()
        let e2 = g.expandedForEvaluation()
        XCTAssertEqual(g, original)   // pure
        XCTAssertEqual(Set(e1.owner.keys), Set(e2.owner.keys))
        XCTAssertEqual(e1.graph, e2.graph)

        let splitID = UUID.derived(from: uv, salt: "out:Vector")
        let combineID = UUID.derived(from: out, salt: "in:Color")
        XCTAssertEqual(UUID.derived(from: uv, salt: "out:Vector"), splitID)
        XCTAssertNotEqual(splitID, uv)
        XCTAssertNotEqual(UUID.derived(from: uv, salt: "in:Vector"), splitID)
        XCTAssertEqual(e1.owner, [splitID: uv, combineID: out])

        let eg = e1.graph
        XCTAssertEqual(eg.node(splitID)?.kind, .splitVector)
        XCTAssertEqual(eg.node(combineID)?.kind, .combineColor)
        XCTAssertEqual(eg.node(combineID)?.inputValues["B"], .float(0.6))
        XCTAssertTrue(eg.nodes.allSatisfy { $0.split.isEmpty })
        assertLinksResolve(eg)
        XCTAssertNotNil(eg.links.first { $0.from == uv && $0.fromSocket == "Vector" && $0.to == splitID })
        XCTAssertNotNil(eg.links.first { $0.from == splitID && $0.fromSocket == "X" && $0.to == combineID && $0.toSocket == "R" })
        XCTAssertNotNil(eg.links.first { $0.from == splitID && $0.fromSocket == "Y" && $0.to == combineID && $0.toSocket == "G" })
        XCTAssertEqual(eg.link(into: out, socket: "Color")?.from, combineID)

        let order = eg.evaluationOrder()
        let pos = { (id: UUID) in try XCTUnwrap(order.firstIndex(of: id)) }
        XCTAssertLessThan(try pos(uv), try pos(splitID))
        XCTAssertLessThan(try pos(splitID), try pos(combineID))
        XCTAssertLessThan(try pos(combineID), try pos(out))
    }

    func testRemovingNodeWithSplitPinsLeavesNoDanglingLinks() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let uv = g.add(.uv, at: .zero)
        let math = g.add(.math, at: .zero)
        g.splitPin(uv, "Vector", isInput: false)
        g.splitPin(out, "Color", isInput: true)
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.x", to: out, toSocket: "Color.r"))
        try g.connect(NodeLink(from: uv, fromSocket: "Vector.z", to: math, toSocket: "A"))
        try g.connect(NodeLink(from: math, fromSocket: "Value", to: out, toSocket: "Roughness"))

        var noUV = g
        noUV.remove(uv)
        XCTAssertEqual(noUV.links.count, 1)
        let e = noUV.expandedForEvaluation()
        assertLinksResolve(e.graph)
        XCTAssertFalse(e.owner.values.contains(uv))
        XCTAssertFalse(e.graph.evaluationOrder().isEmpty)

        var noOut = g
        noOut.remove(out)
        assertLinksResolve(noOut.expandedForEvaluation().graph)
        XCTAssertTrue(noOut.expandedForEvaluation().graph.evaluationOrder().isEmpty)
    }

    func testUndoRestoresSplit() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode).id
        let col = g.add(.color, at: .zero)
        g.nodes[index(g, out)].set("in:Roughness", .float(0.3))
        try g.connect(NodeLink(from: col, fromSocket: "Color", to: out, toSocket: "Color"))
        let before = g

        // The workspace records an edit as before/after graph values; undo assigns `before`.
        var edited = g
        edited.splitPin(out, "Color", isInput: true)
        XCTAssertNotEqual(edited, before)
        edited = before
        XCTAssertEqual(edited, before)
        XCTAssertNotNil(edited.link(into: out, socket: "Color"))
        XCTAssertFalse(edited.node(out)?.split.contains("in:Color") ?? true)
    }

    func testSplitCoordsFallsBackToMeshUV() throws {
        var g = NodeGraph.empty()
        let value = g.add(.value, at: .zero)
        let shape = g.add(.shape, at: .zero)
        g.splitPin(shape, "Coords", isInput: true)
        let n = try XCTUnwrap(g.node(shape))
        let comps = NodeSockets.visibleInputs(n).filter { $0.name.hasPrefix("Coords.") }
        XCTAssertEqual(comps.map { $0.name }, ["Coords.x", "Coords.y", "Coords.z"])
        XCTAssertTrue(comps.allSatisfy { !$0.editable })
        try g.connect(NodeLink(from: value, fromSocket: "Value", to: shape, toSocket: "Coords.x"))

        let e = g.expandedForEvaluation()
        XCTAssertEqual(e.graph, g.expandedForEvaluation().graph)   // stable hidden ids
        let combineID = UUID.derived(from: shape, salt: "in:Coords")
        let uvID = UUID.derived(from: shape, salt: "uv:in:Coords")
        let uvSplitID = UUID.derived(from: shape, salt: "uvsplit:in:Coords")
        XCTAssertEqual(e.owner, [combineID: shape, uvID: shape, uvSplitID: shape])
        let eg = e.graph
        XCTAssertEqual(eg.node(combineID)?.kind, .combineVector)
        XCTAssertEqual(eg.node(uvID)?.kind, .uv)
        XCTAssertEqual(eg.node(uvSplitID)?.kind, .splitVector)
        XCTAssertEqual(eg.link(into: uvSplitID, socket: "Vector")?.from, uvID)
        XCTAssertEqual(eg.link(into: combineID, socket: "X")?.from, value)
        XCTAssertEqual(eg.link(into: combineID, socket: "Y")?.from, uvSplitID)
        XCTAssertEqual(eg.link(into: combineID, socket: "Y")?.fromSocket, "Y")
        XCTAssertEqual(eg.link(into: combineID, socket: "Z")?.from, uvSplitID)
        XCTAssertEqual(eg.link(into: combineID, socket: "Z")?.fromSocket, "Z")
        assertLinksResolve(eg)
    }

    func testSplitWarpDirectionUsesNeutralHalfNotUV() throws {
        var g = NodeGraph.empty()
        let value = g.add(.value, at: .zero)
        let warp = g.add(.warp, at: .zero)
        g.splitPin(warp, "Direction", isInput: true)
        // An unset component (e.g. an older file) reads the pin default, not zero.
        let wi = try XCTUnwrap(g.nodes.firstIndex { $0.id == warp })
        g.nodes[wi].inputValues["Direction.y"] = nil
        let n = try XCTUnwrap(g.node(warp))
        let comps = NodeSockets.visibleInputs(n).filter { $0.name.hasPrefix("Direction.") }
        XCTAssertEqual(comps.map { $0.name }, ["Direction.x", "Direction.y", "Direction.z"])
        XCTAssertTrue(comps.allSatisfy { $0.editable })
        XCTAssertTrue(comps.allSatisfy { $0.defaultValue.x == 0.5 })
        XCTAssertEqual(NodeCard.editableInputs(n, graph: g).filter { $0.name.hasPrefix("Direction.") }.count, 3)
        try g.connect(NodeLink(from: value, fromSocket: "Value", to: warp, toSocket: "Direction.x"))

        let eg = g.expandedForEvaluation().graph
        let combineID = UUID.derived(from: warp, salt: "in:Direction")
        XCTAssertNil(eg.node(UUID.derived(from: warp, salt: "uv:in:Direction")))
        XCTAssertEqual(eg.link(into: combineID, socket: "X")?.from, value)
        XCTAssertNil(eg.link(into: combineID, socket: "Y"))
        XCTAssertEqual(eg.node(combineID)?.inputValues["Y"], .float(0.5))
        XCTAssertEqual(eg.node(combineID)?.inputValues["Z"], .float(0.5))
        assertLinksResolve(eg)
    }

    func testOutputWholeInputsAreNotEditable() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode)
        XCTAssertTrue(NodeSockets.visibleInputs(out).allSatisfy { !$0.editable })
        // Components of a split Output pin keep typed values.
        g.splitPin(out.id, "Color", isInput: true)
        let split = try XCTUnwrap(g.node(out.id))
        let ins = NodeSockets.visibleInputs(split)
        XCTAssertTrue(ins.prefix(4).allSatisfy { $0.editable })
        XCTAssertTrue(ins.dropFirst(4).allSatisfy { !$0.editable })
    }

    func testTexelUnitsFollowSplitVector() throws {
        let cases: [(NodeKind, Bool)] = [(.texel, true), (.uv, false)]
        for (kind, texels) in cases {
            var g = NodeGraph.empty()
            let src = g.add(kind, at: .zero)
            let noise = g.add(.noise, at: .zero)
            g.splitPin(src, "Vector", isInput: false)
            g.splitPin(noise, "Coords", isInput: true)
            try g.connect(NodeLink(from: src, fromSocket: "Vector.x", to: noise, toSocket: "Coords.x"))
            let n = try XCTUnwrap(g.node(noise))
            XCTAssertEqual(NodeEvaluator.coordsAreTexels(n, graph: g), texels, "\(kind)")
        }
    }
}
