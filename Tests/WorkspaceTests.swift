import XCTest
import simd
@testable import PixelPaint

final class WorkspaceTests: XCTestCase {
    func testNewProjectRoundTrip() throws {
        let doc = PaintDocument()
        doc.newModelProject()
        XCTAssertTrue(doc.mesh.objects.isEmpty)
        XCTAssertFalse(doc.canUndo)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertTrue(saved.mesh.vertices.isEmpty)
        let edit = ModelEdit(doc)
        XCTAssertTrue(edit.showGrid)
        edit.addPrimitive(.plane,size:2,segments:4)
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertEqual(doc.mesh.bounds().min.x,-doc.mesh.bounds().max.x,accuracy:0.001)
        doc.performUndo()
        XCTAssertTrue(doc.mesh.indices.isEmpty)
        doc.performRedo()
        XCTAssertTrue(doc.mesh.validScene())
    }
}
