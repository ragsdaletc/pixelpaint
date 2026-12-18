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

extension Build12Tests {
    func testTextureFillAndParameterHistory() throws {
        let doc = PaintDocument()
        doc.addTextureFill()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        XCTAssertEqual(m.activeLayer?.mask?.get(0, 0).x, 255)
        doc.setFillConstant(SIMD4(repeating: 0.25), channel: .roughness, layer: id)
        let source = PixelImage(width: 2, height: 1)
        source.set(0, 0, SIMD4(repeating: 255))
        doc.assignSource(source, channel: .baseColor, layer: id)
        doc.undo.clear()
        doc.undo.byteBudget = 1
        var t = TextureMapping()
        t.offsetU = 0.5
        doc.setMapping(t, layer: id)
        t.offsetU = 0.25
        doc.setMapping(t, layer: id)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.mapping.offsetU, 0.5)
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.get(0, 0).x, 0)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.images[.baseColor]?.get(0, 0).x, 255)
        doc.performRedo()
        XCTAssertEqual(m.activeLayer?.mapping.offsetU, 0.5)
        XCTAssertEqual(m.activeLayer?.images[.roughness]?.get(0, 0).x, 64)
    }

    func testPackedGLB() throws {
        let channels = Dictionary(uniqueKeysWithValues: Channel.allCases.map { ($0, [UInt8](repeating: 255, count: 4)) })
        let maps = MaterialMaps(width: 1, height: 1, channels: channels, normal: [128, 128, 255, 255])
        let images = Exporter.pack(maps, preset: .gltf, prefix: "Test")
        let pngs = try images.map { try XCTUnwrap(Exporter.png($0)) }
        let mat = GLBWriter.MaterialImages(name: "Test", baseColor: pngs[0], orm: pngs[1],
            normal: pngs[2], emissive: pngs[3], alphaMask: false, emissiveStrength: 1)
        let data = try GLBWriter.write(mesh: .sampleCube(), materials: [mat])
        XCTAssertEqual(Array(data.prefix(4)), Array("glTF".utf8))
    }
}

extension Build12Tests {
    // A repeatable CPU timing for material commits, separate from Metal slider previews.
    func testMaterialStackCommitTiming() throws {
        let d = PaintDocument()
        d.resizeActive(width: 512, height: 512)
        let source = PixelImage(width: 1024, height: 1024, fill: SIMD4(64, 128, 192, 255))
        for _ in 0..<4 {
            d.addTextureFill()
            let id = try XCTUnwrap(d.activeLayerIDForEdit)
            for ch in [Channel.baseColor, .roughness, .metallic] {
                d.assignSource(source, channel: ch, layer: id)
            }
        }
        let id = try XCTUnwrap(d.activeLayerIDForEdit)
        var t = TextureMapping()
        t.angle = 35
        let start = ProcessInfo.processInfo.systemUptime
        d.setMapping(t, layer: id)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Material commit 512x512, four fills, three channels on active layer: \(elapsed) s")
        XCTAssertEqual(d.activeMaterialObject.activeLayer?.mapping, t)
    }
}
