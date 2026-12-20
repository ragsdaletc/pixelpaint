import XCTest
import simd
@testable import PixelPaint

final class TransformGizmoTests: XCTestCase {
    func testUnifiedHandles() throws {
        let g = TransformGizmo(center: .zero, right: SIMD3(1,0,0), up: SIMD3(0,1,0), units: 0.01)
        XCTAssertEqual(g.hit(.zero)?.handle.kind, .hub)
        XCTAssertEqual(g.hit(SIMD2(84,0))?.handle.kind, .scaleDot)
        XCTAssertEqual(g.hit(SIMD2(23,-23))?.handle.constraint, [0,2])
        XCTAssertEqual(g.hit(SIMD2(-70,0))?.handle.kind, .rim)
        XCTAssertEqual(g.hit(SIMD2(37,37))?.handle.kind, .arc)
        let x = try XCTUnwrap(g.hit(SIMD2(62,6)))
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

extension TransformGizmoTests {
    func testCompactZView() throws {
        let g = TransformGizmo(center:.zero,right:[1,0,0],up:[0,0,-1],units:0.02)
        XCTAssertEqual(g.hit([62,0])?.handle.constraint,[0])
        XCTAssertEqual(g.hit([0,-62])?.handle.constraint,[1])
        XCTAssertEqual(g.hit([59,-59])?.handle.constraint,[2])
        XCTAssertEqual(g.hit([59,-59])?.handle.operation,.move)
        XCTAssertEqual(g.hit([23,-23])?.handle.constraint,[0,1])
        XCTAssertEqual(g.hit([23,-23])?.handle.kind,.plane)
        XCTAssertEqual(g.hit([0,-84])?.handle.operation,.scale)
        XCTAssertEqual(g.hit([84,0])?.handle.operation,.scale)
        XCTAssertEqual(g.hit([0,29])?.handle.constraint,[0])
        XCTAssertEqual(g.hit([-28,0])?.handle.constraint,[1])
        XCTAssertEqual(g.hit([-37,-37])?.handle.constraint,[2])
        XCTAssertEqual(g.hit([-37,-37])?.handle.operation,.rotate)
        XCTAssertEqual(g.hit([-70,0])?.handle.kind,.rim)
        XCTAssertNil(g.hit([100,0]))
        XCTAssertTrue(g.handles.flatMap { $0.path }.allSatisfy { simd_length($0)<85 })
    }

    func testDepthScaleAndCurvePointHandles() throws {
        for axis in 0..<3 {
            let right = TransformGizmo.axes[(axis+1)%3]
            let up = TransformGizmo.axes[(axis+2)%3]
            for sign: Float in [-1,1] {
                let g = TransformGizmo(center:.zero,right:right,up:up*sign,units:1,scaling:true)
                let point = TransformGizmo(center:.zero,right:right,up:up*sign,units:1,moveOnly:true)
                XCTAssertEqual(point.handles.count,3)
                XCTAssertTrue(point.handles.allSatisfy { $0.kind == .arrow })
                for h in g.handles where h.kind == .arrow || h.kind == .scaleDot {
                    let hit = try XCTUnwrap(g.hit(h.path.last!))
                    XCTAssertEqual(hit.handle.kind,h.kind)
                    XCTAssertEqual(hit.axis,h.axis)
                }
            }
        }
    }
}
