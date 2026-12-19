import XCTest
import simd
@testable import PixelPaint

final class ModelEditTests: XCTestCase {
    func testCubeSeamsAndTriangleSelection() {
        let mesh = MeshData.sampleCube()
        let topo = EditTopology(mesh)
        XCTAssertEqual(Set(topo.corner).count, 8)
        XCTAssertEqual(topo.edges.count, 12)
        XCTAssertEqual(topo.targets(.edge, [0]).count, 2)
        XCTAssertEqual(topo.targets(.face, [0]).count, 4)
        let point = topo.points[0]
        let moved = topo.transform(mesh, targets: [point], action: .move, axes: [2], value: 0.5)
        for i in mesh.vertices.indices {
            XCTAssertEqual(moved.vertices[i].uv, mesh.vertices[i].uv)
            let delta = topo.corner[i] == point ? SIMD3<Float>(0,0.5,0) : .zero
            XCTAssertEqual(moved.vertices[i].position, mesh.vertices[i].position + delta)
        }
    }

    func testAdjustmentCreatesOneUndoAndKeepsGizmo() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.start(.move)
        edit.step = 0.25
        edit.update(0.5)
        edit.update(1)
        edit.endAdjustment()
        XCTAssertEqual(edit.action, .move)
        XCTAssertEqual(edit.step, 0.25)
        XCTAssertFalse(edit.busy)
        XCTAssertTrue(doc.canUndo)
        doc.performUndo()
        XCTAssertFalse(doc.canUndo)
    }

    func testGizmoSwitchPreservesPreview() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.chooseTransform(.move)
        edit.chooseTransform(.rotate)
        XCTAssertEqual(edit.action, .rotate)
        edit.update(30)
        edit.chooseTransform(.scale)
        XCTAssertEqual(edit.action, .scale)
        XCTAssertNotNil(edit.preview)
        edit.finish(false)
        edit.chooseTransform(.scale)
        XCTAssertEqual(edit.value, 1)
        XCTAssertFalse(doc.canUndo)
    }

    func testPreviewCancelAndOneUndo() throws {
        let doc = PaintDocument()
        let original = doc.mesh.vertices.map { $0.position }
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.select(0)
        XCTAssertTrue(edit.selection.isEmpty)
        edit.select(0)
        edit.start(.move)
        edit.toggleAxis(1)
        edit.toggleAxis(2)
        edit.step = 0.1
        edit.update(0.26)
        XCTAssertEqual(edit.value, 0.3, accuracy: 0.0001)
        XCTAssertEqual(doc.mesh.vertices.map { $0.position }, original)
        edit.finish(false)
        XCTAssertFalse(doc.canUndo)
        edit.start(.move)
        edit.toggleAxis(1)
        edit.toggleAxis(2)
        edit.update(0.2)
        edit.update(0.5)
        edit.finish(true)
        let expected = original.map { $0 + SIMD3<Float>(0.5,0,0) }
        XCTAssertEqual(doc.mesh.vertices.map { $0.position }, expected)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.vertices.map { $0.position }, expected)
        doc.performUndo()
        XCTAssertFalse(doc.canUndo)
        XCTAssertEqual(doc.mesh.vertices.map { $0.position }, original)
        doc.performRedo()
        XCTAssertEqual(doc.mesh.vertices.map { $0.position }, expected)
    }

    func testRotationAndScaleAboutCenter() {
        let mesh = MeshData.sampleCube()
        let topo = EditTopology(mesh)
        let all = topo.targets(.object, [0])
        let result = topo.transform(mesh, targets: all, action: .rotate, axes: [2], value: 90)
        let p = mesh.vertices[0].position
        XCTAssertLessThan(simd_distance(result.vertices[0].position,SIMD3(p.z,p.y,-p.x)),0.0001)
        let scaled = topo.transform(mesh, targets: all, action: .scale, axes: [1], value: 2)
        XCTAssertEqual(scaled.vertices[0].position, SIMD3(p.x,p.y,p.z*2))
    }
}

extension ModelEditTests {
    func testAllAxesStartEnabledAndLastOneStaysActive() {
        let edit = ModelEdit(PaintDocument())
        edit.select(0)
        for action in MeshAction.allCases {
            edit.start(action)
            XCTAssertEqual(edit.axes, [0,1,2])
            edit.toggleAxis(2)
            XCTAssertEqual(edit.axes, [0,1])
            edit.toggleAxis(0)
            edit.toggleAxis(1)
            XCTAssertEqual(edit.axes, [1])
            edit.finish(false)
        }
    }

    func testPlaneLocksAndUniformScale() {
        let mesh = MeshData.sampleCube()
        let topo = EditTopology(mesh)
        let all = topo.targets(.object, [0])
        let p = mesh.vertices[0].position
        let uniform = topo.transform(mesh, targets: all, action: .scale, axes: [0,1,2], value: 2)
        XCTAssertEqual(uniform.vertices[0].position, p * 2)
        for action in MeshAction.allCases {
            let result = topo.transform(mesh, targets: all, action: action, axes: [0,1], value: action == .rotate ? 90 : 2)
            let q = result.vertices[0].position
            XCTAssertEqual(q.y, p.y, accuracy: 0.00001)
            XCTAssertNotEqual(q, p)
        }
    }

    func testDragPlaneSnappingAndAxisChange() {
        let edit = ModelEdit(PaintDocument())
        edit.select(0)
        edit.start(.move)
        edit.step = 0.25
        edit.toggleAxis(2)
        edit.move(to: SIMD3(0.27, 0.4, 0.49))
        XCTAssertLessThan(simd_distance(edit.movement, SIMD3(0.25,0,0.5)), 0.00001)
        edit.toggleAxis(0)
        XCTAssertEqual(edit.value, -0.5, accuracy: 0.00001)
        edit.update(1)
        XCTAssertEqual(edit.movement, SIMD3(0,0,-1))
    }

    func testPrecisionKeypadKeepsSmallDistances() {
        var pad = KeypadEntry(value: 0.000125, integer: false, precise: true)
        pad.press(.sign)
        XCTAssertEqual(pad.result(range: nil, clamp: false), -0.000125)
    }
}
