import XCTest
import simd
@testable import PixelPaint

final class CurveTests: XCTestCase {
    var line: CurvePath { CurvePath(points:[[-1,0],[-0.75,0],[1,0]],smooth:false) }

    func testArcLength() throws {
        XCTAssertEqual(try line.locations(3).map { $0.0.x },[-1,0,1])
        XCTAssertThrowsError(try CurvePath().samples())
        var path = line
        path.points = [[0,0],[1,0],[1,1],[0,1]]
        path.closed = true
        XCTAssertEqual(try path.locations(4).map { $0.0 },path.points)
        path.smooth = true
        let values = try path.samples()
        XCTAssertEqual(values.first,values.last)
        XCTAssertEqual(values.count,25)
    }
}

extension CurveTests {
    func testSweep() throws {
        let mesh = try CurveSurface(path:line).mesh()
        XCTAssertEqual(mesh.quads.count,32)
        XCTAssertTrue(mesh.validScene() && mesh.validQuads())
        XCTAssertEqual(mesh.vertices[0].position,mesh.vertices[16].position)
        XCTAssertTrue(mesh.vertices.allSatisfy { simd_length($0.normal).isFinite })
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addCurve(mesh)
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.objects.last?.curveSource,line)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects.count,1)
    }
}

extension CurveTests {
    func testLathe() throws {
        let profile = CurvePath(points:[[0,-1],[0.5,0],[0,1]],smooth:false)
        let part = try CurveSurface(path:profile,lathe:true).mesh()
        XCTAssertEqual(part.indices.count,96)
        XCTAssertTrue(part.validScene())
        XCTAssertThrowsError(try CurveSurface(path:line,lathe:true).mesh())
    }
}
