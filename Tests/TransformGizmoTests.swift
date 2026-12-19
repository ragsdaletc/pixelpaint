import XCTest
import simd
@testable import PixelPaint

final class TransformGizmoTests: XCTestCase {
    func testUnifiedHandles() throws {
        let g = TransformGizmo(center: .zero, right: SIMD3(1,0,0), up: SIMD3(0,1,0), units: 0.01)
        XCTAssertEqual(g.hit(.zero)?.handle.kind, .hub)
        XCTAssertEqual(g.hit(SIMD2(54,0))?.handle.kind, .box)
        XCTAssertEqual(g.hit(SIMD2(29,-29))?.handle.constraint, [0,2])
        XCTAssertEqual(g.hit(SIMD2(132,0))?.handle.kind, .rim)
        XCTAssertEqual(g.hit(SIMD2(57,57))?.handle.kind, .arc)
        let x = try XCTUnwrap(g.hit(SIMD2(104,6)))
        XCTAssertEqual(x.handle.operation, .move)
        XCTAssertEqual(x.axis, 0)
        XCTAssertEqual(x.change(SIMD2(50,20)), 0.5, accuracy: 0.001)
        XCTAssertNil(g.hit(SIMD2(180,0)))
    }

    func testLocalTranslationAndUndo() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.start(.rotate)
        edit.useHandle(.rotate, [2])
        edit.update(90)
        edit.switchSpace()
        edit.useHandle(.move, [0])
        edit.update(1)
        XCTAssertEqual(edit.movement.z, -1, accuracy: 0.001)
        edit.finish(true)
        XCTAssertNotNil(doc.mesh.objects[0].orientation)
        doc.performUndo()
        XCTAssertNil(doc.mesh.objects[0].orientation)
    }

    func testPivotTracksSnappedPreviewAndCancel() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .vertex
        let i = edit.topology.points[0]
        let p = doc.mesh.vertices[i].position
        edit.select(i)
        edit.start(.move)
        XCTAssertEqual(edit.gizmoCenter, p)
        edit.constrainToHandle(2)
        XCTAssertEqual(edit.axes, [2])
        edit.step = 0.25
        edit.update(0.46)
        XCTAssertEqual(edit.gizmoCenter, p + SIMD3(0,0.5,0))
        edit.finish(false)
        XCTAssertEqual(doc.mesh.vertices[i].position, p)
        XCTAssertFalse(doc.canUndo)
    }
}
