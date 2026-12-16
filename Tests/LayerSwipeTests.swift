import XCTest
import CoreGraphics
@testable import PixelPaint

/// Swipe-to-reveal math for layer rows.
final class LayerSwipeTests: XCTestCase {
    func testOffsetClamps() {
        XCTAssertEqual(LayerSwipe.offset(dragX: 50, startOpen: false), 0)
        let far = LayerSwipe.offset(dragX: -400, startOpen: false)
        XCTAssertGreaterThanOrEqual(far, -216)
        XCTAssertLessThan(far, -LayerSwipe.revealWidth)
        XCTAssertEqual(LayerSwipe.offset(dragX: -100, startOpen: false), -100)
        // Open row dragged back right.
        XCTAssertEqual(LayerSwipe.offset(dragX: 92, startOpen: true), -100)
        XCTAssertEqual(LayerSwipe.offset(dragX: 500, startOpen: true), 0)
        XCTAssertGreaterThanOrEqual(LayerSwipe.offset(dragX: -1000, startOpen: true), -216)
    }

    func testSettleByPosition() {
        XCTAssertEqual(LayerSwipe.settle(offset: -100, velocityX: 0), -192)
        XCTAssertEqual(LayerSwipe.settle(offset: -90, velocityX: 0), 0)
    }

    func testSettleByVelocity() {
        XCTAssertEqual(LayerSwipe.settle(offset: -20, velocityX: -500), -192)
        XCTAssertEqual(LayerSwipe.settle(offset: -180, velocityX: 500), 0)
    }

    func testHorizontalDetection() {
        XCTAssertTrue(LayerSwipe.isHorizontalSwipe(translation: CGSize(width: 20, height: 5)))
        XCTAssertFalse(LayerSwipe.isHorizontalSwipe(translation: CGSize(width: 10, height: 2)))
        XCTAssertFalse(LayerSwipe.isHorizontalSwipe(translation: CGSize(width: 20, height: 18)))
        XCTAssertTrue(LayerSwipe.isHorizontalSwipe(translation: CGSize(width: -20, height: -5)))
    }
}
