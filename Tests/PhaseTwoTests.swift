import XCTest
import simd
@testable import PixelPaint

final class PhaseTwoTests: XCTestCase {
    func testPrimitiveOptions() {
        let options = ShapeOptions(height: 4, rings: 6, caps: false, divisions: 3)
        let cylinder = PrimitiveShape.cylinder.mesh(size: 2,segments: 8,options:options)
        XCTAssertEqual(cylinder.bounds().max.y,2)
        XCTAssertEqual(cylinder.indices.count,48)
        XCTAssertEqual(PrimitiveShape.plane.mesh(size: 2,segments: 8,options:options).quads.count,9)
    }

    func testOriginAndReset() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        let before = doc.mesh.vertices.map { $0.position }
        e.select(0)
        e.setOrigin(SIMD3(1,0,0))
        XCTAssertEqual(e.gizmoCenter,SIMD3(1,0,0))
        e.chooseTransform(.scale)
        e.update(2)
        e.finish(true)
        XCTAssertEqual(doc.mesh.vertices[0].position.x,before[0].x*2-1)
        let reset = try e.objectTransforms(reset:true)
        XCTAssertEqual(reset.mesh.vertices.map { $0.position }, before)
        XCTAssertNil(try e.objectTransforms(reset:false).mesh.objects[0].transform)
    }

    func testHoleAndFill() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.mode = .face
        e.selection = [0]
        let original = doc.mesh.indices.count
        e.performMesh { try e.deleteComponents() }
        e.mode = .edge
        e.selectUsing(.boundary)
        XCTAssertEqual(e.selection.count,4)
        let filled = try e.fillLoop()
        XCTAssertEqual(filled.mesh.indices.count,original)
        XCTAssertTrue(filled.mesh.validQuads())
    }

    func testSplitAndSlide() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.mode = .face
        e.selection = [0]
        let sub = try e.subdivide()
        XCTAssertTrue(sub.mesh.validScene())
        XCTAssertTrue(EditTopology(sub.mesh).sideMap().allSatisfy { $0.count == 2 })
        let t = e.topology
        let edges = t.boundary(0).map { t.sides[$0] }
        let knife = try t.splitFaces(doc.mesh, faces: [], fractions: [edges[0]:0.5,edges[2]:0.5],knifeFaces:[0])
        XCTAssertTrue(EditTopology(knife.mesh).sideMap().allSatisfy { $0.count == 2 })
        let moved = try t.slide(doc.mesh, mode:.edge,id:edges[0],direction:0,amount:0.25)
        XCTAssertNotEqual(moved.mesh.vertices.map { $0.position }, doc.mesh.vertices.map { $0.position })
    }

    func testSeparateAndJoin() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        let count = doc.mesh.indices.count
        e.mode = .face
        e.selection = [0]
        e.performMesh { try e.separateFaces() }
        XCTAssertEqual(doc.mesh.objects.count,2)
        e.selection = [0,1]
        let result = try e.joinObjects()
        XCTAssertEqual(result.mesh.indices.count,count)
        XCTAssertEqual(result.mesh.objects.count,1)
        XCTAssertTrue(result.mesh.validScene())
        XCTAssertTrue(result.mesh.validQuads())
    }

    func testWindingAndSmoothNormals() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.select(0)
        let n = e.topology.normal(0,in:doc.mesh)
        e.performMesh { try e.shade(.flip) }
        XCTAssertLessThan(simd_dot(n,e.topology.normal(0,in:doc.mesh)),0)
        e.performMesh { try e.shade(.recalculate) }
        XCTAssertGreaterThan(simd_dot(n,e.topology.normal(0,in:doc.mesh)),0)
        let mesh = try e.shade(.smooth).mesh
        XCTAssertTrue(mesh.validQuads())
        XCTAssertTrue(mesh.vertices.allSatisfy { abs(simd_length($0.normal)-1) < 0.001 })
    }
}

extension PhaseTwoTests {
    func testSharpPersistenceClearingAndSeamIndependence() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.mode = .edge
        let side = try XCTUnwrap(e.topology.sides.firstIndex(where: { $0 >= 0 }))
        let seam = UVMarks(count: doc.mesh.objects[0].indices.count, cuts: [side])
        e.performMesh {
            var mesh = doc.mesh
            mesh.objects[0].uvMarks = seam
            return MeshResult(mesh: mesh, selection: [], mode: .edge)
        }
        e.selection = [e.topology.sides[side]]
        e.performMesh { try e.shade(.sharp) }
        let marked = try XCTUnwrap(doc.mesh.objects[0].sharpSides)
        XCTAssertTrue(marked.contains(side))
        XCTAssertEqual(doc.mesh.objects[0].uvMarks, seam)
        XCTAssertEqual(try ProjectFile.decode(doc.projectData()).mesh.objects[0].sharpSides, marked)
        e.selection = [e.topology.sides[side]]
        e.performMesh { try e.shade(.soften) }
        XCTAssertNil(doc.mesh.objects[0].sharpSides)
        XCTAssertEqual(doc.mesh.objects[0].uvMarks, seam)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects[0].sharpSides, marked)
        doc.performRedo()
        XCTAssertNil(doc.mesh.objects[0].sharpSides)
    }
}
