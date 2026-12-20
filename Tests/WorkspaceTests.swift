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
            XCTAssertEqual(g.handles.filter { $0.kind == .arc }.count,1)
            for h in g.handles where h.kind == .arrow || h.kind == .box {
                let hit = try XCTUnwrap(g.hit(h.path.last!))
                XCTAssertEqual(hit.axis,h.axis)
                XCTAssertEqual(hit.handle.kind,h.kind)
                if h.axis == 1 { XCTAssertLessThan(hit.direction.x,0) }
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
