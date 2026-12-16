import XCTest
@testable import PixelPaint

final class TopBarLogicTests: XCTestCase {
    func testPressureCycles() {
        XCTAssertEqual(PressureMode.size.next, .opacity)
        XCTAssertEqual(PressureMode.opacity.next, .off)
        XCTAssertEqual(PressureMode.off.next, .size)
    }

    func testTolerancePresetsKeepCurrentValue() {
        let t = ToolbarView.tolerances(including: 12)
        XCTAssertTrue(t.contains(12))
        XCTAssertEqual(t, t.sorted())
        XCTAssertEqual(ToolbarView.tolerances(including: 16).filter { $0 == 16 }.count, 1)
    }
}
