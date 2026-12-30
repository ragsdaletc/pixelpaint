import XCTest
import simd
@testable import PixelPaint

final class SceneTests: XCTestCase {
    func testShapesAreUVReady() {
        for shape in PrimitiveShape.allCases {
            for count in [3,24] {
                var mesh = shape.mesh(size: 2, segments: count)
                mesh.ensureScene(shape.rawValue)
                XCTAssertTrue(mesh.validScene())
                XCTAssertFalse(mesh.indices.isEmpty)
                for v in mesh.vertices {
                    XCTAssertTrue((0...1).contains(v.uv.x) && (0...1).contains(v.uv.y))
                }
                for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                    let a = mesh.vertices[Int(mesh.indices[i])]
                    let b = mesh.vertices[Int(mesh.indices[i+1])]
                    let c = mesh.vertices[Int(mesh.indices[i+2])]
                    let n = simd_cross(b.position-a.position,c.position-a.position)
                    XCTAssertGreaterThan(simd_dot(n,a.normal+b.normal+c.normal),0,shape.rawValue)
                }
            }
        }
    }

    func testUnassignedPrimitiveAndIndependentTransform() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let original = doc.mesh.vertices.map { $0.position }
        edit.addPrimitive(.cube, size: 1, segments: 12)
        XCTAssertEqual(doc.materials.count, 1)
        XCTAssertEqual(doc.mesh.objects.count, 2)
        XCTAssertEqual(edit.selection, [1])
        let p = doc.mesh.vertices[original.count].position
        edit.start(.move)
        edit.constrainToHandle(0)
        edit.update(1)
        edit.finish(true)
        XCTAssertEqual(doc.mesh.vertices.prefix(original.count).map { $0.position }, original)
        XCTAssertEqual(doc.mesh.vertices[original.count].position, p + SIMD3<Float>(1,0,0))
        doc.performUndo()
        XCTAssertEqual(doc.mesh.vertices[original.count].position, p)
        doc.performUndo()
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertEqual(doc.mesh.objects.count,1)
        doc.performRedo()
        XCTAssertEqual(doc.mesh.objects.count,2)
        XCTAssertTrue(doc.mesh.validScene())
    }

    func testHierarchyRoundTripAndDelete() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.sphere, size: 1, segments: 16)
        edit.sceneChange { state in
            state.group([0,1])
            state.parent(2, to: 0)
            state.mesh.objects[2].name = "Parts"
            state.mesh.objects[2].hidden = true
        }
        XCTAssertNil(doc.mesh.objects[2].parent)
        XCTAssertFalse(edit.visible(0))
        edit.isolated = [doc.mesh.objects[1].id]
        XCTAssertTrue(edit.visible(1))
        XCTAssertFalse(edit.visible(0))
        let back = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(back.mesh.objects, doc.mesh.objects)
        XCTAssertEqual(back.materials.count, 1)
        edit.sceneChange { $0.duplicate(2) }
        XCTAssertEqual(doc.mesh.objects.count,6)
        XCTAssertEqual(doc.mesh.objects[3].parent,doc.mesh.objects[5].id)
        edit.sceneChange { $0.remove(2) }
        XCTAssertNil(doc.mesh.objects[1].parent)
        edit.sceneChange { $0.remove(0) }
        XCTAssertTrue(doc.mesh.validScene())
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,Submesh.unassigned)
        edit.sceneChange { $0.assign(0,slot: 0) }
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,0)
    }

    func testOverlapDoesNotWeldOrConfusePicking() {
        var mesh = PrimitiveShape.plane.mesh(size: 1, segments: 4)
        mesh.ensureScene("Plane")
        let source = mesh
        var copy = mesh.objects[0]
        copy.id = UUID()
        mesh.appendItem(copy,from: source)
        XCTAssertTrue(mesh.validScene())
        XCTAssertEqual(Set(EditTopology(mesh).corner).count,8)
        let hit = TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.3,0.3), object: 1)
        XCTAssertGreaterThanOrEqual(hit ?? -1,2)
    }
}
