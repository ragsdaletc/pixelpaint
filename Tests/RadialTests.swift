import XCTest
@testable import PixelPaint

final class RadialTests: XCTestCase {
    private let big = CGRect(x: 0, y: 0, width: 2000, height: 2000)

    func testSlotsStartAtTopClockwise() {
        let l = RadialLayout(center: CGPoint(x: 500, y: 500), count: 4, bounds: big)
        XCTAssertEqual(l.slotCenters[0].x, 500, accuracy: 0.5)
        XCTAssertEqual(l.slotCenters[0].y, 415, accuracy: 0.5)
        XCTAssertEqual(l.slotCenters[1].x, 585, accuracy: 0.5)
        XCTAssertEqual(l.slotCenters[1].y, 500, accuracy: 0.5)
    }

    func testClampsNearCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for start in [CGPoint(x: 5, y: 5), CGPoint(x: 995, y: 795), CGPoint(x: 990, y: 10)] {
            let l = RadialLayout(center: start, count: 9, bounds: bounds)
            for c in l.slotCenters {
                XCTAssertGreaterThanOrEqual(c.x - 26, -0.5)
                XCTAssertGreaterThanOrEqual(c.y - 26, -0.5)
                XCTAssertLessThanOrEqual(c.x + 26, 1000.5)
                XCTAssertLessThanOrEqual(c.y + 26, 800.5)
            }
        }
    }

    func testHitCenterSlotOutside() {
        let l = RadialLayout(center: CGPoint(x: 500, y: 500), count: 9, bounds: big)
        XCTAssertEqual(l.hit(CGPoint(x: 500, y: 500)), .center)
        XCTAssertEqual(l.hit(l.slotCenters[2]), .slot(2))
        XCTAssertEqual(l.hit(CGPoint(x: 800, y: 500)), .outside)
    }

    func testDecodeKeepsGapsAndDropsUnknownNames() {
        XCTAssertEqual(RadialAction.decode("brush,nope,,brush,eraser,,,fill"), [.brush, nil, nil, nil, .eraser, nil, nil, .fill])
        XCTAssertEqual(RadialAction.decode(",,,,,,,"), Array(repeating: nil, count: 8), "An emptied wheel stays empty")
        XCTAssertEqual(RadialAction.decode(""), RadialAction.defaults)
        XCTAssertEqual(RadialAction.decode("brush,eraser"), RadialAction.defaults, "Only eight places count")
    }

    func testDefaultsFitAndAreValid() {
        XCTAssertEqual(RadialAction.defaults.count, Wheel.count)
        XCTAssertEqual(RadialAction.decode(Wheel.encode(RadialAction.defaults)), RadialAction.defaults)
    }

    // MARK: - Where the wheel opens

    func testLocalCenterSubtractsOverlayOrigin() {
        let p = RadialLayout.localCenter(windowPoint: CGPoint(x: 500, y: 400),
                                         overlayFrameInWindow: CGRect(x: 0, y: 24, width: 1366, height: 1000))
        XCTAssertEqual(p, CGPoint(x: 500, y: 376))
    }

    func testWheelStaysWhereSummonedAwayFromEdges() {
        let l = RadialLayout(center: CGPoint(x: 700, y: 500), count: 9, bounds: CGRect(x: 0, y: 0, width: 1366, height: 1024))
        XCTAssertEqual(l.center, CGPoint(x: 700, y: 500))
    }

    func testHoldOpensWhereTheFingerWentDown() {
        let p = RadialLayout.holdPoint(touchDown: CGPoint(x: 300, y: 200), recognized: CGPoint(x: 307, y: 205), slop: 12)
        XCTAssertEqual(p, CGPoint(x: 300, y: 200))
    }

    func testHoldIgnoresATouchDownFromAnotherTouch() {
        let far = RadialLayout.holdPoint(touchDown: CGPoint(x: 900, y: 600), recognized: CGPoint(x: 300, y: 200), slop: 12)
        XCTAssertEqual(far, CGPoint(x: 300, y: 200))
        let none = RadialLayout.holdPoint(touchDown: nil, recognized: CGPoint(x: 300, y: 200), slop: 12)
        XCTAssertEqual(none, CGPoint(x: 300, y: 200))
    }

    func testSqueezeOpensWherePencilWasSeen() {
        // The squeeze's own pose can be one left behind on a slider.
        let p = RadialLayout.pencilPoint(seen: CGPoint(x: 900, y: 500), pose: CGPoint(x: 60, y: 300))
        XCTAssertEqual(p, CGPoint(x: 900, y: 500))
        XCTAssertEqual(RadialLayout.pencilPoint(seen: nil, pose: CGPoint(x: 60, y: 300)), CGPoint(x: 60, y: 300))
        XCTAssertEqual(RadialLayout.pencilPoint(seen: nil), CGPoint(x: 400, y: 300))
    }
}
