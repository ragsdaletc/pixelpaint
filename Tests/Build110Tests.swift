import XCTest
import simd
@testable import PixelPaint

final class Build110Tests: XCTestCase {
    /// The sample cube with every face its own small island, placed by `spots` (one per face).
    private func editor(_ spots: [UVPoint]) -> UVEditor {
        var mesh = MeshData.sampleCube()
        for (face,start) in stride(from:0,to:36,by:6).enumerated() {
            let ids = Set(mesh.indices[start..<start+6].map(Int.init))
            let low = ids.reduce(UVPoint(repeating:.infinity)) { simd_min($0,mesh.vertices[$1].uv) }
            for i in ids { mesh.vertices[i].uv = spots[face]+(mesh.vertices[i].uv-low)*0.4 }
        }
        let doc = PaintDocument()
        doc.load(mesh:mesh,name:"Cube",width:64,height:64)
        let editor = UVEditor(doc)
        editor.mode = .island
        return editor
    }
    private let spots: [UVPoint] = [[0.05,0.1],[0.2,0.3],[0.7,0.15],[0.05,0.8],[0.3,0.8],[0.6,0.8]]

    private func low(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:.infinity)) { simd_min($0,e.uv[$1]) }
    }
    private func size(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:-.infinity)) { simd_max($0,e.uv[$1]) } - low(e,face)
    }
    private func pick(_ e: UVEditor, _ faces: [Int]) {
        e.choose(Set(faces.map { e.key($0*6) }))
        XCTAssertEqual(e.affected.count,faces.count*6)
    }

    func testAlignMovesWholeIslands() {
        let e = editor(spots)
        pick(e,[0,1,2])
        let before = e.uv
        e.align(1)
        for face in 0...2 {
            XCTAssertEqual(low(e,face).y,(0.1+0.3+0.15)/3,accuracy:1e-5)
            XCTAssertEqual(low(e,face).x,spots[face].x,accuracy:1e-5)
            XCTAssertEqual(size(e,face).y,0.1,accuracy:1e-5,"Not squashed")
        }
        XCTAssertEqual(low(e,3).y,0.8,accuracy:1e-5,"Not selected")
        e.history(false)
        XCTAssertEqual(e.uv,before)
    }

    func testAlignLinesUpWithAPinnedIsland() {
        let e = editor(spots)
        pick(e,[1])
        e.commit(pins:e.affected)
        pick(e,[0,1,2])
        e.align(1)
        for face in 0...2 { XCTAssertEqual(low(e,face).y,0.3,accuracy:1e-5) }
    }

    func testDistributeMakesEqualGaps() {
        let e = editor(spots)
        pick(e,[0,1,2])
        e.arrange(.distribute(0))
        XCTAssertEqual(low(e,0).x,0.05,accuracy:1e-5)
        XCTAssertEqual(low(e,2).x,0.7,accuracy:1e-5)
        XCTAssertEqual(low(e,1).x,0.375,accuracy:1e-5)
        XCTAssertEqual(size(e,1).x,0.1,accuracy:1e-5)
        XCTAssertEqual(low(e,1).y,0.3,accuracy:1e-5)
    }

    func testTooFewIslandsAndStraightenChangeNothing() {
        let e = editor(spots)
        pick(e,[0])
        let before = e.uv
        e.align(0)
        XCTAssertEqual(e.uv,before)
        pick(e,[0,1])
        e.arrange(.distribute(0))
        XCTAssertEqual(e.uv,before)
        e.align(nil)
        XCTAssertEqual(e.uv,before)
    }

    func testVertexModeStillMovesPoints() {
        let e = editor(spots)
        e.mode = .face
        e.choose([e.key(0)])
        e.align(0)
        XCTAssertEqual(size(e,0).x,0,accuracy:1e-5)
    }
}
