import XCTest
import simd
@testable import PixelPaint

final class Build96Tests:XCTestCase {
    func testBooleanUnionUVSelectAllAcrossMaterials() throws {
        let doc = PaintDocument()
        var state = SceneState(doc)
        state.createMaterial("Tool")
        state.duplicate(0)
        state.assign(1,slot:1)
        for i in state.mesh.objects[1].vertices { state.mesh.vertices[i].position.x += 0.5 }
        var m = MeshModifier(kind:.boolean)
        m.operandID = state.mesh.objects[1].id
        m.operation = .union
        state.mesh.objects[0].modifiers = [m]
        state.mesh = try state.mesh.evaluated(applying:(0,0))
        state.mesh.objects[1].hidden = true
        doc.installScene(state)
        let result = doc.mesh.objects[0]
        XCTAssertEqual(Set(doc.mesh.slots(0)),[0,1])
        let uv = UVEditor(doc)
        for slot in [0,1] {
            uv.showMaterial(slot)
            uv.selectAllVisible()
            XCTAssertEqual(uv.affected,Set(result.indices))
            XCTAssertEqual(uv.overlayTriangles.count,result.indices.count/3)
            uv.selectAllVisible(invert:true)
            XCTAssertTrue(uv.selected.isEmpty)
        }
        uv.selectAllVisible()
        var changed = uv.uv
        for i in uv.affected { changed[i].x *= 0.5 }
        uv.commit(changed)
        XCTAssertEqual(doc.mesh.currentUV(0).coordinates,Array(changed[result.indices]))
        XCTAssertEqual(Set(doc.mesh.slots(0)),[0,1])
        XCTAssertEqual(doc.mesh.currentUV(1).coordinates,state.mesh.currentUV(1).coordinates)
    }

    func testDeleteHiddenAndSharedUsers() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.sceneChange { s in
            s.duplicate(0)
            s.createMaterial("Shared")
            s.assign(1,slot:1)
            s.duplicate(1)
            s.mesh.objects[0].hidden = true
            s.mesh.objects[1].hidden = true
            s.hidden = [0]
            var m = MeshModifier(kind:.boolean)
            m.operandID = s.mesh.objects[1].id
            s.mesh.objects[0].modifiers = [m]
        }
        let ids = doc.mesh.objects.map(\.id)
        edit.selection = [2]
        edit.armed = true
        edit.start(.move)
        edit.deleteObject(ids[1])
        XCTAssertEqual(doc.mesh.objects.map(\.id),[ids[0],ids[2]])
        XCTAssertTrue(edit.selection.isEmpty)
        XCTAssertNil(doc.mesh.objects[0].modifiers?.first?.operandID)
        XCTAssertEqual(doc.mesh.materialUsers(1),[1])
        XCTAssertEqual(doc.activeMaterial,1)
        XCTAssertEqual(doc.hiddenMaterials,[0])
        edit.deleteObject(ids[2])
        XCTAssertEqual(doc.mesh.materialUsers(1),[])
        XCTAssertTrue(doc.mesh.validScene())
        edit.deleteObject(ids[0])
        XCTAssertTrue(doc.mesh.objects.isEmpty)
        XCTAssertTrue(try ProjectFile.decode(doc.projectData()).mesh.validScene())
        for _ in 0..<3 { edit.modelHistory(false) }
        XCTAssertEqual(doc.mesh.objects.map(\.id),ids)
        XCTAssertEqual(doc.mesh.objects[0].modifiers?.first?.operandID,ids[1])
    }

    func testDuplicateStaysInPlaceWithTransform() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.selection = [0]
        edit.setDetail(doc.mesh.objects[0].id,.move,axis:0,value:4)
        edit.sceneChange { $0.duplicate(0) }
        let mesh = doc.mesh
        let a = mesh.objects[0], b = mesh.objects[1]
        XCTAssertNotEqual(a.id,b.id)
        XCTAssertEqual(a.transform,b.transform)
        XCTAssertEqual(a.origin,b.origin)
        XCTAssertEqual(mesh.vertices[a.vertices].map(\.position),mesh.vertices[b.vertices].map(\.position))
        XCTAssertEqual(Set(edit.topology.corner).count,16)
    }

    func testExtrudeInPlaceScaleAndHistory() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        let original = doc.mesh
        edit.mode = .face
        edit.selection = [0]
        edit.beginSurface(.extrude)
        edit.extrudeInPlace()
        XCTAssertEqual(edit.action,.scale)
        XCTAssertEqual(edit.selection,[0])
        XCTAssertEqual(doc.mesh.indices.count,original.indices.count+24)
        XCTAssertEqual(Set(doc.mesh.vertices.map(\.position)),Set(original.vertices.map(\.position)))
        let saved = try ProjectFile.decode(doc.projectData()).mesh
        let topo = EditTopology(saved)
        XCTAssertEqual(Set(topo.corner).count,12)
        XCTAssertTrue(topo.sideMap().allSatisfy { $0.count == 2 })
        edit.update(0.5)
        edit.endAdjustment()
        let positions = Set(doc.mesh.vertices.map(\.position))
        XCTAssertTrue(positions.isSuperset(of:Set(original.vertices.map(\.position))))
        XCTAssertEqual(positions.count,12)
        XCTAssertTrue(EditTopology(doc.mesh).sideMap().allSatisfy { $0.count == 2 })
        edit.modelHistory(false)
        XCTAssertEqual(doc.mesh.indices,saved.indices)
        XCTAssertEqual(Set(edit.topology.corner).count,12)
        edit.modelHistory(false)
        XCTAssertEqual(doc.mesh.indices,original.indices)
        edit.modelHistory(true)
        XCTAssertEqual(Set(edit.topology.corner).count,12)
    }

    func testEdgeRimCanMoveAlone() throws {
        var mesh = PrimitiveShape.plane.mesh(size:2,segments:4)
        mesh.ensureScene("Plane")
        let added = try EditTopology(mesh).extrude(mesh,mode:.edge,selected:[0],distance:0,axis:nil,individual:false,slot:0)
        let topo = EditTopology(added.mesh)
        let ids = topo.targets(.edge,added.selection)
        XCTAssertEqual(ids.count,2)
        let moved = topo.transform(added.mesh,targets:ids,action:.move,axes:[2],value:1)
        XCTAssertTrue(Set(moved.vertices.map(\.position)).isSuperset(of:Set(mesh.vertices.map(\.position))))
        XCTAssertEqual(Set(moved.vertices.map(\.position)).count,6)
    }

    func testLegacyCropWireRoundTrip() throws {
        var graph = NodeGraph.empty()
        let id = graph.add(.uvMapping,at:.zero)
        let target = graph.add(.math,at:.zero)
        let k = try XCTUnwrap(graph.nodes.firstIndex { $0.id == id })
        graph.nodes[k].params["cropRight"] = .float(0.25)
        graph.links.append(NodeLink(from:id,fromSocket:"Cropped",to:target,toSocket:"A"))
        let read = try JSONDecoder().decode(NodeGraph.self,from:JSONEncoder().encode(graph))
        let node = try XCTUnwrap(read.node(id))
        XCTAssertEqual(node.spec.outputs.map(\.name),["Coords"])
        let link = try XCTUnwrap(read.links.first)
        XCTAssertEqual(link.fromSocket,"Value")
        let mask = try XCTUnwrap(read.node(link.from))
        XCTAssertEqual(mask.spec.outputs.map(\.name),["Value"])
        XCTAssertEqual(NodeParams.pack(mask).f[5].x,0.25)
        XCTAssertEqual(NodeKind.uvMapping.spec.outputs.map(\.name),["Coords"])
    }
}
