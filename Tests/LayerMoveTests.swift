import XCTest
@testable import PixelPaint

final class LayerMoveTests: XCTestCase {
    private func layer(_ name: String) -> LayerNode { LayerNode(id: UUID(), name: name, isGroup: false) }
    private func names(_ nodes: [LayerNode]) -> [String] {
        nodes.map { $0.isGroup ? "\($0.name)[\(names($0.children).joined(separator: ","))]" : $0.name }
    }

    func testMoveAboveSibling() {
        let a = layer("A"), b = layer("B"), c = layer("C")
        var t = [a, b, c]
        XCTAssertTrue(t.move(c.id, to: a.id, .above))
        XCTAssertEqual(names(t), ["C", "A", "B"])
    }

    func testMoveInsideGroup() {
        let a = layer("A"), x = layer("x")
        let g = LayerNode.group(name: "G", children: [x])
        var t = [a, g]
        XCTAssertTrue(t.move(a.id, to: g.id, .inside))
        XCTAssertEqual(names(t), ["G[A,x]"])
    }

    func testMoveOutOfGroup() {
        let x = layer("x"), y = layer("y"), a = layer("A")
        let g = LayerNode.group(name: "G", children: [x, y])
        var t = [g, a]
        XCTAssertTrue(t.move(y.id, to: a.id, .below))
        XCTAssertEqual(names(t), ["G[x]", "A", "y"])
    }

    func testCannotMoveIntoOwnDescendant() {
        let z = layer("z")
        let h = LayerNode.group(name: "H", children: [z])
        let g = LayerNode.group(name: "G", children: [h])
        var t = [g]
        XCTAssertFalse(t.move(g.id, to: h.id, .inside))
        XCTAssertFalse(t.move(g.id, to: z.id, .above))
        XCTAssertEqual(names(t), ["G[H[z]]"])
    }

    func testInsideNonGroupRefused() {
        let a = layer("A"), b = layer("B")
        var t = [a, b]
        XCTAssertFalse(t.move(a.id, to: b.id, .inside))
        XCTAssertEqual(names(t), ["A", "B"])
    }

    func testMoveOntoSelfRefused() {
        let a = layer("A")
        var t = [a]
        XCTAssertFalse(t.move(a.id, to: a.id, .above))
    }

    func testDropFractions() {
        XCTAssertEqual(DropPosition.from(fraction: 0.5, targetIsGroup: true), .inside)
        XCTAssertEqual(DropPosition.from(fraction: 0.5, targetIsGroup: false), .below)
        XCTAssertEqual(DropPosition.from(fraction: 0.1, targetIsGroup: true), .above)
        XCTAssertEqual(DropPosition.from(fraction: 0.9, targetIsGroup: true), .below)
    }
}
