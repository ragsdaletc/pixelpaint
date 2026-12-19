import XCTest
import simd
@testable import PixelPaint

final class ModifierTests: XCTestCase {
    func testStackRoundTripAndApplyPrefix() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        let base = mesh.vertices.map { $0.position }
        var a = MeshModifier(kind:.array)
        a.count = 3
        var b = MeshModifier(kind:.array)
        b.enabled = false
        mesh.objects[0].modifiers = [a,b]
        let data = try JSONEncoder().encode(mesh.objects)
        XCTAssertEqual(try JSONDecoder().decode([SceneItem].self,from:data),mesh.objects)
        let generated = try mesh.evaluated()
        XCTAssertEqual(generated.indices.count,mesh.indices.count*3)
        XCTAssertTrue(generated.validScene())
        XCTAssertTrue(generated.validQuads())
        XCTAssertEqual(mesh.vertices.map { $0.position },base)
        let applied = try mesh.evaluated(applying:(0,0))
        XCTAssertEqual(applied.objects[0].modifiers,[b])
        XCTAssertEqual(applied.vertices.count,generated.vertices.count)
    }

    func testMirrorSeamAndRadialSpacing() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        mesh.objects[0].modifiers = [MeshModifier(kind:.mirror)]
        let mirrored = try mesh.evaluated()
        XCTAssertTrue(mirrored.validQuads())
        XCTAssertTrue(EditTopology(mirrored).sideMap().allSatisfy { $0.count == 2 })
        XCTAssertEqual(mirrored.bounds().min,mesh.bounds().min)
        XCTAssertEqual(mirrored.bounds().max,mesh.bounds().max)
        var radial = MeshModifier(kind:.array)
        radial.radial = true
        radial.axis = 2
        radial.count = 4
        radial.distance = 2
        mesh.objects[0].modifiers = [radial]
        let array = try mesh.evaluated()
        XCTAssertEqual(array.bounds().max.x,2.5,accuracy:0.001)
        XCTAssertEqual(array.bounds().min.z,-2.5,accuracy:0.001)
    }

    func testStackHistory() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.changeModifiers(0) { $0.append(MeshModifier(kind:.array)) }
        XCTAssertEqual(doc.paintMesh.indices.count,doc.mesh.indices.count*2)
        doc.performUndo()
        XCTAssertNil(doc.generated)
        doc.performRedo()
        XCTAssertNotNil(doc.generated)
    }
}

extension ModifierTests {
    func testSolidifyAndBevel() throws {
        var mesh = PrimitiveShape.plane.mesh(size:2,segments:4)
        mesh.ensureScene("Sheet")
        var shell = MeshModifier(kind:.solidify)
        shell.distance = 0.2
        mesh.objects[0].modifiers = [shell]
        let thick = try mesh.evaluated()
        XCTAssertEqual(thick.quads.count,6)
        XCTAssertEqual(thick.bounds().max.y,0.1,accuracy:0.0001)
        XCTAssertTrue(EditTopology(thick).sideMap().allSatisfy { $0.count == 2 })
        mesh.objects[0].modifiers = [shell,MeshModifier(kind:.bevel)]
        let rounded = try mesh.evaluated()
        XCTAssertGreaterThan(rounded.indices.count,thick.indices.count)
        XCTAssertTrue(rounded.validScene())
        XCTAssertTrue(rounded.validQuads())
    }
}
