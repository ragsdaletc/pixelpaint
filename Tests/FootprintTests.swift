import XCTest
@testable import PixelPaint

final class FootprintTests: XCTestCase {
    func testUnrotatedSquareMatchesToday() {
        let expected = Set((0..<3).flatMap { j in (0..<3).map { SIMD2($0, j) } })
        XCTAssertEqual(Set(Footprint.square(size: 3, rotation: 0, round: false)), expected)
    }

    func testRoundIgnoresRotation() {
        XCTAssertEqual(Set(Footprint.square(size: 6, rotation: 0.7, round: true)),
                       Set(Footprint.square(size: 6, rotation: 0, round: true)))
    }

    func testQuarterTurnEqualsUnrotated() {
        XCTAssertEqual(Set(Footprint.square(size: 4, rotation: .pi / 2, round: false)),
                       Set(Footprint.square(size: 4, rotation: 0, round: false)))
    }

    func testFortyFiveDegreesIsDiamondish() {
        let f = Footprint.square(size: 5, rotation: .pi / 4, round: false)
        XCTAssertTrue(f.count >= 21 && f.count <= 29, "\(f.count)")
        XCTAssertFalse(f.contains(SIMD2(0, 0)))
        XCTAssertTrue(f.contains(SIMD2(2, 2)))
    }

    func testSizeOneIsSingleTexel() {
        XCTAssertEqual(Footprint.square(size: 1, rotation: 0.3, round: false), [SIMD2(0, 0)])
    }
}
