import XCTest
import CoreGraphics
@testable import PixelPaint

/// Where a press-and-hold lifted layer row lands.
final class LayerDropTests: XCTestCase {
    private let h: CGFloat = 46

    /// Rows stacked from y = 0, one per (isGroup, depth).
    private func rows(_ spec: [(Bool, Int)]) -> [LayerDropRow] {
        spec.enumerated().map { i, s in
            LayerDropRow(id: UUID(), isGroup: s.0, minY: CGFloat(i) * h, height: h, depth: s.1)
        }
    }

    private func check(_ r: (target: UUID, pos: DropPosition)?, _ target: UUID, _ pos: DropPosition,
                       file: StaticString = #filePath, line: UInt = #line) {
        guard let r = r else { return XCTFail("no drop", file: file, line: line) }
        XCTAssertEqual(r.target, target, file: file, line: line)
        XCTAssertEqual(r.pos, pos, file: file, line: line)
    }

    func testDropAboveFirstRow() {
        let rs = rows([(false, 0), (false, 0), (false, 0)])
        check(LayerDrop.resolve(rows: rs, y: -30, dragged: rs[2].id, hoverOnGroup: 0), rs[0].id, .above)
        // Dragging the first row itself: above everything is above the next row.
        check(LayerDrop.resolve(rows: rs, y: -5, dragged: rs[0].id, hoverOnGroup: 0), rs[1].id, .above)
    }

    func testDropBelowLastRow() {
        let rs = rows([(false, 0), (false, 0), (false, 0)])
        check(LayerDrop.resolve(rows: rs, y: 500, dragged: rs[0].id, hoverOnGroup: 0), rs[2].id, .below)
        check(LayerDrop.resolve(rows: rs, y: 3 * h, dragged: rs[0].id, hoverOnGroup: 0), rs[2].id, .below)
        // Dragging the last row itself: below everything is below the one before it.
        check(LayerDrop.resolve(rows: rs, y: 900, dragged: rs[2].id, hoverOnGroup: 0), rs[1].id, .below)
    }

    func testDropBelowAllWhenListEndsInExpandedGroup() {
        // A, G[x, y]: below everything lands after G at the top level, not inside G.
        let rs = rows([(false, 0), (true, 0), (false, 1), (false, 1)])
        check(LayerDrop.resolve(rows: rs, y: 900, dragged: rs[0].id, hoverOnGroup: 0), rs[1].id, .below)
        // Dragging a child out of the group: still the top level.
        check(LayerDrop.resolve(rows: rs, y: 900, dragged: rs[3].id, hoverOnGroup: 0), rs[1].id, .below)
        // Nested group ending the list: G[H[z]] still resolves to below G.
        let ns = rows([(false, 0), (true, 0), (true, 1), (false, 2)])
        check(LayerDrop.resolve(rows: ns, y: 900, dragged: ns[0].id, hoverOnGroup: 0), ns[1].id, .below)
    }

    func testHalfSplitOnLayer() {
        let rs = rows([(false, 0), (false, 0), (false, 0)])
        check(LayerDrop.resolve(rows: rs, y: h + 10, dragged: rs[0].id, hoverOnGroup: 5), rs[1].id, .above)
        check(LayerDrop.resolve(rows: rs, y: h + 30, dragged: rs[0].id, hoverOnGroup: 5), rs[1].id, .below)
    }

    func testGroupMiddleNeedsHover() {
        // A layer, then a group with no visible contents.
        let rs = rows([(false, 0), (true, 0)])
        let upperMiddle = h + h * 0.4
        let lowerMiddle = h + h * 0.6
        check(LayerDrop.resolve(rows: rs, y: upperMiddle, dragged: rs[0].id, hoverOnGroup: 0.2), rs[1].id, .above)
        check(LayerDrop.resolve(rows: rs, y: lowerMiddle, dragged: rs[0].id, hoverOnGroup: 0.2), rs[1].id, .below)
        check(LayerDrop.resolve(rows: rs, y: upperMiddle, dragged: rs[0].id, hoverOnGroup: 0.6), rs[1].id, .inside)
        check(LayerDrop.resolve(rows: rs, y: lowerMiddle, dragged: rs[0].id, hoverOnGroup: 0.6), rs[1].id, .inside)
        // Outside the middle third, hovering doesn't matter.
        check(LayerDrop.resolve(rows: rs, y: h + 4, dragged: rs[0].id, hoverOnGroup: 3), rs[1].id, .above)
        check(LayerDrop.resolve(rows: rs, y: 2 * h - 4, dragged: rs[0].id, hoverOnGroup: 3), rs[1].id, .below)
        XCTAssertEqual(LayerDrop.hoveredGroup(rows: rs, y: upperMiddle, dragged: rs[0].id), rs[1].id)
        XCTAssertNil(LayerDrop.hoveredGroup(rows: rs, y: h + 4, dragged: rs[0].id))
        XCTAssertNil(LayerDrop.hoveredGroup(rows: rs, y: 10, dragged: rs[1].id))
    }

    func testCollapsedGroupAcceptsInside() {
        // Collapsed group (its children aren't rows) between two layers.
        let rs = rows([(false, 0), (true, 0), (false, 0)])
        check(LayerDrop.resolve(rows: rs, y: h * 1.5, dragged: rs[2].id, hoverOnGroup: 0.5), rs[1].id, .inside)
        // Its lower half without the hover is below the group (it has no visible contents).
        check(LayerDrop.resolve(rows: rs, y: h * 1.8, dragged: rs[0].id, hoverOnGroup: 0), rs[1].id, .below)
    }

    func testDraggedRowAndChildrenIgnored() {
        // 0 A, 1 G (expanded), 2 x (in G), 3 y (in G), 4 B
        let rs = rows([(false, 0), (true, 0), (false, 1), (false, 1), (false, 0)])
        let g = rs[1].id
        XCTAssertEqual(LayerDrop.excluded(rows: rs, dragged: g), 1..<4)
        // Over the group's own place (its header and contents): no move.
        XCTAssertNil(LayerDrop.resolve(rows: rs, y: h * 1.5, dragged: g, hoverOnGroup: 5))
        XCTAssertNil(LayerDrop.resolve(rows: rs, y: h * 2.5, dragged: g, hoverOnGroup: 5))
        XCTAssertNil(LayerDrop.resolve(rows: rs, y: h * 3.9, dragged: g, hoverOnGroup: 5))
        // The rows around it still take drops.
        check(LayerDrop.resolve(rows: rs, y: h * 4.2, dragged: g, hoverOnGroup: 0), rs[4].id, .above)
        check(LayerDrop.resolve(rows: rs, y: h * 0.8, dragged: g, hoverOnGroup: 0), rs[0].id, .below)
        // Dragging a child leaves its siblings and the group as targets.
        check(LayerDrop.resolve(rows: rs, y: h * 3.2, dragged: rs[2].id, hoverOnGroup: 0), rs[3].id, .above)
        XCTAssertEqual(LayerDrop.excluded(rows: rs, dragged: rs[2].id), 2..<3)
    }

    func testBelowExpandedGroupHeaderIsTopOfItsContents() {
        // 0 A, 1 G (expanded), 2 x (in G)
        let rs = rows([(false, 0), (true, 0), (false, 1)])
        check(LayerDrop.resolve(rows: rs, y: h * 1.9, dragged: rs[0].id, hoverOnGroup: 0), rs[2].id, .above)
    }

    func testNoOpDetection() {
        let a = LayerNode(id: UUID(), name: "A", isGroup: false)
        let b = LayerNode(id: UUID(), name: "B", isGroup: false)
        let c = LayerNode(id: UUID(), name: "C", isGroup: false)
        let t = [a, b, c]
        XCTAssertTrue(LayerDrop.isNoOp(t, moving: b.id, to: a.id, .below))
        XCTAssertTrue(LayerDrop.isNoOp(t, moving: b.id, to: c.id, .above))
        XCTAssertTrue(LayerDrop.isNoOp(t, moving: b.id, to: b.id, .above))
        XCTAssertFalse(LayerDrop.isNoOp(t, moving: b.id, to: a.id, .above))
        // A refused move isn't a no-op: the document reports it (lock toast).
        var locked = c
        locked.locked = true
        XCTAssertFalse(LayerDrop.isNoOp([a, b, locked], moving: c.id, to: a.id, .above))
    }

    func testClampedContentYStaysInVisibleList() {
        // List scrolled to 300, 400 pt tall: visible content is 300 ..< 700.
        XCTAssertEqual(LayerDrop.clampedContentY(y: 450, offset: 300, height: 400), 450)
        XCTAssertEqual(LayerDrop.clampedContentY(y: 120, offset: 300, height: 400), 300)
        XCTAssertEqual(LayerDrop.clampedContentY(y: 1100, offset: 300, height: 400), 699.5)
        XCTAssertLessThan(LayerDrop.clampedContentY(y: 700, offset: 300, height: 400), 700)
        // Degenerate height never inverts the range.
        XCTAssertEqual(LayerDrop.clampedContentY(y: 50, offset: 10, height: 0), 10)
    }

    func testAutoScrollSpeed() {
        let height: CGFloat = 400
        XCTAssertEqual(LayerDrop.autoScrollSpeed(viewportY: 200, viewportHeight: height), 0)
        XCTAssertEqual(LayerDrop.autoScrollSpeed(viewportY: 44, viewportHeight: height), 0)
        XCTAssertLessThan(LayerDrop.autoScrollSpeed(viewportY: 20, viewportHeight: height), 0)
        XCTAssertEqual(LayerDrop.autoScrollSpeed(viewportY: -50, viewportHeight: height), -LayerDrop.maxScrollSpeed)
        XCTAssertGreaterThan(LayerDrop.autoScrollSpeed(viewportY: 380, viewportHeight: height), 0)
        XCTAssertEqual(LayerDrop.autoScrollSpeed(viewportY: 500, viewportHeight: height), LayerDrop.maxScrollSpeed)
        // Deeper into the band scrolls faster.
        XCTAssertLessThan(LayerDrop.autoScrollSpeed(viewportY: 5, viewportHeight: height),
                          LayerDrop.autoScrollSpeed(viewportY: 30, viewportHeight: height))
    }
}
