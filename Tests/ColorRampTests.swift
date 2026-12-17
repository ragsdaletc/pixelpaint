import XCTest
@testable import PixelPaint

final class ColorRampTests: XCTestCase {
    private let black = RGB8(0, 0, 0)
    private let white = RGB8(255, 255, 255)

    private func hue(_ c: RGB8) -> Float {
        let l = OKLab.from(c)
        return atan2f(l.z, l.y)
    }

    private func angularDistance(_ a: Float, _ b: Float) -> Float {
        var d = abs(a - b).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d = 2 * .pi - d }
        return d
    }

    func testStepCountClamped() {
        XCTAssertEqual(ColorRamp.generate(from: black, to: white, steps: 1, blend: .straight, hueShift: 0.5).count, 3)
        XCTAssertEqual(ColorRamp.generate(from: black, to: white, steps: 40, blend: .straight, hueShift: 0.5).count, 16)
        XCTAssertEqual(ColorRamp.generate(from: black, to: white, steps: 6, blend: .straight, hueShift: 0.5).count, 6)
    }

    func testEndpointsExact() {
        let r = ColorRamp.generate(from: black, to: white, steps: 6, blend: .straight, hueShift: 0.5)
        XCTAssertEqual(r.first, RGB8(0, 0, 0))
        XCTAssertEqual(r.last, RGB8(255, 255, 255))
    }

    func testOrderedDarkToLight() {
        let r = ColorRamp.generate(from: white, to: black, steps: 6, blend: .straight, hueShift: 0.5)
        XCTAssertEqual(r.first, black)
        XCTAssertEqual(r.last, white)
        let ramp = ColorRamp.generate(from: RGB8(255, 0, 0), to: RGB8(255, 255, 0), steps: 8, blend: .straight, hueShift: 0.5)
        for i in 1..<ramp.count {
            let prev = OKLab.from(ramp[i - 1]).x, cur = OKLab.from(ramp[i]).x
            XCTAssertTrue(cur > prev || ramp[i] == ramp[i - 1], "step \(i)")
        }
    }

    func testHueShiftedDiffersButKeepsEndpoints() {
        let a = RGB8(90, 110, 140), b = RGB8(245, 235, 200)
        let s = ColorRamp.generate(from: a, to: b, steps: 7, blend: .straight, hueShift: 0.5)
        let h = ColorRamp.generate(from: a, to: b, steps: 7, blend: .hueShifted, hueShift: 0.5)
        XCTAssertEqual(s.first, h.first)
        XCTAssertEqual(s.last, h.last)
        XCTAssertTrue(zip(s, h).contains { $0 != $1 })
    }

    func testHueShiftedRotatesCoolDarkWarmLight() {
        let a = RGB8(120, 40, 50), b = RGB8(240, 200, 230)
        let s = ColorRamp.generate(from: a, to: b, steps: 7, blend: .straight, hueShift: 1)
        let h = ColorRamp.generate(from: a, to: b, steps: 7, blend: .hueShifted, hueShift: 1)
        let cool: Float = 250 * .pi / 180, warm: Float = 90 * .pi / 180
        XCTAssertLessThan(angularDistance(hue(h[1]), cool), angularDistance(hue(s[1]), cool))
        XCTAssertLessThan(angularDistance(hue(h[5]), warm), angularDistance(hue(s[5]), warm))
    }

    func testOKLabRoundTrip() {
        var colors: [RGB8] = []
        for i in 0..<20 {
            colors.append(RGB8(UInt8((i * 13) % 256), UInt8((i * 71 + 5) % 256), UInt8((i * 37 + 90) % 256)))
        }
        for c in colors {
            let back = OKLab.toRGB8(OKLab.from(c))
            XCTAssertLessThanOrEqual(abs(Int(back.r) - Int(c.r)), 1)
            XCTAssertLessThanOrEqual(abs(Int(back.g) - Int(c.g)), 1)
            XCTAssertLessThanOrEqual(abs(Int(back.b) - Int(c.b)), 1)
        }
    }

    func testMoveColor() {
        let a = RGB8(1, 0, 0), b = RGB8(2, 0, 0), c = RGB8(3, 0, 0), d = RGB8(4, 0, 0)
        var p = Palette(name: "t", colors: [a, b, c, d])
        p.moveColor(from: 0, to: 2)
        XCTAssertEqual(p.colors, [b, c, a, d])
        p.moveColor(from: -1, to: 2)
        p.moveColor(from: 1, to: 9)
        XCTAssertEqual(p.colors, [b, c, a, d])
    }

    func testSameSlotDropOnBuiltInMakesNoCopy() throws {
        let doc = PaintDocument()
        doc.userPalettes = []
        let builtIn = try XCTUnwrap(Palette.builtIns.first { $0.colors.count >= 2 })
        doc.activePaletteID = builtIn.id
        doc.movePaletteColor(from: 1, to: 1)
        doc.movePaletteColor(from: 0, to: builtIn.colors.count) // past the end
        doc.movePaletteColor(from: -1, to: 0)
        XCTAssertTrue(doc.userPalettes.isEmpty)
        XCTAssertEqual(doc.activePaletteID, builtIn.id)

        // A real move still copies the built-in first.
        doc.movePaletteColor(from: 0, to: 1)
        XCTAssertEqual(doc.userPalettes.count, 1)
        XCTAssertEqual(doc.userPalettes.first?.colors.first, builtIn.colors[1])
        XCTAssertEqual(doc.activePaletteID, doc.userPalettes.first?.id)
        doc.deleteActivePalette()
    }
}
