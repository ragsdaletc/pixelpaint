import XCTest
import simd
@testable import PixelPaint

final class Build95Tests:XCTestCase {
    func testCurveFollowsEditsAndSurvivesReload() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.beginCurve(preset:.line)
        edit.endCurve(save:true)
        var m = MeshModifier(kind:.curve)
        m.pathObjectID = try XCTUnwrap(doc.mesh.objects.last?.id)
        m.distance = 0.25
        edit.changeModifiers(0) { $0.append(m) }
        let original = doc.mesh.vertices[0].position
        let mesh = try ProjectFile.decode(doc.projectData()).mesh
        let preview = try mesh.evaluated()
        XCTAssertEqual(preview.vertices[0].position.x,original.x+0.25,accuracy:0.001)
        XCTAssertEqual(preview.vertices[0].position.y,original.y,accuracy:0.001)
        XCTAssertEqual(preview.vertices[0].position.z,original.z,accuracy:0.001)
        edit.beginCurve(index:1)
        edit.drawing?.place([-2,0,0],at:0)
        let live = try XCTUnwrap(edit.curvePreview?.mesh)
        XCTAssertLessThan(live.bounds().min.x,-1.9)
        edit.endCurve(save:true)
        XCTAssertEqual(doc.mesh.vertices[0].position,original)
        let after = try doc.mesh.evaluated(exporting:true)
        XCTAssertEqual(after.vertices[0].position,live.vertices[0].position)
        edit.changeModifiers(0,apply:0) { _ in }
        XCTAssertNil(doc.mesh.objects[0].modifiers)
        XCTAssertEqual(doc.mesh.vertices[0].position,after.vertices[0].position)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects[0].modifiers,[m])
    }

    func testCurveBendsIntermediateVertices() throws {
        var plane = PrimitiveShape.plane.mesh(size:2,segments:4,options:ShapeOptions(divisions:4))
        plane.ensureScene("Grid")
        var m = MeshModifier(kind:.curve)
        m.arrayPath = CurvePath(smooth:true)
        m.arrayControls = [[-2,0,0],[0,1,0],[2,0,0]]
        let result = try plane.deformed(m)
        let center = try XCTUnwrap(plane.vertices.firstIndex { simd_length($0.position)<0.001 })
        XCTAssertLessThan(simd_distance(result.vertices[center].position,[0,1,0]),0.001)
        XCTAssertEqual(result.indices,plane.indices)
        XCTAssertTrue(result.validQuads())
        XCTAssertEqual(result.vertices.map(\.uv),plane.vertices.map(\.uv))
    }

    func testSimpleModesAndVertexMask() throws {
        var cube = MeshData.sampleCube()
        cube.ensureScene("Box")
        var mod = MeshModifier(kind:.simple)
        for style in DeformStyle.allCases {
            mod.style = style
            let result = try cube.deformed(mod)
            XCTAssertNotEqual(result.vertices.map(\.position),cube.vertices.map(\.position))
            XCTAssertTrue(result.vertices.allSatisfy { simd_length($0.normal).isFinite })
            XCTAssertTrue(result.validQuads())
        }
        cube.objects[0].vertexGroups = [PointGroup(name:"Corner",corners:[0])]
        mod.groupName = "Corner"
        let limited = try cube.deformed(mod)
        let point = cube.vertices[Int(cube.indices[0])].position
        for i in cube.vertices.indices {
            let p = cube.vertices[i].position
            XCTAssertEqual(limited.vertices[i].position != p,p == point)
        }
    }

    func testTransformWindowSurvivesUndoRedo() {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.selection = [0]
        e.armed = true
        e.start(.rotate)
        e.constrainToHandle(2)
        e.step = 15
        let before = doc.mesh.vertices[0].position
        e.update(45)
        e.endAdjustment()
        let after = doc.mesh.vertices[0].position
        XCTAssertNotEqual(before,after)
        e.modelHistory(false)
        XCTAssertEqual(e.action,.rotate)
        XCTAssertEqual(e.selection,[0])
        XCTAssertEqual(e.axes,[2])
        XCTAssertEqual(e.step,15)
        XCTAssertEqual(doc.mesh.vertices[0].position,before)
        e.modelHistory(true)
        XCTAssertEqual(e.action,.rotate)
        XCTAssertEqual(doc.mesh.vertices[0].position,after)
    }

    func testBareMeshCanUnwrapSaveExportAndAssign() throws {
        let doc = PaintDocument()
        doc.newModelProject()
        let e = ModelEdit(doc)
        e.addPrimitive(.cube,size:1,segments:4)
        XCTAssertTrue(doc.mesh.slots(0).isEmpty)
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.chart.material,Submesh.unassigned)
        XCTAssertEqual(uv.chart.triangles.count,12)
        let saved = try ProjectFile.decode(doc.projectData()).mesh
        XCTAssertEqual(saved.submeshes.first?.materialIndex,Submesh.unassigned)
        let image = GLBWriter.MaterialImages(name:"Default",alphaMask:false,emissiveStrength:1)
        let glb = try GLBWriter.write(mesh:saved,materials:[image])
        let imported = try GLTFLoader.load(glb,sidecars:[:])
        XCTAssertEqual(imported.indices.count,saved.indices.count)
        doc.changeScene { $0.assign(0,slot:0) }
        XCTAssertEqual(doc.mesh.slots(0),[0])
        doc.performUndo()
        XCTAssertTrue(doc.mesh.slots(0).isEmpty)
    }

    func testAxisGridsAndFocusLock() {
        for axis in TransformGizmo.axes {
            for sign:Float in [-1,1] {
                let forward = axis*sign
                let (a,b) = AxisProjection.gridAxes(forward:forward,parallel:true)
                XCTAssertEqual(forward[a],0)
                XCTAssertEqual(forward[b],0)
                XCTAssertNotEqual(a,b)
            }
        }
        let e = ModelEdit(PaintDocument())
        e.cameraLocked = true
        e.focusObject(0)
        XCTAssertNil(e.focusRequest)
        e.cameraLocked = false
        e.focusObject(0)
        XCTAssertEqual(e.focusRequest,e.doc.mesh.objects[0].id)
    }
}
