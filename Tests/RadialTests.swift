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

    func testDecodeSanitizes() {
        XCTAssertEqual(RadialAction.decode("brush,nope,brush,eraser"), [.brush, .eraser])
        XCTAssertEqual(RadialAction.decode(RadialAction.allCases.map(\.rawValue).joined(separator: ",")).count, 10)
        XCTAssertEqual(RadialAction.decode(""), [])
    }

    func testDefaultsFitAndAreValid() {
        XCTAssertLessThanOrEqual(RadialAction.defaults.count, RadialAction.maxSlots)
        XCTAssertEqual(RadialAction.decode(RadialAction.encode(RadialAction.defaults)), RadialAction.defaults)
    }
}
