import XCTest
@testable import PixelPaint

final class Build12Tests: XCTestCase {
    func testSourceReplacementAndRelinking() throws {
        let doc = PaintDocument()
        doc.addFillLayer()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let original = PixelImage(width: 64, height: 16, fill: SIMD4(10, 20, 30, 255))
        doc.assignSource(original, channel: .baseColor, layer: id)
        doc.assignSource(original, channel: .roughness, layer: id)
        var independent = TextureMapping()
        independent.offsetU = 0.25
        doc.setMapping(independent, layer: id, channel: .roughness)
        let before = m.activeLayer?.images[.roughness]
        var shared = TextureMapping()
        shared.tileU = 3
        doc.setMapping(shared, layer: id)
        XCTAssertTrue(m.activeLayer?.images[.roughness] === before)
        let replacement = PixelImage(width: 8, height: 4, fill: SIMD4(80, 80, 80, 255))
        doc.assignSource(replacement, channel: .roughness, layer: id)
        XCTAssertEqual(m.activeLayer?.overrides[.roughness], independent)
        let saved = try ProjectFile.decode(doc.projectData())
        let layer = try XCTUnwrap(saved.materials[doc.activeMaterial].activeLayer)
        XCTAssertEqual(layer.sources[.baseColor]?.width, 64)
        XCTAssertEqual(layer.sources[.roughness]?.height, 4)
        XCTAssertEqual(layer.images[.roughness]?.width, m.width)
        XCTAssertEqual(layer.mapping, shared)
        XCTAssertEqual(layer.overrides[.roughness], independent)
        doc.linkSource(.roughness, layer: id)
        XCTAssertNil(m.activeLayer?.overrides[.roughness])
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.overrides[.roughness], independent)
        doc.resizeActive(width: 16, height: 32)
        XCTAssertEqual(m.activeLayer?.sources[.baseColor]?.width, 64)
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.width, 16)
    }

    func testOldFileAndScalarSource() throws {
        let doc = PaintDocument()
        var data = try doc.projectData()
        data[4] = 4
        let loaded = try ProjectFile.decode(data)
        XCTAssertTrue(loaded.materials[0].layers.allSatisfy { $0.sources.isEmpty })
        let gray = PaintDocument.sourceImage((1, 1, [139, 46, 46, 200]), channel: .ao)
        XCTAssertEqual(gray.get(0, 0), SIMD4(66, 66, 66, 200))
    }

    func testBudgetRetainsLatestUndo() {
        let doc = PaintDocument()
        doc.undo.byteBudget = 1
        doc.addLayer()
        let first = doc.activeMaterialObject.activeLayerID
        doc.addLayer()
        doc.performUndo()
        XCTAssertEqual(doc.activeMaterialObject.activeLayerID, first)
        XCTAssertFalse(doc.canUndo)
        doc.performRedo()
        XCTAssertTrue(doc.canUndo)
    }

    func testTriplanarConstant() throws {
        let map = PositionMap(mesh: .sampleCube(), materialIndex: 0, width: 16, height: 16)
        let i = try XCTUnwrap(map.covered.firstIndex(of: true))
        let pixel = SIMD4<UInt8>(55, 77, 99, 255)
        let source = PixelImage(width: 4, height: 2, fill: pixel)
        var t = TextureMapping()
        t.projection = .triplanar
        let out = t.render([.baseColor: source], width: 16, height: 16, map: map, center: .zero, extent: 2)
        XCTAssertEqual(out[.baseColor]?.get(i % 16, i / 16), pixel)
    }
}
