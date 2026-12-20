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
