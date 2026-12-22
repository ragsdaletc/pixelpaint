import XCTest
@testable import PixelPaint

final class Build100Tests:XCTestCase {
    func testNamedSlotsShareOneMaterialAndDeleteIndependently() throws {
        let doc = PaintDocument()
        doc.changeScene { $0.add(.cube,size:1,segments:4) }
        let i = 1
        XCTAssertTrue(doc.mesh.objectSlots(i).isEmpty)
        let wall = PointGroup(name:"Wall",corners:Set(0..<6),material:0)
        let roof = PointGroup(name:"Roof",corners:Set(6..<12),material:0)
        let empty = PointGroup(name:"Trim",material:Submesh.unassigned)
        doc.changeScene { state in
            for s in [wall,roof,empty] { state.mesh.updateSlot(i,s) }
        }
        XCTAssertEqual(doc.mesh.objectSlots(i),[wall,roof,empty])
        XCTAssertEqual(doc.mesh.materialUsers(0),[0,1])
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.objectSlots(i),[wall,roof,empty])
        var new = wall
        new.name = "Brick"
        doc.changeScene { $0.mesh.updateSlot(i,new,replacing:wall.name) }
        let offset = doc.mesh.objects[i].indices.lowerBound
        doc.changeScene { $0.mesh.deleteSlot(i,new.name) }
        XCTAssertEqual(doc.mesh.objectSlots(i),[roof,empty])
        XCTAssertEqual(doc.mesh.submeshes.first(where:{ $0.indexStart == offset })?.materialIndex,Submesh.unassigned)
        XCTAssertEqual(doc.mesh.submeshes.first(where:{ $0.indexStart == offset+6 })?.materialIndex,0)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objectSlots(i),[new,roof,empty])
        doc.performRedo()
        XCTAssertEqual(doc.mesh.objectSlots(i),[roof,empty])
    }

    func testVertexEdgeFaceMembershipAndQuadIntegrity() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let topo = edit.topology
        edit.mode = .face
        edit.selection = [0]
        let face = edit.materialCorners(0)
        XCTAssertEqual(face,Set(0..<6))
        let vertices = Set(face.map { topo.points[$0] })
        XCTAssertEqual(vertices.count,4)
        edit.mode = .edge
        edit.selection = Set(topo.edges.indices.filter { vertices.contains(topo.edges[$0].x) && vertices.contains(topo.edges[$0].y) })
        let edge = edit.materialCorners(0)
        edit.mode = .vertex
        edit.selection = vertices
        XCTAssertEqual(edge,edit.materialCorners(0))
        XCTAssertTrue(edge.isSuperset(of:face))
        let partial = PointGroup(name:"Partial",corners:Set(0..<3),material:Submesh.unassigned)
        doc.changeScene { $0.mesh.updateSlot(0,partial) }
        XCTAssertTrue(doc.mesh.validQuads())
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,0)
        XCTAssertEqual(doc.mesh.objectSlots(0).last,partial)
        let complete = PointGroup(name:"Partial",corners:edge,material:Submesh.unassigned)
        doc.changeScene { $0.mesh.updateSlot(0,complete) }
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,Submesh.unassigned)
        XCTAssertEqual(doc.mesh.submeshes.first?.indexCount,6)
        XCTAssertEqual(complete.faceCount(doc.mesh.slotPartners(0)),1)
        XCTAssertTrue(doc.mesh.validQuads())
    }

    func testLegacySlotImportReplacementAndIndependentCopy() throws {
        let doc = PaintDocument()
        let original = try XCTUnwrap(doc.mesh.objectSlots(0).first)
        XCTAssertEqual(original.material,0)
        XCTAssertEqual(original.corners.count,doc.mesh.indices.count)
        doc.changeScene { state in
            state.duplicate(0)
            state.createMaterial("Separate",copying:0)
            var copy = original
            copy.material = state.active
            state.mesh.updateSlot(1,copy)
        }
        XCTAssertEqual(doc.mesh.materialUsers(0),[0])
        XCTAssertEqual(doc.mesh.materialUsers(1),[1])
        doc.changeScene { $0.removeMaterial(0,replacingWith:1) }
        XCTAssertEqual(doc.mesh.materialUsers(0),[0,1])
        XCTAssertEqual(doc.mesh.objects[1].vertexGroups?.first?.material,0)
        XCTAssertTrue(doc.mesh.validScene())
    }
}
