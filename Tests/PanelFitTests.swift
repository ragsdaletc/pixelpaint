import XCTest
import CoreGraphics
@testable import PixelPaint

final class PanelFitTests: XCTestCase {
    func testFitsWithoutScroll() {
        let r = PanelFit.height(content: 500, available: 800)
        XCTAssertEqual(r.height, 500)
        XCTAssertFalse(r.scrolls)
    }

    func testTallScrolls() {
        let r = PanelFit.height(content: 900, available: 800)
        XCTAssertEqual(r.height, 768)
        XCTAssertTrue(r.scrolls)
    }

    func testTinyMeasurementIsFloored() {
        let r = PanelFit.height(content: 20, available: 800)
        XCTAssertEqual(r.height, 160)
        XCTAssertFalse(r.scrolls)
    }

    func testChipRows() {
        XCTAssertEqual(PanelFit.chipRows(Array(1...7)).map(\.count), [4, 3])
        XCTAssertEqual(PanelFit.chipRows(Array(1...4)).map(\.count), [4])
        XCTAssertTrue(PanelFit.chipRows([Int]()).isEmpty)
    }
}
