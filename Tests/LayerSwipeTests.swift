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

    func testReleaseVelocityAveragesRecentSamples() {
        typealias S = LayerSwipe.Sample
        // Steady 1000 pt/s leftward with one noisy last step: the average stays near it.
        let samples = [S(time: 0.00, x: 300), S(time: 0.02, x: 280), S(time: 0.04, x: 260),
                       S(time: 0.06, x: 240), S(time: 0.08, x: 220), S(time: 0.081, x: 200)]
        let v = LayerSwipe.releaseVelocity(samples)
        XCTAssertLessThan(v, -900)
        XCTAssertGreaterThan(v, -1500)
        // Old samples outside the window are ignored.
        let late = [S(time: 0.0, x: 0), S(time: 1.0, x: 100), S(time: 1.05, x: 105)]
        XCTAssertEqual(LayerSwipe.releaseVelocity(late), 100, accuracy: 0.001)
        // A lift after a pause: only one sample in the window.
        XCTAssertEqual(LayerSwipe.releaseVelocity([S(time: 0, x: 0), S(time: 0.5, x: 0)]), 0)
        XCTAssertEqual(LayerSwipe.releaseVelocity([]), 0)
    }
}
