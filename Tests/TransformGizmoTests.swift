import XCTest
import simd
@testable import PixelPaint

final class TransformGizmoTests: XCTestCase {
    private func front(_ op: MeshAction, axes: Set<Int> = [0,1,2]) -> TransformGizmo {
        TransformGizmo(center: .zero, operation: op, enabled: axes,
                       right: SIMD3(1,0,0), up: SIMD3(0,1,0), units: 0.01)
    }

    func testHitAndDisabledAxes() throws {
        let g = front(.move)
        XCTAssertNil(g.hit(.zero))
        XCTAssertEqual(g.handles.map { $0.axis }, [0,2])
        let x = try XCTUnwrap(g.hit(SIMD2(90,6)))
        XCTAssertEqual(x.axis, 0)
        XCTAssertEqual(x.change(SIMD2(50,20)), 0.5, accuracy: 0.001)
        XCTAssertNil(front(.move, axes: [2]).hit(SIMD2(90,6)))
        let z = try XCTUnwrap(front(.scale).hit(SIMD2(0,-100)))
        XCTAssertEqual(z.axis, 2)
        XCTAssertEqual(z.change(SIMD2(20,-50)), 0.5, accuracy: 0.001)
    }

    func testPlaneRingPreservesConstraint() throws {
        let g = front(.rotate, axes: [0,2])
        XCTAssertEqual(g.handles.count, 1)
        let h = try XCTUnwrap(g.hit(SIMD2(82,0)))
        XCTAssertEqual(h.axis, 1)
        let edit = ModelEdit(PaintDocument())
        edit.select(0)
        edit.start(.rotate)
        edit.toggleAxis(1)
        edit.constrainToHandle(h.axis)
        XCTAssertEqual(edit.axes, [0,2])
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
