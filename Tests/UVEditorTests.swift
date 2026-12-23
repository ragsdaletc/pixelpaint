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

extension UVEditorTests {
    func testProjectPackAndUndo() throws {
        let doc = PaintDocument()
        let e = UVEditor(doc)
        let original = e.uv
        let positions = doc.mesh.indices.map { doc.mesh.vertices[Int($0)].position }
        e.project(.cube)
        e.applyProjection()
        let done = expectation(description:"applied")
        func poll() {
            if e.processing { DispatchQueue.main.asyncAfter(deadline:.now()+0.02) { poll() } } else { done.fulfill() }
        }
        poll()
        wait(for:[done],timeout:10)
        XCTAssertNil(doc.errorMessage)
        XCTAssertTrue(e.chart.overlaps(e.uv).isEmpty)
        XCTAssertEqual(e.chart.groups.count,6)
        XCTAssertEqual(positions,doc.mesh.indices.map { doc.mesh.vertices[Int($0)].position })
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.indices.map { saved.mesh.vertices[Int($0)].uv },e.uv)
        e.history(false)
        XCTAssertEqual(e.uv,original)
        for method in UVProjection.allCases {
            let shape = e.chart.fitted(method,rotation:UVProjectionShape.rotation(method,axis:2),faces:[],margin:e.paddingUV)
            let result = method == .view
                ? try e.chart.projected(from:matrix_identity_float4x4,aspect:1,faces:[],margin:e.paddingUV)
                : try e.chart.projected(shape,faces:[],laidOut:false,margin:e.paddingUV).values
            XCTAssertTrue(result.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }
    }

    func testPinAndTransform() throws {
        let doc = PaintDocument()
        let e = UVEditor(doc)
        // The sample cube is a single connected cross until its edges are cut.
        e.commit(seams:Set(e.chart.topo.edges.indices))
        e.mode = .island
        e.tap(0)
        let original = e.uv
        e.transformTool = .move
        e.transform(by:UVPoint(0.125,0))
        XCTAssertEqual(e.uv[0].x,original[0].x+0.125)
        XCTAssertEqual(e.uv[6],original[6])
        e.commit(e.uv)
        e.commit(pins:e.affected)
        XCTAssertFalse(e.chart.pinned.isEmpty)
        let result = try e.chart.packed(e.uv,margin:UVPoint(repeating:0.01),normalize:true,fixed:e.chart.pinned)
        XCTAssertEqual(result[0],e.uv[0])
        XCTAssertTrue(doc.mesh.validQuads())
    }

    func testOverlapDetectionAndNoSharedEdgeFalsePositive() {
        let e = UVEditor(PaintDocument())
        let original = e.uv
        XCTAssertTrue(e.chart.overlaps(original).isEmpty)
        var copy = original
        for i in 0..<3 { copy[6+i] = copy[i] }
        XCTAssertTrue(e.chart.overlaps(copy).isSuperset(of:[0,2]))
        XCTAssertEqual(e.chart.distortion(0,original),0,accuracy:0.001)
    }
}
