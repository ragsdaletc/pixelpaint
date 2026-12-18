import XCTest
@testable import PixelPaint

final class PencilActionTests: XCTestCase {
    func testSwitchEraserFromBrush() {
        XCTAssertEqual(PencilActions.resolveTap(.switchEraser, current: .brush, previous: .fill), .setTool(.eraser))
    }
    func testSwitchEraserBack() {
        XCTAssertEqual(PencilActions.resolveTap(.switchEraser, current: .eraser, previous: .fill), .setTool(.fill))
    }
    func testSwitchEraserBackWhenPreviousIsEraser() {
        XCTAssertEqual(PencilActions.resolveTap(.switchEraser, current: .eraser, previous: .eraser), .setTool(.brush))
    }
    func testSwitchPrevious() {
        XCTAssertEqual(PencilActions.resolveTap(.switchPrevious, current: .brush, previous: .line), .setTool(.line))
    }
    func testShowInk() {
        XCTAssertEqual(PencilActions.resolveTap(.showInk, current: .brush, previous: .brush), .openBrush)
    }
    func testShowColor() {
        XCTAssertEqual(PencilActions.resolveTap(.showColor, current: .brush, previous: .brush), .openColor)
    }
    func testIgnore() {
        XCTAssertEqual(PencilActions.resolveTap(.ignore, current: .brush, previous: .eraser), .none)
    }
}

extension PencilActionTests {
    func testEndEditingOnlyOutsideField() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 40)
        XCTAssertFalse(EndEditingOnTap.shouldEndEditing(firstResponderFrame: nil, touch: .zero))
        XCTAssertFalse(EndEditingOnTap.shouldEndEditing(firstResponderFrame: frame, touch: CGPoint(x: 50, y: 20)))
        XCTAssertTrue(EndEditingOnTap.shouldEndEditing(firstResponderFrame: frame, touch: CGPoint(x: 200, y: 200)))
    }
}
