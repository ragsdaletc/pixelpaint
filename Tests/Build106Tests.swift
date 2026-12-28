import XCTest
import simd
@testable import PixelPaint

final class Build106Tests: XCTestCase {
    typealias V = SIMD3<Float>

    // MARK: UV objects

    private func twoCubes(shared: Bool = true) -> PaintDocument {
        let doc = PaintDocument()
        var state = SceneState(doc)
        if !shared { state.createMaterial("Other") }
        state.duplicate(0)
        if !shared { state.assign(1, slot: 1); state.active = 0 }
        doc.installScene(state)
        return doc
    }

    func testSelectingAnObjectShowsAllItsUVsWithNoneSelected() {
        let doc = twoCubes()
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.shownObjects, [0])
        uv.show([1])
        XCTAssertEqual(uv.shownObjects, [1])
        XCTAssertTrue(uv.selected.isEmpty)
        let range = doc.mesh.objects[1].indices
        XCTAssertEqual(uv.visibleTriangles.count, range.count/3)
        XCTAssertTrue(uv.visibleTriangles.allSatisfy { range.contains(3*$0) }, "Only this object, even on a shared texture")
        XCTAssertFalse(uv.model.canEdit(0))
        // Every UV is there to pick from.
        uv.tap(range.lowerBound)
        XCTAssertEqual(uv.selected.count, 1)
        uv.selectUVs(1)
        XCTAssertEqual(uv.affected, Set(range))
    }

    func testHierarchyTapsAddRemoveAndUndo() {
        let doc = twoCubes(shared: false)
        let uv = UVEditor(doc)
        uv.tap(0)
        let face = uv.selected
        uv.model.selectionOp = .add
        uv.tapObject(1)
        XCTAssertEqual(uv.shownObjects, [0, 1])
        XCTAssertEqual(uv.selected, face, "Showing more keeps what was selected")
        XCTAssertEqual(uv.chart.material, 1)
        XCTAssertEqual(doc.activeMaterial, 1)
        XCTAssertEqual(uv.visibleTriangles.count, 24)
        uv.model.selectionOp = .subtract
        uv.tapObject(0)
        XCTAssertEqual(uv.shownObjects, [1])
        XCTAssertTrue(uv.selected.isEmpty)
        uv.history(false)
        XCTAssertEqual(uv.shownObjects, [0, 1])
        XCTAssertEqual(uv.selected, face)
        uv.history(true)
        XCTAssertEqual(uv.shownObjects, [1])
        uv.tapObject(1)
        XCTAssertTrue(uv.visibleTriangles.isEmpty)
    }

    func testMovingOneObjectsUVsLeavesTheOtherAlone() {
        let doc = twoCubes()
        let uv = UVEditor(doc)
        let before = doc.mesh.currentUV(0).coordinates
        uv.show([1])
        uv.selectUVs(1)
        uv.transformTool = .move
        uv.transform(by: [0.25, 0])
        uv.commit(uv.uv)
        XCTAssertEqual(doc.mesh.currentUV(0).coordinates, before)
        XCTAssertNotEqual(doc.mesh.currentUV(1).coordinates, before)
        XCTAssertEqual(uv.shownObjects, [1])
        XCTAssertFalse(uv.selected.isEmpty)
    }

    func testSelectionCarriesBetweenViews() {
        let doc = twoCubes()
        let model = ModelEdit(doc)
        model.selectHierarchyItem(1)
        model.saveWorkspace()
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.shownObjects, [1])
        XCTAssertTrue(uv.selected.isEmpty)
        uv.show([0])
        uv.model.saveWorkspace()
        XCTAssertEqual(ModelEdit(doc, restoring: true).selection, [0])
    }

    func testHidingAndRenamingKeepTheUVSelection() {
        let doc = twoCubes()
        let uv = UVEditor(doc)
        uv.tap(0)
        let face = uv.selected
        uv.changeObjects { $0.mesh.objects[0].name = "Box" }
        XCTAssertEqual(uv.selected, face)
        uv.changeObjects { $0.mesh.objects[0].hidden = true }
        XCTAssertTrue(uv.visibleTriangles.isEmpty)
        XCTAssertFalse(uv.canShow(0))
        uv.changeObjects { $0.mesh.objects[0].hidden = false }
        XCTAssertEqual(uv.visibleTriangles.count, 12)
    }

    func testHierarchyOrderSkipsCollapsed() {
        let doc = twoCubes()
        var mesh = doc.mesh
        mesh.objects[0].parent = mesh.objects[1].id
        XCTAssertEqual(mesh.hierarchyOrder(collapsed: []), [1, 0])
        XCTAssertEqual(mesh.hierarchyOrder(collapsed: [mesh.objects[1].id]), [1])
    }

    // MARK: Curves

    private func draft(_ points: [V], smooth: Bool = false, lathe: Bool = false) -> CurveDraft {
        var recipe = CurveSurface(path: CurvePath(smooth: smooth), lathe: lathe, spatial: lathe ? nil : [])
        recipe.path.steps = 6
        var d = CurveDraft(recipe: recipe, index: nil, transform: ObjectTransform(matrix_identity_float3x3, .zero))
        for p in points { d.place(p) }
        return d
    }

    func testTappingTheLineAddsAPointBetween() throws {
        var d = draft([[0,0,0],[10,0,0],[10,10,0]])
        let flat: (V) -> V? = { [$0.x,$0.y,1] }
        let hit = try XCTUnwrap(d.insertion(near: [10,4], tolerance: 1, project: flat))
        XCTAssertEqual(hit.index, 2)
        XCTAssertLessThan(simd_distance(hit.point, [10,4,0]), 0.001)
        XCTAssertNil(d.insertion(near: [4,5], tolerance: 1, project: flat))
        d.recipe.path.handleOverrides = [0,2]
        d.insert(hit.point, at: hit.index)
        XCTAssertEqual(d.points.count, 4)
        XCTAssertEqual(d.points[3], [10,10,0])
        XCTAssertEqual(d.recipe.path.points.count, 4)
        XCTAssertEqual(d.recipe.path.handleOverrides, [0,3], "Each point keeps its own setting")
        d.remove(2)
        XCTAssertEqual(d.points, [[0,0,0],[10,0,0],[10,10,0]])
        XCTAssertEqual(d.recipe.path.handleOverrides, [0,2])
    }

    func testInsertionAllowsForPerspective() throws {
        let d = draft([[-1,0,1],[1,0,3]])
        let hit = try XCTUnwrap(d.insertion(near: [-0.2,0], tolerance: 0.1) { [$0.x/$0.z,$0.y/$0.z,$0.z] })
        XCTAssertEqual(hit.point.x/hit.point.z, -0.2, accuracy: 0.001)
        XCTAssertEqual(hit.point.z, hit.point.x+2, accuracy: 0.001)
    }

    func testOnePointCanBeLinearOnA3DCurve() throws {
        var d = draft([[0,0,0],[1,1,0],[2,0,1],[3,1,0]], smooth: true)
        let curved = try XCTUnwrap(d.line())
        d.recipe.path.toggleHandle(0)
        d.recipe.path.toggleHandle(1)
        let mixed = try XCTUnwrap(d.line())
        XCTAssertLessThan(mixed.points.count, curved.points.count)
        XCTAssertEqual(mixed.segments.filter { $0 == 0 }.count, 1, "Straight between two linear points")
        XCTAssertEqual(mixed.segments.filter { $0 == 2 }.count, 6)
        XCTAssertNoThrow(try d.recipe.mesh())
        d.recipe.path.toggleHandle(0)
        d.recipe.path.toggleHandle(1)
        XCTAssertEqual(d.line()?.points, curved.points)
    }

    func testPointPositionsReadAndWrite() {
        var d = draft([[1,2,3],[4,5,6]])
        XCTAssertEqual(d.position(0), [1,-3,2], "Z is up")
        d.setPosition(0, 1, 5)
        XCTAssertEqual(d.points[0], [1,2,-5])
        d.setPosition(0, 2, 7)
        XCTAssertEqual(d.position(0), [1,5,7])
        XCTAssertEqual(d.points[1], [4,5,6])
        var lathe = draft([[0.5,1,0],[0.75,2,0]], lathe: true)
        XCTAssertEqual(lathe.position(1), [0.75,2])
        lathe.setPosition(1, 0, -3)
        lathe.setPosition(1, 1, 4)
        XCTAssertEqual(lathe.position(1), [0,4])
    }

    // MARK: Gizmo

    /// From every camera angle, touching a control's own drawing picks that kind of control.
    func testEveryControlCanBeGrabbedFromAnyAngle() {
        var checked = 0, wrong = 0
        for yaw in stride(from: Float(0), to: 360, by: 15) {
            for pitch: Float in [-75,-45,-20,5,20,45,75] {
                let a = yaw * .pi/180, b = pitch * .pi/180
                let right = V(cosf(a),0,-sinf(a))
                let up = V(-sinf(a)*sinf(b),cosf(b),-cosf(a)*sinf(b))
                let g = TransformGizmo(center: .zero, right: right, up: up, units: 1)
                for h in g.handles where h.opacity > 0.6 && [.arrow,.scaleDot,.planeScale].contains(h.kind) {
                    checked += 1
                    let hit = g.hit(h.path.last!)
                    if hit?.handle.kind != h.kind || hit?.axis != h.axis { wrong += 1 }
                }
            }
        }
        XCTAssertGreaterThan(checked, 800)
        XCTAssertLessThan(Float(wrong)/Float(checked), 0.08, "\(wrong) of \(checked) gave another control")
    }

    func testHiddenRingHalvesAreNotGrabbed() {
        let tilt = Float.pi/5
        let g = TransformGizmo(center: .zero, right: [1,0,0], up: [0,cosf(tilt),-sinf(tilt)], units: 1)
        for h in g.handles where h.kind == .arc && !h.facing {
            for k in h.front.indices where h.front[k] < 0.05 {
                guard let hit = g.hit((h.path[k]+h.path[k+1])/2), hit.handle.kind == .arc, hit.axis == h.axis else { continue }
                // Only the drawn half, where the two run close together.
                let p = (h.path[k]+h.path[k+1])/2
                let near = h.front.indices.contains { h.front[$0] > 0.4 && simd_distance(h.path[$0],p) < 20 }
                XCTAssertTrue(near)
            }
        }
        XCTAssertTrue(g.surrounds([60,0]))
        XCTAssertFalse(g.surrounds([200,0]))
    }
}
