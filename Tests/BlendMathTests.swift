import XCTest
@testable import PixelPaint

final class BlendMathTests: XCTestCase {
    private func v(_ x: Float) -> SIMD3<Float> { SIMD3(repeating: x) }

    func testMultiply() { XCTAssertEqual(BlendMath.blend(v(0.5), v(0.5), .multiply, isColor: true).x, 0.25, accuracy: 1e-4) }
    func testScreen() { XCTAssertEqual(BlendMath.blend(v(0.5), v(0.5), .screen, isColor: true).x, 0.75, accuracy: 1e-4) }
    func testSubtract() { XCTAssertEqual(BlendMath.blend(v(0.3), v(0.5), .subtract, isColor: true).x, 0, accuracy: 1e-4) }
    func testDivideByZeroIsWhite() { XCTAssertEqual(BlendMath.blend(v(0.4), v(0), .divide, isColor: true).x, 1, accuracy: 1e-4) }
    func testSignedAddRaises() { XCTAssertEqual(BlendMath.blend(v(0.5), v(0.75), .signedAdd, isColor: false).x, 1.0, accuracy: 1e-4) }
    func testSignedAddLowers() { XCTAssertEqual(BlendMath.blend(v(0.5), v(0.25), .signedAdd, isColor: false).x, 0.0, accuracy: 1e-4) }
    func testSignedAddMidIsNoop() { XCTAssertEqual(BlendMath.blend(v(0.3), v(0.5), .signedAdd, isColor: false).x, 0.3, accuracy: 1e-4) }
    func testDifference() { XCTAssertEqual(BlendMath.blend(v(0.2), v(0.7), .difference, isColor: true).x, 0.5, accuracy: 1e-4) }

    func testHueKeepsBaseSatAndValue() {
        let r = BlendMath.blend(SIMD3(1, 0, 0), SIMD3(0, 0, 0.5), .hue, isColor: true)
        XCTAssertEqual(r.z, 1, accuracy: 1e-4)
        XCTAssertEqual(r.x, 0, accuracy: 1e-4)
    }

    func testComponentModesActNormalOnScalars() {
        XCTAssertEqual(BlendMath.blend(v(0.2), v(0.9), .hue, isColor: false).x, 0.9, accuracy: 1e-4)
    }

    func testAllModesFiniteOnGrid() {
        let vals: [Float] = [0, 0.001, 0.5, 0.999, 1]
        for m in BlendMode.allCases {
            for b in vals {
                for s in vals {
                    let r = BlendMath.blend(v(b), v(s), m, isColor: true)
                    XCTAssertTrue(r.x.isFinite && r.x >= 0 && r.x <= 1, "\(m) \(b) \(s)")
                }
            }
        }
    }

    func testLegacyMapping() {
        XCTAssertEqual(BlendMode.fromLegacy(4), .replace)
        XCTAssertEqual(BlendMode.fromLegacy(1), .multiply)
        XCTAssertEqual(BlendMode.fromLegacy(2), .add)
        XCTAssertEqual(BlendMode.fromLegacy(3), .overlay)
        XCTAssertEqual(BlendMode.fromLegacy(0), .normal)
    }

    func testGroupsListEveryModeOnce() {
        let listed = BlendMode.groups.flatMap(\.modes)
        XCTAssertEqual(Set(listed).count, listed.count)
        XCTAssertEqual(Set(listed), Set(BlendMode.allCases))
    }
}
