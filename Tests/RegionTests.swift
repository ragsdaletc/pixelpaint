import XCTest
@testable import PixelPaint

final class RegionTests: XCTestCase {
    func testStrokeAndModes() {
        let box = RegionStroke(tool: .box, radius: 1, points: [CGPoint(x: 30,y: 30), .zero])
        XCTAssertTrue(box.path.contains(CGPoint(x: 10,y: 12)))
        XCTAssertEqual(SelectionOp.add.combine([1],[2]), [1,2])
        XCTAssertEqual(SelectionOp.subtract.combine([1,2],[1]), [2])
        XCTAssertEqual(SelectionOp.replace.combine([1],[2]), [2])
    }
}
