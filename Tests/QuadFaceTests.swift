import XCTest
@testable import PixelPaint

final class QuadFaceTests: XCTestCase {
    func testCubeBoundaryAndWireframe() {
        let mesh = MeshData.sampleCube()
        let topo = EditTopology(mesh)
        XCTAssertEqual(Set(topo.faceID).count, 6)
        XCTAssertEqual(topo.wireIndices.count, 6 * 4 * 2)
        for i in stride(from: 0, to: 12, by: 2) {
            XCTAssertEqual(topo.faceID[i+1], i)
            XCTAssertEqual(topo.boundary(i), topo.boundary(i+1))
            let sides = topo.boundary(i).map { topo.sides[$0] }
            XCTAssertEqual(Set(sides).count,4)
            XCTAssertFalse(sides.contains(-1))
            XCTAssertEqual(topo.targets(.face,[i]),topo.targets(.face,[i+1]))
        }
    }

    func testMixedPrimitivePolygons() {
        for (shape, count) in [(PrimitiveShape.plane,1),(.cube,6),(.cone,0),(.cylinder,12),(.sphere,48),(.torus,48)] {
            let mesh = shape.mesh(size: 1, segments: 12)
            XCTAssertTrue(mesh.validQuads())
            XCTAssertEqual(mesh.quads.count,count,shape.rawValue)
            let topo = EditTopology(mesh)
            XCTAssertEqual(Set(topo.faceID).count,mesh.indices.count/3-count)
        }
    }

    func testOBJMaterialReorderAndUVGeneration() throws {
        let text = """
        v 0 0 0
        v 1 0 0
        v 1 1 0
        v 0 1 0
        usemtl A
        f 1 2 3
        usemtl B
        f 1 2 3 4 # quad
        usemtl A
        f 1 3 4
        """
        let mesh = try OBJLoader.load(Data(text.utf8))
        XCTAssertEqual(mesh.quads,[SIMD2(2,3)])
        let mapped = AutoUV.generate(mesh,textureSize: 64)
        XCTAssertEqual(mapped.quads,mesh.quads)
        XCTAssertEqual(EditTopology(mapped).faceID,[0,1,2,2])
    }

    func testSplitJoinUndoAndPersistence() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let original = doc.mesh.indices
        edit.mode = .face
        edit.select(0)
        edit.changeFaces()
        XCTAssertEqual(edit.selection,[0,1])
        XCTAssertEqual(doc.mesh.quads.count,5)
        XCTAssertNotNil(edit.joinPair)
        edit.changeFaces()
        XCTAssertEqual(edit.selection,[0])
        XCTAssertEqual(doc.mesh.indices,original)
        XCTAssertEqual(doc.mesh.quads.count,6)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.quads.count,5)
        doc.performRedo()
        let restored = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(restored.mesh.quads,doc.mesh.quads)
        XCTAssertEqual(restored.mesh.indices,original)
    }

    func testQuadOffsetsFollowSceneEdits() {
        let doc = PaintDocument()
        var state = SceneState(doc)
        state.add(.plane,size: 1,segments: 4)
        state.duplicate(1)
        state.remove(0)
        XCTAssertTrue(state.mesh.validQuads())
        XCTAssertEqual(state.mesh.quads,[SIMD2(0,1),SIMD2(2,3)])
        state.mesh.quads.append(SIMD2(1,2))
        XCTAssertFalse(state.mesh.validQuads())
    }

    func testSingleFaceTransformKeepsUVs() {
        let cube = MeshData.sampleCube()
        let topology = EditTopology(cube)
        let targets = topology.targets(.face,[0])
        let moved = topology.transform(cube,targets: targets,action: .move,axes: [0],value: 1)
        for i in 0..<4 {
            XCTAssertEqual(moved.vertices[i].position.x,cube.vertices[i].position.x+1)
        }
        XCTAssertEqual(moved.vertices.map { $0.uv },cube.vertices.map { $0.uv })
        XCTAssertEqual(moved.quads,cube.quads)
    }
}
