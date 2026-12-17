import XCTest
import CoreGraphics
import simd
@testable import PixelPaint

final class NodeGeometryTests: XCTestCase {
    private func uvGraph() -> (NodeGraph, UUID) {
        var g = NodeGraph.empty()
        let id = g.add(.uv, at: SIMD2<Float>(100, 100))
        return (g, id)
    }

    func testNodeGrowsWhenPinSplit() throws {
        var (g, id) = uvGraph()
        let before = try XCTUnwrap(g.node(id))
        XCTAssertEqual(NodeGeometry.rows(before), 1)
        let h0 = NodeGeometry.size(before).height
        g.splitPin(id, "Vector", isInput: false)
        let after = try XCTUnwrap(g.node(id))
        XCTAssertEqual(NodeGeometry.rows(after), 3)
        XCTAssertEqual(NodeGeometry.size(after).height - h0, 2 * NodeGeometry.row)
    }

    func testComponentSocketOffsetsAreDistinct() throws {
        var (g, id) = uvGraph()
        g.splitPin(id, "Vector", isInput: false)
        let n = try XCTUnwrap(g.node(id))
        let ys = try ["x", "y", "z"].map { c -> CGFloat in
            try XCTUnwrap(NodeGeometry.socketOffset(n, socket: NodeSockets.componentSocket("Vector", c), isInput: false)).y
        }
        XCTAssertEqual(Set(ys).count, 3)
        XCTAssertNil(NodeGeometry.socketOffset(n, socket: "Vector", isInput: false))
    }

    func testSocketTypeOfComponentIsValue() {
        var (g, id) = uvGraph()
        XCTAssertEqual(NodeGeometry.socketType(SocketRef(node: id, socket: "Vector", isInput: false), in: g), .vector)
        g.splitPin(id, "Vector", isInput: false)
        XCTAssertEqual(NodeGeometry.socketType(SocketRef(node: id, socket: "Vector.x", isInput: false), in: g), .value)
    }
}
