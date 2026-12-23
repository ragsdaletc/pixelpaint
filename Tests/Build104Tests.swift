import XCTest
import simd
@testable import PixelPaint

final class Build104Tests: XCTestCase {
    // MARK: Number fields

    func testTypedValuesReachTheLimitNotTheRange() throws {
        let tiling = try XCTUnwrap(NodeKind.image.spec.params.first { $0.name == "tileU" })
        XCTAssertEqual(tiling.range, 0.01...64)
        XCTAssertEqual(NumberField.commit("500", range: tiling.limits ?? tiling.range, clamp: true, integer: false), 500)
        let blur = try XCTUnwrap(NodeKind.blur.spec.params.first)
        XCTAssertEqual(blur.range, 1...64)
        // Real fractions keep their range.
        let opacity = try XCTUnwrap(NodeKind.materialFill.spec.params.first { $0.name == "opacity" })
        XCTAssertNil(opacity.limits)
        XCTAssertTrue(opacity.clamp)
    }

    func testObjectSizeDragsInCentimeters() {
        let range: ClosedRange<Float> = 0.001...10000
        XCTAssertEqual(NumberField.scrubbed(1, travel: 1, range: range, integer: false), 1.01, accuracy: 0.001)
        XCTAssertEqual(NumberField.scrubbed(1, travel: 100, range: range, integer: false), 2.718, accuracy: 0.01)
        XCTAssertEqual(NumberField.scrubbed(0.05, travel: -10, range: range, integer: false), 0.0452, accuracy: 0.0001)
        // UV position: an enormous range that includes zero.
        XCTAssertEqual(NumberField.scrubbed(0, travel: 10, range: -10000...10000, integer: false), 0.1, accuracy: 0.001)
    }

    func testSlowDragsAreFiner() {
        func travel(_ seconds: Double) -> Float {
            let start = Date(timeIntervalSince1970: 0)
            var drag = NumberField.Scrub(start: 0, x: 0, time: start)
            for i in 1...10 { drag.move(to: CGFloat(i * 5), at: start.addingTimeInterval(seconds * Double(i) / 10)) }
            return drag.travel
        }
        XCTAssertEqual(travel(0.1), 50, accuracy: 0.01)
        XCTAssertEqual(travel(5), 10, accuracy: 0.01)
    }

    func testSmallValuesStayReadable() {
        XCTAssertEqual(NumberField.display(1.5, integer: false), "1.50")
        XCTAssertEqual(NumberField.display(0.025, integer: false), "0.025")
        XCTAssertEqual(NumberField.display(0, integer: false), "0.00")
    }

    // MARK: Bevel

    private func cylinder(caps: Bool, segments: Int = 12) -> MeshData {
        var options = ShapeOptions()
        options.caps = caps
        var mesh = PrimitiveShape.cylinder.mesh(size: 1, segments: segments, options: options)
        mesh.ensureScene("Cylinder")
        return mesh
    }

    private func upright(_ mesh: MeshData, _ t: EditTopology) -> Set<Int> {
        Set(t.edges.indices.filter {
            let e = t.edges[$0]
            let d = mesh.vertices[Int(e.x)].position - mesh.vertices[Int(e.y)].position
            return abs(d.y) > 0.9
        })
    }

    func testBevelLongEdgesOfOpenCylinder() throws {
        let mesh = cylinder(caps: false)
        let t = EditTopology(mesh)
        let long = upright(mesh, t)
        XCTAssertEqual(long.count, 12)
        for picked in [long, Set(long.prefix(1))] {
            for steps in [1, 3] {
                let result = try t.bevel(mesh, selected: picked, width: 0.03, segments: steps, profile: 0.42, slot: 0)
                XCTAssertTrue(result.mesh.validScene())
                let sides = EditTopology(result.mesh).sideMap()
                XCTAssertTrue(sides.allSatisfy { $0.count == 1 || $0.count == 2 })
                // Each end of a beveled edge adds its steps to the rim and nothing covers the opening.
                XCTAssertEqual(sides.filter { $0.count == 1 }.count, 2 * (12 + picked.count * steps))
                XCTAssertEqual(result.selection.count, picked.count * steps)
            }
        }
    }

    func testBevelSkipsRimEdges() throws {
        let mesh = cylinder(caps: false)
        let t = EditTopology(mesh)
        let long = upright(mesh, t)
        let all = Set(t.edges.indices)
        let a = try t.bevel(mesh, selected: all, width: 0.03, segments: 2, profile: 0.42, slot: 0)
        let b = try t.bevel(mesh, selected: long, width: 0.03, segments: 2, profile: 0.42, slot: 0)
        XCTAssertEqual(a.mesh.indices.count, b.mesh.indices.count)
        XCTAssertThrowsError(try t.bevel(mesh, selected: all.subtracting(long), width: 0.03, segments: 1, profile: 0.42, slot: 0))
    }

    /// Edges that meet on the border of a flat sheet leave a corner that has to be filled.
    func testBevelMeetingAtABorderLeavesNoHole() throws {
        var options = ShapeOptions()
        options.divisions = 2
        var mesh = PrimitiveShape.plane.mesh(size: 2, segments: 4, options: options)
        mesh.ensureScene("Plane")
        let t = EditTopology(mesh)
        let map = t.sideMap()
        let inner = Set(t.edges.indices.filter { map[$0].count == 2 })
        func area(_ m: MeshData) -> Float {
            stride(from: 0, to: m.indices.count, by: 3).reduce(0) { sum, i in
                let p = (0..<3).map { m.vertices[Int(m.indices[i + $0])].position }
                return sum + simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
            }
        }
        for picked in [inner, Set(inner.prefix(1))] {
            let result = try t.bevel(mesh, selected: picked, width: 0.1, segments: 1, profile: 0.42, slot: 0)
            XCTAssertEqual(area(result.mesh), area(mesh), accuracy: 0.001)
        }
    }

    // MARK: Smart unwrap

    private func check(_ mesh: MeshData, _ name: String, angle: Float = 66, islands: ClosedRange<Int>) throws {
        let chart = UVChart(mesh, material: 0, topo: EditTopology(mesh))
        let made = try chart.smartUnwrapped([], angle: angle, keepSeams: false, margin: UVPoint(repeating: 0.01))
        XCTAssertTrue(chart.corners.allSatisfy { made.values[$0].x >= 0 && made.values[$0].y >= 0
            && made.values[$0].x <= 1 && made.values[$0].y <= 1 }, name)
        XCTAssertTrue(chart.overlaps(made.values).isEmpty, "\(name) overlaps")
        for t in chart.triangles {
            let a = made.values[t * 3]
            // Same handedness as the automatic UVs, so pictures aren't mirrored.
            XCTAssertLessThan(uvCross(made.values[t * 3 + 1] - a, made.values[t * 3 + 2] - a), 0, "\(name) mirrored")
        }
        let after = try chart.updating(made.values, seams: made.seams, pins: [])
        let count = UVChart(after, material: 0, topo: EditTopology(after)).groups.count
        XCTAssertTrue(islands.contains(count), "\(name): \(count) islands")
    }

    func testSmartUnwrapShapes() throws {
        try check(PaintDocument().mesh, "cube", islands: 6...6)
        try check(cylinder(caps: true, segments: 32), "cylinder", islands: 4...6)
        try check(cylinder(caps: false, segments: 32), "tube", islands: 2...4)
        for shape in [PrimitiveShape.sphere, .torus, .cone] {
            var mesh = shape.mesh(size: 1, segments: 24)
            mesh.ensureScene("Shape")
            try check(mesh, shape.rawValue, islands: 2...40)
        }
    }

    func testSmartUnwrapKeepsCubeFacesSquareToTheSheet() throws {
        let mesh = PaintDocument().mesh
        let chart = UVChart(mesh, material: 0, topo: EditTopology(mesh))
        let uv = try chart.smartUnwrapped([], angle: 66, keepSeams: false, margin: UVPoint(repeating: 0.01)).values
        for i in chart.corners where chart.topo.sides[i] >= 0 {
            let d = simd_abs(uv[EditTopology.next(i)] - uv[i])
            XCTAssertLessThan(min(d.x, d.y), 0.0005)
        }
    }

    func testSmartUnwrapIsOneUndoStepAndReplacesItsSeams() throws {
        let doc = PaintDocument()
        let edit = UVEditor(doc)
        let before = doc.mesh.vertices.map(\.uv)
        func run() {
            edit.smartUnwrap()
            let done = expectation(description: "unwrapped")
            func poll() {
                if edit.processing { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() } } else { done.fulfill() }
            }
            poll()
            wait(for: [done], timeout: 10)
        }
        run()
        XCTAssertNil(doc.errorMessage)
        XCTAssertEqual(edit.chart.markedEdges.count, 12)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.vertices.map(\.uv), before)
        XCTAssertFalse(doc.canUndo)
    }

    func testSmartUnwrapOfSelectedFacesLeavesTheRest() throws {
        let mesh = PaintDocument().mesh
        let chart = UVChart(mesh, material: 0, topo: EditTopology(mesh))
        let face = chart.topo.faceID[chart.triangles[0]]
        let made = try chart.smartUnwrapped([face], angle: 66, keepSeams: false, margin: UVPoint(repeating: 0.01))
        for i in chart.corners where chart.topo.faceID[i / 3] != face { XCTAssertEqual(made.values[i], chart.coordinates[i]) }
        XCTAssertEqual(made.seams.count, 4)
    }

    func testSmartUnwrapAngleChangesDoNotPileUpSeams() throws {
        let mesh = cylinder(caps: true, segments: 32)
        let chart = UVChart(mesh, material: 0, topo: EditTopology(mesh))
        let margin = UVPoint(repeating: 0.01)
        let fine = try chart.smartUnwrapped([], angle: 20, keepSeams: false, margin: margin)
        let direct = try chart.smartUnwrapped([], angle: 66, keepSeams: false, margin: margin)
        let marked = try chart.updating(fine.values, seams: fine.seams, pins: [])
        let again = UVChart(marked, material: 0, topo: EditTopology(marked))
        XCTAssertEqual(try again.smartUnwrapped([], angle: 66, keepSeams: false, margin: margin).seams.count, direct.seams.count)
        XCTAssertGreaterThanOrEqual(try again.smartUnwrapped([], angle: 66, keepSeams: true, margin: margin).seams.count, fine.seams.count)
    }
}
