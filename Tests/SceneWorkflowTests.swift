import XCTest
import simd
@testable import PixelPaint

final class SceneWorkflowTests: XCTestCase {
    func testLastMeshRemovalAndUndo() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let original = doc.mesh.objects
        edit.sceneChange { $0.remove(0) }
        XCTAssertTrue(doc.mesh.objects.isEmpty)
        XCTAssertTrue(doc.mesh.indices.isEmpty)
        XCTAssertTrue(doc.mesh.validScene())
        XCTAssertTrue(try ProjectFile.decode(doc.projectData()).mesh.objects.isEmpty)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects,original)
        doc.performRedo()
        edit.addPrimitive(.cube,size:2,segments:4)
        XCTAssertEqual(doc.mesh.objects.count,1)
        XCTAssertTrue(doc.mesh.validScene())
        XCTAssertEqual(doc.mesh.bounds().max.x,1,accuracy:0.0001)
    }
}

extension SceneWorkflowTests {
    func testTenPointsAndUndo() throws {
        let e = ModelEdit(PaintDocument())
        e.beginCurve()
        e.drawing?.recipe.path.smooth = false
        for x: Float in [0,0.2,9] { e.drawing?.place([x,0,0]) }
        e.resampleCurve(10)
        let points = try XCTUnwrap(e.drawing?.points)
        XCTAssertEqual(points.count,10)
        for (i,p) in points.enumerated() { XCTAssertEqual(p.x,Float(i),accuracy:0.00001) }
        e.curveHistory(false)
        XCTAssertEqual(e.drawing?.points.count,3)
        e.curveHistory(true)
        XCTAssertEqual(e.drawing?.points.count,10)
    }

    func testProfileInsertionAndClosedSpacing() throws {
        let path = CurvePath(points:[[0,0],[1,0],[1,1],[0,1]],smooth:false,closed:true)
        let edge = try XCTUnwrap(path.insertion(near:[0.3,0.01],tolerance:0.04))
        XCTAssertEqual(edge.index,1)
        XCTAssertEqual(edge.point,[0.3,0])
        XCTAssertEqual(path.insertion(near:[0,0.5],tolerance:0.04)?.index,4)
        XCTAssertNil(path.insertion(near:[0.5,0.5],tolerance:0.04))
        var smooth = path
        smooth.smooth = true
        let samples = try smooth.samples()
        XCTAssertEqual(smooth.insertion(near:samples[9],tolerance:0.01)?.index,2)
        let d = CurveDraft(recipe:CurveSurface(path:path),index:nil,transform:ObjectTransform(matrix_identity_float3x3,.zero))
        let result = try d.resampled(8)
        XCTAssertEqual(result.path.points.last,[0,0.5])
        XCTAssertEqual(result.path.points.count,8)
    }
}

extension SceneWorkflowTests {
    func testSharedViewAcrossWorkspaces() {
        let doc = PaintDocument()
        let model = ModelEdit(doc)
        model.display = .wire
        model.orthographic = true
        model.showGrid = true
        doc.gridOpacity = 0.63
        doc.uvWireOpacity = 0.2
        doc.wireOpacity = 0.8
        doc.show3DWire = true
        let uv = UVEditor(doc)
        XCTAssertTrue(uv.model.through)
        XCTAssertTrue(uv.model.orthographic)
        XCTAssertTrue(uv.model.showGrid)
        XCTAssertEqual(doc.gridOpacity,0.63)
        XCTAssertEqual(doc.uvWireRGBA.w,0.2)
        XCTAssertEqual(doc.wireRGBA.w,0.8)
        XCTAssertTrue(doc.modelWire(editing:false))
        doc.chooseChannel(.roughness)
        XCTAssertEqual(doc.viewMode,.roughness)
        XCTAssertEqual(model.display,.material)
        XCTAssertFalse(uv.model.through)
        XCTAssertFalse(doc.canUndo)
    }
}

extension SceneWorkflowTests {
    func testLivePrimitiveIsOneAddition() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let original = doc.mesh.objects
        edit.addPrimitive(.plane,size:1,segments:24)
        let id = try XCTUnwrap(edit.creation?.id)
        let material = doc.activeMaterialObject
        for n in [2,4] {
            edit.adjustPrimitive(id:id,size:2,segments:24,options:ShapeOptions(divisions:n))
            XCTAssertEqual(doc.mesh.objects.last?.id,id)
            XCTAssertEqual(doc.mesh.objects.last?.indices.count,6*n*n)
            XCTAssertEqual(doc.mesh.objects.count,original.count+1)
            XCTAssertTrue(doc.activeMaterialObject === material)
            XCTAssertTrue(doc.mesh.validScene())
            XCTAssertTrue(doc.mesh.validQuads())
        }
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects,original)
        doc.performRedo()
        XCTAssertEqual(doc.mesh.objects.last?.indices.count,96)
        edit.adjustPrimitive(id:id,size:1,segments:24,options:ShapeOptions())
        XCTAssertEqual(doc.mesh.objects.last?.indices.count,96)
    }
}
