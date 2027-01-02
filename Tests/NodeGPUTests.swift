import XCTest
import Metal
import simd
@testable import PixelPaint

final class NodeGPUTests: XCTestCase {
    // MARK: - CPU: params packing

    private func node(_ kind: NodeKind, _ params: [String: NodeValue] = [:]) -> GraphNode {
        GraphNode(id: UUID(), kind: kind, position: .zero, params: params, exposed: [])
    }

    func testPackMathParams() throws {
        let n = node(.math, ["op": .option("multiply")])
        let p = NodeParams.pack(n)
        let index = try XCTUnwrap(NodeCatalog.mathOps.firstIndex(of: "multiply"))
        XCTAssertEqual(Int(p.i[0].x), index)
    }

    func testPackOutputHasNoParams() {
        XCTAssertEqual(NodeParams.pack(node(.output)), NodeParams())
    }

    func testPackUnknownOptionUsesDefault() {
        let p = NodeParams.pack(node(.math, ["op": .option("fract")]))
        XCTAssertEqual(Int(p.i[0].x), NodeCatalog.mathOps.firstIndex(of: "add"))
    }

    func testMathOpsMatchSpec() {
        XCTAssertEqual(NodeCatalog.mathOps, ["add", "subtract", "multiply", "divide", "min", "max", "power",
                                             "abs", "floor", "modulo", "step", "smoothstep",
                                             "sin", "cos", "fraction", "lerp", "sign", "negate", "clamp"])
    }

    func testBlendPacksRawModeAndSkipsStackOnlyModes() {
        XCTAssertFalse(NodeCatalog.blendOptions.contains("replace"))
        XCTAssertFalse(NodeCatalog.blendOptions.contains("passthrough"))
        let p = NodeParams.pack(node(.blend, ["mode": .option("multiply"), "factor": .float(0.75)]))
        XCTAssertEqual(Int(p.i[0].x), NodeCatalog.blendOptions.firstIndex(of: "multiply"))
        XCTAssertEqual(Int(p.i[0].y), BlendMode.multiply.rawValue)
        XCTAssertEqual(p.f[0].x, 0.75)
    }

    func testParamsByteLayout() {
        var p = NodeParams()
        p.f[1] = SIMD4<Float>(1, 2, 3, 4)
        p.setInt(5, 7)
        p.info = SIMD4<UInt32>(10, 20, 3, 9)
        let b = p.bytes
        XCTAssertEqual(b.count, NodeParams.byteCount)
        let f = b.withUnsafeBytes { $0.load(fromByteOffset: 16 + 8, as: Float.self) }
        XCTAssertEqual(f, 3)
        let i = b.withUnsafeBytes { $0.load(fromByteOffset: 256 + 16 + 4, as: Int32.self) }
        XCTAssertEqual(i, 7)
        let w = b.withUnsafeBytes { $0.load(fromByteOffset: 320 + 12, as: UInt32.self) }
        XCTAssertEqual(w, 9)
    }

    func testParamsLayoutIs336Bytes() {
        XCTAssertEqual(NodeParams().bytes.count, 336)
    }

    func testReservedSlotsAreLast() {
        XCTAssertEqual(NodeParams.paramIntSlots, 12)
        XCTAssertEqual(NodeParams.pairBaseSlot, 14)
        XCTAssertEqual(NodeParams.extraCountSlot, 15)
        var p = NodeParams()
        p.setInt(NodeParams.extraCountSlot, 7)
        let b = p.bytes
        // f is 256 bytes, i is 64 (256..<320), info 320..<336: slot 15 is bytes 316..<320,
        // the last int just before info.
        let slot = b.withUnsafeBytes { $0.load(fromByteOffset: 316, as: Int32.self) }
        XCTAssertEqual(slot, 7)
        let infoFirst = b.withUnsafeBytes { $0.load(fromByteOffset: 320, as: UInt32.self) }
        XCTAssertEqual(infoFirst, 0)
    }

    func testGenericPackingFillsUpTo16Floats() {
        let specs = (0..<12).map {
            ParamSpec(name: "p\($0)", label: "P", defaultValue: .float(0), range: nil, options: [])
        }
        var values: [String: NodeValue] = [:]
        for k in 0..<12 { values["p\(k)"] = .float(Float(k) + 1) }
        let p = NodeParams.packGeneric(params: specs, values: values)
        XCTAssertEqual(p.f[11].x, 12)
        XCTAssertEqual(p.f[0].x, 1)
    }

    func testSeedGoesToInfo() {
        let p = NodeParams.packGeneric(node(.noise, ["type": .option("white"), "seed": .int(42)]))
        XCTAssertEqual(p.info.w, 42)
        XCTAssertEqual(p.i[0].x, Int32(NodeCatalog.noiseTypes.firstIndex(of: "white")!))
    }

    func testHalfBits() {
        XCTAssertEqual(NodeGPU.halfBits(0), 0)
        XCTAssertEqual(NodeGPU.halfBits(1), 0x3c00)
        XCTAssertEqual(NodeGPU.halfBits(0.5), 0x3800)
        XCTAssertEqual(NodeGPU.halfBits(-2), 0xc000)
        XCTAssertEqual(NodeGPU.halfBits(100_000), 0x7c00)
    }

    func testConversionToValueUsesWireForm() {
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(1, 1, 1, 1), from: .color, to: .value),
                       SIMD4<Float>(1, 1, 1, 1))
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(0.3, 0.6, 0.9, 0), from: .vector, to: .value).w, 1)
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

    private func run(_ graph: NodeGraph, inputs: NodeInputs = NodeInputs(), size: Int = 4,
                     evaluator: NodeEvaluator? = nil) throws -> ([Channel: [UInt8]], [UInt8]) {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let ev = evaluator ?? NodeEvaluator(width: size, height: size)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(ev.evaluate(graph: graph, inputs: inputs, dirty: [], commands: cb))
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        let done = expectation(description: "bytes")
        var result: ([Channel: [UInt8]], [UInt8]) = ([:], [])
        ev.outputBytes { channels, coverage in
            result = (channels, coverage)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    private func mapData(size: Int, uncovered: Set<Int>) -> ModelMapData {
        let n = size * size
        var covered = [Bool](repeating: true, count: n)
        for i in uncovered { covered[i] = false }
        return ModelMapData(width: size, height: size,
                            positionTexels: [SIMD3<Float>](repeating: .zero, count: n),
                            normals: [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: n),
                            curvature: [Float](repeating: 0.5, count: n),
                            ao: [Float](repeating: 1, count: n),
                            island: [Float](repeating: 0, count: n), covered: covered)
    }

    func testMathMultiplyOnGPU() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let a = b.add(.value, ["value": .float(0.5)])
        let c = b.add(.value, ["value": .float(0.5)])
        let m = b.add(.math, ["op": .option("multiply")])
        try b.wire(a, "Value", m, "A")
        try b.wire(c, "Value", m, "B")
        try b.wire(m, "Value", b.outputID, "Roughness")
        let (channels, coverage) = try run(b.graph)
        let rough = try XCTUnwrap(channels[.roughness])
        XCTAssertEqual(rough.count, 16 * 4)
        for t in 0..<16 {
            XCTAssertEqual(Int(rough[t * 4]), 64, accuracy: 1)
            XCTAssertEqual(rough[t * 4 + 3], 255)
        }
        XCTAssertEqual(Set(channels.keys), [.roughness])
        XCTAssertEqual(coverage, [UInt8](repeating: 255, count: 16))
    }

    func testOutputPackLeavesUncoveredTransparent() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let maps = try XCTUnwrap(ModelMaps(data: mapData(size: 4, uncovered: [0])))
        var b = Built()
        let col = b.add(.color, ["color": .color(SIMD4<Float>(1, 0, 0, 1))])
        try b.wire(col, "Color", b.outputID, "Color")
        let (channels, coverage) = try run(b.graph, inputs: NodeInputs(maps: maps))
        let color = try XCTUnwrap(channels[.baseColor])
        XCTAssertEqual(color[3], 0)
        XCTAssertEqual(coverage[0], 0)
        for t in 1..<16 {
            XCTAssertEqual(color[t * 4], 255)
            XCTAssertEqual(color[t * 4 + 3], 255)
            XCTAssertEqual(coverage[t], 255)
        }
    }

    func testEvaluatorTreatsMissingLayerAsEmpty() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let layer = b.add(.layerInput, ["layer": .layer(UUID())])
        try b.wire(layer, "Color", b.outputID, "Color")
        try b.wire(layer, "Coverage", b.outputID, "Mask")
        let (channels, coverage) = try run(b.graph, inputs: NodeInputs(layer: { _ in nil }))
        let color = try XCTUnwrap(channels[.baseColor])
        for t in 0..<16 { XCTAssertEqual(color[t * 4 + 3], 0) }
        XCTAssertEqual(coverage, [UInt8](repeating: 0, count: 16))
    }

    func testLayerMaskSocket() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let layer = b.add(.layerInput, ["layer": .layer(UUID())])
        try b.wire(layer, "Mask", b.outputID, "Mask")
        var inputs = NodeInputs()
        inputs.layerMask = { _ in NodeGPU.shared?.constant(SIMD4(repeating: 0.5)) }
        let (_, coverage) = try run(b.graph, inputs: inputs)
        XCTAssertEqual(Int(coverage[0]), 128, accuracy: 1)
    }

    func testMaskSocketSetsCoverageNotOpacityChannel() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let col = b.add(.color)
        let half = b.add(.value, ["value": .float(0.5)])
        try b.wire(col, "Color", b.outputID, "Color")
        try b.wire(half, "Value", b.outputID, "Mask")
        let (channels, coverage) = try run(b.graph)
        let color = try XCTUnwrap(channels[.baseColor])
        for t in 0..<16 {
            XCTAssertEqual(Int(color[t * 4 + 3]), 128, accuracy: 1)
            XCTAssertEqual(Int(coverage[t]), 128, accuracy: 1)
        }
        XCTAssertNil(channels[.opacity])
    }

    func testValueToColorConvertsAndSplitColorPairs() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let col = b.add(.color, ["color": .color(SIMD4<Float>(0.2, 0.4, 0.6, 1))])
        let split = b.add(.splitColor)
        try b.wire(col, "Color", split, "Color")
        try b.wire(split, "B", b.outputID, "Metal")
        try b.wire(split, "G", b.outputID, "Emissive")   // value -> color conversion
        let (channels, _) = try run(b.graph)
        let metal = try XCTUnwrap(channels[.metallic])
        let emissive = try XCTUnwrap(channels[.emissive])
        XCTAssertEqual(Int(metal[0]), 153, accuracy: 1)
        XCTAssertEqual(Int(emissive[0]), 102, accuracy: 1)
        XCTAssertEqual(Int(emissive[2]), 102, accuracy: 1)
        XCTAssertEqual(emissive[3], 255)
    }

    func testReevaluatesOnlyWhenSomethingChanged() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var b = Built()
        let v = b.add(.value, ["value": .float(0.2)])
        try b.wire(v, "Value", b.outputID, "Height")
        let ev = NodeEvaluator(width: 4, height: 4)
        _ = try run(b.graph, evaluator: ev)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertFalse(ev.evaluate(graph: b.graph, inputs: NodeInputs(), dirty: [], commands: cb))
        cb.commit()
        let i = b.graph.nodes.firstIndex { $0.id == v }!
        b.graph.nodes[i].params["value"] = .float(1)
        let (channels, _) = try run(b.graph, evaluator: ev)
        XCTAssertEqual(channels[.height]?[0], 255)
    }

    func testThumbnailIs48() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let v = b.add(.value)
        try b.wire(v, "Value", b.outputID, "Height")
        let ev = NodeEvaluator(width: 4, height: 4)
        _ = try run(b.graph, evaluator: ev)
        let img = try XCTUnwrap(ev.thumbnail(for: v))
        XCTAssertEqual(img.width, 48)
        XCTAssertEqual(img.height, 48)
        XCTAssertNil(ev.thumbnail(for: UUID()))
    }

    private func blendResult(a: SIMD4<Float>, b: SIMD4<Float>, factor: Float) throws -> [UInt8] {
        var g = Built()
        let ca = g.add(.color, ["color": .color(a)])
        let cb = g.add(.color, ["color": .color(b)])
        let bl = g.add(.blend, ["mode": .option("normal"), "factor": .float(factor)])
        try g.wire(ca, "Color", bl, "A")
        try g.wire(cb, "Color", bl, "B")
        try g.wire(bl, "Color", g.outputID, "Color")
        let (channels, _) = try run(g.graph)
        return try XCTUnwrap(channels[.baseColor])
    }

    func testBlendOverTransparentBaseKeepsSourceColor() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let c = try blendResult(a: .zero, b: SIMD4<Float>(1, 0, 0, 1), factor: 0.5)
        XCTAssertEqual(c[0], 255)
        XCTAssertEqual(c[1], 0)
        XCTAssertEqual(c[2], 0)
        XCTAssertEqual(Int(c[3]), 128, accuracy: 1)
    }

    func testBlendOverOpaqueBaseMixes() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let c = try blendResult(a: SIMD4<Float>(0, 0, 1, 1), b: SIMD4<Float>(1, 0, 0, 1), factor: 0.5)
        XCTAssertEqual(Int(c[0]), 128, accuracy: 1)
        XCTAssertEqual(c[1], 0)
        XCTAssertEqual(Int(c[2]), 128, accuracy: 1)
        XCTAssertEqual(c[3], 255)
    }
}

extension NodeGPUTests {
    func testPaintMaskCombinationAndInversion() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var b = Built()
        let value = b.add(.value, ["value": .float(0.5)])
        let mask = b.add(.paintMask)
        try b.wire(value, "Value", mask, "Base")
        try b.wire(mask, "Value", b.outputID, "Mask")
        var inputs = NodeInputs()
        inputs.paintMask = gpu.constant(SIMD4(repeating: 0.5))
        let (_, first) = try run(b.graph, inputs: inputs)
        XCTAssertEqual(Int(first[0]), 64, accuracy: 1)
        inputs.maskInverted = true
        let (_, second) = try run(b.graph, inputs: inputs)
        XCTAssertEqual(Int(second[0]), 191, accuracy: 1)
        inputs.corrections = gpu.constant(SIMD4(repeating: 1))
        let (_, finalMask) = try run(b.graph, inputs: inputs)
        XCTAssertEqual(finalMask[0], 0)
    }
}

extension NodeGPUTests {
    func testPassthroughDropsReadbackAfterFilteredGraph() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let original = NodeGraph.painting()
        var g = original
        let output = try XCTUnwrap(g.outputNode?.id)
        let source = try XCTUnwrap(g.paintID)
        let invert = g.add(.invert, at: .zero)
        let mask = g.add(.value, at: .zero)
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == mask })
        g.nodes[i].params["value"] = .float(0.5)
        try g.connect(NodeLink(from: source, fromSocket: "Color", to: invert, toSocket: "Color"))
        try g.connect(NodeLink(from: invert, fromSocket: "Color", to: output, toSocket: "Color"))
        try g.connect(NodeLink(from: mask, fromSocket: "Value", to: output, toSocket: "Mask"))
        var inputs = NodeInputs()
        inputs.paint[.baseColor] = gpu.constant(SIMD4(0.25, 0, 0, 0.5))
        let evaluator = NodeEvaluator(width: 4, height: 4)
        let (result, coverage) = try run(g.processingGraph, inputs: inputs, evaluator: evaluator)
        XCTAssertEqual(Set(result.keys), [.baseColor])
        let color = try XCTUnwrap(result[.baseColor])
        XCTAssertEqual(Int(color[0]), 191, accuracy: 1)
        XCTAssertEqual(Int(color[3]), 128, accuracy: 1)
        XCTAssertEqual(Int(try XCTUnwrap(coverage.first)), 128, accuracy: 1)
        let (direct, emptyMask) = try run(original.processingGraph, inputs: inputs, evaluator: evaluator)
        XCTAssertTrue(direct.isEmpty)
        XCTAssertTrue(emptyMask.isEmpty)
    }

    func testInvalidDuplicatePaintSourceIsRejected() throws {
        var g = NodeGraph.painting()
        g.nodes.append(try XCTUnwrap(NodeGraph.painting().nodes.first { $0.kind == .paint }))
        let data = try JSONEncoder().encode(g)
        XCTAssertThrowsError(try JSONDecoder().decode(NodeGraph.self, from: data))
    }
}

extension NodeGPUTests {
    func testEverythingBelowIncludesBaseUnderPaintAndOnUnusedChannels() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let doc = PaintDocument()
        let m = PaintMaterial(name: "Test", width: 4, height: 4)
        m.fill[.baseColor] = SIMD4(0, 0, 1, 1)
        m.fill[.roughness] = SIMD4(repeating: 0.25)
        let paint = LayerNode.paint(name: "Ink", width: 4, height: 4)
        paint.images[.baseColor]?.set(0, 0, SIMD4(255, 0, 0, 128))
        var b = Built()
        let below = b.add(.everythingBelow)
        try b.wire(below, "Color", b.outputID, "Color")
        try b.wire(below, "Roughness", b.outputID, "Roughness")
        let top = LayerNode.nodeLayer(name: "Top", graph: b.graph, width: 4, height: 4)
        m.layers = [top, paint]
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        // Simulator Metal lacks framebuffer fetch. Supply the premultiplied layer result.
        let pre = PixelImage(width: 4, height: 4)
        pre.set(0, 0, SIMD4(128, 0, 0, 128))
        let textures = doc.nodes.belowTextures(top.id, m, gpu: gpu, commands: cb) { channel in
            XCTAssertEqual(channel, .baseColor)
            return pre.gpuTexture()
        }
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        let (channels, _) = try run(b.graph, inputs: NodeInputs(below: textures))
        let color = try XCTUnwrap(channels[.baseColor])
        XCTAssertEqual(Int(color[0]), 128, accuracy: 1)
        XCTAssertEqual(Int(color[2]), 127, accuracy: 1)
        XCTAssertEqual(color[3], 255)
        XCTAssertEqual(color[6], 255)
        XCTAssertEqual(Int(try XCTUnwrap(channels[.roughness]?.first)), 64, accuracy: 1)
    }
}

extension NodeGPUTests {
    func testBlendDisplayLabelsKeepWireAndParameterKeys() throws {
        let blend = node(.blend).spec
        XCTAssertEqual(blend.inputs.first { $0.name == "Factor" }?.label, "Mask")
        XCTAssertEqual(blend.params.first { $0.name == "factor" }?.label, "Opacity")
    }

    func testColorDabSkipsIndependentBranches() throws {
        var graph = NodeGraph.painting()
        let paint = try XCTUnwrap(graph.paintID)
        let output = try XCTUnwrap(graph.outputNode?.id)
        let color = graph.add(.invert, at: .zero)
        let roughness = graph.add(.clamp, at: .zero)
        try graph.connect(NodeLink(from: paint, fromSocket: "Color", to: color, toSocket: "Color"))
        try graph.connect(NodeLink(from: color, fromSocket: "Color", to: output, toSocket: "Color"))
        try graph.connect(NodeLink(from: paint, fromSocket: "Roughness", to: roughness, toSocket: "Value"))
        try graph.connect(NodeLink(from: roughness, fromSocket: "Value", to: output, toSocket: "Roughness"))
        XCTAssertEqual(NodeEvaluator.paintBranches(graph.processingGraph, paint: paint, changed: [.baseColor]),
                       [paint, color, output])
    }

    func testRegionalStrokeMatchesFullPackOnLift() throws {
        guard let gpu = NodeGPU.shared else { throw XCTSkip("Metal unavailable") }
        var graph = NodeGraph.painting()
        let paint = try XCTUnwrap(graph.paintID)
        let output = try XCTUnwrap(graph.outputNode?.id)
        let invert = graph.add(.invert, at: .zero)
        try graph.connect(NodeLink(from: paint, fromSocket: "Color", to: invert, toSocket: "Color"))
        try graph.connect(NodeLink(from: invert, fromSocket: "Color", to: output, toSocket: "Color"))
        let evaluator = NodeEvaluator(width: 64, height: 64)
        evaluator.wantsThumbnails = false
        var pixels = [UInt8](repeating: 255, count: 64*64*4)
        let buffer = try XCTUnwrap(gpu.device.makeBuffer(length: pixels.count, options: .storageModeShared))
        func render(live: Bool, bounds: PixelBox? = nil) throws {
            var inputs = NodeInputs()
            inputs.paint[.baseColor] = pixels.withUnsafeBytes {
                gpu.makeTexture(width: 64, height: 64, format: .rgba8Unorm, bytes: $0, bytesPerRow: 256)
            }
            let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            XCTAssertTrue(evaluator.evaluate(graph: graph.processingGraph, inputs: inputs,
                dirty: [paint], commands: cb, live: live, bounds: bounds))
            if live {
                let tex = try XCTUnwrap(evaluator.preview?.channels[.baseColor])
                let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
                blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(0,0,0),
                          sourceSize: MTLSizeMake(64,64,1), to: buffer, destinationOffset: 0,
                          destinationBytesPerRow: 256, destinationBytesPerImage: 64*256)
                blit.endEncoding()
            }
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertNil(cb.error)
        }
        try render(live: true)
        let index = (63*64+61)*4
        pixels[index] = 0
        try render(live: true, bounds: PixelBox(x0: 61, y0: 63, x1: 61, y1: 63))
        let preview = Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: pixels.count))
        XCTAssertEqual(preview[index], 255)
        XCTAssertEqual(preview[0], 0)
        try render(live: false)
        let done = expectation(description: "Full readback")
        evaluator.outputBytes { channels, _ in
            XCTAssertEqual(channels[.baseColor], preview)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(NodeEvaluator.pointwise(.blur))
        XCTAssertFalse(NodeEvaluator.pointwise(.warp))
    }
}

extension NodeGPUTests {
    func testColorLerpEndpointsAndMidpoint() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let red = b.add(.color, ["color": .color(SIMD4(1,0,0,1))])
        let blue = b.add(.color, ["color": .color(SIMD4(0,0,1,1))])
        let mix = b.add(.colorLerp)
        try b.wire(red, "Color", mix, "A")
        try b.wire(blue, "Color", mix, "B")
        try b.wire(mix, "Color", b.outputID, "Color")
        let i = try XCTUnwrap(b.graph.nodes.firstIndex { $0.id == mix })
        for t: Float in [0, 0.5, 1] {
            b.graph.nodes[i].set("in:Factor", .float(t))
            let (channels, _) = try run(b.graph)
            let color = try XCTUnwrap(channels[.baseColor])
            XCTAssertEqual(Float(color[0]), 255 * (1-t), accuracy: 1)
            XCTAssertEqual(color[1], 0)
            XCTAssertEqual(Float(color[2]), 255 * t, accuracy: 1)
            XCTAssertEqual(color[3], 255)
        }
    }
}

extension NodeGPUTests {
    func testTypedMixAndClampFactor() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Built()
        let id = b.add(.colorLerp, ["mixType":.option("vector")])
        let i = try XCTUnwrap(b.graph.nodes.firstIndex { $0.id == id })
        b.graph.nodes[i].set("in:A", .vector([1,0,0]))
        b.graph.nodes[i].set("in:B", .vector([0,0,1]))
        b.graph.nodes[i].set("in:Factor", .float(0.25))
        try b.wire(id, "Color", b.outputID, "Color")
        let (channels,_) = try run(b.graph)
        let rgb = try XCTUnwrap(channels[.baseColor])
        XCTAssertEqual(Float(rgb[0]),191,accuracy:1)
        XCTAssertEqual(Float(rgb[2]),64,accuracy:1)
        b.graph.nodes[i].set("mixType", .option("value"))
        b.graph.nodes[i].set("in:A", .float(0))
        b.graph.nodes[i].set("in:B", .float(0.25))
        b.graph.nodes[i].set("in:Factor", .float(2))
        let (clamped,_) = try run(b.graph)
        XCTAssertEqual(Float(try XCTUnwrap(clamped[.baseColor]?.first)),64,accuracy:1)
        b.graph.nodes[i].set("clampFactor", .bool(false))
        let (free,_) = try run(b.graph)
        XCTAssertEqual(Float(try XCTUnwrap(free[.baseColor]?.first)),128,accuracy:1)
    }
}
