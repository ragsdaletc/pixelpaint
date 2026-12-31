import XCTest
import simd
@testable import PixelPaint

final class Build87Tests: XCTestCase {
    func testDetailsAbsoluteValuesAndHistory() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.expandedObjects = true
        e.addPrimitive(.cube, size: 1, segments: 8)
        let id = doc.mesh.objects[1].id
        e.setDetail(id,.move,axis:1,value:-4)
        e.setDetail(id,.rotate,axis:2,value:45)
        e.setDetail(id,.scale,axis:0,value:3)
        e.setDetail(id,.scale,axis:0,value:2)
        XCTAssertEqual(e.objectDetails(1).position,[0,-4,0])
        XCTAssertEqual(e.objectDetails(1).degrees.z,45,accuracy:0.001)
        XCTAssertEqual(e.objectDetails(1).scale.x,2,accuracy:0.001)
        doc.performUndo()
        XCTAssertEqual(e.objectDetails(1).scale.x,3,accuracy:0.001)
        doc.performRedo()
        XCTAssertEqual(e.objectDetails(1).scale.x,2,accuracy:0.001)
        e.select(0)
        XCTAssertEqual(e.selectionOrder.last,0)
        XCTAssertTrue(e.expandedObjects)
    }

    func testPathOnlyRoundTripAndBevel() throws {
        let doc = PaintDocument()
        doc.newModelProject()
        let e = ModelEdit(doc)
        e.beginCurve(preset:.circle)
        e.endCurve(save:true)
        XCTAssertTrue(e.expandedObjects)
        let path = try XCTUnwrap(doc.mesh.objects.first)
        XCTAssertTrue(path.isPath)
        XCTAssertFalse(path.group)
        XCTAssertTrue(doc.mesh.indices.isEmpty)
        XCTAssertFalse(doc.mesh.vertices.isEmpty)
        let saved = try ProjectFile.decode(doc.projectData()).mesh
        XCTAssertEqual(saved.objects.first?.curveRecipe,path.curveRecipe)
        e.beginCurve(index:0)
        e.drawing?.recipe.bevel = true
        e.endCurve(save:true)
        XCTAssertFalse(doc.mesh.indices.isEmpty)
        XCTAssertEqual(e.selectedCurve,0)
        XCTAssertEqual(doc.mesh.objects.first?.id,path.id)
        let slots = doc.materials.count
        e.beginCurve(index:0)
        e.drawing?.recipe.bevel = false
        e.endCurve(save:true)
        XCTAssertTrue(doc.mesh.indices.isEmpty)
        e.beginCurve(index:0)
        e.drawing?.recipe.bevel = true
        e.endCurve(save:true)
        XCTAssertEqual(doc.materials.count,slots)
        e.convertCurve()
        XCTAssertNil(e.selectedCurve)
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects.first?.liveCurve,true)
    }

    func testLinkedArrayTracksPathAndTransform() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.beginCurve(preset:.line)
        e.endCurve(save:true)
        let id = try XCTUnwrap(doc.mesh.objects.last?.id)
        e.setDetail(id,.move,axis:2,value:3)
        var mod = MeshModifier(kind:.array)
        mod.pathObjectID = id
        mod.usePath = true
        mod.count = 2
        e.changeModifiers(0) { $0.append(mod) }
        let base = doc.mesh.vertices[0].position
        let result = try doc.mesh.evaluated()
        XCTAssertEqual(result.vertices[0].position,base + SIMD3(-0.5,3,0))
        e.beginCurve(index:1)
        e.drawing?.place([-2,3,0],at:0)
        let live = try XCTUnwrap(e.curvePreview?.mesh)
        XCTAssertEqual(live.vertices[0].position,base + SIMD3(-2,3,0))
        XCTAssertEqual(doc.mesh.vertices[0].position,base)
        e.endCurve(save:true)
        XCTAssertEqual(try doc.mesh.evaluated().vertices[0].position,base + SIMD3(-2,3,0))
    }

    func testVisibilityHidesBothHalvesOfQuadsWithoutChangingMesh() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        let indices = doc.mesh.indices
        e.mode = .face
        e.selection = [0]
        e.hideSelectedFaces()
        XCTAssertTrue(e.selection.isEmpty)
        var count = 0
        e.visibleTriangles { _,_,_ in count += 1 }
        XCTAssertEqual(count,indices.count/3 - 2)
        e.selectUsing(.all)
        XCTAssertFalse(e.selection.contains(0))
        let mesh = doc.mesh
        let ranges = mesh.submeshes.flatMap { e.faceVisibility.ranges($0,item:mesh.objects[0]) }
        XCTAssertEqual(ranges.reduce(0) { $0 + $1.count },indices.count-6)
        e.faceVisibility.reveal()
        e.selectUsing(.all)
        XCTAssertTrue(e.selection.contains(0))
        XCTAssertEqual(doc.mesh.indices,indices)
    }

    func testUnusedSocketsRespectOperationAndPreserveWires() throws {
        var g = NodeGraph.empty()
        let m = g.add(.math,at:.zero)
        let v = g.add(.value,at:.zero)
        try g.connect(NodeLink(from:v,fromSocket:"Value",to:m,toSocket:"B"))
        let k = try XCTUnwrap(g.nodes.firstIndex { $0.id == m })
        for op in ["abs","floor","sin","cos","fraction","sign","negate","clamp"] {
            g.nodes[k].set("op",.option(op))
            XCTAssertEqual(NodeSockets.visibleInputs(g.nodes[k]).map(\.name),["A"])
        }
        g.nodes[k].set("op",.option("smoothstep"))
        XCTAssertEqual(NodeSockets.visibleInputs(g.nodes[k]).map(\.name),["A","B"])
        XCTAssertEqual(g.link(into:m,socket:"B")?.from,v)
        let vector = g.add(.vectorMath,at:.zero)
        var n = try XCTUnwrap(g.node(vector))
        for op in ["length","normalize","rotate","scale"] {
            n.set("op",.option(op))
            XCTAssertFalse(NodeSockets.visibleInputs(n).contains { $0.name == "B" })
        }
        let image = g.add(.image,at:.zero)
        var texture = try XCTUnwrap(g.node(image))
        texture.set("projection",.option("Triplanar"))
        XCTAssertEqual(NodeSockets.visibleInputs(texture).map(\.name),["Color"])
        texture.set("projection",.option("UV"))
        XCTAssertEqual(NodeSockets.visibleInputs(texture).map(\.name),["Coords","Color"])
    }
}
