import XCTest
import simd
@testable import PixelPaint

final class SurfaceTests: XCTestCase {
    func testExtrudePreviewUndoAndRoundTrip() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        let original = doc.mesh.indices
        e.mode = .face
        e.select(0)
        e.beginSurface(.extrude)
        e.update(0.1)
        let m = try XCTUnwrap(e.preview)
        XCTAssertEqual(m.quads.count,10)
        XCTAssertEqual(doc.mesh.indices,original)
        e.finish(false)
        XCTAssertFalse(doc.canUndo)
        e.beginSurface(.extrude)
        e.update(0.3)
        e.update(0.5)
        e.finish(true)
        XCTAssertEqual(doc.materials.count,2)
        XCTAssertEqual(doc.mesh.vertices[0].position.z,1,accuracy:0.001)
        let back = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(back.mesh.quads.count,10)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.indices,original)
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertFalse(doc.canUndo)
        doc.performRedo()
        XCTAssertEqual(doc.mesh.quads.count,10)
    }

    func testRegionAndIndividualSides() throws {
        let m = PaintDocument().mesh
        let t = EditTopology(m)
        for individual in [false,true] {
            let r = try t.extrude(m, mode: .face, selected: [0,2], distance: 0.2, axis: nil, individual: individual, slot: 1)
            XCTAssertEqual(r.mesh.quads.count, individual ? 14 : 12)
            XCTAssertTrue(r.mesh.validScene())
            XCTAssertEqual(r.selection.count,2)
        }
    }

    func testEdgeExtrusionAndParallelGuard() throws {
        var m = PrimitiveShape.plane.mesh(size: 1, segments: 4)
        m.ensureScene("Plane")
        let t = EditTopology(m)
        let r = try t.extrude(m,mode: .edge, selected: [0],distance: -1,axis: nil,individual: false,slot: 1)
        XCTAssertEqual(r.mesh.quads.count,2)
        XCTAssertEqual(r.selection.count,1)
        XCTAssertThrowsError(try t.extrude(m,mode: .edge,selected: [0],distance: 1,axis: 0,individual: false,slot: 1))
    }
}
