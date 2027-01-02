import Metal
import simd
import XCTest
@testable import PixelPaint

/// The Smooth texture style: soft brushes, smooth shapes and fills, nodes that move by parts of a pixel, and finished textures.
final class Build123Tests: XCTestCase {
    // MARK: Help

    private func document(size: Int = 64, smooth: Bool = true) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: size, height: size)
        doc.activeMaterialObject.smooth = smooth
        doc.brush.color = SIMD4(200, 10, 20, 255)
        doc.brush.channels = [.baseColor]
        doc.pressureMode = .off
        doc.tool = .brush
        doc.brushShape = .round
        doc.brushSize = 10
        doc.dynamics = BrushDynamics()
        return doc
    }

    /// How much was painted on every texel, 0 to 255.
    private func paint(_ doc: PaintDocument) -> [Int] {
        let m = doc.activeMaterialObject
        guard let id = m.activeLayerID, let image = m.ensureImage(layerID: id, channel: .baseColor) else { return [] }
        return (0..<image.width * image.height).map { Int(image.pixels[$0 * 4 + 3]) }
    }

    private func stamp(_ doc: PaintDocument, _ at: SIMD2<Float>, times: Int = 1) {
        doc.painter.beginStroke()
        for _ in 0..<times { doc.painter.stampUV(material: 0, at: at, pressure: 1) }
        doc.painter.endStroke()
    }

    private func furthest(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 255 }
    private func covered(_ values: [Int]) -> Float { Float(values.reduce(0, +)) / 255 }

    // MARK: Brushes

    func testHardnessOnlyCountsOnSmoothMaterials() {
        let hard = document(), soft = document(), pixel = document(smooth: false)
        soft.dynamics.edge = 0
        pixel.dynamics.edge = 0
        for doc in [hard, soft, pixel] { stamp(doc, SIMD2(32, 32)) }
        let a = paint(hard), b = paint(soft)
        XCTAssertEqual(a[32 * 64 + 32], 255)
        XCTAssertEqual(covered(a), 25 * .pi, accuracy: 2, "As much as a circle five wide on each side")
        XCTAssertTrue(a.contains { $0 > 20 && $0 < 235 }, "Its edge is smoothed over a texel")
        for y in 0..<64 { for x in 0..<32 { XCTAssertEqual(a[y * 64 + x], a[y * 64 + 63 - x], accuracy: 1) } }
        XCTAssertLessThan(covered(b), 50)
        let row = (32..<40).map { b[32 * 64 + $0] }
        XCTAssertEqual(row, row.sorted(by: >), "It only gets fainter outward")
        XCTAssertEqual(Set(paint(pixel)), [0, 255], "Pixel keeps its hard edge")
    }

    func testSmoothStampsMoveByPartsOfATexel() {
        let a = document(), b = document(), c = document(smooth: false), d = document(smooth: false)
        stamp(a, SIMD2(32, 32))
        stamp(b, SIMD2(32.3, 32))
        stamp(c, SIMD2(32, 32))
        stamp(d, SIMD2(32.3, 32))
        XCTAssertNotEqual(paint(a), paint(b))
        XCTAssertEqual(covered(paint(a)), covered(paint(b)), accuracy: 1)
        XCTAssertEqual(paint(c), paint(d))
    }

    func testDistanceToALineForSquareBrushes() {
        let places: [(SIMD2<Float>, SIMD2<Float>)] = [(SIMD2(3, 1), SIMD2(6, 0)), (SIMD2(-2, 1), SIMD2(6, 0)), (SIMD2(1, 4), SIMD2(5, 3)),
                                                      (SIMD2(4, -1), SIMD2(3, 5)), (SIMD2(2, 2), .zero)]
        for (p, back) in places {
            let slow = (0...4000).map { simd_reduce_max(simd_abs(p - back * (Float($0) / 4000))) }.min()!
            XCTAssertEqual(BrushEdge.side(p, back), slow, accuracy: 0.01, "\(p) \(back)")
        }
        XCTAssertEqual(BrushEdge.distance(SIMD2(3, 2), SIMD2(6, 0)), 2, accuracy: 0.0001)
        XCTAssertEqual(BrushEdge.distance(SIMD2(-3, 4), SIMD2(6, 0)), 5, accuracy: 0.0001)
    }

    func testFewerStampsLeaveTheSameSoftLine() {
        for round in [true, false] {
            func line(spaced: Bool) -> (paint: [Int], stamps: Int) {
                let doc = document(size: 128)
                doc.brushSize = 24
                doc.brushShape = round ? .round : .square
                doc.dynamics.edge = 50
                doc.painter.beginStroke()
                let from = SIMD2<Float>(24, 24), to = SIMD2<Float>(96, 70)
                var stamps = 0
                for k in 0...300 {
                    let p = from + (to - from) * (Float(k) / 300)
                    if !spaced || doc.painter.spaced(SIMD3(p.x, p.y, 0), pressure: 1, unit: 1) {
                        doc.painter.stampUV(material: 0, at: p, pressure: 1)
                        stamps += 1
                    } else { doc.painter.passOver(p) }
                }
                if spaced, doc.painter.takeOwedStamp() { doc.painter.stampUV(material: 0, at: to, pressure: 1) }
                doc.painter.endStroke()
                return (paint(doc), stamps)
            }
            let few = line(spaced: true), many = line(spaced: false)
            XCTAssertLessThan(few.stamps, 40)
            XCTAssertLessThanOrEqual(furthest(few.paint, many.paint), 4, "round \(round)")
        }
    }

    func testFlowBuildsUp() {
        for smooth in [true, false] {
            let once = document(smooth: smooth), more = document(smooth: smooth)
            once.dynamics.rate = 50
            more.dynamics.rate = 50
            stamp(once, SIMD2(32, 32))
            stamp(more, SIMD2(32, 32), times: 3)
            XCTAssertEqual(paint(once)[32 * 64 + 32], 128, accuracy: 1)
            XCTAssertEqual(paint(more)[32 * 64 + 32], 223, accuracy: 1)
        }
        var settings = BrushDynamics()
        XCTAssertEqual([settings.edge, settings.rate], [100, 100])
        settings.edge = 100
        settings.rate = 100
        XCTAssertEqual(settings, BrushDynamics(), "Nothing is saved for a brush that has neither")
    }

    func testTheLargestBrushAndUndo() {
        let doc = document()
        doc.brushSize = PaintDocument.largestBrush
        stamp(doc, SIMD2(32, 32))
        XCTAssertEqual(Set(paint(doc)), [255])
        doc.performUndo()
        XCTAssertEqual(Set(paint(doc)), [0])
        for size in 1...PaintDocument.largestBrush { XCTAssertEqual(BrushScale.size(BrushScale.place(size)), size) }
        XCTAssertLessThan(BrushScale.size(0.5), 40, "Small sizes get most of the slider")
    }

    func testTipsKeepMoreDetailForSmoothMaterials() throws {
        var rgba: [UInt8] = []
        for _ in 0..<128 { for x in 0..<128 { let v = UInt8(x * 2); rgba += [v, v, v, 255] } }
        let tip = BrushTip(rgba: rgba, width: 128, height: 128)
        XCTAssertEqual(tip.pixels.count, 64 * 64)
        XCTAssertEqual(tip.detail?.count, 128 * 128)
        let picture = TipPicture(tip)
        XCTAssertEqual(picture.level(256), 0)
        XCTAssertEqual(picture.level(32), 2)
        for level in 0..<3 { XCTAssertEqual(picture.sample(SIMD2(0.25, 0), level), 0.625, accuracy: 0.02) }
        // A tip from before only has the small version.
        var old = tip
        old.detail = nil
        XCTAssertEqual(TipPicture(old).sample(SIMD2(0.25, 0), 0), 0.625, accuracy: 0.02)
    }

    func testAStampOnTheModelMatchesTheOneOnTheTexture() {
        let flat = document(size: 128), solid = document(size: 128)
        let map = solid.positionMap(for: 0)
        // The middle of the front face.
        let i = map.positions.indices.filter { map.covered[$0] && map.positions[$0].z > 0.499 }
            .min { simd_length(SIMD2(map.positions[$0].x, map.positions[$0].y)) < simd_length(SIMD2(map.positions[$1].x, map.positions[$1].y)) }!
        let texel = SIMD2(Float(i % 128) + 0.5, Float(i / 128) + 0.5)
        stamp(flat, texel)
        solid.painter.beginStroke()
        let camera = CameraBasis(eye: [0, 0, 4], right: [1, 0, 0], up: [0, 1, 0], forward: [0, 0, -1])
        solid.painter.stampWorld(hit: PickHit(objectIndex: 0, material: 0, uv: texel / 128, position: map.positions[i]), pressure: 1, camera: camera)
        solid.painter.endStroke()
        let a = paint(flat), b = paint(solid)
        XCTAssertEqual(b[i], 255)
        XCTAssertTrue(b.contains { $0 > 20 && $0 < 235 })
        XCTAssertEqual(covered(a), covered(b), accuracy: covered(a) * 0.2)
    }

    // MARK: Shapes, fills and selections

    func testShapesGetSmoothEdges() {
        func draw(_ kind: ShapeKind, _ ends: [SIMD2<Int>], filled: Bool, size: Int = 3) -> PaintDocument {
            let doc = document()
            doc.tool = Tool(rawValue: kind.rawValue)!
            doc.brushSize = size
            doc.painter.beginShape()
            for end in ends { doc.painter.updateShape(material: 0, kind: kind, from: SIMD2(10, 10), to: end, filled: filled) }
            doc.painter.endStroke()
            return doc
        }
        let box = paint(draw(.rect, [SIMD2(19, 19)], filled: true))
        XCTAssertEqual(covered(box), 100, accuracy: 0.01)
        XCTAssertEqual(Set(box), [0, 255], "A box on whole texels needs no smoothing")
        XCTAssertEqual(covered(paint(draw(.ellipse, [SIMD2(29, 29)], filled: true))), 100 * .pi, accuracy: 4)
        let line = draw(.line, [SIMD2(40, 22)], filled: false)
        XCTAssertTrue(paint(line).contains { $0 > 20 && $0 < 235 })
        // Changing the shape while it's drawn leaves nothing behind, and it's a single step to undo.
        XCTAssertEqual(paint(draw(.line, [SIMD2(50, 60), SIMD2(12, 50), SIMD2(40, 22)], filled: false)), paint(line))
        line.performUndo()
        XCTAssertEqual(Set(paint(line)), [0])
    }

    func testShapesOnTheModelMatchTheTexture() {
        for kind in [ShapeKind.rect, .line, .ellipse] {
            let flat = document(), solid = document()
            for doc in [flat, solid] {
                doc.tool = Tool(rawValue: kind.rawValue)!
                doc.brushSize = 1
            }
            let map = solid.positionMap(for: 0), from = SIMD2(18, 18), to = SIMD2(28, 25)
            flat.painter.beginShape()
            flat.painter.updateShape(material: 0, kind: kind, from: from, to: to, filled: kind == .rect)
            flat.painter.endStroke()
            let start = map.positions[from.y * 64 + from.x], end = map.positions[to.y * 64 + to.x]
            XCTAssertGreaterThan(min(start.z, end.z), 0.499, "Both are on the front")
            let view = ShapeCamera(camera: CameraBasis(eye: [0, 0, 4], right: [1, 0, 0], up: [0, 1, 0], forward: [0, 0, -1]), parallel: false)
            let hit = PickHit(objectIndex: 0, material: 0, uv: (SIMD2(Float(from.x), Float(from.y)) + 0.5) / 64, position: start)
            XCTAssertTrue(solid.painter.beginShape(on: hit, view: view) { p, _ in p.z > 0.499 })
            solid.painter.updateShape(kind: kind, origin: view.camera.eye, ray: view.ray(to: end), filled: kind == .rect) { _ in nil }
            solid.painter.endStroke()
            XCTAssertGreaterThan(covered(paint(flat)), 5)
            XCTAssertLessThanOrEqual(furthest(paint(flat), paint(solid)), 8, "\(kind)")
        }
    }

    func testDistancesAndSoftFills() {
        var on = [Bool](repeating: true, count: 9 * 7)
        on[3 * 9 + 4] = false
        let d = SoftEdge.distances(on, width: 9, height: 7)
        for y in 0..<7 {
            for x in 0..<9 { XCTAssertEqual(d[y * 9 + x], simd_length(SIMD2(Float(x - 4), Float(y - 3))), accuracy: 0.001) }
        }
        let left = (0..<64 * 64).filter { $0 % 64 < 32 }
        func row(_ counts: @escaping (Int) -> Bool) -> [Int: Float] {
            Dictionary(uniqueKeysWithValues: SoftEdge.spread(left, width: 64, height: 64, soft: 8, counts: counts)
                .filter { $0.texel / 64 == 5 }.map { ($0.texel % 64, $0.weight) })
        }
        let open = row { _ in true }
        XCTAssertEqual(open[0], 1, "The edge of the texture doesn't count")
        XCTAssertEqual((open[31] ?? 0) + (open[32] ?? 0), 1, accuracy: 0.001)
        XCTAssertGreaterThan(open[31] ?? 0, 0.5)
        XCTAssertNil(open[40])
        // Where the UV island ends, the fill stays whole.
        let closed = row { $0 % 64 < 32 }
        XCTAssertEqual(closed.count, 32)
        XCTAssertEqual(Set(closed.values), [1])
    }

    func testSoftSelection() throws {
        let doc = document()
        doc.selectionSoftness = 4
        let half = try XCTUnwrap(PixelArea(width: 64, height: 64, (0..<64 * 64).map { $0 % 64 < 32 }))
        doc.selectPixels(half, on: 0)
        let area = try XCTUnwrap(doc.paintLimit?.area)
        XCTAssertEqual(area.weight(0, 10), 1)
        XCTAssertEqual(area.weight(31, 10), 0.104, accuracy: 0.01)
        XCTAssertEqual(area.weight(20, 10), 1)
        XCTAssertEqual(area.weight(32, 10), 0)
        doc.brushSize = 256
        stamp(doc, SIMD2(32, 32))
        XCTAssertEqual(paint(doc)[10 * 64 + 31], 27, accuracy: 2)
        XCTAssertEqual(paint(doc)[10 * 64 + 10], 255)
        XCTAssertEqual(paint(doc)[10 * 64 + 32], 0)
        doc.setSelectionSoftness(0)
        XCTAssertEqual(doc.paintLimit?.area.weight(31, 10), 1)
        doc.setSelectionSoftness(8)
        doc.setSmooth(false)
        XCTAssertEqual(doc.paintLimit?.area.weight(31, 10), 1, "Pixel materials have hard edges")
    }

    // MARK: Nodes

    private func evaluate(_ kind: NodeKind?, _ params: [String: NodeValue] = [:], smooth: Bool, picture side: Int = 8,
                          direction: Float? = nil) throws -> [Int] {
        let gpu = try XCTUnwrap(NodeGPU.shared), id = UUID(), size = 8
        var bytes: [UInt8] = []
        for _ in 0..<side { for x in 0..<side { let v = UInt8(x * 240 / side); bytes += [v, v, v, 255] } }
        let texture = try bytes.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: side, height: side, format: .rgba8Unorm, bytes: raw, bytesPerRow: side * 4))
        }
        var graph = NodeGraph.empty()
        func add(_ kind: NodeKind, _ params: [String: NodeValue]) -> UUID {
            let id = graph.add(kind, at: .zero)
            graph.nodes[graph.nodes.firstIndex { $0.id == id }!].params.merge(params) { $1 }
            return id
        }
        var last = add(.image, ["image": .image(id)])
        if let kind {
            let node = add(kind, params)
            try graph.connect(NodeLink(from: last, fromSocket: "Color", to: node, toSocket: "Color"))
            if let direction {
                let value = add(.value, ["value": .float(direction)])
                try graph.connect(NodeLink(from: value, fromSocket: "Value", to: node, toSocket: "Direction"))
            }
            last = node
        }
        try graph.connect(NodeLink(from: last, fromSocket: "Color", to: XCTUnwrap(graph.outputNode?.id), toSocket: "Color"))
        var inputs = NodeInputs(images: [id: texture])
        inputs.smooth = smooth
        let evaluator = NodeEvaluator(width: size, height: size), commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: inputs, dirty: [], commands: commands))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let done = expectation(description: "bytes")
        var out: [UInt8] = []
        evaluator.outputBytes { channels, _ in
            out = channels[.baseColor] ?? []
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(out.count, size * size * 4)
        return (0..<size).map { Int(out[(3 * size + $0) * 4]) }
    }

    private func check(_ values: [Int], _ expected: [Int], _ message: String, line: UInt = #line) {
        XCTAssertEqual(values.count, expected.count, message, line: line)
        XCTAssertLessThanOrEqual(furthest(values, expected), 1, "\(message): \(values)", line: line)
    }

    func testNodesMoveByPartsOfAPixel() throws {
        let plain = (0..<8).map { $0 * 30 }
        for smooth in [false, true] {
            check(try evaluate(nil, smooth: smooth), plain, "A picture of the same size")
            check(try evaluate(.transform, smooth: smooth), plain, "Transform that does nothing")
            check(try evaluate(.warp, ["amount": .float(0)], smooth: smooth), plain, "Warp that does nothing")
        }
        let aside: [String: NodeValue] = ["offset": .vector(SIMD3(0.5, 0, 0)), "tile": .bool(false)]
        check(try evaluate(.transform, aside, smooth: false), plain, "Half a pixel is none")
        check(try evaluate(.transform, aside, smooth: true), [0] + (1..<8).map { $0 * 30 - 15 }, "Half of both")
        check(try evaluate(.warp, ["amount": .float(1)], smooth: false, direction: 0.75), (1..<8).map { $0 * 30 } + [210], "A whole pixel")
        check(try evaluate(.warp, ["amount": .float(1)], smooth: true, direction: 0.75), (0..<7).map { $0 * 30 + 15 } + [210], "Half a pixel")
    }

    func testTheImageNodeBlends() throws {
        check(try evaluate(nil, smooth: false, picture: 4), [0, 0, 60, 60, 120, 120, 180, 180], "Pixel")
        let smooth = try evaluate(nil, smooth: true, picture: 4)
        check(Array(smooth[1...6]), [15, 45, 75, 105, 135, 165], "Between the pixels")
        check(smooth, [45, 15, 45, 75, 105, 135, 165, 135], "It repeats")
        // Eight pixels for every one: the average of them instead of one.
        let small = try evaluate(nil, smooth: true, picture: 64)
        for (x, v) in small.enumerated() where x > 0 && x < 7 { XCTAssertEqual(v, x * 30 + 13, accuracy: 3, "\(small)") }
    }

    // MARK: Finished textures

    func testColorGoesOnPastTheIslands() throws {
        let doc = document(), map = doc.positionMap(for: 0), gpu = GPU.shared
        let bytes: [UInt8] = map.covered.flatMap { $0 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
        XCTAssertTrue(bytes.contains(0))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
        let buffer = try XCTUnwrap(gpu.device.makeBuffer(bytes: bytes, length: bytes.count, options: .storageModeShared))
        let result = try XCTUnwrap(gpu.device.makeBuffer(length: bytes.count, options: .storageModeShared))
        let painted = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc)), commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let all = MTLSize(width: 64, height: 64, depth: 1), zero = MTLOrigin(x: 0, y: 0, z: 0)
        let up = try XCTUnwrap(commands.makeBlitCommandEncoder())
        up.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: 256, sourceBytesPerImage: 256 * 64, sourceSize: all,
                to: painted, destinationSlice: 0, destinationLevel: 0, destinationOrigin: zero)
        up.endEncoding()
        let finished = FinishedMaps(), surface = try XCTUnwrap(doc.finishedSurface(0))
        XCTAssertTrue(finished.isOutdated(surface, width: 64, height: 64))
        finished.encode([.baseColor: painted], changed: [.baseColor], surface: surface, width: 64, height: 64, heightFill: 0.5, strength: 1, commands)
        XCTAssertFalse(finished.isOutdated(surface, width: 64, height: 64))
        let shown = try XCTUnwrap(finished[.baseColor])
        XCTAssertEqual(shown.mipmapLevelCount, 7)
        let down = try XCTUnwrap(commands.makeBlitCommandEncoder())
        down.copy(from: shown, sourceSlice: 0, sourceLevel: 0, sourceOrigin: zero, sourceSize: all,
                  to: result, destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256 * 64)
        down.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let values = UnsafeBufferPointer(start: result.contents().assumingMemoryBound(to: UInt8.self), count: bytes.count)
        XCTAssertEqual(values.filter { $0 != 255 }.count, 0, "Every texel between the islands has the color of the nearest one")
    }

    func testSmoothResizingAndSpacing() {
        let image = PixelImage(width: 4, height: 1)
        for (x, v) in [UInt8(0), 100, 200, 100].enumerated() { image.set(x, 0, SIMD4(v, v, v, 255)) }
        let half = image.resized(width: 2, height: 1, smooth: true)
        XCTAssertEqual(Int(half.get(0, 0).x), 50, accuracy: 1)
        XCTAssertEqual(Int(half.get(1, 0).x), 150, accuracy: 1)
        // What's see-through has no say in the color.
        image.set(0, 0, SIMD4(0, 0, 0, 0))
        let mixed = image.resized(width: 2, height: 1, smooth: true).get(0, 0)
        XCTAssertEqual(Int(mixed.x), 100, accuracy: 1)
        XCTAssertEqual(Int(mixed.w), 128, accuracy: 1)
        XCTAssertEqual([AutoUV.gap(2048, smooth: false), AutoUV.gap(512, smooth: true), AutoUV.gap(2048, smooth: true)], [2, 4, 16])
    }

    func testTheStyleIsSavedAndExported() throws {
        let doc = document()
        XCTAssertEqual(try ProjectFile.decode(doc.projectData()).materials.first?.smooth, true)
        doc.activeMaterialObject.smooth = false
        XCTAssertEqual(try ProjectFile.decode(doc.projectData()).materials.first?.smooth, false)
        for smooth in [true, false] {
            let png = try XCTUnwrap(Exporter.png(Exporter.Image(name: "M", width: 2, height: 2, rgba: [UInt8](repeating: 255, count: 16), hasAlpha: false)))
            let material = GLBWriter.MaterialImages(name: "M", baseColor: png, alphaMask: false, emissiveStrength: 1, smooth: smooth)
            let glb = try GLBWriter.write(mesh: .sampleCube(), materials: [material])
            XCTAssertEqual(glb.range(of: Data("9987".utf8)) != nil, smooth)
        }
    }

    func testSmoothOutlinesCanBeDrawn() throws {
        try XCTSkipUnless(SmoothOutlines.isSupported)
        _ = ViewportPipelines.with(samples: 4)
        let picture = try XCTUnwrap(ScenePicture(width: 8, height: 8, normals: false, samples: 4))
        XCTAssertEqual(picture.samples?.color.sampleCount, 4)
        XCTAssertTrue(picture.fits(width: 8, height: 8, normals: false, samples: 4))
        XCTAssertFalse(picture.fits(width: 8, height: 8, normals: false))
    }
}
