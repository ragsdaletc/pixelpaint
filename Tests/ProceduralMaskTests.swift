import XCTest
@testable import PixelPaint

final class ProceduralMaskTests: XCTestCase {
    func testCorrectionsSurviveRegenerationAndSave() throws {
        let doc = PaintDocument()
        doc.addTextureFill()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let graph = try XCTUnwrap(NodeStarters.all.first { $0.graphForNewLayer().hasMaskOutput }).maskGraph()
        doc.attachMaskGraph(graph, to: id)
        func generate(_ value: UInt8) {
            doc.nodes.applyMask([UInt8](repeating: value, count: m.width * m.height),
                                layer: id, material: m, doc: doc)
        }
        generate(64)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(2, 2).x, 64)
        doc.tool = .eraser
        doc.brushSize = 1
        doc.painter.beginStroke()
        doc.painter.stampUV(material: doc.activeMaterial, at: SIMD2(2.5, 2.5), pressure: 1)
        doc.painter.endStroke()
        generate(128)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(2, 2).x, 255)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(8, 8).x, 128)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(2, 2).x, 128)
        doc.performRedo()
        let saved = try ProjectFile.decode(doc.projectData())
        let layer = try XCTUnwrap(saved.materials[doc.activeMaterial].activeLayer)
        XCTAssertEqual(layer.nodeGraph, graph)
        XCTAssertEqual(layer.resolvedMask?.get(2, 2).x, 255)
        XCTAssertEqual(layer.resolvedMask?.get(8, 8).x, 128)
        doc.clearMaskCorrections(id)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(2, 2).x, 128)
        doc.performUndo()
        doc.invertMask()
        doc.setMaskEverywhere(show: true)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(8, 8).x, 255)
        doc.setMaskEverywhere(show: false)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(2, 2).x, 0)
        doc.performUndo()
        doc.performUndo()
        doc.performUndo()
        doc.nodes.reset()
        doc.flattenMask(id)
        XCTAssertNil(m.activeLayer?.nodeGraph)
        XCTAssertEqual(m.activeLayer?.mask?.get(2, 2).x, 255)
        doc.performUndo()
        XCTAssertNotNil(m.activeLayer?.procedural)
    }

    func testClippingAndInversion() {
        let base = PixelImage(width: 2, height: 2, fill: SIMD4(repeating: 128))
        var mask = ProceduralMask(generated: base.copy(), corrections: PixelImage(width: 2, height: 2))
        XCTAssertEqual(mask.resolve(base: base).get(0, 0).x, 64)
        mask.inverted = true
        XCTAssertEqual(mask.resolve(base: base).get(0, 0).x, 191)
    }
}
