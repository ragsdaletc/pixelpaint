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
