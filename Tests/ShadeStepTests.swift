import XCTest
import Foundation
@testable import PixelPaint

/// The shading brush: one step along the active palette per stroke.
final class ShadeStepTests: XCTestCase {
    private let g0 = RGB8(20, 20, 20)
    private let g1 = RGB8(80, 80, 80)
    private let g2 = RGB8(150, 150, 150)
    private let g3 = RGB8(220, 220, 220)
    private var ramp: [RGB8] { [g0, g1, g2, g3] }

    private func px(_ c: RGB8, _ a: UInt8 = 255) -> SIMD4<UInt8> {
        SIMD4(c.r, c.g, c.b, a)
    }

    // MARK: ShadeStep

    func testStepsOneTowardLight() {
        XCTAssertEqual(ShadeStep.next(px(g1), ramp: ramp, direction: .lighten), px(g2))
        XCTAssertEqual(ShadeStep.next(px(g1), ramp: ramp, direction: .darken), px(g0))
    }

    func testClampsAtEnds() {
        XCTAssertEqual(ShadeStep.next(px(g3), ramp: ramp, direction: .lighten), px(g3))
        XCTAssertEqual(ShadeStep.next(px(g0), ramp: ramp, direction: .darken), px(g0))
    }

    func testOffRampSnapsOnly() {
        let near = RGB8(146, 152, 149)
        XCTAssertEqual(ShadeStep.next(px(near), ramp: ramp, direction: .lighten), px(g2))
        XCTAssertEqual(ShadeStep.next(px(near), ramp: ramp, direction: .darken), px(g2))
    }

    func testTransparentUntouched() {
        XCTAssertNil(ShadeStep.next(px(g1, 0), ramp: ramp, direction: .lighten))
    }

    func testAlphaPreserved() {
        XCTAssertEqual(ShadeStep.next(px(g1, 128), ramp: ramp, direction: .lighten), px(g2, 128))
    }

    func testShortRampReturnsNil() {
        XCTAssertNil(ShadeStep.next(px(g1), ramp: [g1], direction: .lighten))
        XCTAssertNil(ShadeStep.next(px(g1), ramp: [], direction: .darken))
    }

    func testDuplicateColorsUseFirstOccurrence() {
        XCTAssertEqual(ShadeStep.next(px(g0), ramp: [g0, g1, g0, g3], direction: .lighten), px(g1))
    }

    func testSnapTieGoesToLowerIndex() {
        // A point exactly halfway between two ramp entries in OKLab (exact in binary floats).
        let p = SIMD3<Float>(0.5, 0, 0)
        let dark = SIMD3<Float>(0.25, 0, 0)
        let light = SIMD3<Float>(0.75, 0, 0)
        XCTAssertEqual(ShadeStep.nearestIndex(p, in: [dark, light]), 0)
        XCTAssertEqual(ShadeStep.nearestIndex(p, in: [light, dark]), 0)
        XCTAssertEqual(ShadeStep.nearestIndex(p, in: [SIMD3<Float>(0, 0, 0), light, dark]), 1)
    }

    // MARK: Document

    private func shadeDoc(palette colors: [RGB8]?) -> PaintDocument {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        let layer = LayerNode.paint(name: "P", width: m.width, height: m.height)
        m.layers = [layer]
        m.baseSelected = false
        m.activeLayerID = layer.id
        m.editingMask = false
        if let colors = colors {
            let pal = Palette(name: "Greys", colors: colors)
            doc.userPalettes = [pal]
            doc.activePaletteID = pal.id
        } else {
            doc.activePaletteID = nil
        }
        doc.tool = .shade
        doc.toast = nil
        return doc
    }

    func testBlockReasons() {
        let none = shadeDoc(palette: nil)
        XCTAssertEqual(none.paintBlockReason(), "Pick a palette with at least two colors to shade with.")

        let one = shadeDoc(palette: [g1])
        XCTAssertEqual(one.paintBlockReason(), "Pick a palette with at least two colors to shade with.")

        let ok = shadeDoc(palette: ramp)
        XCTAssertNil(ok.paintBlockReason())
        // Shade ignores the brush's channels.
        ok.brush.channels = [.roughness]
        XCTAssertNil(ok.paintBlockReason())

        let m = ok.activeMaterialObject
        m.layers[0].mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(255, 255, 255, 255))
        m.editingMask = true
        XCTAssertEqual(ok.paintBlockReason(), "Shading works on layer color, not masks.")

        m.editingMask = false
        m.layers[0].enabledChannels = [.roughness]
        XCTAssertEqual(ok.paintBlockReason(), "This layer has the brush's channels turned off.")
    }

    func testMirroredStampsStepOnce() throws {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 8, height: 8)
        let m = doc.activeMaterialObject
        XCTAssertEqual(m.width, 8)
        var layer = LayerNode.paint(name: "P", width: 8, height: 8)
        let image = PixelImage(width: 8, height: 8, fill: px(g1))
        layer.images[.baseColor] = image
        m.layers = [layer]
        m.baseSelected = false
        m.activeLayerID = layer.id
        m.editingMask = false
        let pal = Palette(name: "Greys", colors: ramp)
        doc.userPalettes = [pal]
        doc.activePaletteID = pal.id
        doc.tool = .shade
        doc.shadeDirection = .lighten
        doc.brushSize = 1
        doc.brushShape = .square
        doc.pressureMode = .size
        doc.dither = .off
        doc.restrictToPalette = false
        doc.mirrorX = true
        doc.mirrorY = false
        doc.mirrorZ = false
        XCTAssertNil(doc.paintBlockReason())

        // Front face of the sample cube: texels x 2…3, y 2…3; x = 2 and x = 3 mirror each other.
        doc.painter.beginStroke()
        doc.painter.stampUV(material: 0, at: SIMD2(2.5, 2.5), pressure: 1)
        doc.painter.stampUV(material: 0, at: SIMD2(3.5, 2.5), pressure: 1)
        doc.painter.endStroke()

        XCTAssertEqual(image.get(2, 2), px(g2))
        XCTAssertEqual(image.get(3, 2), px(g2))
        XCTAssertEqual(image.get(0, 0), px(g1)) // untouched

        // A new stroke steps again.
        doc.painter.beginStroke()
        doc.painter.stampUV(material: 0, at: SIMD2(2.5, 2.5), pressure: 1)
        doc.painter.endStroke()
        XCTAssertEqual(image.get(2, 2), px(g3))
        XCTAssertEqual(image.get(3, 2), px(g3))
    }
}
