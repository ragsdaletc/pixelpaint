import XCTest
import simd
@testable import PixelPaint

final class SolidTests: XCTestCase {
    func scene() -> MeshData {
        var a = MeshData.sampleCube()
        a.ensureScene("Base")
        let b = a
        var item = b.objects[0]
        item.id = UUID()
        a.appendItem(item,from:b,offset:[0.5,0,0])
        var m = MeshModifier(kind:.boolean)
        m.operandID = item.id
        a.objects[0].modifiers = [m]
        return a
    }

    func testBooleans() throws {
        var mesh = scene()
        for operation in SolidOperation.allCases {
            mesh.objects[0].modifiers?[0].operation = operation
            let result = try mesh.evaluated()
            XCTAssertTrue(result.validScene())
            XCTAssertTrue(result.objects[1].indices.isEmpty)
            let box = result.bounds()
            XCTAssertEqual(box.max.x-box.min.x,operation == .union ? 1.5 : 0.5,accuracy:0.001)
            let exported = try mesh.evaluated(exporting:true)
            XCTAssertEqual(result.indices.count,exported.indices.count)
            XCTAssertEqual(try mesh.evaluated(applying:(0,0)).objects[1].indices.count,36)
        }
    }
    func testEmptyCut() {
        var mesh = scene()
        mesh.objects[0].modifiers?[0].operation = .intersection
        for i in mesh.objects[1].vertices { mesh.vertices[i].position.x += 2 }
        XCTAssertThrowsError(try mesh.evaluated())
    }
}

extension SolidTests {
    func testReduction() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        var smooth = MeshModifier(kind:.subdivision)
        smooth.segments = 2
        mesh.objects[0].modifiers = [smooth]
        let dense = try mesh.evaluated()
        mesh.objects[0].modifiers = [smooth,MeshModifier(kind:.decimate)]
        let reduced = try mesh.evaluated()
        XCTAssertLessThan(reduced.indices.count,dense.indices.count)
        XCTAssertTrue(reduced.validScene())
        XCTAssertTrue(reduced.vertices.allSatisfy { $0.uv.x.isFinite && $0.uv.y.isFinite })
    }
}

extension SolidTests {
    func testRemeshAndHistory() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        var m = MeshModifier(kind:.remesh)
        m.resolution = 12
        edit.changeModifiers(0) { $0.append(m) }
        let preview = doc.paintMesh
        XCTAssertGreaterThan(preview.indices.count,doc.mesh.indices.count)
        XCTAssertTrue(preview.validScene() && preview.validQuads())
        XCTAssertTrue(preview.vertices.allSatisfy { $0.uv.x.isFinite && $0.uv.y.isFinite })
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.objects.first?.modifiers,[m])
        edit.changeModifiers(0,apply:0) { _ in }
        XCTAssertNil(doc.mesh.objects.first?.modifiers)
        XCTAssertEqual(doc.mesh.indices.count,preview.indices.count)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects.first?.modifiers,[m])
        doc.performUndo()
        XCTAssertEqual(doc.mesh.indices.count,36)
    }

    func testOpenRemeshRejected() {
        var sheet = PrimitiveShape.plane.mesh(size:2,segments:4)
        sheet.ensureScene("Open")
        sheet.objects[0].modifiers = [MeshModifier(kind:.remesh)]
        XCTAssertThrowsError(try sheet.evaluated())
    }
}
