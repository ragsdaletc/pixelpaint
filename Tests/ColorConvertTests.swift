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

    func testRememberedHue() {
        XCTAssertEqual(ColorConvert.rememberedHue(previous: 10, rgb: SIMD3(0, 0, 1)), 240, accuracy: 1e-3)
        XCTAssertEqual(ColorConvert.rememberedHue(previous: 123, rgb: SIMD3(0.5, 0.5, 0.5)), 123)
        XCTAssertEqual(ColorConvert.rememberedHue(previous: 123, rgb: SIMD3(0, 0, 0)), 123)
    }

    func testHueWrapAndBlack() {
        let a = ColorConvert.rgb(h: 360, s: 1, v: 1), b = ColorConvert.rgb(h: 0, s: 1, v: 1)
        XCTAssertEqual(a.x, b.x, accuracy: 1e-6)
        XCTAssertEqual(a.y, b.y, accuracy: 1e-6)
        XCTAssertEqual(a.z, b.z, accuracy: 1e-6)
        XCTAssertEqual(ColorConvert.rgb(h: 200, s: 0.7, v: 0), SIMD3<Float>(0, 0, 0))
    }

    func testParseHexRejectsBadLengths() {
        XCTAssertNil(ColorConvert.parseHex("ABCD"))
        XCTAssertNil(ColorConvert.parseHex("ABCDE"))
        XCTAssertNotNil(ColorConvert.parseHex("  #ff8800 "))
    }
}
