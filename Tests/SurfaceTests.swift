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

extension SurfaceTests {
    func testInsetQuadWidthAndCollapse() throws {
        let m = PaintDocument().mesh
        let t = EditTopology(m)
        let r = try t.inset(m,selected:[0],width:0.1,individual:false,slot:1)
        XCTAssertEqual(r.mesh.quads.count,10)
        XCTAssertEqual(r.mesh.vertices[0].position.x,-0.4,accuracy:0.0001)
        XCTAssertEqual(r.mesh.vertices[0].uv,m.vertices[0].uv)
        XCTAssertThrowsError(try t.inset(m,selected:[0],width:0.6,individual:false,slot:1))
    }

    func testRegionInsetHasNoInternalWall() throws {
        let m = PaintDocument().mesh
        let t = EditTopology(m)
        for separate in [false,true] {
            let r = try t.inset(m,selected:[0,2],width:0.1,individual:separate,slot:1)
            XCTAssertEqual(r.mesh.quads.count, separate ? 14 : 12)
            XCTAssertTrue(r.mesh.validScene())
        }
    }
}

extension SurfaceTests {
    func testCubeRingAndLoopCuts() throws {
        let m = PaintDocument().mesh
        let t = EditTopology(m)
        XCTAssertEqual(t.ring(0).count,4)
        let result = try t.cut(m,seed:0,count:2,slide:0.25,slot:1)
        XCTAssertEqual(result.mesh.quads.count,14)
        XCTAssertEqual(result.selection.count,8)
        XCTAssertTrue(result.mesh.validQuads())
        let next = EditTopology(result.mesh)
        XCTAssertEqual(next.loop(try XCTUnwrap(result.selection.first)).count,4)
        XCTAssertEqual(next.edges.count,28)
    }

    func testCenterCutPreviewCommit() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .edge
        edit.select(0)
        edit.beginSurface(.cut)
        XCTAssertEqual(edit.preview?.quads.count,10)
        edit.finish(true)
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertEqual(edit.selection.count,4)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.quads.count,6)
    }
}
