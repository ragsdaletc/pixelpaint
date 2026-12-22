import XCTest
import simd
@testable import PixelPaint

final class WorkspaceTests: XCTestCase {
    func testNewProjectRoundTrip() throws {
        let doc = PaintDocument()
        doc.newModelProject()
        XCTAssertTrue(doc.mesh.objects.isEmpty)
        XCTAssertFalse(doc.canUndo)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertTrue(saved.mesh.vertices.isEmpty)
        let edit = ModelEdit(doc)
        XCTAssertTrue(edit.showGrid)
        edit.addPrimitive(.plane,size:2,segments:4)
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertEqual(doc.mesh.bounds().min.x,-doc.mesh.bounds().max.x,accuracy:0.001)
        doc.performUndo()
        XCTAssertTrue(doc.mesh.indices.isEmpty)
        doc.performRedo()
        XCTAssertTrue(doc.mesh.validScene())
    }
}

extension WorkspaceTests {
    func testAxisViewHandlesStaySeparated() throws {
        for angle: Float in [-0.02,0,0.02] {
            let g = TransformGizmo(center:.zero,right:[cos(angle),0,sin(angle)],up:[0,1,0],units:1)
            XCTAssertEqual(g.handles.filter { $0.kind == .arc }.count,3)
            for h in g.handles where h.kind == .arrow || h.kind == .scaleDot {
                let hit = try XCTUnwrap(g.hit(h.path.last!))
                XCTAssertEqual(hit.axis,h.axis)
                XCTAssertEqual(hit.handle.kind,h.kind)
                if h.axis == 1 { XCTAssertGreaterThan(hit.direction.x,0) }
            }
        }
    }
}

extension WorkspaceTests {
    func testUVLivePreview() throws {
        let doc = PaintDocument()
        let e = UVEditor(doc)
        e.tap(0)
        let old = e.uv
        e.transformTool = .move
        e.transform(by:[0.25,0])
        let live = try XCTUnwrap(e.liveCorners)
        XCTAssertEqual(live.contents().assumingMemoryBound(to:Vertex.self)[0].uv.x,old[0].x+0.25)
        XCTAssertFalse(doc.canUndo)
        e.cancelPreview()
        XCTAssertNil(e.liveCorners)
        XCTAssertEqual(e.uv,old)
    }
}

extension WorkspaceTests {
    func testSpatialEditingAndConversion() throws {
        let doc = PaintDocument()
        doc.newModelProject()
        let edit = ModelEdit(doc)
        edit.beginCurve()
        edit.drawing?.place([0,0,0])
        edit.drawing?.place([1,0,0])
        edit.drawing?.place([1,0,1])
        XCTAssertNotNil(edit.curvePreview)
        edit.endCurve(save:true)
        XCTAssertEqual(edit.selectedCurve,0)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.objects.first?.curveRecipe?.spatial?.last,[1,0,1])
        edit.beginCurve(index:0)
        edit.drawing?.place([1,1,1],at:2)
        edit.endCurve(save:true)
        XCTAssertEqual(doc.mesh.objects.count,1)
        XCTAssertTrue(doc.mesh.validQuads())
        edit.convertCurve()
        XCTAssertNil(doc.mesh.objects.first?.liveCurve)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects.first?.liveCurve,true)
    }

    func testEditableLathe() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.beginCurve(lathe:true)
        e.drawing?.place([0.3,-0.5,0])
        e.drawing?.place([0.5,0.5,0])
        e.endCurve(save:true)
        XCTAssertEqual(e.selectedCurve,1)
        XCTAssertTrue(doc.mesh.validScene())
    }
}

extension WorkspaceTests {
    func testSpatialArrayPath() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        var m = MeshModifier(kind:.array)
        m.arrayPath = CurvePath(points:[[0,0],[1,0]],smooth:false)
        m.usePath = true
        e.changeModifiers(0) { $0.append(m) }
        e.beginArrayPath(0,m)
        e.drawing?.place([0,0,3],at:1)
        e.endCurve(save:true)
        XCTAssertEqual(doc.mesh.objects.count,1)
        XCTAssertEqual(doc.paintMesh.bounds().max.z,3.5,accuracy:0.001)
        doc.performUndo()
        XCTAssertNil(doc.mesh.objects[0].modifiers?[0].arrayControls)
    }
}
