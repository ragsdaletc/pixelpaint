import XCTest
import Observation
import simd
@testable import PixelPaint

final class Build114Tests: XCTestCase {
    private let red = SIMD4<UInt8>(200, 10, 20, 255)

    private func document(_ mesh: MeshData = .sampleCube(), size: Int = 64) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: mesh, name: "Cube", width: size, height: size)
        doc.brush.color = red
        doc.brush.channels = [.baseColor]
        doc.pressureMode = .off
        return doc
    }

    private func picture(_ doc: PaintDocument) -> PixelImage {
        let m = doc.activeMaterialObject
        return m.ensureImage(layerID: m.activeLayerID!, channel: .baseColor)!
    }

    private func painted(_ image: PixelImage) -> Set<SIMD2<Int>> {
        var out = Set<SIMD2<Int>>()
        for y in 0..<image.height { for x in 0..<image.width where image.get(x, y).w > 0 { out.insert(SIMD2(x, y)) } }
        return out
    }

    // MARK: Match 3D size between objects

    func testMatchingCountsTextureSizes() throws {
        let doc = PaintDocument()
        doc.changeScene {
            $0.add(.plane, size: 1, segments: 1)
            $0.add(.plane, size: 1, segments: 1)
        }
        let chart = UVChart(doc.mesh, material: Submesh.unassigned, topo: EditTopology(doc.mesh))
        let first = doc.mesh.objects[0].indices
        // The first object's texture has twice the pixels each way.
        let values = try XCTUnwrap(chart.matchingSize(chart.coordinates, islands: Set(chart.groups.keys), shown: Set(chart.groups.keys)) {
            first.contains(3 * $0) ? 4 : 1
        })
        func area(_ range: Range<Int>) -> Float {
            range.filter { $0 % 3 == 0 }.reduce(Float(0)) { $0 + chart.areas($1 / 3, values).y }
        }
        XCTAssertEqual(area(doc.mesh.objects[1].indices) / area(first), 4, accuracy: 0.001)
    }

    // MARK: Big brushes

    func testFacesThatShareTexelsAreBothOnTheMap() {
        var mesh = MeshData.sampleCube()
        // Give the left face the right face's part of the texture.
        let left = mesh.vertices.indices.filter { mesh.vertices[$0].normal.x < -0.9 }
        let right = mesh.vertices.indices.filter { mesh.vertices[$0].normal.x > 0.9 }
        for i in left {
            let p = mesh.vertices[i].position
            func gap(_ j: Int) -> Float { abs(mesh.vertices[j].position.y - p.y) + abs(mesh.vertices[j].position.z - p.z) }
            mesh.vertices[i].uv = mesh.vertices[right.min { gap($0) < gap($1) }!].uv
        }
        let doc = document(mesh)
        let map = doc.positionMap(for: 0)
        XCTAssertFalse(map.shared.isEmpty)
        func texels(_ side: Float) -> Set<Int> {
            var out = Set<Int>()
            map.forEachPlace(near: SIMD3(side * 0.5, 0, 0), radius: 0.2) { i, p, _ in
                if p.x * side > 0.4, simd_length(p - SIMD3(side * 0.5, 0, 0)) < 0.2 { out.insert(i) }
            }
            return out
        }
        XCTAssertFalse(texels(1).isEmpty)
        XCTAssertEqual(texels(1), texels(-1), "A brush on either face reaches the same texels")
    }

    func testBigBrushLeavesTheSameLineWithFewerStamps() {
        XCTAssertEqual(Painter.solidStep(size: 1, round: true), 0)
        XCTAssertEqual(Painter.solidStep(size: 20, round: true), 2, accuracy: 0.001)
        XCTAssertEqual(Painter.solidStep(size: 20, round: false), 0.5)
        func line(_ to: SIMD2<Float>, spaced: Bool) -> Set<SIMD2<Int>> {
            let doc = document(size: 128)
            doc.tool = .brush
            doc.brushSize = 24
            doc.brushShape = .round
            doc.painter.beginStroke()
            let from = SIMD2<Float>(24, 24)
            for k in 0...300 {
                let p = from + (to - from) * (Float(k) / 300)
                if !spaced || doc.painter.spaced(SIMD3(p.x, p.y, 0), pressure: 1, unit: 1) {
                    doc.painter.stampUV(material: 0, at: p, pressure: 1)
                }
            }
            if spaced, doc.painter.takeOwedStamp() { doc.painter.stampUV(material: 0, at: to, pressure: 1) }
            doc.painter.endStroke()
            return painted(picture(doc))
        }
        XCTAssertEqual(line(SIMD2(100, 24), spaced: true), line(SIMD2(100, 24), spaced: false))
        let every = line(SIMD2(100, 80), spaced: false), some = line(SIMD2(100, 80), spaced: true)
        XCTAssertTrue(some.isSubset(of: every))
        XCTAssertGreaterThan(Double(some.count), Double(every.count) * 0.99)
    }

    // MARK: Refreshing and gliding

    @Observable final class Value { var a = 0; var b = 0 }

    func testWatchReportsOnlyWhatItReads() async throws {
        let value = Value()
        var calls = 0
        Watch.follow(value, { _ = $0.a }) { _ in calls += 1 }
        value.b = 1
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(calls, 0)
        for i in 1...2 {
            value.a = i
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(calls, i)
        }
    }

    func testGlidesEndWhereTheyShould() {
        XCTAssertEqual(Glide.ease(0), 0)
        XCTAssertEqual(Glide.ease(1), 1)
        XCTAssertGreaterThan(Glide.ease(0.5), 0.5)
        var from = ViewCamera(target: .zero, distance: 1, yaw: 3, pitch: 0, mesh: 0)
        var to = from
        to.yaw = -3
        to.distance = 4
        let middle = from.toward(to, 0.5)
        XCTAssertEqual(middle.distance, 2, accuracy: 0.001)
        XCTAssertGreaterThan(middle.yaw, 3, "The short way round")
        XCTAssertEqual(from.toward(to, 1), to)
        from = to
        let a = SheetPlace(origin: .zero, scale: 1), b = SheetPlace(origin: CGPoint(x: -100, y: 50), scale: 4)
        XCTAssertEqual(a.toward(b, 1), b)
        XCTAssertEqual(a.toward(b, 0), a)
        XCTAssertEqual(a.toward(b, 0.5).scale, 2, accuracy: 0.001)
    }

    func testLinesSnapTo45() {
        XCTAssertNil(Painter.heading(SIMD2(3, 0)))
        XCTAssertNil(Painter.heading(SIMD2(10, 9)))
        XCTAssertEqual(Painter.heading(SIMD2(10, 0)), 0)
        XCTAssertEqual(Painter.heading(SIMD2(10, 10)), 1)
        XCTAssertEqual(Painter.heading(SIMD2(-10, 0)), 4)
        XCTAssertEqual(Painter.heading(SIMD2(10, -10)), 7)
    }

    // MARK: Picking pixels

    func testAreas() throws {
        let box = try XCTUnwrap(PixelArea.box(SIMD2(5, 6), SIMD2(2, 3), width: 16, height: 16))
        XCTAssertEqual([box.x, box.y, box.width, box.height], [2, 3, 4, 4])
        XCTAssertNil(PixelArea.box(SIMD2(20, 20), SIMD2(30, 30), width: 16, height: 16))
        let lasso = try XCTUnwrap(PixelArea.inside([SIMD2(1, 1), SIMD2(5, 1), SIMD2(5, 4), SIMD2(1, 4)], width: 16, height: 16))
        XCTAssertEqual(lasso, PixelArea.box(SIMD2(1, 1), SIMD2(4, 3), width: 16, height: 16))
        let more = PixelArea.box(SIMD2(8, 8), SIMD2(9, 9), width: 16, height: 16)
        let both = try XCTUnwrap(PixelArea.combine(box, more, .add, width: 16, height: 16))
        XCTAssertTrue(both.contains(2, 3) && both.contains(9, 9) && !both.contains(7, 7))
        XCTAssertEqual(PixelArea.combine(both, more, .subtract, width: 16, height: 16), box)
        XCTAssertNil(PixelArea.combine(box, box, .subtract, width: 16, height: 16))
        XCTAssertEqual(PixelArea.inverted(PixelArea.inverted(box, width: 16, height: 16), width: 16, height: 16), box)
    }

    func testFourTurnsComeBack() throws {
        let area = try XCTUnwrap(PixelArea(width: 16, height: 16, pixels: [3 * 16 + 4, 3 * 16 + 5, 4 * 16 + 4, 8 * 16 + 4]))
        var turned = area
        for _ in 0..<4 { turned = turned.turned(.clockwise) }
        XCTAssertEqual(turned, area)
        XCTAssertNotEqual(area.turned(.clockwise), area)
        XCTAssertEqual(area.turned(.flipAcross).turned(.flipAcross), area)
        XCTAssertEqual(PixelArea.turned([1, 2, 3, 4, 5, 6], width: 3, height: 2, .clockwise), [4, 1, 5, 2, 6, 3])
        XCTAssertEqual(PixelArea.turned([1, 2, 3, 4], width: 2, height: 2, .flipDown), [3, 4, 1, 2])
    }

    func testPaintingStaysInside() {
        let doc = document()
        let image = picture(doc)
        doc.selectPixels(PixelArea.box(SIMD2(10, 10), SIMD2(13, 13), width: 64, height: 64), on: 0)
        doc.tool = .brush
        doc.brushSize = 20
        doc.painter.beginStroke()
        doc.painter.stampUV(material: 0, at: SIMD2(12, 12), pressure: 1)
        doc.painter.endStroke()
        XCTAssertEqual(painted(image).count, 16)
        doc.deselectPixels()
        XCTAssertNil(doc.selectedPixels)
        doc.performUndo()
        XCTAssertNotNil(doc.selectedPixels, "Deselecting can be undone")
        XCTAssertEqual(painted(image).count, 16)
    }

    func testMovedPixelsLeaveWhatTheyPassOverAlone() throws {
        let doc = document()
        let image = picture(doc)
        let blue = SIMD4<UInt8>(0, 0, 255, 255)
        for y in 0..<2 { for x in 0..<2 { image.set(x, y, red); image.set(x + 4, y, blue) } }
        let area = try XCTUnwrap(PixelArea.box(SIMD2(0, 0), SIMD2(1, 1), width: 64, height: 64))
        doc.tool = .select
        doc.selectPixels(area, on: 0)
        func move(_ x: Int) {
            guard let now = doc.selectedPixels else { return XCTFail("Nothing picked") }
            doc.beginPixelMove()
            doc.movePixels(to: now.moved(SIMD2(1, 0)))
            doc.movePixels(to: now.moved(SIMD2(x, 0)))
            doc.endPixelMove()
        }
        move(4)
        XCTAssertEqual(image.get(0, 0).w, 0)
        XCTAssertEqual(image.get(4, 0), red)
        XCTAssertEqual(doc.selectedPixels?.x, 4)
        move(4)
        XCTAssertEqual(image.get(4, 0), blue, "What it was dropped on is still there")
        XCTAssertEqual(image.get(8, 1), red)
        doc.performUndo()
        XCTAssertEqual(image.get(4, 0), red)
        XCTAssertEqual(doc.selectedPixels?.x, 4)
        doc.performUndo()
        XCTAssertEqual(image.get(0, 0), red)
        XCTAssertEqual(image.get(4, 0), blue)
        XCTAssertEqual(doc.selectedPixels, area)
        doc.performRedo()
        XCTAssertEqual(image.get(4, 0), red)
        XCTAssertEqual(doc.selectedPixels?.x, 4)
    }

    func testCopyPasteTurnAndDelete() throws {
        let doc = document()
        let image = picture(doc)
        image.set(0, 0, red)
        doc.tool = .select
        doc.selectPixels(PixelArea.box(SIMD2(0, 0), SIMD2(2, 1), width: 64, height: 64), on: 0)
        doc.turnPixels(.flipAcross)
        XCTAssertEqual(painted(image), [SIMD2(2, 0)])
        doc.copyPixels()
        doc.deletePixels()
        XCTAssertTrue(painted(image).isEmpty)
        doc.pastePixels()
        XCTAssertEqual(painted(image), [SIMD2(2, 0)])
        doc.selectColor(material: 0, x: 2, y: 0)
        XCTAssertEqual(doc.selectedPixels.map { [$0.x, $0.y, $0.width, $0.height] }, [2, 0, 1, 1])
        // On a mask, colors turn gray and the hole takes the mask's own value.
        doc.addMask(white: false)
        let mask = try XCTUnwrap(doc.activeMaterialObject.activeLayer?.mask)
        doc.pastePixels()
        XCTAssertEqual(mask.get(2, 0).x, Painter.maskGray(red))
        doc.deletePixels()
        XCTAssertEqual(mask.get(2, 0).x, 0)
    }

    // MARK: Gradients

    func testGradientLevels() {
        var options = GradientOptions(steps: 0)
        XCTAssertEqual(options.level(0.3, x: 0, y: 0), 0.3)
        options = GradientOptions(steps: 4, dithered: false)
        XCTAssertEqual((0..<4).map { options.level(Float($0) / 4 + 0.1, x: 0, y: 0) }, [0, Float(1) / 3, Float(2) / 3, 1])
        options.dithered = true
        XCTAssertEqual(options.level(0, x: 1, y: 3), 0)
        XCTAssertEqual(options.level(1, x: 0, y: 2), 1)
        options.steps = 2
        let on = (0..<16).filter { options.level(0.5, x: $0 % 4, y: $0 / 4) == 1 }
        XCTAssertEqual(on.count, 8, "Half way, half of the texels change")
    }

    func testGradientFillsAndUndoes() {
        let doc = document()
        let image = picture(doc)
        doc.gradient = GradientOptions(steps: 0)
        doc.tool = .gradient
        XCTAssertTrue(doc.painter.beginGradient(material: 0, at: SIMD2(0, 0)))
        doc.painter.updateGradient(from: SIMD2(0, 0), to: SIMD2(0, 64))
        doc.painter.updateGradient(from: SIMD2(0.5, 0), to: SIMD2(63.5, 0))
        doc.painter.endGradient(keep: true)
        XCTAssertEqual(image.get(0, 40), red)
        XCTAssertEqual(image.get(63, 5), SIMD4(255, 255, 255, 255))
        XCTAssertEqual(image.get(30, 0), image.get(30, 63))
        doc.performUndo()
        XCTAssertTrue(painted(image).isEmpty)
        XCTAssertTrue(doc.painter.beginGradient(material: 0, at: SIMD2(0, 0)))
        doc.painter.updateGradient(from: SIMD2(0, 0), to: SIMD2(9, 0))
        doc.painter.endGradient(keep: false)
        XCTAssertTrue(painted(image).isEmpty)
        doc.performRedo()
        XCTAssertEqual(image.get(0, 40), red, "A tap doesn't become a step")
    }

    func testGradientStaysInsideTheSelection() {
        let doc = document()
        let image = picture(doc)
        doc.selectPixels(PixelArea.box(SIMD2(4, 4), SIMD2(7, 7), width: 64, height: 64), on: 0)
        doc.gradient = GradientOptions(steps: 0, fades: true)
        doc.tool = .gradient
        XCTAssertTrue(doc.painter.beginGradient(material: 0, at: SIMD2(4, 4)))
        doc.painter.updateGradient(from: SIMD2(4.5, 0), to: SIMD2(7.5, 0))
        doc.painter.endGradient(keep: true)
        XCTAssertEqual(image.get(4, 4).w, 255)
        XCTAssertEqual(image.get(7, 4).w, 0)
        XCTAssertEqual(painted(image).count, 12)
    }

    func testGradientOnTheModelCoversTheWholeObject() {
        let doc = document()
        doc.gradient = GradientOptions(steps: 0)
        doc.tool = .gradient
        let map = doc.positionMap(for: 0)
        let hit = PickHit(objectIndex: 0, material: 0, uv: .zero, position: .zero)
        XCTAssertTrue(doc.painter.beginGradient(on: hit) { SIMD2($0.x, $0.y) })
        doc.painter.updateGradient(from: SIMD2(0, -0.5), to: SIMD2(0, 0.5))
        doc.painter.endGradient(keep: true)
        let image = picture(doc)
        for i in map.covered.indices where map.covered[i] {
            XCTAssertEqual(image.get(i % map.width, i / map.width).w, 255)
        }
    }
}
