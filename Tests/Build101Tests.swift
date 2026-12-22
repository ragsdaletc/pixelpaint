import XCTest
import simd
@testable import PixelPaint

final class Build101Tests:XCTestCase {
    func testStackTransformedAndMirroredIslands() throws {
        var mesh = PrimitiveShape.plane.mesh(size:1,segments:4)
        mesh.ensureScene("Panel")
        let chart = UVChart(mesh,material:mesh.submeshes[0].materialIndex,topo:EditTopology(mesh))
        let corners = try XCTUnwrap(chart.groups.values.first)
        let vertices = Set(corners.map { chart.vertex[$0] }).sorted()
        XCTAssertEqual(vertices.count,4)
        var points = chart.coordinates
        points[vertices[0]] += UVPoint(0.11,0.27)
        let base = try XCTUnwrap(IslandShape(chart,corners,points))
        let rotated = points.map { UVPoint(-$0.y,$0.x)*3+UVPoint(0.1,0.3) }
        let aligned = try XCTUnwrap(IslandShape(chart,corners,rotated))
        XCTAssertNotNil(aligned.mapping(to:base,mirror:false))
        let mirror = try XCTUnwrap(IslandShape(chart,corners,rotated.map { UVPoint(-$0.x,$0.y) }))
        XCTAssertNil(mirror.mapping(to:base,mirror:false))
        XCTAssertNotNil(mirror.mapping(to:base,mirror:true))
        points[vertices[1]].x += 0.2
        XCTAssertNil(IslandShape(chart,corners,points)?.mapping(to:base,mirror:true))
    }

    func testHierarchyOrderParentAndCycleGuard() throws {
        let doc = PaintDocument()
        doc.changeScene { state in
            state.duplicate(0)
            state.duplicate(0)
        }
        var mesh = doc.mesh
        mesh.placeObjects([1,2],by:0,zone:-1)
        XCTAssertEqual(mesh.objects.map(\.hierarchyRank),[2,0,1])
        mesh.placeObjects([1,2],by:0,zone:0)
        XCTAssertEqual(mesh.branch([0]),[0,1,2])
        mesh.placeObjects([0],by:1,zone:0)
        XCTAssertNil(mesh.objects[0].parent)
        XCTAssertTrue(mesh.validScene())
        XCTAssertEqual(mesh.indices,doc.mesh.indices)
    }

    func testPrimitiveKeepsTransformWhileAdjusting() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.plane,size:1,segments:4)
        let id = try XCTUnwrap(edit.creation?.id)
        XCTAssertTrue(edit.armed)
        edit.setDetail(id,.move,axis:0,value:3)
        edit.setDetail(id,.scale,axis:0,value:2,uniform:true)
        edit.adjustPrimitive(id:id,size:2,segments:4,options:ShapeOptions(divisions:3))
        let item = try XCTUnwrap(doc.mesh.objects.last)
        XCTAssertEqual(item.indices.count,54)
        XCTAssertEqual(ObjectDetails(item).position.x,3,accuracy:0.001)
        XCTAssertEqual(ObjectDetails(item).scale,SIMD3<Float>(repeating:2))
        XCTAssertEqual(try XCTUnwrap(doc.mesh.vertices[item.vertices].map { $0.position.x }.max()),5,accuracy:0.001)
    }

    func testMixedProfileAndFileReplacement() throws {
        var profile = CurvePath(points:[[0,0],[1,0],[1,1]],smooth:false)
        XCTAssertEqual(try profile.samples().count,3)
        profile.handleOverrides = [1]
        XCTAssertGreaterThan(try profile.samples().count,3)
        profile.shiftHandles(at:0,by:1)
        XCTAssertTrue(profile.automatic(2))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try Data([0]).write(to:url)
        try ProjectFile.overwrite(JSONEncoder().encode(profile),at:url)
        XCTAssertEqual(try JSONDecoder().decode(CurvePath.self,from:Data(contentsOf:url)),profile)
    }
}
