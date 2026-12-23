import XCTest
import simd
@testable import PixelPaint

/// A spot measured on the original, smaller gizmo.
private func sized(_ p: SIMD2<Float>) -> SIMD2<Float> { p*TransformGizmo.size }

final class TransformGizmoTests: XCTestCase {
    func testUnifiedHandles() throws {
        let g = TransformGizmo(center: .zero, right: SIMD3(1,0,0), up: SIMD3(0,1,0), units: 0.01)
        XCTAssertEqual(g.hit(.zero)?.handle.kind, .hub)
        XCTAssertEqual(g.hit(sized(SIMD2(84,0)))?.handle.kind, .scaleDot)
        XCTAssertEqual(g.hit(sized(SIMD2(23,-23)))?.handle.constraint, [0,2])
        XCTAssertEqual(g.hit(sized(SIMD2(-70,0)))?.handle.kind, .rim)
        XCTAssertEqual(g.hit(sized(SIMD2(37,37)))?.handle.kind, .arc)
        let x = try XCTUnwrap(g.hit(sized(SIMD2(62,6))))
        XCTAssertEqual(x.handle.operation, .move)
        XCTAssertEqual(x.axis, 0)
        XCTAssertEqual(x.change(SIMD2(50,20)), 0.5, accuracy: 0.001)
        XCTAssertNil(g.hit(sized(SIMD2(180,0))))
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
        XCTAssertEqual(g.hit(sized([62,0]))?.handle.constraint,[0])
        XCTAssertEqual(g.hit(sized([0,-62]))?.handle.constraint,[1])
        XCTAssertEqual(g.hit(sized([59,-59]))?.handle.constraint,[0,1])
        XCTAssertEqual(g.hit(sized([59,-59]))?.handle.operation,.scale)
        XCTAssertEqual(g.hit(sized([23,-23]))?.handle.constraint,[0,1])
        XCTAssertEqual(g.hit(sized([23,-23]))?.handle.kind,.plane)
        XCTAssertEqual(g.hit(sized([0,-84]))?.handle.operation,.scale)
        XCTAssertEqual(g.hit(sized([84,0]))?.handle.operation,.scale)
        XCTAssertEqual(g.hit(sized([0,29]))?.handle.constraint,[0])
        XCTAssertEqual(g.hit(sized([-28,0]))?.handle.constraint,[1])
        XCTAssertEqual(g.hit(sized([-37,-37]))?.handle.constraint,[2])
        XCTAssertEqual(g.hit(sized([-37,-37]))?.handle.operation,.rotate)
        XCTAssertEqual(g.hit(sized([-70,0]))?.handle.kind,.rim)
        XCTAssertNil(g.hit(sized([100,0])))
        XCTAssertTrue(g.handles.flatMap { $0.path }.allSatisfy { simd_length($0)<85*TransformGizmo.size })
    }

    func testHiddenDepthAndCurvePointHandles() throws {
        for axis in 0..<3 {
            let right = TransformGizmo.axes[(axis+1)%3]
            let up = TransformGizmo.axes[(axis+2)%3]
            for sign: Float in [-1,1] {
                let g = TransformGizmo(center:.zero,right:right,up:up*sign,units:1)
                let point = TransformGizmo(center:.zero,right:right,up:up*sign,units:1,moveOnly:true)
                XCTAssertEqual(point.handles.count,2)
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

extension TransformGizmoTests {
    func testReferenceControlsAcrossAllPoles() throws {
        for axis in 0..<3 {
            for sign: Float in [-1,1] {
                let right = TransformGizmo.axes[(axis+1)%3]
                let up = TransformGizmo.axes[(axis+2)%3] * sign
                let g = TransformGizmo(center:.zero,right:right,up:up,units:0.01)
                let plane = Set([0,1,2]).subtracting([axis])
                XCTAssertFalse(g.handles.contains { $0.axis == axis && ($0.kind == .arrow || $0.kind == .scaleDot) })
                let scale = try XCTUnwrap(g.hit(sized([58,-58*sign])))
                XCTAssertEqual(scale.handle.kind,.planeScale)
                XCTAssertEqual(scale.handle.constraint,plane)
                XCTAssertEqual(scale.handle.operation,.scale)
                XCTAssertGreaterThan(scale.change([10,-10*sign]),0)
                let hub = try XCTUnwrap(g.hit(.zero))
                XCTAssertEqual(hub.handle.operation,.move)
                let offset = hub.displacement([20,-10],right:right,up:up,
                    frame:simd_quatf(real:1,imag:.zero),units:0.01)
                XCTAssertLessThan(simd_distance(offset,right*0.2 + up*0.1),0.00001)
                let rim = try XCTUnwrap(g.hit(sized([-70,0])))
                XCTAssertEqual(rim.handle.operation,.scale)
                XCTAssertEqual(rim.handle.constraint,[0,1,2])
                XCTAssertEqual(rim.change([-25,0]),0.25,accuracy:0.0001)
                XCTAssertEqual(rim.change([0,25]),0,accuracy:0.0001)
            }
        }
    }

    func testContinuousProjectionAndFade() throws {
        var previous: TransformGizmo?
        for i in -60...60 {
            let angle = Float(i)*0.01
            let g = TransformGizmo(center:.zero,right:[cosf(angle),0,sinf(angle)],up:[0,1,0],units:1)
            let arrow = g.handles.first { $0.kind == .arrow && $0.axis == 1 }
            if let arrow {
                XCTAssertEqual(arrow.path.first,.zero)
                XCTAssertEqual(arrow.path.last!.x,-70*TransformGizmo.size*sinf(angle),accuracy:0.0001)
                let dot = try XCTUnwrap(g.handles.first { $0.kind == .scaleDot && $0.axis == 1 })
                XCTAssertEqual(arrow.opacity,dot.opacity)
                if arrow.opacity < 0.2 { XCTAssertNotEqual(g.hit(arrow.path.last!)?.handle.kind,.arrow) }
            }
            if let previous {
                let before = previous.handles.first { $0.kind == .arrow && $0.axis == 1 }?.opacity ?? 0
                let after = arrow?.opacity ?? 0
                XCTAssertLessThan(abs(after-before),0.04)
                if i <= 0 { XCTAssertLessThanOrEqual(after,before) }
                else { XCTAssertGreaterThanOrEqual(after,before) }
                for ring in g.handles where ring.kind == .arc {
                    let prior = try XCTUnwrap(previous.handles.first { $0.kind == .arc && $0.axis == ring.axis })
                    XCTAssertEqual(ring.path.count,prior.path.count)
                    for (a,b) in zip(ring.path,prior.path) {
                        XCTAssertLessThan(simd_distance(a,b),0.53*TransformGizmo.size)
                    }
                }
            }
            previous = g
        }
    }

    func testLocalPlaneScaleLeavesThirdAxisAlone() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.start(.rotate)
        edit.useHandle(.rotate,[2])
        edit.update(30)
        edit.switchSpace()
        let g = TransformGizmo(center:.zero,right:edit.frame.act(TransformGizmo.axes[0]),
                               up:edit.frame.act(TransformGizmo.axes[1]),units:1,frame:edit.frame)
        let handle = try XCTUnwrap(g.hit(sized([58,-58]))?.handle)
        edit.useHandle(handle.operation,handle.constraint)
        edit.update(2)
        edit.finish(true)
        let scale = edit.objectDetails(0).scale
        XCTAssertLessThan(simd_distance(scale,[2,2,1]),0.0001)
        doc.performUndo()
        XCTAssertEqual(edit.objectDetails(0).scale,[1,1,1])
    }
}
