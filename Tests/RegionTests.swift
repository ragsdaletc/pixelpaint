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

extension RegionTests {
    func testConnectedSelectionAndMaterialBoundaries() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addPrimitive(.plane, size: 2, segments: 4)
        e.mode = .edge
        e.selectUsing(.boundary)
        XCTAssertEqual(e.selection.count, 4)
        let rim = e.selection
        doc.activeMaterial = 1
        e.selectUsing(.material)
        XCTAssertEqual(e.selection, rim)
        e.selectUsing(.invert)
        XCTAssertTrue(e.selection.isDisjoint(with: rim))
        XCTAssertFalse(e.selection.isEmpty)
        e.mode = .vertex
        e.selection = [try XCTUnwrap(e.topology.points.first)]
        let seed = e.selection
        e.selectUsing(.grow)
        XCTAssertEqual(e.selection.count, 4)
        e.selectUsing(.shrink)
        XCTAssertEqual(e.selection, seed)
        e.selectUsing(.linked)
        XCTAssertEqual(e.selection.count, 8)
        e.selectUsing(.all)
        XCTAssertEqual(e.selection.count, 12)
        e.selectUsing(.none)
        XCTAssertTrue(e.selection.isEmpty)
    }

    func testVisibilityModesAndRegionFiltering() {
        let e = ModelEdit(PaintDocument())
        e.mode = .vertex
        e.display = .solid
        XCTAssertFalse(e.through)
        e.display = .wire
        XCTAssertTrue(e.through)
        e.display = .xray
        XCTAssertTrue(e.through)
        let ids = e.regionHits(interior: { _,_,_ in false }, edgeHit: { _,_ in false }) { $0.x > 0 }
        XCTAssertEqual(ids.count, 4)
    }
}
