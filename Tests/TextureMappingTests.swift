import XCTest
@testable import PixelPaint

final class TextureMappingTests: XCTestCase {
    func testWrapAndBoxProjection() {
        var t = TextureMapping()
        XCTAssertEqual(t.wrapped(-0.25), 0.75)
        t.wrap = .mirror
        XCTAssertEqual(t.wrapped(-0.25), 0.25)
        XCTAssertEqual(t.wrapped(1.25), 0.75)
        t.wrap = .clamp
        XCTAssertEqual(t.wrapped(-1), 0)
        XCTAssertEqual(t.wrapped(2), 1)
        t.wrap = .clip
        XCTAssertNil(t.wrapped(-0.1))
        t.projection = .box
        let p = SIMD3<Float>(1, 2, 3)
        XCTAssertEqual(t.projected(p, normal: SIMD3(1, 0, 0)), SIMD2(3, -2))
        XCTAssertEqual(t.projected(p, normal: SIMD3(0, 1, 0)), SIMD2(1, 3))
        XCTAssertEqual(t.projected(p, normal: SIMD3(0, 0, 1)), SIMD2(1, -2))
    }

    func testSampling() {
        let img = PixelImage(width: 2, height: 2)
        for i in 0..<4 { img.set(i % 2, i / 2, SIMD4(UInt8(i + 1), 0, 0, 255)) }
        var t = TextureMapping()
        func sample() -> [UInt8] {
            let out = t.render([.baseColor: img], width: 2, height: 2, map: nil, center: .zero, extent: 1)
            return stride(from: 0, to: 16, by: 4).map { out[.baseColor]!.pixels[$0] }
        }
        XCTAssertEqual(sample(), [1, 2, 3, 4])
        t.angle = 90
        XCTAssertEqual(sample(), [3, 1, 4, 2])
        t.angle = 0
        t.offsetU = 0.5
        XCTAssertEqual(sample(), [2, 1, 4, 3])
        t.wrap = .clip
        XCTAssertEqual(sample(), [0, 1, 0, 3])
        t.offsetU = 0
        t.tileV = 3
        t.wrap = .tile
        XCTAssertEqual(sample(), [3, 4, 1, 2])
    }

    func testMappingLifecycle() throws {
        let d = PaintDocument()
        let m = d.activeMaterialObject
        let layer = LayerNode.paint(name: "Test", width: m.width, height: m.height)
        let source = try XCTUnwrap(layer.images[.baseColor])
        source.set(0, 0, SIMD4(repeating: 255))
        m.layers = [layer]
        m.activeLayerID = layer.id
        d.paintLayer(layer.id)
        var t = TextureMapping()
        t.offsetU = 0.5
        d.setMapping(t, layer: layer.id)
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.get(m.width / 2, 0).x, 255)
        XCTAssertTrue(Painter.targets(for: m, brush: d.brush, erasing: false).isEmpty)
        let back = try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(d)))
        let saved = back.materials[d.activeMaterial].activeLayer
        XCTAssertEqual(saved?.mapping, t)
        XCTAssertEqual(saved?.mappingSource?[.baseColor]?.pixels, source.pixels)
        d.setMapping(t, layer: layer.id, flatten: true)
        XCTAssertNil(m.activeLayer?.mappingSource)
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.get(m.width / 2, 0).x, 255)
        d.performUndo()
        XCTAssertEqual(m.activeLayer?.mapping, t)
        d.setMapping(TextureMapping(), layer: layer.id)
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.pixels, source.pixels)
        d.toggleLock(layer.id)
        d.setMapping(t, layer: layer.id)
        XCTAssertNil(m.activeLayer?.mappingSource)
    }
}

extension TextureMappingTests {
    func testPreviewCommitsOnceAndCancelsCleanly() throws {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        doc.addLayer()
        let id = try XCTUnwrap(m.activeLayerID)
        doc.undo.clear()
        doc.refreshUndoState()
        var t = TextureMapping()
        for i in 1...20 {
            t.angle = Float(i)
            doc.previewMapping(t, layer: id)
        }
        XCTAssertFalse(doc.canUndo)
        XCTAssertEqual(m.activeLayer?.mapping, TextureMapping())
        XCTAssertEqual(m.mappingPreview?.settings, t)
        doc.endMappingPreview(layer: id, commit: true)
        XCTAssertNil(m.mappingPreview)
        XCTAssertEqual(m.activeLayer?.mapping, t)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.mapping, TextureMapping())
        XCTAssertFalse(doc.canUndo)
        doc.previewMapping(t, layer: id)
        doc.endMappingPreview(layer: id, commit: false)
        XCTAssertNil(m.mappingPreview)
        XCTAssertFalse(doc.canUndo)
    }
}
