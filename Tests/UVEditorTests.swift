import XCTest
import simd
@testable import PixelPaint

final class UVEditorTests: XCTestCase {
    func testSeamsAndUnwrap() throws {
        let doc = PaintDocument()
        let e = UVEditor(doc)
        XCTAssertThrowsError(try e.chart.unwrapped(pins:[]))
        e.mode = .edge
        e.select(Set(e.chart.topo.edges.indices))
        e.commit(seams:e.selected)
        XCTAssertEqual(e.chart.markedEdges.count,12)
        let coords = try e.chart.unwrapped(pins:[])
        XCTAssertTrue(coords.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x <= 1 && $0.y <= 1 })
        e.commit(coords)
        XCTAssertTrue(doc.mesh.validQuads())
        XCTAssertEqual(e.chart.groups.count,6)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.objects[0].uvMarks,doc.mesh.objects[0].uvMarks)
    }
}
