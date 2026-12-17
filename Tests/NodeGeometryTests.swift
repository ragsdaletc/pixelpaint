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

    func testNodesTouchingRect() throws {
        var g = NodeGraph.empty()
        let out = try XCTUnwrap(g.outputNode)
        let a = g.add(.value, at: SIMD2<Float>(Float(out.position.x) - 400, Float(out.position.y)))
        let b = g.add(.value, at: SIMD2<Float>(Float(out.position.x) - 200, Float(out.position.y)))
        let far = g.add(.value, at: SIMD2<Float>(Float(out.position.x) - 2000, Float(out.position.y) + 2000))
        // Over a, b and Output, not the far node.
        let all = [a, b, out.id].compactMap { g.node($0) }.map(NodeGeometry.rect)
        let over = all.dropFirst().reduce(all[0]) { $0.union($1) }
        XCTAssertEqual(NodeGeometry.nodes(touching: over, in: g), [a, b])
        XCTAssertFalse(NodeGeometry.nodes(touching: over, in: g).contains(far))
        // A rect just clipping a's corner still counts.
        let ra = try XCTUnwrap(g.node(a)).position
        let corner = CGRect(x: CGFloat(ra.x) - 10, y: CGFloat(ra.y) - 10, width: 12, height: 12)
        XCTAssertEqual(NodeGeometry.nodes(touching: corner, in: g), [a])
        // Empty space.
        let empty = CGRect(x: CGFloat(out.position.x) + 5000, y: CGFloat(out.position.y) + 5000, width: 100, height: 100)
        XCTAssertTrue(NodeGeometry.nodes(touching: empty, in: g).isEmpty)
    }
}
