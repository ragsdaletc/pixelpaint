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
        XCTAssertEqual(SelectionOp.replace.combine([1,2],[2,3]), [2,3])
    }
}

extension RegionTests {
    func testConnectedSelectionAndMaterialBoundaries() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addPrimitive(.plane, size: 2, segments: 4)
        doc.changeScene { state in
            state.createMaterial("Rim")
            state.assign(1,slot:1)
        }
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

extension RegionTests {
    func testBrushSweepsAcrossLongEdgesAndLargeFaces() {
        let brush = SelectionBrush(start:.zero,end:CGPoint(x:100,y:0),radius:5)
        XCTAssertTrue(brush.contains(CGPoint(x:60,y:5)))
        XCTAssertFalse(brush.contains(CGPoint(x:60,y:6)))
        XCTAssertTrue(brush.hitsEdge(CGPoint(x:50,y:-100),CGPoint(x:50,y:100)))
        XCTAssertFalse(brush.hitsEdge(CGPoint(x:110,y:0),CGPoint(x:200,y:0)))
        XCTAssertTrue(brush.hitsTriangle(CGPoint(x:-500,y:-500),CGPoint(x:500,y:-500),CGPoint(x:0,y:500)))
        XCTAssertFalse(brush.hitsTriangle(CGPoint(x:0,y:12),CGPoint(x:10,y:12),CGPoint(x:0,y:24)))
    }

    func testUVBrushUsesUVKeysInBothPanes() {
        let uv = UVEditor(PaintDocument())
        uv.transformTool = .brush
        XCTAssertEqual(uv.model.regionTool,.brush)
        for mode in UVSelection.allCases {
            uv.mode = mode
            let hits = uv.model.regionHits(interior:{ _,_,_ in true },edgeHit:{ _,_ in true },{ _ in true })
            XCTAssertEqual(hits,Set(uv.chart.corners.map(uv.key)).subtracting([-1]))
            uv.model.regionSelection = hits
            XCTAssertEqual(uv.selected,hits)
            XCTAssertFalse(uv.model.selection.isEmpty)
        }
        uv.transformTool = .move
        XCTAssertEqual(uv.model.regionTool,.tap)
    }

    func testAddAndSubtractAreIdempotent() {
        let uv = UVEditor(PaintDocument())
        let model = ModelEdit(uv.doc)
        uv.model.selectionOp = .add
        model.selectionOp = .add
        for _ in 0..<2 { uv.tap(0); model.tapSelection(0) }
        XCTAssertEqual(uv.selected,[uv.key(0)])
        XCTAssertEqual(model.selection,[0])
        uv.model.selectionOp = .subtract
        model.selectionOp = .subtract
        for _ in 0..<2 { uv.tap(0); model.tapSelection(0) }
        XCTAssertTrue(uv.selected.isEmpty)
        XCTAssertTrue(model.selection.isEmpty)
    }
}
