import XCTest
import simd
@testable import PixelPaint

final class Build127Tests: XCTestCase {
    func testHingeRoundTrip() throws {
        var m = MeshData.sampleCube()
        m.ensureScene("Body")
        m.duplicate(0)
        m.objects[0].name = "Body"
        let parent = m.objects[0].id
        m.objects[1].name = "Lid"
        m.objects[1].parent = parent
        m.objects[0].origin = SIMD3(1,2,3)
        m.objects[0].orientation = simd_quatf(angle:0.4,axis:SIMD3(0,1,0)).vector
        m.objects[1].origin = SIMD3(0,1,-1)
        let material = GLBWriter.MaterialImages(name:"Shared",alphaMask:false,emissiveStrength:1)
        let result = try GLTFLoader.load(GLBWriter.write(mesh:m,materials:[material],preserveParts:true),sidecars:[:])
        XCTAssertTrue(result.validScene())
        XCTAssertEqual(result.objects.map(\.name),["Body","Lid"])
        let lid = try XCTUnwrap(result.objects.last)
        XCTAssertEqual(lid.parent,result.objects.first?.id)
        let pivot = try XCTUnwrap(lid.origin)
        XCTAssertLessThan(simd_distance(pivot,SIMD3(0,1,-1)),0.0001)
        XCTAssertEqual(m.indices.count,result.indices.count)
        for (a,b) in zip(m.indices,result.indices) {
            XCTAssertLessThan(simd_distance(m.vertices[Int(a)].position,result.vertices[Int(b)].position),0.0001)
        }
        let combined = try GLTFLoader.load(GLBWriter.write(mesh:m,materials:[material],preserveParts:false),sidecars:[:])
        XCTAssertEqual(combined.objects.count,1)
    }
}
