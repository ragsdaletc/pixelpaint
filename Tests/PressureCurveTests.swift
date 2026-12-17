import XCTest
import Foundation
@testable import PixelPaint

final class PressureCurveTests: XCTestCase {
    func testDefaultMatchesLegacy() {
        let c = PressureCurve.preset(.default)
        for p: Float in [0, 0.1, 0.3, 0.625, 0.9, 1.2] {
            XCTAssertEqual(c.evaluate(p), min(1, max(0, p * 1.6)), accuracy: 0.0001)
        }
    }

    func testLinearIsIdentity() {
        let c = PressureCurve.preset(.linear)
        for i in 0...10 {
            let p = Float(i) / 10
            XCTAssertEqual(c.evaluate(p), p, accuracy: 0.02)
        }
    }

    func testSoftAboveFirmBelow() {
        let soft = PressureCurve.preset(.soft).evaluate(0.3)
        let lin = PressureCurve.preset(.linear).evaluate(0.3)
        let firm = PressureCurve.preset(.firm).evaluate(0.3)
        XCTAssertGreaterThan(soft, lin)
        XCTAssertGreaterThan(lin, firm)
    }

    func testEndpoints() {
        for preset in PressureCurve.Preset.allCases {
            let c = PressureCurve.preset(preset)
            XCTAssertEqual(c.evaluate(0), 0, accuracy: 0.001)
            XCTAssertEqual(c.evaluate(1), 1, accuracy: 0.001)
        }
    }

    func testExtremeControlPointsStayInRange() {
        var c = PressureCurve.preset(.custom)
        c.c1 = SIMD2<Float>(1.4, -0.3)
        c.c2 = SIMD2<Float>(-0.2, 1.5)
        var prev: Float = 0
        for i in 0..<50 {
            let v = c.evaluate(Float(i) / 49)
            XCTAssertGreaterThanOrEqual(v, 0)
            XCTAssertLessThanOrEqual(v, 1)
            XCTAssertGreaterThanOrEqual(v, prev - 0.0001)
            prev = v
        }
    }

    func testCodableRoundTrip() throws {
        var c = PressureCurve.preset(.custom)
        c.c1 = SIMD2<Float>(0.2, 0.7)
        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(PressureCurve.self, from: data)
        XCTAssertEqual(back, c)
    }
}
