import XCTest
@testable import PixelPaint

final class BrushVariationTests: XCTestCase {
    func testLegacyDefaultsAndDirection() throws {
        let json = Data(#"{"spacing":50,"stabilization":10}"#.utf8)
        let old = try JSONDecoder().decode(BrushDynamics.self, from: json)
        XCTAssertEqual(old.options, StampOptions())
        var seq = DabSequence(seed: 12)
        let first = seq.next(old.options, point: .zero, size: 8, opacity: 1)
        XCTAssertEqual(first, BrushDab(size: 8, opacity: 1, angle: 0))
        let follow = StampOptions(angle: 45, follow: true)
        let second = seq.next(follow, point: SIMD2(0,1), size: 8, opacity: 1)
        XCTAssertEqual(second.angle, Float.pi * 0.75, accuracy: 0.0001)
        XCTAssertEqual(seq.next(follow, point: SIMD2(0,1), size: 8, opacity: 1), second)
    }

    func testVariationBoundsAndReplay() {
        let options = StampOptions(rotation: 90, size: 50, opacity: 50, scatter: 200)
        var a = DabSequence(seed: 42)
        var b = DabSequence(seed: 42)
        for _ in 0..<100 {
            let mark = a.next(options, point: .zero, size: 20, opacity: 0.8)
            XCTAssertEqual(mark, b.next(options, point: .zero, size: 20, opacity: 0.8))
            XCTAssertTrue((10...20).contains(mark.size))
            XCTAssertTrue((0.4...0.8).contains(mark.opacity))
            XCTAssertLessThanOrEqual(abs(mark.angle), Float.pi / 2)
            XCTAssertLessThanOrEqual(hypot(mark.offset.x, mark.offset.y), 40.001)
        }
    }

    func testPresetAndHover() throws {
        let doc = PaintDocument()
        doc.tool = .brush
        doc.brushSize = 8
        doc.dynamics.options = StampOptions(angle: 45, rotation: 90, size: 50, opacity: 50, scatter: 150)
        doc.savePreset(named: "Scatter test")
        let id = try XCTUnwrap(doc.savedPresets.last?.id)
        defer { doc.deletePreset(id) }
        doc.toggleBrushFavorite(id)
        let preset = try XCTUnwrap(BrushPresetStore.load().first { $0.id == id })
        XCTAssertEqual(preset.favorite, true)
        let setup = try XCTUnwrap(preset.setup)
        XCTAssertEqual(setup.dynamics.options, doc.dynamics.options)
        XCTAssertNotNil(BrushSample.render(setup))
        doc.painter.brushRotation = 0.2
        let a = doc.painter.previewStampUV(material: doc.activeMaterial, at: SIMD2(10,10))
        XCTAssertEqual(a, doc.painter.previewStampUV(material: doc.activeMaterial, at: SIMD2(10,10)))
        XCTAssertEqual(doc.painter.brushRotation, 0.2)
    }
}
