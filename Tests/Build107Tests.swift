import XCTest
import simd
@testable import PixelPaint

final class Build107Tests: XCTestCase {
    typealias V = SIMD3<Float>

    /// Two cubes with the same UVs, `gap` apart.
    private func twoCubes(shared: Bool = true, gap: Float = 0) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        var state = SceneState(doc)
        if !shared { state.createMaterial("Other") }
        state.duplicate(0)
        if !shared { state.assign(1, slot: 1); state.active = 0 }
        for i in state.mesh.objects[1].vertices { state.mesh.vertices[i].position.x += gap }
        doc.installScene(state)
        return doc
    }

    private func paintView(_ doc: PaintDocument) -> ViewportView {
        let view = ViewportView(doc: doc)
        view.updateCamera()
        return view
    }

    private func editView(_ doc: PaintDocument, _ edit: ModelEdit) -> ViewportView {
        let view = ViewportView(doc: doc, preview: true)
        view.configureEditor(edit)
        view.updateCamera()
        return view
    }

    // MARK: Cameras

    func testEachWorkspaceKeepsItsOwnCamera() {
        let doc = twoCubes()
        let model = editView(doc, ModelEdit(doc))
        let firstUV = UVEditor(doc), uvEditor = UVEditor(doc)
        let uv = editView(doc, firstUV.model)
        let paint = paintView(doc)
        let views: [(ViewportView, Float)] = [(model, 1), (uv, 2), (paint, 3)]
        for (view, yaw) in views {
            view.camera.yaw = yaw
            view.camera.target = [yaw,0,0]
            view.camera.distance = yaw*2
        }
        // Another view's framing doesn't move the rest.
        doc.requestFrame()
        let rebuilt: [(ViewportView, Float)] = [(editView(doc, ModelEdit(doc)), 1), (editView(doc, uvEditor.model), 2), (paintView(doc), 3)]
        for (view, yaw) in rebuilt {
            XCTAssertEqual(view.camera.yaw, yaw)
            XCTAssertEqual(view.camera.target, [yaw,0,0])
            XCTAssertEqual(view.camera.distance, yaw*2)
        }
        withExtendedLifetime((firstUV, uvEditor)) {}
    }

    func testTheNodePreviewDoesNotMoveAnyCamera() {
        let doc = twoCubes()
        paintView(doc).camera.yaw = 2
        let preview = ViewportView(doc: doc, preview: true)
        preview.updateCamera()
        preview.camera.yaw = 1
        XCTAssertEqual(doc.cameras[.paint]?.yaw, 2)
        XCTAssertEqual(doc.cameras.count, 1)
    }

    func testANewModelIsFramedAgain() {
        let doc = twoCubes()
        let first = paintView(doc)
        let framed = first.camera.distance
        first.camera.distance = framed*5
        doc.requestFrame()
        first.updateCamera()
        XCTAssertEqual(first.camera.distance, framed, accuracy: 0.0001, "Asking to frame still works")
        first.camera.distance = framed*5
        doc.load(mesh: .sampleCube(), name: "Next", width: 32, height: 32)
        XCTAssertTrue(doc.cameras.isEmpty)
        XCTAssertEqual(paintView(doc).camera.distance, framed, accuracy: 0.0001)
    }

    // MARK: Hidden parts

    func testHiddenObjectsAreHiddenEverywhere() {
        let doc = twoCubes(gap: 5)
        let wire = doc.wireframe3D(for: 0).count, flat = doc.wireframe(for: 0).count
        doc.changeScene { $0.mesh.objects[1].hidden = true }
        XCTAssertFalse(doc.objectVisible(1))
        XCTAssertFalse(ModelEdit(doc).visible(1))
        XCTAssertFalse(UVEditor(doc).canShow(1))
        XCTAssertEqual(doc.wireframe3D(for: 0).count, wire/2)
        XCTAssertEqual(doc.wireframe(for: 0).count, flat/2)
        // Hidden from the UV view, too.
        UVEditor(doc).changeObjects { $0.mesh.objects[1].hidden = false }
        XCTAssertTrue(doc.objectVisible(1))
        XCTAssertEqual(doc.wireframe3D(for: 0).count, wire)
    }

    func testIsolationIsSharedAndSurvivesTheUVView() {
        let doc = twoCubes()
        let id = doc.mesh.objects[1].id
        let model = ModelEdit(doc)
        model.isolated = id
        model.saveWorkspace()
        XCTAssertFalse(doc.objectVisible(0))
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.shownObjects, [1])
        uv.reload()
        uv.model.saveWorkspace()
        XCTAssertEqual(ModelEdit(doc, restoring: true).isolated, id)
        // An isolated object that's gone can't leave everything hidden.
        var state = SceneState(doc)
        state.remove(1)
        doc.installScene(state)
        XCTAssertNil(doc.isolated)
        XCTAssertTrue(doc.objectVisible(0))
    }

    func testTheBrushLeavesHiddenObjectsAlone() throws {
        let doc = twoCubes(shared: false)
        doc.brushSize = 6
        let pm = doc.positionMap(for: 0)
        let i = 8*pm.width + 8
        let k = try XCTUnwrap(pm.covered[i] ? i : pm.covered.firstIndex(of: true))
        let n = pm.normals[k], p = pm.positions[k]
        let up: V = abs(n.y) > 0.9 ? [1,0,0] : [0,1,0]
        let right = simd_normalize(simd_cross(-n, up))
        let camera = CameraBasis(eye: p+n*3, right: right, up: simd_cross(right, -n), forward: -n)
        let uv = SIMD2((Float(k%pm.width)+0.5)/Float(pm.width), (Float(k/pm.width)+0.5)/Float(pm.height))
        let hit = PickHit(objectIndex: 0, material: 0, uv: uv, position: p)
        func painted() -> Set<Int> { Set(doc.painter.previewStampWorld(hit: hit, camera: camera).filter { !$0.value.isEmpty }.keys) }
        XCTAssertEqual(painted(), [0,1])
        doc.changeScene { $0.mesh.objects[1].hidden = true }
        XCTAssertEqual(painted(), [0])
        doc.changeScene { $0.mesh.objects[1].hidden = false }
        XCTAssertEqual(painted(), [0,1])
        doc.isolated = doc.mesh.objects[0].id
        XCTAssertEqual(painted(), [0])
    }

    func testSharedTexelsStayPaintableOnTheObjectThatShows() {
        let doc = twoCubes(gap: 5)
        XCTAssertTrue(doc.paintMap(for: 0) === doc.positionMap(for: 0), "Nothing hidden, nothing extra")
        XCTAssertTrue(doc.positionMap(for: 0).owners.contains(1))
        doc.changeScene { $0.mesh.objects[1].hidden = true }
        let map = doc.paintMap(for: 0)
        XCTAssertFalse(map.owners.contains(1))
        XCTAssertTrue(map.owners.contains(0))
        XCTAssertTrue(doc.positionMap(for: 0).owners.contains(1), "Bakes still see everything")
    }

    func testTheBrushLeavesHiddenFacesAlone() {
        let doc = twoCubes(gap: 5)
        doc.changeScene { $0.mesh.objects[1].hidden = true }
        let all = doc.paintMap(for: 0).covered.filter { $0 }.count
        let topology = EditTopology(doc.mesh)
        doc.faceVisibility.hide([topology.faceID[0]], mesh: doc.mesh, topology: topology)
        XCTAssertLessThan(doc.paintMap(for: 0).covered.filter { $0 }.count, all)
        doc.faceVisibility.showHidden = true
        XCTAssertEqual(doc.paintMap(for: 0).covered.filter { $0 }.count, all)
    }
}
