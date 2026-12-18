import XCTest
@testable import PixelPaint

final class MaskTests: XCTestCase {
    private func fixture() -> PaintDocument {
        let d = PaintDocument()
        let m = PaintMaterial(name: "Test", width: 8, height: 8)
        d.load(mesh: .sampleCube(), name: "Cube", width: 8, height: 8, materials: [m])
        m.layers = [LayerNode.paint(name: "Paint", width: 8, height: 8)]
        m.activeLayerID = m.layers[0].id
        d.brushSize = 1
        d.brush.opacity = 1
        d.tool = .brush
        return d
    }

    func testGrayAndSwatch() {
        let red = SIMD4<UInt8>(139, 46, 46, 255)
        for v: UInt8 in [0, 100, 255] {
            XCTAssertEqual(Painter.maskGray(SIMD4(v, v, v, 255)), v)
        }
        XCTAssertEqual(Painter.maskGray(red), 66)
        XCTAssertEqual(Painter.maskTexel(current: 255, goal: 0, amount: 0.5), 128)
        XCTAssertEqual(PaintDocument.swatchColor(brush: red, onMask: true), SIMD4(66, 66, 66, 255))
        XCTAssertEqual(PaintDocument.swatchColor(brush: red, onMask: false), red)
    }

    func testStampsAndFill() throws {
        let d = fixture()
        func stamp(_ color: SIMD4<UInt8>, at i: Int) {
            d.brush.color = color
            d.painter.beginStroke()
            d.painter.stampUV(material: 0, at: SIMD2(repeating: Float(i)), pressure: 1)
            d.painter.endStroke()
        }
        d.addMask(white: false)
        let mask = try XCTUnwrap(d.activeMaterialObject.activeLayer?.mask)
        stamp(SIMD4(repeating: 255), at: 2)
        XCTAssertEqual(mask.get(2, 2).x, 255)
        stamp(SIMD4(139, 46, 46, 255), at: 3)
        XCTAssertEqual(mask.get(3, 3).x, 66)
        d.tool = .eraser
        stamp(SIMD4(0, 0, 0, 255), at: 4)
        XCTAssertEqual(mask.get(4, 4).x, 255)
        d.tool = .fill
        d.fillAllLayers = false
        d.fillTolerance = 0
        d.brush.color = SIMD4(100, 100, 100, 255)
        d.painter.beginStroke()
        XCTAssertTrue(d.painter.fill(material: 0, x: 0, y: 0))
        d.painter.endStroke()
        XCTAssertEqual(mask.get(7, 7).x, 100)
        XCTAssertEqual(mask.get(3, 3).x, 66)
        d.tool = .brush
        d.addFillLayer()
        let fill = try XCTUnwrap(d.activeMaterialObject.activeLayer?.mask)
        stamp(SIMD4(0, 0, 0, 255), at: 2)
        XCTAssertEqual(fill.get(2, 2).x, 0)
        stamp(SIMD4(repeating: 255), at: 2)
        XCTAssertEqual(fill.get(2, 2).x, 255)
    }

    func testSelectionAndUndo() throws {
        let d = fixture()
        let m = d.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        d.addMask(white: true)
        XCTAssertTrue(m.editingMask)
        d.invertMask()
        XCTAssertEqual(m.activeLayer?.mask?.get(0, 0).x, 0)
        d.performUndo()
        XCTAssertEqual(m.activeLayer?.mask?.get(0, 0).x, 255)
        d.paintLayer(id)
        XCTAssertFalse(m.editingMask)
        d.paintMask(id)
        XCTAssertTrue(m.editingMask)
        XCTAssertNil(d.maskViewLayer(material: 0))
        d.toggleMaskView(id)
        d.selectLayer(id)
        XCTAssertEqual(d.maskViewLayer(material: 0), id)
        d.toggleMaskView(id)
        XCTAssertFalse(m.maskView)
        d.toggleMaskView(id)
        d.addLayer()
        XCTAssertNil(d.maskViewLayer(material: 0))
        d.toggleMaskView(id)
        d.removeMask()
        XCTAssertNil(m.activeLayer?.mask)
        XCTAssertFalse(m.editingMask)
        XCTAssertFalse(m.maskView)
    }

    func testMenu() {
        XCTAssertEqual(LayerRowMenu.maskItems(hasMask: false, isGroup: false), ["Add white mask", "Add black mask"])
        XCTAssertEqual(LayerRowMenu.maskItems(hasMask: true, isGroup: false), ["Invert mask", "Remove mask"])
        XCTAssertTrue(LayerRowMenu.maskItems(hasMask: false, isGroup: true).isEmpty)
    }
}
