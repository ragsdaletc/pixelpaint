import XCTest
import simd
@testable import PixelPaint

final class Build94Tests:XCTestCase {
    func testFaceSlotsAndUndo() throws {
        let doc = PaintDocument()
        let original = doc.mesh
        let topo = EditTopology(original)
        doc.changeScene {
            $0.createMaterial("Trim")
            $0.assignFaces([0,4],topology:topo,slot:1)
        }
        XCTAssertEqual(doc.mesh.indices,original.indices)
        XCTAssertEqual(doc.mesh.submeshes.filter { $0.materialIndex == 1 }.map(\.indexCount),[6,6])
        XCTAssertTrue(doc.mesh.validQuads())
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.selectMaterialFaces(1,remove:false)
        XCTAssertEqual(edit.selection,[0,4])
        edit.selectMaterialFaces(1,remove:true)
        XCTAssertTrue(edit.selection.isEmpty)
        edit.discardSelectionHistory()
        let saved = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(saved.mesh.slots(0),[1,0])
        doc.performUndo()
        XCTAssertEqual(doc.materials.count,1)
        XCTAssertEqual(doc.mesh.submeshes.count,1)
        doc.performRedo()
        XCTAssertEqual(doc.activeMaterialObject.name,"Trim")
    }

    func testMaterialRenameDeleteAndRestore() throws {
        let doc = PaintDocument()
        let before = doc.activeMaterialObject.name
        doc.changeScene { $0.mesh.materialNames[0] = "Metal" }
        XCTAssertEqual(doc.materials[0].name,"Metal")
        doc.performUndo()
        XCTAssertEqual(doc.materials[0].name,before)
        doc.performRedo()
        doc.changeScene {
            $0.createMaterial("Plastic")
            $0.createMaterial("Glass")
            $0.assign(0,slot:2)
            $0.hidden = [2]
        }
        doc.changeScene { $0.removeMaterial(0,replacingWith:1) }
        XCTAssertEqual(doc.activeMaterial,1)
        XCTAssertEqual(doc.hiddenMaterials,[1])
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,1)
        doc.performUndo()
        XCTAssertEqual(doc.materials.map(\.name),["Metal","Plastic","Glass"])
        XCTAssertEqual(doc.mesh.submeshes.first?.materialIndex,2)
    }

    func testSharedAndSingleUserMaterials() throws {
        let doc = PaintDocument()
        doc.changeScene { $0.duplicate(0) }
        XCTAssertEqual(doc.mesh.materialUsers(0),[0,1])
        let m = doc.activeMaterialObject
        let source = LayerNode.paint(name:"Source",width:32,height:32)
        var above = LayerNode.paint(name:"Top",width:32,height:32)
        var graph = NodeGraph.empty()
        let link = graph.add(.layerInput,at:.zero)
        let k = try XCTUnwrap(graph.nodes.firstIndex { $0.id == link })
        graph.nodes[k].params["layer"] = .layer(source.id)
        above.nodeGraph = graph
        above.locked = true
        m.layers = [above,source]
        m.activeLayerID = source.id
        doc.changeScene { $0.detachMaterial(1,name:"Copy") }
        XCTAssertEqual(doc.mesh.materialUsers(0),[0])
        XCTAssertEqual(doc.mesh.materialUsers(1),[1])
        let copy = doc.activeMaterialObject
        XCTAssertNotEqual(m.activeLayerID,copy.activeLayerID)
        XCTAssertTrue(copy.layers[0].locked)
        XCTAssertEqual(copy.layers[0].nodeGraph?.nodes.first { $0.kind == .layerInput }?.params["layer"],.layer(copy.layers[1].id))
        let pixels = try XCTUnwrap(copy.layers[1].images[.baseColor])
        pixels.set(0,0,[255,0,0,255])
        XCTAssertNotEqual(pixels.get(0,0),source.images[.baseColor]?.get(0,0))
    }

    func testUVSwitchPinsGroupsUndoAndFile() throws {
        let doc = PaintDocument()
        var mesh = doc.mesh
        let initial = mesh.currentUV(0)
        var second = initial
        second.name = "Lightmap"
        second.coordinates = second.coordinates.map { $0*0.5 }
        second.marks = UVMarks(count:mesh.indices.count,cuts:[1],pins:[0])
        mesh.objects[0].otherUVs = [second]
        mesh.objects[0].vertexGroups = [PointGroup(name:"Corner",corners:[0,3])]
        try mesh.activateUV(0,map:0)
        doc.changeScene { $0.mesh = mesh }
        let file = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(file.mesh.currentUV(0),second)
        XCTAssertEqual(file.mesh.objects[0].otherUVs,[initial])
        let edit = ModelEdit(doc)
        let group = try XCTUnwrap(file.mesh.objects[0].vertexGroups?.first)
        edit.groupSelection(0,group:group,remove:false)
        XCTAssertEqual(edit.selection,[edit.topology.points[0]])
        edit.discardSelectionHistory()
        doc.performUndo()
        XCTAssertEqual(doc.mesh.currentUV(0),initial)
        doc.performRedo()
        XCTAssertEqual(doc.mesh.currentUV(0),second)
        try mesh.activateUV(0,map:0)
        XCTAssertEqual(mesh.currentUV(0),initial)
    }

    func testGLBSecondaryUVAndExportToggles() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        var map = mesh.currentUV(0)
        map.name = "Lightmap"
        map.coordinates = map.coordinates.map { $0*0.25 }
        mesh.objects[0].otherUVs = [map]
        var array = MeshModifier(kind:.array)
        array.exportEnabled = false
        mesh.objects[0].modifiers = [array]
        XCTAssertEqual(try mesh.evaluated().indices.count,72)
        let result = try mesh.evaluated(exporting:true)
        XCTAssertEqual(result.indices.count,36)
        let material = GLBWriter.MaterialImages(name:"Cube",alphaMask:false,emissiveStrength:1)
        let data = try GLBWriter.write(mesh:result,materials:[material])
        let loaded = try GLTFLoader.load(data,sidecars:[:])
        XCTAssertEqual(loaded.objects.first?.otherUVs?.first?.coordinates,map.coordinates)
        mesh.objects[0].excludeFromExport = true
        XCTAssertThrowsError(try GLBWriter.write(mesh:mesh,materials:[material]))
    }
}

extension Build94Tests {
    func testProjectionAndUVSwitchKeepObjectsAndPaths() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        var recipe = CurveSurface(path:CurvePath(points:[[0,0],[1,0]]))
        recipe.bevel = false
        let part = try recipe.pathGeometry()
        mesh.appendItem(part.objects[0],from:part)
        var map = mesh.currentUV(0)
        map.name = "Backup"
        mesh.objects[0].otherUVs = [map]
        var projected = AutoUV.generate(mesh,textureSize:128)
        XCTAssertTrue(projected.validScene())
        XCTAssertEqual(projected.objects.map(\.id),mesh.objects.map(\.id))
        try projected.activateUV(0,map:0)
        XCTAssertTrue(projected.validScene())
        XCTAssertEqual(projected.currentUV(0),map)
        XCTAssertEqual(projected.objects[1].vertices.count,part.vertices.count)
    }

    func testCornerDataAfterDeletingFace() throws {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Cube")
        let data = mesh.currentUV(0)
        mesh.objects[0].otherUVs = [data]
        mesh.objects[0].vertexGroups = [PointGroup(name:"Test",corners:[0,6,7])]
        var builder = MeshBuilder(mesh,slot:0)
        builder.removed = [0,1]
        let result = try builder.build().mesh
        XCTAssertEqual(result.objects[0].otherUVs?.first?.coordinates,Array(data.coordinates.dropFirst(6)))
        XCTAssertEqual(result.objects[0].vertexGroups?.first?.corners,[0,1])
    }
}
