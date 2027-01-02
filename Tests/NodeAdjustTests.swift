import XCTest
import Metal
import simd
@testable import PixelPaint

final class NodeAdjustTests: XCTestCase {
    private func node(_ kind: NodeKind, _ params: [String: NodeValue] = [:]) -> GraphNode {
        GraphNode(id: UUID(), kind: kind, position: .zero, params: params, exposed: [])
    }

    // MARK: - CPU: packing

    func testPackRampStops() {
        let stops = [RampStop(position: 1, color: SIMD4<Float>(0, 0, 1, 1)),
                     RampStop(position: 0, color: SIMD4<Float>(1, 0, 0, 1)),
                     RampStop(position: 0.5, color: SIMD4<Float>(0, 1, 0, 1))]
        let n = node(.colorRamp, ["ramp": .ramp(stops)])
        let data = NodeParams.extraData(for: n, inputs: NodeInputs())
        XCTAssertEqual(data.count, 6)
        XCTAssertEqual(data[0], SIMD4<Float>(1, 0, 0, 1))
        XCTAssertEqual(data[1].x, 0)
        XCTAssertEqual(data[2], SIMD4<Float>(0, 1, 0, 1))
        XCTAssertEqual(data[3].x, 0.5)
        XCTAssertEqual(data[4], SIMD4<Float>(0, 0, 1, 1))
        XCTAssertEqual(data[5].x, 1)
        let bytes = data.withUnsafeBytes { Array($0) }
        XCTAssertEqual(bytes.count, 6 * 16)
    }

    func testRampStopsCappedAtSixteen() {
        let stops = (0..<20).map { RampStop(position: Float($0) / 20, color: .one) }
        let data = NodeParams.extraData(for: node(.colorRamp, ["ramp": .ramp(stops)]), inputs: NodeInputs())
        XCTAssertEqual(data.count, 32)
    }

    func testDitherOptionsExcludeBrushOnlyPatterns() {
        XCTAssertFalse(NodeCatalog.ditherOptions.contains("off"))
        XCTAssertFalse(NodeCatalog.ditherOptions.contains("pressure"))
        XCTAssertTrue(NodeCatalog.ditherOptions.contains("checker"))
    }

    func testPackDitherDropsBrushOnlyPatterns() {
        let checker = DitherPattern.checker.rawValue
        XCTAssertEqual(Int(NodeParams.pack(node(.dither, ["pattern": .option("rows")])).i[0].x),
                       DitherPattern.rows.rawValue)
        for name in ["off", "pressure", "nonsense"] {
            XCTAssertEqual(Int(NodeParams.pack(node(.dither, ["pattern": .option(name)])).i[0].x), checker)
        }
    }

    func testPaletteExtraDataUsesCopyOrActive() {
        let copy = PaletteCopy(name: "x", colors: [SIMD4<Float>(1, 0, 0, 1)])
        let active = [SIMD4<Float>(0, 1, 0, 1), SIMD4<Float>(0, 0, 1, 1)]
        let inputs = NodeInputs(palette: active)
        XCTAssertEqual(NodeParams.extraData(for: node(.snapToPalette, ["palette": .palette(copy)]),
                                            inputs: inputs), copy.colors)
        XCTAssertEqual(NodeParams.extraData(for: node(.snapToPalette), inputs: inputs), active)
    }

    func testTransformCropsWithinColorOutput() throws {
        let bytes = try adjustColor(.transform, ["cropLeft":.float(0.25),"cropBottom":.float(0.25),
            "offset":.vector([1,0,0])], source:[1,1,1,1])
        for y in 0..<4 {
            for x in 0..<4 {
                let start = 4*(4*y+x)
                XCTAssertEqual(Array(bytes[start..<start+4]),x == 1 || y == 3 ? [0,0,0,255] : [255,255,255,255])
            }
        }
    }

    func testTransformHasScaleXY() {
        XCTAssertEqual(NodeKind.transform.spec.params.map { $0.name },
                       ["offset", "rotation", "scaleX", "scaleY", "tile", "cropLeft", "cropRight", "cropTop", "cropBottom"])
        for name in ["scaleX", "scaleY"] {
            let p = NodeKind.transform.spec.params.first { $0.name == name }
            XCTAssertEqual(p?.defaultValue, .float(1))
            XCTAssertEqual(p?.range, 0.1...8)
        }
    }

    func testWarpHasAngleAndDirectionNotEditable() throws {
        let spec = NodeKind.warp.spec
        XCTAssertEqual(spec.params.map { $0.name }, ["push", "amount", "angle", "tile"])
        let angle = try XCTUnwrap(spec.params.first { $0.name == "angle" })
        XCTAssertFalse(angle.clamp)
        XCTAssertEqual(angle.range, 0...360)
        let dir = try XCTUnwrap(spec.inputs.first { $0.name == "Direction" })
        XCTAssertFalse(dir.editable)
    }

    func testPackAdjustParams() {
        let t = NodeParams.pack(node(.transform, ["offset": .vector(SIMD3<Float>(3, -2, 0)),
                                                  "rotation": .float(90), "scaleX": .float(2), "scaleY": .float(3),
                                                  "tile": .bool(false)]))
        XCTAssertEqual(t.f[0].x, 3)
        XCTAssertEqual(t.f[0].y, -2)
        XCTAssertEqual(t.f[1].x, 90)
        XCTAssertEqual(t.f[2].x, 2)
        XCTAssertEqual(t.f[3].x, 3)
        XCTAssertEqual(t.i[0].x, 0)
        XCTAssertEqual(NodeParams.pack(node(.posterize, ["steps": .int(6)])).i[0].x, 6)
    }

    // MARK: - GPU

    private struct Built {
        var graph = NodeGraph.empty()
        var outputID: UUID { graph.outputNode!.id }

        mutating func add(_ kind: NodeKind, _ params: [String: NodeValue] = [:]) -> UUID {
            let id = graph.add(kind, at: .zero)
            let i = graph.nodes.firstIndex { $0.id == id }!
            graph.nodes[i].params = params
            return id
        }

        mutating func wire(_ from: UUID, _ fromSocket: String, _ to: UUID, _ toSocket: String) throws {
            try graph.connect(NodeLink(from: from, fromSocket: fromSocket, to: to, toSocket: toSocket))
        }
    }

    private func run(_ graph: NodeGraph, inputs: NodeInputs = NodeInputs(), size: Int = 4) throws
        -> [Channel: [UInt8]] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let ev = NodeEvaluator(width: size, height: size)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(ev.evaluate(graph: graph, inputs: inputs, dirty: [], commands: cb))
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        let done = expectation(description: "bytes")
        var result: [Channel: [UInt8]] = [:]
        ev.outputBytes { channels, _ in
            result = channels
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    /// Color source -> adjust node -> Output Color; returns the base color bytes.
    private func adjustColor(_ kind: NodeKind, _ params: [String: NodeValue], source: SIMD4<Float>,
                             inputs: NodeInputs = NodeInputs()) throws -> [UInt8] {
        var g = Built()
        let c = g.add(.color, ["color": .color(source)])
        let n = g.add(kind, params)
        try g.wire(c, "Color", n, "Color")
        try g.wire(n, "Color", g.outputID, "Color")
        return try XCTUnwrap(try run(g.graph, inputs: inputs)[.baseColor])
    }

    /// A size x size picture whose grey level rises left to right (0 to 255), opaque.
    private func gradientImage(size: Int) throws -> (UUID, MTLTexture) {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var bytes = [UInt8]()
        for _ in 0..<size {
            for x in 0..<size {
                let v = UInt8(x * 255 / (size - 1))
                bytes += [v, v, v, 255]
            }
        }
        let tex = try bytes.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: size, height: size, format: .rgba8Unorm,
                                          bytes: raw, bytesPerRow: size * 4))
        }
        return (UUID(), tex)
    }

    private func ditherField(_ value: Float, _ pattern: DitherPattern, size: Int = 8) throws -> [UInt8] {
        var g = Built()
        let v = g.add(.value, ["value": .float(value)])
        let d = g.add(.dither, ["pattern": .option(String(describing: pattern))])
        try g.wire(v, "Value", d, "Value")
        try g.wire(d, "Value", g.outputID, "Roughness")
        let rough = try XCTUnwrap(try run(g.graph, size: size)[.roughness])
        return (0..<(size * size)).map { rough[$0 * 4] }
    }

    private static let ditherCoverage: [DitherPattern: Float] = [
        .checker: 0.5, .quarter: 0.25, .threeQuarter: 0.75, .rows: 0.5, .columns: 0.5, .diagonal: 0.25
    ]

    func testDitherMatchesCPU() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        for (pattern, c) in Self.ditherCoverage {
            let field = try ditherField(c, pattern)
            for y in 0..<8 {
                for x in 0..<8 {
                    let expected: UInt8 = pattern.covers(x, y, amount: 1) ? 255 : 0
                    XCTAssertEqual(field[y * 8 + x], expected, "\(pattern) at \(x),\(y)")
                }
            }
        }
    }

    func testDitherEndpointsAreEmptyAndFull() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        for pattern in Self.ditherCoverage.keys {
            XCTAssertEqual(Set(try ditherField(0, pattern)), [0], "\(pattern) at 0")
            XCTAssertEqual(Set(try ditherField(1, pattern)), [255], "\(pattern) at 1")
        }
    }

    func testDitherDensityRisesAlongGradient() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (id, tex) = try gradientImage(size: 16)
        for pattern in [DitherPattern.checker, .threeQuarter, .diagonal] {
            var g = Built()
            let img = g.add(.image, ["image": .image(id), "tile": .bool(false)])
            let d = g.add(.dither, ["pattern": .option(String(describing: pattern))])
            try g.wire(img, "Color", d, "Value")
            try g.wire(d, "Value", g.outputID, "Roughness")
            let r = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 16)[.roughness])
            // Bayer and every pattern repeat every 4 columns, so a column must never have
            // fewer texels on than the column 4 to its left (which sees a lower value).
            var counts = [Int]()
            for x in 0..<16 {
                var count = 0
                for y in 0..<16 where r[(y * 16 + x) * 4] == 255 { count += 1 }
                counts.append(count)
            }
            for x in 4..<16 {
                XCTAssertGreaterThanOrEqual(counts[x], counts[x - 4], "\(pattern) column \(x)")
            }
            let previous = counts[15]
            XCTAssertEqual(previous, 16)
            XCTAssertEqual(counts[0], 0)
        }
    }

    func testPosterizeSteps() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (id, tex) = try gradientImage(size: 16)
        var g = Built()
        let img = g.add(.image, ["image": .image(id), "tile": .bool(false)])
        let p = g.add(.posterize, ["steps": .int(4)])
        try g.wire(img, "Color", p, "Color")
        try g.wire(p, "Color", g.outputID, "Color")
        let color = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 16)[.baseColor])
        var distinct = Set<UInt8>()
        for t in 0..<256 { distinct.insert(color[t * 4]) }
        XCTAssertEqual(distinct, [0, 85, 170, 255])
    }

    func testPixelateMakesBlocks() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (id, tex) = try gradientImage(size: 16)
        for pick in ["middle", "average"] {
            var g = Built()
            let img = g.add(.image, ["image": .image(id), "tile": .bool(false)])
            let p = g.add(.pixelate, ["size": .int(4), "pick": .option(pick)])
            try g.wire(img, "Color", p, "Color")
            try g.wire(p, "Color", g.outputID, "Color")
            let color = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 16)[.baseColor])
            var seen = Set<UInt8>()
            for y in 0..<16 {
                for x in 0..<16 {
                    let value = color[(y * 16 + x) * 4]
                    XCTAssertEqual(value, color[((y / 4 * 4) * 16 + x / 4 * 4) * 4], "\(pick) \(x) \(y)")
                    seen.insert(value)
                }
            }
            XCTAssertEqual(seen.count, 4, pick)
        }
    }

    func testSwitchUsesTheChosenInputAndAMissingPartIsBlack() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        for (choice, expected) in [("A", UInt8(255)), ("B", UInt8(0))] {
            var g = Built()
            let a = g.add(.color, ["color": .color(SIMD4<Float>(1, 0, 0, 1))]), b = g.add(.color, ["color": .color(SIMD4<Float>(0, 0, 1, 1))])
            let s = g.add(.switcher, ["choice": .option(choice)]), part = g.add(.partMask)
            try g.wire(a, "Color", s, "A")
            try g.wire(b, "Color", s, "B")
            try g.wire(s, "Color", g.outputID, "Color")
            try g.wire(part, "Value", g.outputID, "Roughness")
            let out = try run(g.graph)
            XCTAssertEqual(out[.baseColor]?[0], expected)
            XCTAssertEqual(out[.roughness]?[0], 0)
        }
    }

    func testSnapToPaletteUsesOnlyPaletteColors() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (id, tex) = try gradientImage(size: 16)
        let red = SIMD4<Float>(1, 0, 0, 1), white = SIMD4<Float>(1, 1, 1, 1)
        var g = Built()
        let img = g.add(.image, ["image": .image(id), "tile": .bool(false)])
        let s = g.add(.snapToPalette, ["palette": .palette(PaletteCopy(name: "t", colors: [red, white]))])
        try g.wire(img, "Color", s, "Color")
        try g.wire(s, "Color", g.outputID, "Color")
        let color = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 16)[.baseColor])
        var seen = Set<[UInt8]>()
        for t in 0..<256 { seen.insert(Array(color[t * 4..<t * 4 + 4])) }
        XCTAssertEqual(seen, [[255, 0, 0, 255], [255, 255, 255, 255]])
    }

    func testSnapToActivePaletteAndEmptyPassThrough() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let src = SIMD4<Float>(0.2, 0.2, 0.2, 1)
        let snapped = try adjustColor(.snapToPalette, [:], source: src,
                                      inputs: NodeInputs(palette: [SIMD4<Float>(0, 1, 0, 1)]))
        XCTAssertEqual(Array(snapped[0..<4]), [0, 255, 0, 255])
        let pass = try adjustColor(.snapToPalette, [:], source: src)
        XCTAssertEqual(Int(pass[0]), 51, accuracy: 1)
    }

    func testInvertAndLevels() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let inv = try adjustColor(.invert, [:], source: SIMD4<Float>(1, 0, 0.5, 1))
        XCTAssertEqual(inv[0], 0)
        XCTAssertEqual(inv[1], 255)
        XCTAssertEqual(Int(inv[2]), 128, accuracy: 1)
        XCTAssertEqual(inv[3], 255)
        let lv = try adjustColor(.levels, ["inLow": .float(0.25), "inHigh": .float(0.75)],
                                 source: SIMD4<Float>(0.25, 0.5, 0.75, 1))
        XCTAssertEqual(lv[0], 0)
        XCTAssertEqual(Int(lv[1]), 128, accuracy: 1)
        XCTAssertEqual(lv[2], 255)
    }

    func testHsvAdjustHueShift() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        // Red shifted by 1/3 turn is green.
        let c = try adjustColor(.hsvAdjust, ["hue": .float(Float(1.0) / Float(3.0))], source: SIMD4<Float>(1, 0, 0, 1))
        XCTAssertEqual(Int(c[0]), 0, accuracy: 2)
        XCTAssertEqual(Int(c[1]), 255, accuracy: 2)
        XCTAssertEqual(Int(c[2]), 0, accuracy: 2)
    }

    func testColorRampInterpolates() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let stops = [RampStop(position: 0, color: SIMD4<Float>(0, 0, 0, 1)),
                     RampStop(position: 1, color: SIMD4<Float>(1, 0, 0, 1))]
        var g = Built()
        let v = g.add(.value, ["value": .float(0.5)])
        let r = g.add(.colorRamp, ["ramp": .ramp(stops)])
        try g.wire(v, "Value", r, "Value")
        try g.wire(r, "Color", g.outputID, "Color")
        let c = try XCTUnwrap(try run(g.graph)[.baseColor])
        XCTAssertEqual(Int(c[0]), 128, accuracy: 2)
        XCTAssertEqual(c[1], 0)
    }

    func testThresholdOnGPU() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var g = Built()
        let v = g.add(.value, ["value": .float(0.5)])
        let t = g.add(.threshold, ["threshold": .float(0.5)])
        try g.wire(v, "Value", t, "Value")
        try g.wire(t, "Value", g.outputID, "Roughness")
        let rough = try XCTUnwrap(try run(g.graph)[.roughness])
        XCTAssertEqual(rough[0], 255)
    }

    func testImageNodeReadsPictureNearest() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let px: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255]
        let tex = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 2, height: 2, format: .rgba8Unorm, bytes: raw, bytesPerRow: 8))
        }
        let id = UUID()
        var g = Built()
        let img = g.add(.image, ["image": .image(id)])
        try g.wire(img, "Color", g.outputID, "Color")
        let c = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 2)[.baseColor])
        XCTAssertEqual(c, px)
    }

    func testImageNodeMissingPictureIsTransparent() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var g = Built()
        let img = g.add(.image, ["image": .image(UUID())])
        try g.wire(img, "Alpha", g.outputID, "Roughness")
        let r = try XCTUnwrap(try run(g.graph, size: 2)[.roughness])
        XCTAssertEqual(r[0], 0)
    }

    func testTransformOffsetTilesAndBlurKeepsFlat() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        // 4x1-ish: columns red, green, blue, white repeated down 4 rows.
        var px = [UInt8]()
        for _ in 0..<4 {
            px += [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
        }
        let tex = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 4, height: 4, format: .rgba8Unorm, bytes: raw, bytesPerRow: 16))
        }
        let id = UUID()
        var g = Built()
        let img = g.add(.image, ["image": .image(id)])
        let t = g.add(.transform, ["offset": .vector(SIMD3<Float>(1, 0, 0)), "tile": .bool(true)])
        try g.wire(img, "Color", t, "Color")
        try g.wire(t, "Color", g.outputID, "Color")
        let c = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]))[.baseColor])
        // Content moves one texel right: column 0 now holds the old column 3 (white).
        XCTAssertEqual(Array(c[0..<4]), [255, 255, 255, 255])
        XCTAssertEqual(Array(c[4..<8]), [255, 0, 0, 255])

        let flat = try adjustColor(.blur, ["radius": .float(2)], source: SIMD4<Float>(0, 0.5, 1, 1))
        XCTAssertEqual(flat[0], 0)
        XCTAssertEqual(Int(flat[1]), 128, accuracy: 1)
        XCTAssertEqual(flat[2], 255)
    }

    func testBlurSpreadsSingleDot() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        // 9x9 black picture with one white texel in the middle; radius 1 averages 3x3.
        var px = [UInt8](repeating: 0, count: 9 * 9 * 4)
        for t in 0..<81 { px[t * 4 + 3] = 255 }
        let mid = (4 * 9 + 4) * 4
        px[mid] = 255; px[mid + 1] = 255; px[mid + 2] = 255
        let tex = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 9, height: 9, format: .rgba8Unorm, bytes: raw, bytesPerRow: 36))
        }
        let id = UUID()
        var g = Built()
        let img = g.add(.image, ["image": .image(id)])
        let b = g.add(.blur, ["radius": .float(1)])
        try g.wire(img, "Color", b, "Color")
        try g.wire(b, "Color", g.outputID, "Color")
        let c = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 9)[.baseColor])
        // Centre and its neighbours are 1/9 grey (28); two texels away stays black.
        XCTAssertEqual(Int(c[mid]), 28, accuracy: 2)
        XCTAssertEqual(Int(c[(4 * 9 + 5) * 4]), 28, accuracy: 2)
        XCTAssertEqual(Int(c[(3 * 9 + 3) * 4]), 28, accuracy: 2)
        XCTAssertEqual(c[(4 * 9 + 6) * 4], 0)
        XCTAssertEqual(c[mid + 3], 255)
    }

    private func warpResult(direction: Float?) throws -> [UInt8] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var px = [UInt8]()
        for _ in 0..<8 {
            for x in 0..<8 { let v = UInt8(x * 10); px += [v, 0, 0, 255] }
        }
        let tex = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 8, height: 8, format: .rgba8Unorm, bytes: raw, bytesPerRow: 32))
        }
        let id = UUID()
        var g = Built()
        let img = g.add(.image, ["image": .image(id)])
        let w = g.add(.warp, ["amount": .float(2)])
        try g.wire(img, "Color", w, "Color")
        if let direction {
            let d = g.add(.value, ["value": .float(direction)])
            try g.wire(d, "Value", w, "Direction")
        }
        try g.wire(w, "Color", g.outputID, "Color")
        return try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 8)[.baseColor])
    }

    func testWarpUnconnectedDoesNotShiftAndDirectionOneShiftsAmount() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let none = try warpResult(direction: nil)
        // Direction 1.0 gives (1 - 0.5) * 2 * 2 = +2 texels: texel x reads from x + 2, clamped.
        let shifted = try warpResult(direction: 1)
        for x in 0..<8 {
            XCTAssertEqual(none[x * 4], UInt8(x * 10), "unconnected x=\(x)")
            XCTAssertEqual(shifted[x * 4], UInt8(min(x + 2, 7) * 10), "shifted x=\(x)")
        }
    }

    func testEdgeDetectFindsStep() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        // Left half black, right half white, 8 wide.
        var px = [UInt8]()
        for _ in 0..<8 {
            for x in 0..<8 { let v: UInt8 = x < 4 ? 0 : 255; px += [v, v, v, 255] }
        }
        let tex = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 8, height: 8, format: .rgba8Unorm, bytes: raw, bytesPerRow: 32))
        }
        let id = UUID()
        var g = Built()
        let img = g.add(.image, ["image": .image(id)])
        let e = g.add(.edgeDetect, ["width": .float(1)])
        try g.wire(img, "Color", e, "Value")
        try g.wire(e, "Value", g.outputID, "Roughness")
        let r = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: tex]), size: 8)[.roughness])
        for x in 0..<8 {
            let expected: UInt8 = (x == 3 || x == 4) ? 255 : 0
            XCTAssertEqual(r[(2 * 8 + x) * 4], expected, "x=\(x)")
        }
    }
}

extension NodeAdjustTests {
    func testGrowShrinkAndDirectionalBlur() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var px = [UInt8]()
        for _ in 0..<8 {
            for x in 0..<8 {
                let v: UInt8 = x < 4 ? 0 : 255
                px += [v, v, v, 255]
            }
        }
        let texture = try px.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 8, height: 8, format: .rgba8Unorm, bytes: raw, bytesPerRow: 32))
        }
        func row(_ kind: NodeKind, _ radius: Int, angle: Float = 0, tile: Bool = false, one: Bool = false) throws -> [UInt8] {
            var g = Built()
            let id = UUID()
            let img = g.add(.image, ["image": .image(id)])
            let filter = g.add(kind, ["radius": .int(radius), "tile": .bool(tile), "angle": .float(angle), "oneSided": .bool(one)])
            let socket = kind == .growShrink ? "Value" : "Color"
            try g.wire(img, "Color", filter, socket)
            try g.wire(filter, socket, g.outputID, "Roughness")
            let maps = try run(g.graph, inputs: NodeInputs(images: [id: texture]), size: 8)
            let bytes = try XCTUnwrap(maps[.roughness])
            return (0..<8).map { bytes[$0 * 4] }
        }
        XCTAssertEqual(try row(.growShrink, 1), [0,0,0,255,255,255,255,255])
        XCTAssertEqual(try row(.growShrink, -1), [0,0,0,0,0,255,255,255])
        XCTAssertEqual(try row(.growShrink, 1, tile: true).first, 255)
        XCTAssertEqual(try row(.directionalBlur, 1), [0,0,0,85,170,255,255,255])
        XCTAssertEqual(try row(.directionalBlur, 2, one: true), [0,0,0,0,85,170,255,255])
        XCTAssertEqual(try row(.directionalBlur, 2, angle: 180, one: true), [0,0,85,170,255,255,255,255])
        XCTAssertEqual(try row(.directionalBlur, 0, one: true), try row(.growShrink, 0))
        XCTAssertEqual(try row(.directionalBlur, 1, angle: 90), try row(.growShrink, 0))
    }
}

extension NodeAdjustTests {
    /// The multi-pass filters against a plain one-pixel-at-a-time version, at small and large sizes.
    func testLargeFiltersMatchDirectVersions() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        for size in [8, 24] { try checkFilters(gpu, size) }
    }

    private func checkFilters(_ gpu: NodeGPU, _ n: Int) throws {
        var state: UInt32 = 7
        let grey = (0..<n * n).map { _ -> Int in
            state = state &* 1664525 &+ 1013904223
            return state >> 28 == 0 ? Int(state >> 16 & 255) : 40
        }
        let pixels: [UInt8] = grey.flatMap { v -> [UInt8] in [UInt8(v), UInt8(v), UInt8(v), 255] }
        let texture = try pixels.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: n, height: n, format: .rgba8Unorm, bytes: raw, bytesPerRow: n * 4))
        }
        func filtered(_ kind: NodeKind, _ params: [String: NodeValue]) throws -> [Int] {
            var g = Built()
            let id = UUID()
            let img = g.add(.image, ["image": .image(id)])
            let filter = g.add(kind, params)
            let socket = kind == .blur ? "Color" : "Value"
            try g.wire(img, "Color", filter, socket)
            try g.wire(filter, socket, g.outputID, "Roughness")
            let bytes = try XCTUnwrap(try run(g.graph, inputs: NodeInputs(images: [id: texture]), size: n)[.roughness])
            return (0..<n * n).map { Int(bytes[$0 * 4]) }
        }
        func at(_ x: Int, _ y: Int, _ tile: Bool) -> Int {
            tile ? grey[(y % n + n) % n * n + (x % n + n) % n] : grey[min(max(y, 0), n - 1) * n + min(max(x, 0), n - 1)]
        }
        let plain = try filtered(.growShrink, ["radius": .int(0)])
        XCTAssertEqual(plain, grey, "the unfiltered picture")
        func compare(_ got: [Int], _ name: String, _ expected: (Int, Int) -> Int) {
            let worst = (0..<n * n).map { abs(got[$0] - expected($0 % n, $0 / n)) }.max() ?? 0
            XCTAssertLessThanOrEqual(worst, 1, "\(name) at \(n)")
        }
        for r in n == 24 ? [1, 2, 7, 20] : [3, 64] {
            compare(try filtered(.blur, ["radius": .float(Float(r))]), "blur \(r)") { x, y in
                var sum = 0
                for j in -r...r { for i in -r...r { sum += at(x + i, y + j, false) } }
                return Int((Float(sum) / Float((2 * r + 1) * (2 * r + 1))).rounded())
            }
            for (sign, tile) in [(1, false), (-1, false), (1, true)] {
                compare(try filtered(.growShrink, ["radius": .int(sign * r), "tile": .bool(tile)]), "grow \(sign * r) \(tile)") { x, y in
                    var best = sign * at(x, y, tile)
                    for j in -r...r { for i in -r...r where i * i + j * j <= r * r { best = max(best, sign * at(x + i, y + j, tile)) } }
                    return sign * best
                }
            }
            compare(try filtered(.edgeDetect, ["width": .float(Float(r))]), "edge \(r)") { x, y in
                for j in 1 - r...r - 1 {
                    for i in 1 - r...r - 1 {
                        let c = at(x + i, y + j, false)
                        for d in [(1, 0), (-1, 0), (0, 1), (0, -1)] where at(min(max(x + i, 0), n - 1) + d.0, min(max(y + j, 0), n - 1) + d.1, false) != c { return 255 }
                    }
                }
                return 0
            }
        }
    }

    func testMaterialFillChannels() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let source = b.add(.materialFill, ["color": .color(SIMD4<Float>(1,0,0,1)),
            "roughness": .float(0.25), "metal": .float(1), "ao": .float(0.75)])
        for (name, _) in LayerNode.socketChannels { try b.wire(source, name, b.outputID, name) }
        let maps = try run(b.graph)
        XCTAssertEqual(maps.count, 8)
        XCTAssertEqual(maps[.normal].map { Array($0.prefix(3)) }, [128, 128, 255], "A fill is flat")
        XCTAssertEqual(maps[.baseColor]?.first, 255)
        XCTAssertEqual(maps[.roughness]?.first, 64)
        XCTAssertEqual(maps[.metallic]?.first, 255)
        XCTAssertEqual(maps[.ao]?.first, 191)
    }

    func testImageRepeatMirrorAndClip() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (key, texture) = try gradientImage(size: 8)
        func row(_ wrap: String) throws -> [UInt8] {
            var b = Built()
            let image = b.add(.image, ["image": .image(key), "wrap": .option(wrap), "tileU": .float(2)])
            try b.wire(image, "Color", b.outputID, "Color")
            let result = try run(b.graph, inputs: NodeInputs(images: [key: texture]), size: 8)
            return try XCTUnwrap(result[.baseColor])
        }
        let repeated = try row("Repeat")
        let mirrored = try row("Mirror")
        XCTAssertEqual(repeated[0], repeated[16])
        XCTAssertNotEqual(repeated[0], mirrored[0])
        XCTAssertEqual(try row("Clip")[3], 0)
        XCTAssertEqual(try row("Clip")[15], 255)
        XCTAssertEqual(node(.image, ["tile": .bool(false)]).value("wrap"), .option("Clamp"))
    }
}
