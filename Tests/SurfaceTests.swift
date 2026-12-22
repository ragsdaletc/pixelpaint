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

extension SurfaceTests {
    func testBevelClosedCubeAndSingleEdge() throws {
        let mesh = PaintDocument().mesh
        let t = EditTopology(mesh)
        for selected: Set<Int> in [[0],Set(t.edges.indices)] {
            for steps in [1,3] {
                let result = try t.bevel(mesh,selected:selected,width:0.1,segments:steps,profile:0.42,slot:1)
                XCTAssertTrue(result.mesh.validScene())
                XCTAssertEqual(result.mode,.face)
                XCTAssertTrue(EditTopology(result.mesh).sideMap().allSatisfy { $0.count == 2 })
                XCTAssertGreaterThanOrEqual(result.selection.count,steps*selected.count)
            }
        }
    }

    func testBevelRejectsCollapseAndBoundary() {
        let mesh = PaintDocument().mesh
        XCTAssertThrowsError(try EditTopology(mesh).bevel(mesh,selected:[0],width:2,segments:1,profile:0.42,slot:1))
        var plane = PrimitiveShape.plane.mesh(size:1,segments:4)
        plane.ensureScene("Plane")
        XCTAssertThrowsError(try EditTopology(plane).bevel(plane,selected:[0],width:0.1,segments:1,profile:0.42,slot:1))
    }
}

extension SurfaceTests {
    func testMergeTwoCubeCorners() throws {
        let m = PaintDocument().mesh
        let t = EditTopology(m)
        let edge = t.edges[0]
        let r = try t.merge(m,selected:[edge.x,edge.y],slot:1)
        XCTAssertEqual(r.mode,.vertex)
        XCTAssertEqual(r.selection.count,1)
        XCTAssertEqual(Set(EditTopology(r.mesh).corner).count,7)
        XCTAssertEqual(r.mesh.quads.count,4)
    }

    func testDissolveLoopRestoresCube() throws {
        let m = PaintDocument().mesh
        let cut = try EditTopology(m).cut(m,seed:0,count:1,slide:0,slot:1)
        let r = try EditTopology(cut.mesh).dissolve(cut.mesh,selected:cut.selection,slot:1)
        XCTAssertEqual(r.mesh.quads.count,6)
        XCTAssertEqual(EditTopology(r.mesh).edges.count,12)
    }

    func testBridgeSeparateBoundaryEdges() throws {
        var m = PrimitiveShape.plane.mesh(size:1,segments:4)
        m.ensureScene("Test")
        let part = m
        m.appendItem(part.objects[0],from:part,offset:SIMD3(0,0,-2))
        m.objects = []
        m.ensureScene("Two patches")
        let t = EditTopology(m)
        let a = t.sides[4], b = t.sides[6]
        let r = try t.bridge(m,selected:[a,b],slot:1)
        XCTAssertEqual(r.mesh.quads.count,3)
        XCTAssertEqual(r.selection.count,1)
        XCTAssertTrue(r.mesh.validScene())
        XCTAssertThrowsError(try t.bridge(m,selected:[a],slot:1))
    }
}

extension SurfaceTests {
    func testInsetDragThenPrecisionWithLiveUndoAndRedo() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.select(0)
        edit.beginSurface(.inset)
        edit.update(0.05)
        edit.update(0.1)
        XCTAssertFalse(doc.canUndo)
        edit.endAdjustment()
        XCTAssertTrue(doc.canUndo)
        XCTAssertEqual(doc.mesh.vertices[0].position.x,-0.4,accuracy:0.0001)
        let sides = doc.materials.last
        edit.step = 0.25
        edit.update(0.2,snap:false)
        edit.endAdjustment()
        XCTAssertEqual(doc.mesh.vertices[0].position.x,-0.3,accuracy:0.0001)
        XCTAssertEqual(doc.mesh.quads.count,10)
        XCTAssertTrue(sides === doc.materials.last)
        edit.surfaceHistory(redo:false)
        XCTAssertEqual(edit.surfaceTool,.inset)
        XCTAssertEqual(edit.value,0.1)
        XCTAssertEqual(edit.step,0.25)
        XCTAssertEqual(doc.mesh.vertices[0].position.x,-0.4,accuracy:0.0001)
        edit.surfaceHistory(redo:false)
        XCTAssertFalse(doc.canUndo)
        XCTAssertEqual(doc.mesh.quads.count,6)
        XCTAssertNil(edit.preview)
        edit.surfaceHistory(redo:true)
        edit.surfaceHistory(redo:true)
        XCTAssertEqual(edit.value,0.2)
        XCTAssertFalse(doc.canRedo)
        edit.finish(true)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.vertices[0].position.x,-0.4,accuracy:0.0001)
        doc.performUndo()
        XCTAssertFalse(doc.canUndo)
    }

    func testNoUndoForCancelledRepeatedOrInvalidSurfaceValues() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.select(0)
        edit.beginSurface(.inset)
        edit.update(0.1)
        edit.endAdjustment()
        edit.update(0.2)
        edit.endAdjustment(cancelled:true)
        XCTAssertEqual(edit.value,0.1)
        edit.update(0.1)
        edit.endAdjustment()
        edit.update(0.6)
        edit.endAdjustment()
        XCTAssertEqual(edit.value,0.1)
        XCTAssertNotNil(edit.issue)
        edit.surfaceHistory(redo:false)
        XCTAssertFalse(doc.canUndo)
        edit.update(0.2)
        edit.endAdjustment()
        XCTAssertFalse(doc.canRedo)
        edit.update(0)
        edit.endAdjustment()
        XCTAssertEqual(doc.mesh.quads.count,6)
        edit.surfaceHistory(redo:false)
        XCTAssertEqual(edit.value,0.2)
    }

    func testCutCountUndoKeepsSourceAndTool() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .edge
        edit.select(0)
        edit.beginSurface(.cut)
        edit.endAdjustment()
        edit.cutCount = 2
        edit.refreshSurface()
        edit.endAdjustment()
        XCTAssertEqual(doc.mesh.quads.count,14)
        edit.surfaceHistory(redo:false)
        XCTAssertEqual(edit.cutCount,1)
        XCTAssertEqual(doc.mesh.quads.count,10)
        edit.surfaceHistory(redo:false)
        edit.finish(true)
        XCTAssertEqual(doc.mesh.quads.count,6)
        XCTAssertFalse(doc.canUndo)
    }

    func testTransformSettingsDoNotConsumeHistoryOrClearRedo() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.start(.move)
        edit.update(0.2)
        edit.endAdjustment()
        edit.step = 0.5
        edit.toggleAxis(1)
        edit.switchSpace()
        doc.performUndo()
        XCTAssertFalse(doc.canUndo)
        edit.step = 0.1
        edit.toggleAxis(2)
        edit.switchSpace()
        XCTAssertTrue(doc.canRedo)
        XCTAssertFalse(doc.canUndo)
    }
}

extension SurfaceTests {
    func testWireRangesDuringZeroDragAfterExtrude() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.select(0)
        edit.beginSurface(.extrude)
        edit.update(0.2)
        edit.endAdjustment()
        edit.update(0)
        XCTAssertEqual(edit.displayTopology.wireRanges.count,(edit.preview ?? doc.mesh).submeshes.count)
        XCTAssertEqual(edit.preview?.quads.count,6)
        edit.endAdjustment(cancelled:true)
        XCTAssertEqual(edit.value,0.2)
        XCTAssertEqual(edit.preview?.quads.count,10)
        edit.update(0.4)
        edit.endAdjustment()
        XCTAssertEqual(doc.mesh.quads.count,10)
        XCTAssertEqual(doc.materials.count,2)
        edit.surfaceHistory(redo:false)
        XCTAssertEqual(doc.mesh.vertices[0].position.z,0.7,accuracy:0.0001)
    }

    func testBevelAndSlideAdjustmentsUseOneStepPerRelease() {
        for tool in [SurfaceTool.bevel,.slide] {
            let doc = PaintDocument()
            let edit = ModelEdit(doc)
            edit.mode = .edge
            edit.select(0)
            edit.beginSurface(tool)
            edit.update(0.05)
            edit.update(0.1)
            edit.endAdjustment()
            XCTAssertTrue(doc.canUndo)
            edit.update(0.15)
            edit.endAdjustment()
            edit.surfaceHistory(redo:false)
            XCTAssertEqual(edit.value,0.1)
            edit.surfaceHistory(redo:false)
            XCTAssertFalse(doc.canUndo)
            XCTAssertEqual(edit.value,0)
            edit.surfaceHistory(redo:true)
            XCTAssertEqual(edit.value,0.1)
        }
    }
}
