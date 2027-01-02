import XCTest
import simd
@testable import PixelPaint

final class Build127Tests: XCTestCase {
    func testHingeRoundTrip() throws {
        var m = MeshData.sampleCube()
        m.ensureScene("Body")
        var copy = m.objects[0]
        copy.id = UUID()
        let body = m
        m.appendItem(copy,from:body)
        m.objects[0].name = "Body"
        let parent = m.objects[0].id
        m.objects[1].name = "Lid"
        m.objects[1].parent = parent
        m.objects[0].origin = SIMD3(1,2,3)
        m.objects[0].orientation = simd_quatf(angle:0.4,axis:SIMD3(0,1,0)).vector
        m.objects[1].origin = SIMD3(0,1,-1)
        m.objects[1].collisionBox = true
        m.objects[1].attachmentName = "Hinge"
        m.objects[1].sharedUV = true
        m.objects[1].uvName = "Paint"
        var second = m.currentUV(1)
        second.name = "Bake"
        second.shared = false
        m.objects[1].otherUVs = [second]
        let material = GLBWriter.MaterialImages(name:"Shared",alphaMask:false,emissiveStrength:1)
        let result = try GLTFLoader.load(GLBWriter.write(mesh:m,materials:[material],preserveParts:true),sidecars:[:])
        XCTAssertTrue(result.validScene())
        XCTAssertEqual(result.objects.map(\.name),["Body","Lid"])
        let lid = try XCTUnwrap(result.objects.last)
        XCTAssertEqual(lid.parent,result.objects.first?.id)
        XCTAssertEqual(lid.attachmentName,"Hinge")
        XCTAssertEqual(lid.collisionBox,true)
        XCTAssertEqual(lid.uvName,"Paint")
        XCTAssertEqual(lid.sharedUV,true)
        XCTAssertEqual(lid.otherUVs?.first?.name,"Bake")
        XCTAssertEqual(lid.otherUVs?.first?.shared,false)
        let pivot = try XCTUnwrap(lid.origin)
        XCTAssertLessThan(simd_distance(pivot,SIMD3(0,1,-1)),0.0001)
        XCTAssertEqual(m.indices.count,result.indices.count)
        for (a,b) in zip(m.indices,result.indices) {
            XCTAssertLessThan(simd_distance(m.vertices[Int(a)].position,result.vertices[Int(b)].position),0.0001)
        }
        let combined = try GLTFLoader.load(GLBWriter.write(mesh:m,materials:[material],preserveParts:false),sidecars:[:])
        XCTAssertEqual(combined.objects.count,1)
    }

    func testReportRespectsExportVisibility() {
        var mesh = MeshData.sampleCube()
        mesh.ensureScene("Chest")
        let before = AssetReview(mesh,reduced:false)
        XCTAssertEqual(before.triangles,mesh.indices.count/3)
        XCTAssertEqual(before.parts.count,1)
        mesh.objects[0].excludeFromExport = true
        XCTAssertNotNil(AssetReview(mesh,reduced:false).failure)
    }
}
