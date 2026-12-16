import XCTest
@testable import PixelPaint

final class TopBarLogicTests: XCTestCase {
    func testPressureCycles() {
        XCTAssertEqual(PressureMode.size.next, .opacity)
        XCTAssertEqual(PressureMode.opacity.next, .off)
        XCTAssertEqual(PressureMode.off.next, .size)
    }
}
