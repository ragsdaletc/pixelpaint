import XCTest
@testable import PixelPaint

final class BrushDynamicsTests: XCTestCase {
    func testSpacingAndStabilizer() {
        var s = StrokeSampler()
        XCTAssertTrue(s.accepts(.zero, interval: 3))
        XCTAssertFalse(s.accepts(SIMD3(2,0,0), interval: 3))
        XCTAssertTrue(s.accepts(SIMD3(4,0,0), interval: 3))
        XCTAssertTrue(s.accepts(SIMD3(6,0,0), interval: 3))
        XCTAssertEqual(s.smooth(.zero, amount: 50), .zero)
        XCTAssertEqual(s.smooth(SIMD2(10,0), amount: 50), SIMD2(5,0))
        XCTAssertEqual(s.smooth(SIMD2(10,0), amount: 50, ending: true), SIMD2(10,0))
    }

    func testSoftStampAndUndo() throws {
        let doc = PaintDocument()
        doc.addLayer()
        doc.brushSize = 2
        doc.tool = .brush
        doc.pressureMode = .off
        doc.dynamics.tip = BrushTip(rgba: [0,0,0,0, 0,0,0,128, 0,0,0,255, 0,0,0,0], width: 2, height: 2)
        let image = try XCTUnwrap(doc.activeMaterialObject.activeLayer?.images[.baseColor])
        doc.painter.beginStroke()
        for _ in 0..<3 { doc.painter.stampUV(material: doc.activeMaterial, at: SIMD2(4,4), pressure: 1) }
        doc.painter.endStroke()
        XCTAssertEqual(image.get(3,3).w, 0)
        XCTAssertEqual(image.get(4,3).w, 128)
        XCTAssertEqual(image.get(3,4).w, 255)
        doc.performUndo()
        XCTAssertEqual(image.get(4,3).w, 0)
        XCTAssertEqual(image.get(3,4).w, 0)
    }

    func testPresetAndProject() throws {
        let doc = PaintDocument()
        let tip = BrushTip(rgba: [255,255,255,255], width: 1, height: 1)
        XCTAssertEqual(tip.sample(0,0), 1)
        doc.dynamics = BrushDynamics(tip: tip, spacing: 125, stabilization: 40)
        doc.brushSize = 9
        doc.brushShape = .round
        doc.pressureMode = .opacity
        doc.savePreset(named: "Dynamics test")
        let saved = try XCTUnwrap(doc.savedPresets.last)
        defer { doc.deletePreset(saved.id) }
        let loaded = try XCTUnwrap(BrushPresetStore.load().first { $0.id == saved.id })
        doc.dynamics = BrushDynamics()
        doc.brushSize = 1
        doc.brushShape = .square
        doc.pressureMode = .off
        doc.applyPreset(loaded)
        XCTAssertEqual(doc.brushSize, 9)
        XCTAssertEqual(doc.brushShape, .round)
        XCTAssertEqual(doc.pressureMode, .opacity)
        XCTAssertEqual(doc.dynamics.tip, tip)
        XCTAssertEqual(doc.dynamics.spacing, 125)
        XCTAssertEqual(doc.dynamics.stabilization, 40)
        XCTAssertEqual(try ProjectFile.decode(doc.projectData()).settings.dynamics, doc.dynamics)
    }
}
