import XCTest
import simd
@testable import PixelPaint

final class ModelMapsTests: XCTestCase {
    private func makeMap() -> PositionMap {
        PositionMap(mesh: MeshData.sampleCube(), materialIndex: 0, width: 32, height: 32)
    }

    /// True when some spatial neighbor of texel i has a clearly different normal.
    private func touchesEdge(_ pm: PositionMap, _ i: Int) -> Bool {
        var found = false
        let radius = 2.5 * pm.texelWorldSize
        pm.forEachCandidate(near: pm.positions[i], radius: radius) { j in
            if simd_length(pm.positions[j] - pm.positions[i]) > radius { return }
            if pm.covered[j], simd_dot(pm.normals[j], pm.normals[i]) < 0.5 { found = true }
        }
        return found
    }

    func testPositionIsInTexels() {
        let pm = makeMap()
        let data = ModelMapData.build(mesh: MeshData.sampleCube(), positionMap: pm)
        guard let i = pm.covered.firstIndex(of: true) else { return XCTFail("no covered texel") }
        let expected = pm.positions[i] / pm.texelWorldSize
        XCTAssertLessThan(simd_length(data.positionTexels[i] - expected), 1e-3)
    }

    func testCurvatureFlatFaceIsHalf() {
        let pm = makeMap()
        let c = CurvatureBaker.bake(pm)
        var checked = 0
        for i in 0..<(pm.width * pm.height) where pm.covered[i] && !touchesEdge(pm, i) {
            XCTAssertEqual(c[i], 0.5, accuracy: 0.05)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }

    func testCurvatureCubeEdgeIsConvex() {
        let pm = makeMap()
        let c = CurvatureBaker.bake(pm)
        var best: Float = 0.5
        for i in 0..<(pm.width * pm.height) where pm.covered[i] && touchesEdge(pm, i) {
            best = max(best, c[i])
        }
        XCTAssertGreaterThan(best, 0.6)
    }

    func testIslandValueDeterministic() {
        XCTAssertEqual(ModelMapData.islandValue(7), ModelMapData.islandValue(7))
        XCTAssertNotEqual(ModelMapData.islandValue(0), ModelMapData.islandValue(1))
        XCTAssertEqual(ModelMapData.islandValue(-1), 0)
        let v = ModelMapData.islandValue(12345)
        XCTAssertTrue(v >= 0 && v <= 1)
    }

    func testUncoveredTexelsAreNeutral() {
        let pm = makeMap()
        let c = CurvatureBaker.bake(pm)
        var checked = 0
        for i in 0..<(pm.width * pm.height) where !pm.covered[i] {
            XCTAssertEqual(c[i], 0.5)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }
}
