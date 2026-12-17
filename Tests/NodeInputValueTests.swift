import XCTest
import simd
@testable import PixelPaint

final class NodeInputValueTests: XCTestCase {
    func testUnconnectedInputUsesTypedValue() throws {
        var g = NodeGraph.empty()
        let m = g.add(.math, at: .zero)
        let v = g.add(.value, at: .zero)
        var node = try XCTUnwrap(g.node(m))
        // Untyped: the socket default.
        XCTAssertEqual(NodeEvaluator.unconnectedValue(node, socket: "B", graph: g)?.x, 0.5)
        XCTAssertEqual(NodeEvaluator.unconnectedValue(node, socket: "A", graph: g)?.x, 0)
        // Typed beyond any slider range: kept as typed.
        node.set("in:B", .float(1000))
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == m })
        g.nodes[i] = node
        XCTAssertEqual(NodeEvaluator.unconnectedValue(node, socket: "B", graph: g)?.x, 1000)
        // Wired: nil.
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: m, toSocket: "B"))
        XCTAssertNil(NodeEvaluator.unconnectedValue(node, socket: "B", graph: g))
        XCTAssertNil(NodeEvaluator.unconnectedValue(node, socket: "NoSuchSocket", graph: g))
    }

    func testUnwiredDefaultsKeepKernelBehavior() {
        let blend = GraphNode(id: UUID(), kind: .blend, position: .zero, params: [:], exposed: [])
        XCTAssertEqual(blend.inputDefault("Factor").x, 1)
        let combine = GraphNode(id: UUID(), kind: .combineColor, position: .zero, params: [:], exposed: [])
        XCTAssertEqual(combine.inputDefault("A").x, 1)
        XCTAssertEqual(combine.inputDefault("R").x, 0)
    }

    func testMathHasFactorInputAndNoBParam() {
        let spec = NodeKind.math.spec
        XCTAssertEqual(spec.inputs.map { $0.name }, ["A", "B", "Factor"])
        XCTAssertFalse(spec.params.contains { $0.name == "b" })
        XCTAssertEqual(spec.inputs[1].defaultValue.x, 0.5)
        XCTAssertEqual(spec.inputs[2].defaultValue.x, 0.5)
    }

    func testExposedInputListedAndHiddenWhenConnected() throws {
        var g = NodeGraph.empty()
        let m = g.add(.math, at: .zero)
        let v = g.add(.value, at: .zero)
        g = GraphEditing.toggleExposed(g, node: m, param: "in:B")
        let key = GraphEditing.exposedKey(node: m, param: "in:B")
        XCTAssertEqual(ExposedParams.entries(g).map { $0.key }, [key])
        let entry = try XCTUnwrap(ExposedParams.entries(g).first)
        XCTAssertEqual(entry.param, "in:B")
        XCTAssertEqual(ExposedParams.parseKey(key)?.param, "in:B")
        let spec = try XCTUnwrap(ExposedParams.spec(for: entry, in: g))
        XCTAssertNil(spec.range)
        XCTAssertFalse(spec.clamp)
        XCTAssertEqual(spec.defaultValue, .float(0.5))

        try g.connect(NodeLink(from: v, fromSocket: "Value", to: m, toSocket: "B"))
        XCTAssertTrue(ExposedParams.entries(g).isEmpty)
        g.disconnect(to: m, socket: "B")
        XCTAssertEqual(ExposedParams.entries(g).map { $0.key }, [key])
    }

    func testExposedInputSkipsNonEditableAndSplitPins() {
        var g = NodeGraph.empty()
        let n = g.add(.noise, at: .zero)
        g = GraphEditing.toggleExposed(g, node: n, param: "in:Coords")
        XCTAssertTrue(ExposedParams.entries(g).isEmpty)

        let w = g.add(.warp, at: .zero)
        g = GraphEditing.toggleExposed(g, node: w, param: "in:Direction")
        XCTAssertEqual(ExposedParams.entries(g).count, 1)
        let i = g.nodes.firstIndex { $0.id == w }!
        g.nodes[i].split.insert("in:Direction")
        XCTAssertTrue(ExposedParams.entries(g).isEmpty)
        g = GraphEditing.toggleExposed(g, node: w, param: "in:Direction.x")
        XCTAssertEqual(ExposedParams.entries(g).map { $0.param }, ["in:Direction.x"])
    }
}
