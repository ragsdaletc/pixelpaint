import XCTest
import simd
@testable import PixelPaint

final class ModelEditTests: XCTestCase {
    func testCubeSeamsAndTriangleSelection() {
        let mesh = MeshData.sampleCube()
        let topo = EditTopology(mesh)
        XCTAssertEqual(Set(topo.corner).count, 8)
        XCTAssertEqual(topo.edges.count, 18)
        XCTAssertEqual(topo.targets(.edge, [0]).count, 2)
        XCTAssertEqual(topo.targets(.face, [0]).count, 3)
        let point = topo.points[0]
        let moved = topo.transform(mesh, targets: [point], action: .move, axis: 2, value: 0.5)
        for i in mesh.vertices.indices {
            XCTAssertEqual(moved.vertices[i].uv, mesh.vertices[i].uv)
            let delta = topo.corner[i] == point ? SIMD3<Float>(0,0.5,0) : .zero
            XCTAssertEqual(moved.vertices[i].position, mesh.vertices[i].position + delta)
        }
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
        edit.step = 0.1
        edit.update(0.26)
        XCTAssertEqual(edit.value, 0.3, accuracy: 0.0001)
        XCTAssertEqual(doc.mesh.vertices.map { $0.position }, original)
        edit.finish(false)
        XCTAssertFalse(doc.canUndo)
        edit.start(.move)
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
        let result = topo.transform(mesh, targets: all, action: .rotate, axis: 2, value: 90)
        let p = mesh.vertices[0].position
        XCTAssertLessThan(simd_distance(result.vertices[0].position,SIMD3(p.z,p.y,-p.x)),0.0001)
        let scaled = topo.transform(mesh, targets: all, action: .scale, axis: 1, value: 2)
        XCTAssertEqual(scaled.vertices[0].position, SIMD3(p.x,p.y,p.z*2))
    }
}
