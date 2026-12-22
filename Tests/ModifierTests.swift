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

extension ModifierTests {
    func testSubdivisionLevelsAndBoundaries() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        mesh.objects[0].modifiers = [MeshModifier(kind:.subdivision)]
        let preview = try mesh.evaluated()
        let exported = try mesh.evaluated(exporting:true)
        XCTAssertEqual(preview.quads.count,24)
        XCTAssertEqual(exported.quads.count,96)
        XCTAssertTrue(EditTopology(preview).sideMap().allSatisfy { $0.count == 2 })
        XCTAssertEqual(preview.vertices[0].position.x,-5.0/18.0,accuracy:0.001)
        XCTAssertTrue(exported.vertices.allSatisfy { abs(simd_length($0.normal)-1)<0.001 })
        var plane = PrimitiveShape.plane.mesh(size:2,segments:4)
        plane.ensureScene("Sheet")
        plane.objects[0].modifiers = mesh.objects[0].modifiers
        let smooth = try plane.evaluated()
        XCTAssertEqual(smooth.bounds().max.x,1,accuracy:0.001)
        XCTAssertEqual(smooth.quads.count,4)
        XCTAssertEqual(smooth.vertices[0].position.x,-0.75,accuracy:0.001)
    }
}

extension ModifierTests {
    func testSavedStackPreservesOtherObjectsAndCage() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.plane,size:2,segments:4)
        let count = doc.mesh.indices.count
        let original = doc.mesh.objects[0]
        edit.changeModifiers(1) { $0.append(MeshModifier(kind:.solidify)) }
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.indices.count,count)
        XCTAssertEqual(saved.mesh.objects[0],original)
        XCTAssertEqual(saved.mesh.objects[1].modifiers?.first?.kind,.solidify)
        let result = try saved.mesh.evaluated()
        XCTAssertEqual(result.indices.count,doc.paintMesh.indices.count)
        XCTAssertEqual(result.objects.count,2)
        XCTAssertEqual(result.submeshes.last?.materialIndex,Submesh.unassigned)
        edit.changeModifiers(1,apply:0) { _ in }
        XCTAssertEqual(doc.mesh.indices.count,result.indices.count)
        XCTAssertNil(doc.mesh.objects[1].modifiers)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.indices.count,count)
        XCTAssertTrue(doc.mesh.hasModifiers)
    }
}
