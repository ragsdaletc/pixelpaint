import XCTest
import simd
@testable import PixelPaint

final class TriangleFillTests: XCTestCase {
    private func vertex(_ x: Float, _ y: Float, _ z: Float, uv: SIMD2<Float>) -> Vertex {
        Vertex(position: SIMD3(x, y, z), normal: SIMD3(0, 0, 1), uv: uv)
    }

    /// Material 0: two triangles split on the diagonal of a unit UV square (t0 below it, t1 above it),
    /// then a degenerate triangle (t2) with equal UVs. Material 1: one triangle (t3).
    private func makeMesh() -> MeshData {
        let v = [
            vertex(0, 0, 0, uv: SIMD2(0, 0)), vertex(1, 0, 0, uv: SIMD2(1, 0)),
            vertex(1, 1, 0, uv: SIMD2(1, 1)), vertex(0, 1, 0, uv: SIMD2(0, 1)),
            vertex(0, 0, 0, uv: SIMD2(0.6, 0.6)), vertex(1, 0, 0, uv: SIMD2(0.6, 0.6)),
            vertex(1, 1, 0, uv: SIMD2(0.6, 0.6)),
        ]
        var mesh = MeshData()
        mesh.vertices = v
        mesh.indices = [0, 1, 2, 0, 2, 3, 4, 5, 6, 0, 1, 2]
        mesh.submeshes = [Submesh(indexStart: 0, indexCount: 9, materialIndex: 0),
                          Submesh(indexStart: 9, indexCount: 3, materialIndex: 1)]
        mesh.materialNames = ["a", "b"]
        return mesh
    }

    func testTrianglePickedByUV() {
        let mesh = makeMesh()
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.1), position: .zero), 0)
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.1, 0.9), position: .zero), 1)
    }

    func testOverlappingUVsPickNearest3D() {
        var mesh = MeshData()
        mesh.vertices = [
            vertex(0, 0, 0, uv: SIMD2(0, 0)), vertex(1, 0, 0, uv: SIMD2(1, 0)), vertex(0, 1, 0, uv: SIMD2(0, 1)),
            vertex(0, 0, 1, uv: SIMD2(0, 0)), vertex(1, 0, 1, uv: SIMD2(1, 0)), vertex(0, 1, 1, uv: SIMD2(0, 1)),
        ]
        mesh.indices = [0, 1, 2, 3, 4, 5]
        mesh.submeshes = [Submesh(indexStart: 0, indexCount: 6, materialIndex: 0)]
        let hit = TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.2), position: SIMD3(0.2, 0.2, 0.9))
        XCTAssertEqual(hit, 1)
        let low = TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.2), position: SIMD3(0.2, 0.2, 0.1))
        XCTAssertEqual(low, 0)
    }

    func testTexelsAreHardCenters() {
        let mesh = makeMesh()
        let texels = TriangleFill.texels(ofTriangle: 0, in: mesh, width: 4, height: 4)
        XCTAssertTrue(texels.contains(0 * 4 + 3))
        XCTAssertFalse(texels.contains(3 * 4 + 0))
        XCTAssertEqual(texels.count, 10)
        XCTAssertEqual(Set(texels).count, texels.count)
    }

    func testDegenerateTriangleFillsOneTexel() {
        let mesh = makeMesh()
        XCTAssertEqual(TriangleFill.texels(ofTriangle: 2, in: mesh, width: 4, height: 4), [2 * 4 + 2])
    }

    /// t0 has a proper UV footprint; t1's UVs collapsed to one point, far away in 3D.
    private func makeCollapsedMesh() -> MeshData {
        var mesh = MeshData()
        mesh.vertices = [
            vertex(0, 0, 0, uv: SIMD2(0, 0)), vertex(1, 0, 0, uv: SIMD2(0.5, 0)), vertex(0, 1, 0, uv: SIMD2(0, 0.5)),
            vertex(5, 5, 5, uv: SIMD2(0.9, 0.9)), vertex(6, 5, 5, uv: SIMD2(0.9, 0.9)),
            vertex(5, 6, 5, uv: SIMD2(0.9, 0.9)),
        ]
        mesh.indices = [0, 1, 2, 3, 4, 5]
        mesh.submeshes = [Submesh(indexStart: 0, indexCount: 6, materialIndex: 0)]
        mesh.materialNames = ["a"]
        return mesh
    }

    func testZeroUVAreaTriangleIsPickedByNearest3D() {
        let mesh = makeCollapsedMesh()
        let hit = TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.9, 0.9), position: SIMD3(5.2, 5.2, 5))
        XCTAssertEqual(hit, 1)
        XCTAssertEqual(TriangleFill.texels(ofTriangle: 1, in: mesh, width: 4, height: 4).count, 1)
        // A hit inside a real UV triangle still goes by UV.
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.1, 0.1), position: SIMD3(5, 5, 5)), 0)
    }

    func testPreferredTriangleIsTriedFirst() {
        let mesh = makeMesh()
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.1), position: .zero,
                                             preferring: 0), 0)
        // A preferred triangle that doesn't contain the UV (or is in another material) is ignored.
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.1, 0.9), position: .zero,
                                             preferring: 0), 1)
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.1), position: .zero,
                                             preferring: 3), 0)
    }

    func testTriangleOutsideMaterialIgnored() {
        let mesh = makeMesh()
        // t3 is in material 1; asking for material 0 never returns it, even where only it could match.
        let hit = TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.1), position: .zero)
        XCTAssertNotEqual(hit, 3)
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 1, uv: SIMD2(0.2, 0.1), position: .zero), 3)
        XCTAssertNil(TriangleFill.triangle(in: mesh, material: 2, uv: SIMD2(0.2, 0.1), position: .zero))
    }
}

extension TriangleFillTests {
    func testUVOnlyPickingSkipsEmptySpaceAndRespectsMaterial() {
        let mesh = makeMesh()
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.2, 0.8)), 1)
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 1, uv: SIMD2(0.8, 0.2)), 3)
        XCTAssertNil(TriangleFill.triangle(in: mesh, material: 1, uv: SIMD2(0.2, 0.8)))
        XCTAssertNil(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(-0.1, 0.2)))
        XCTAssertEqual(TriangleFill.triangle(in: mesh, material: 0, uv: SIMD2(0.5, 0.5), preferring: 1), 1)
    }
}
