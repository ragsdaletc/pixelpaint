import simd
import XCTest
@testable import PixelPaint

final class RegionTests: XCTestCase {
    func testParallelProjection() {
        let p = parallelProjection(height: 2, aspect: 2, near: 1, far: 11)
        let a = p * SIMD4<Float>(2,1,-1,1)
        let b = p * SIMD4<Float>(2,1,-11,1)
        XCTAssertEqual(a.x,b.x)
        XCTAssertEqual(a.z,0,accuracy: 0.0001)
        XCTAssertEqual(b.z,1,accuracy: 0.0001)
    }
    func testStrokeAndModes() {
        let box = RegionStroke(tool: .box, radius: 1, points: [CGPoint(x: 30,y: 30), .zero])
        XCTAssertTrue(box.path.contains(CGPoint(x: 10,y: 12)))
        XCTAssertEqual(SelectionOp.add.combine([1],[2]), [1,2])
        XCTAssertEqual(SelectionOp.subtract.combine([1,2],[1]), [2])
        XCTAssertEqual(SelectionOp.replace.combine([1],[2]), [2])
    }
}
