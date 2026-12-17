import XCTest
import simd
@testable import PixelPaint

final class ColorConvertTests: XCTestCase {
    func testHSVRoundTrip() {
        for c in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0.2, 0.4, 0.6), SIMD3<Float>(0.5, 0.5, 0.5)] {
            let hsv = ColorConvert.hsv(c)
            XCTAssertGreaterThanOrEqual(hsv.x, 0)
            XCTAssertLessThan(hsv.x, 360)
            let back = ColorConvert.rgb(h: hsv.x, s: hsv.y, v: hsv.z)
            XCTAssertEqual(back.x, c.x, accuracy: 1e-4)
            XCTAssertEqual(back.y, c.y, accuracy: 1e-4)
            XCTAssertEqual(back.z, c.z, accuracy: 1e-4)
        }
        XCTAssertEqual(ColorConvert.hsv(SIMD3(0.5, 0.5, 0.5)).y, 0, accuracy: 1e-6)
    }

    func testHexFormatAndParse() {
        XCTAssertEqual(ColorConvert.hex(SIMD3(1, 0.5, 0)), "FF8000")
        XCTAssertEqual(ColorConvert.parseHex("#f80"), ColorConvert.parseHex("FF8800"))
        XCTAssertNotNil(ColorConvert.parseHex("FF8800"))
        XCTAssertNil(ColorConvert.parseHex("zz"))
    }
}
