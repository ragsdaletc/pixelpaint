import XCTest
import simd
@testable import PixelPaint

final class Build105Tests: XCTestCase {
    private typealias P = SIMD3<Float>
    private let margin = UVPoint(repeating: 0.01)

    private func chart(_ mesh: MeshData) -> UVChart { UVChart(mesh, material: 0, topo: EditTopology(mesh)) }

    private func primitive(_ shape: PrimitiveShape) -> MeshData {
        var mesh = shape.mesh(size: 1, segments: 24)
        mesh.ensureScene("Shape")
        return mesh
    }

    private func waitWhile(_ busy: @escaping () -> Bool) {
        let done = expectation(description: "finished")
        func poll() {
            if busy() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() } } else { done.fulfill() }
        }
        poll()
        wait(for: [done], timeout: 20)
    }

    private func mirrored(_ c: UVChart, _ uv: [UVPoint]) -> Int {
        c.triangles.filter { uvCross(uv[$0 * 3 + 1] - uv[$0 * 3], uv[$0 * 3 + 2] - uv[$0 * 3]) >= 0 }.count
    }

    // MARK: Layouts

    func testSpreadOutProjectionsAreCleanAndNotMirrored() throws {
        let cases: [(UVProjection, MeshData, Int)] = [
            (.cube, PaintDocument().mesh, 6), (.cylinder, primitive(.cylinder), 3), (.sphere, primitive(.sphere), 1),
        ]
        for (method, mesh, islands) in cases {
            let c = chart(mesh), name = method.rawValue
            let shape = c.fitted(method, rotation: UVProjectionShape.rotation(method, axis: 2), faces: [], margin: margin)
            let made = try c.projected(shape, faces: [], laidOut: true, margin: margin)
            XCTAssertTrue(c.corners.allSatisfy { made.values[$0].min() >= 0 && made.values[$0].max() <= 1 }, name)
            XCTAssertEqual(mirrored(c, made.values), 0, name)
            XCTAssertTrue(c.overlaps(made.values).isEmpty, name)
            let after = try c.updating(made.values, seams: made.seams, pins: [])
            XCTAssertEqual(chart(after).groups.count, islands, name)
            // Every edge the result is cut along is marked, so Unwrap can use the same cuts.
            let flat = UVChart(after, material: 0, topo: EditTopology(after), respectUV: false)
            XCTAssertEqual(flat.groups.count, islands, name)
        }
    }

    func testCylinderSeamRunsDownTheBack() throws {
        let c = chart(primitive(.cylinder))
        let shape = c.fitted(.cylinder, rotation: UVProjectionShape.rotation(.cylinder, axis: 2), faces: [], margin: margin)
        let seams = try c.projected(shape, faces: [], laidOut: false, margin: margin).seams
        let upright = seams.filter {
            let e = c.topo.edges[$0]
            return abs(c.mesh.vertices[Int(e.x)].position.y - c.mesh.vertices[Int(e.y)].position.y) > 0.1
        }
        XCTAssertEqual(upright.count, 1)
        let edge = try XCTUnwrap(upright.first.map { c.topo.edges[$0] })
        XCTAssertEqual(c.mesh.vertices[Int(edge.x)].position.z, shape.center.z - shape.size.z / 2, accuracy: 0.001)
    }

    func testProjectingSelectedFacesLeavesTheRest() throws {
        let c = chart(PaintDocument().mesh)
        let face = c.topo.faceID[c.triangles[0]]
        let way = try XCTUnwrap(c.direction(of: [face]))
        let shape = c.fitted(.flat, rotation: UVProjectionShape.facing(way), faces: [face], margin: .zero)
        let made = try c.projected(shape, faces: [face], laidOut: false, margin: .zero)
        for i in c.corners {
            if c.topo.faceID[i / 3] != face { XCTAssertEqual(made.values[i], c.coordinates[i]); continue }
            // A square face fills the sheet corner to corner.
            for k in 0..<2 { XCTAssertEqual(abs(made.values[i][k] - 0.5), 0.5, accuracy: 0.0001) }
        }
        XCTAssertEqual(made.seams.count, 4)
    }

    // MARK: Adjusting

    func testMovingAndScalingAFlatProjection() throws {
        let c = chart(PaintDocument().mesh)
        let shape = c.fitted(.flat, rotation: UVProjectionShape.rotation(.flat, axis: 1), faces: [], margin: .zero)
        func uv(_ s: UVProjectionShape) throws -> [UVPoint] {
            try c.projected(s, faces: [], laidOut: false, margin: .zero).values
        }
        let start = try uv(shape)
        var moved = shape, wide = shape
        moved.center.x += shape.size.x / 4
        wide.size.x *= 2
        let shifted = try uv(moved), halved = try uv(wide)
        for i in c.corners {
            XCTAssertEqual(shifted[i].x, start[i].x - 0.25, accuracy: 0.0001)
            XCTAssertEqual(shifted[i].y, start[i].y, accuracy: 0.0001)
            XCTAssertEqual(halved[i].x - 0.5, (start[i].x - 0.5) / 2, accuracy: 0.0001)
        }
    }

    func testHandlesMoveTurnAndScale() throws {
        let shape = UVProjectionShape(method: .cube)
        let right = P(1, 0, 0), up = P(0, 1, 0)
        let gizmo = TransformGizmo(center: SIMD2(200, 200), right: right, up: up, units: 0.01, frame: shape.rotation)
        func drag(_ kind: TransformGizmo.Kind, _ axis: Int, _ delta: SIMD2<Float>) throws -> UVProjectionShape {
            let handle = try XCTUnwrap(gizmo.handles.first { $0.kind == kind && $0.axis == axis })
            let spot = kind == .arc ? handle.path[6] : handle.path.last!
            let hit = try XCTUnwrap(gizmo.hit(spot))
            XCTAssertEqual(hit.handle.kind, kind)
            return shape.dragged(hit, delta, right: right, up: up, units: 0.01)
        }
        let moved = try drag(.arrow, 0, SIMD2(20, 0))
        XCTAssertEqual(moved.center.x, 0.2, accuracy: 0.001)
        XCTAssertEqual(moved.size, shape.size)
        let taller = try drag(.scaleDot, 2, SIMD2(0, -50))
        XCTAssertEqual(taller.size.y, 1.5, accuracy: 0.001)
        XCTAssertEqual(taller.size.x, 1)
        let turned = try drag(.arc, 1, SIMD2(15, 15))
        XCTAssertNotEqual(turned.rotation, shape.rotation)
        XCTAssertEqual(turned.center, shape.center)
    }

    func testAnglesRoundTrip() {
        let q = ObjectDetails.rotation(degrees: P(20, -35, 110))
        let back = ObjectDetails.degrees(q)
        for k in 0..<3 { XCTAssertEqual(back[k], [20, -35, 110][k], accuracy: 0.01) }
        for method in UVProjection.shapes {
            for axis in 0..<3 {
                let turn = UVProjectionShape.rotation(method, axis: axis)
                let way = turn.act(method == .flat ? P(0, 0, 1) : P(0, 1, 0))
                let expected = method == .flat && axis == 1 ? -TransformGizmo.axes[1] : TransformGizmo.axes[axis]
                XCTAssertLessThan(simd_distance(way, expected), 0.001, "\(method) \(axis)")
            }
        }
    }

    // MARK: Session

    func testProjectionPreviewsThenAppliesAsOneStep() throws {
        let doc = PaintDocument()
        let edit = UVEditor(doc)
        let before = doc.mesh.vertices.map(\.uv)
        edit.project(.cylinder)
        waitWhile { edit.projecting }
        XCTAssertNotNil(edit.projection)
        XCTAssertNotNil(edit.liveCorners)
        XCTAssertNotEqual(edit.uv, edit.chart.coordinates)
        XCTAssertEqual(doc.mesh.vertices.map(\.uv), before)

        edit.cancelProjection()
        XCTAssertNil(edit.liveCorners)
        XCTAssertEqual(edit.uv, edit.chart.coordinates)
        XCTAssertFalse(doc.canUndo)

        edit.project(.cube)
        edit.projection?.rotation = simd_quatf(angle: 0.3, axis: P(0, 1, 0))
        edit.applyProjection()
        waitWhile { edit.processing || edit.projecting }
        XCTAssertNil(doc.errorMessage)
        XCTAssertNil(edit.projection)
        XCTAssertNotEqual(doc.mesh.vertices.map(\.uv), before)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.vertices.map(\.uv), before)
        XCTAssertFalse(doc.canUndo)
    }

    // MARK: Unwrap

    /// Seams that leave the faces joined in one piece without closing a loop.
    private func treeSeams(_ c: UVChart) -> Set<Int> {
        var joined = UVGroups(c.topo.faceID.count), cuts = Set<Int>()
        for (e, list) in c.pairs.enumerated() where list.count == 2 {
            let a = c.topo.faceID[list[0] / 3], b = c.topo.faceID[list[1] / 3]
            if joined.find(a) == joined.find(b) { cuts.insert(e) } else { joined.join(a, b) }
        }
        return cuts
    }

    func testUnwrapIsUprightAndNotMirrored() throws {
        let base = chart(PaintDocument().mesh)
        for (seams, islands) in [(Set(base.topo.edges.indices), 6), (treeSeams(base), 1)] {
            let c = chart(try base.updating(nil, seams: seams, pins: []))
            let uv = try c.unwrapped(pins: [])
            XCTAssertEqual(mirrored(c, uv), 0, "\(islands) islands")
            for i in c.corners where c.topo.sides[i] >= 0 {
                let d = simd_abs(uv[EditTopology.next(i)] - uv[i])
                XCTAssertLessThan(min(d.x, d.y), 0.002, "\(islands) islands")
            }
        }
    }

    func testUnwrapFollowsPinnedCornersEvenWhenMirrored() throws {
        let base = chart(PaintDocument().mesh)
        let c = chart(try base.updating(nil, seams: Set(base.topo.edges.indices), pins: []))
        let face = c.topo.faceID[c.triangles[0]]
        let own = c.corners.filter { c.topo.faceID[$0 / 3] == face }
        for flip in [false, true] {
            var uv = c.coordinates
            if flip { for i in own { uv[i].x = 1 - uv[i].x } }
            let held = chart(try c.updating(uv, seams: c.markedEdges, pins: Set(own)))
            let result = try held.unwrapped(pins: held.pinned)
            for i in own { XCTAssertLessThan(simd_distance(result[i], held.coordinates[i]), 0.0001) }
        }
    }
}
