import XCTest
import simd
@testable import PixelPaint

final class CurveTests: XCTestCase {
    var line: CurvePath { CurvePath(points:[[-1,0],[-0.75,0],[1,0]],smooth:false) }

    func testArcLength() throws {
        XCTAssertEqual(try line.locations(3).map { $0.0.x },[-1,0,1])
        XCTAssertThrowsError(try CurvePath().samples())
        var path = line
        path.points = [[0,0],[1,0],[1,1],[0,1]]
        path.closed = true
        XCTAssertEqual(try path.locations(4).map { $0.0 },path.points)
        path.smooth = true
        let values = try path.samples()
        XCTAssertEqual(values.first,values.last)
        XCTAssertEqual(values.count,25)
    }
}
