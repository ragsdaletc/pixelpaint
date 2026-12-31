import Metal
import simd
import XCTest
@testable import PixelPaint

/// What a shader graph becomes: does it compile, and does each node give what it gives in a layer?
final class ShaderTests: XCTestCase {
    // MARK: Help

    struct Build {
        var graph: NodeGraph
        init(_ graph: NodeGraph = NodeGraph.empty()) { self.graph = graph }

        /// A shader with the layers wired through.
        static func shader() -> Build { Build(ShaderGraph.starter().graph.adapted(to: .material)) }
        /// A post process with the picture wired through.
        static func post() -> Build { Build(ShaderGraph.starter(for: .post).graph.adapted(to: .post)) }

        var out: UUID { graph.outputNode!.id }
        var layers: UUID { graph.nodes.first { $0.kind == .shaderLayers }!.id }
        var scene: UUID { graph.nodes.first { $0.kind == .sceneRead }!.id }

        mutating func add(_ kind: NodeKind, _ params: [String: NodeValue] = [:], typed: [String: NodeValue] = [:]) -> UUID {
            let id = graph.add(kind, at: .zero)
            let i = graph.nodes.firstIndex { $0.id == id }!
            graph.nodes[i].params.merge(params) { $1 }
            graph.nodes[i].inputValues.merge(typed) { $1 }
            return id
        }

        mutating func wire(_ from: UUID, _ output: String, _ to: UUID, _ input: String) throws {
            graph.links.removeAll { $0.to == to && $0.toSocket == input }
            try graph.connect(NodeLink(from: from, fromSocket: output, to: to, toSocket: input))
        }

        mutating func edit(_ id: UUID, _ change: (inout GraphNode) -> Void) {
            change(&graph.nodes[graph.nodes.firstIndex { $0.id == id }!])
        }
    }

    func compile(_ code: ShaderCode, _ name: String, nodes: Bool = false, passes: [ShaderBuild.Pass]? = nil) -> ShaderBuild? {
        XCTAssertEqual(code.problems, [], name)
        let program = ShaderProgram(code, nodes: nodes)
        do { return try ShaderBuild(program, passes: passes ?? ShaderBuild.passes(for: code)) } catch {
            let report = (error as? ShaderBuild.Failure)?.report ?? "\(error)"
            let source = program.source.components(separatedBy: "\n")
            // The lines the compiler points at, which the report leaves out.
            let lines = report.components(separatedBy: "program_source:").dropFirst().prefix(6).compactMap { part -> String? in
                guard let n = Int(part.prefix { $0.isNumber }), source.indices.contains(n - 1) else { return nil }
                return "\(n): \(source[n - 1])"
            }
            XCTFail("\(name): \(report.prefix(1500))\n\(lines.joined(separator: "\n"))")
            return nil
        }
    }

    func sideBySide<T>(_ count: Int, _ work: (Int) -> T?) -> [T?] {
        var out = [T?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { i in
            let made = work(i)
            lock.lock()
            out[i] = made
            lock.unlock()
        }
        return out
    }

    func ready(_ code: ShaderCode, _ build: ShaderBuild, images: [UUID: Data] = [:]) -> ReadyShader {
        let numbers = code.values.isEmpty ? [SIMD4<Float>.zero] : code.values.map(\.number)
        return ReadyShader(build: build, code: code,
                           values: GPU.shared.device.makeBuffer(bytes: numbers, length: numbers.count * 16, options: .storageModeShared),
                           pictures: LiveShader.textures(code.pictures, images))
    }

    func texture(_ size: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        return try XCTUnwrap(GPU.shared.device.makeTexture(descriptor: desc))
    }

    func pixels(_ t: MTLTexture) -> [SIMD4<Float>] {
        var out = [SIMD4<Float>](repeating: .zero, count: t.width * t.height)
        t.getBytes(&out, bytesPerRow: t.width * 16, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        return out
    }

    /// Plain numbers for some of the outputs of a graph's nodes, over the whole texture.
    private func draw(_ code: ShaderCode, _ shader: ReadyShader, _ outputs: [Int], size: Int, material: PaintMaterial? = nil,
                      time: Float = 0, on stage: ShaderStage? = ShaderStage.square) throws -> [Int: [SIMD4<Float>]] {
        let stage = try XCTUnwrap(stage)
        let m = material ?? PaintMaterial(name: "Test", width: size, height: size)
        let pipeline = try XCTUnwrap(shader.build[.numbers])
        let commands = try XCTUnwrap(GPU.shared.queue.makeCommandBuffer())
        var targets: [Int: MTLTexture] = [:]
        for i in outputs {
            let target = try texture(size)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let enc = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
            enc.setRenderPipelineState(pipeline)
            enc.setFrontFacing(.counterClockwise)
            stage.draw(enc, shader, m, pick: SIMD4(Int32(i), 5, 0, 0), time: time)
            enc.endEncoding()
            targets[i] = target
        }
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        return targets.mapValues(pixels)
    }

    /// The same from the kernels that run nodes in a layer.
    func evaluate(_ graph: NodeGraph, _ nodes: [UUID], inputs: NodeInputs, size: Int) throws -> [UUID: [SIMD4<Float>]] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let evaluator = NodeEvaluator(width: size, height: size)
        evaluator.evaluatesAllNodes = true
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: inputs, dirty: [], commands: commands))
        var buffers: [UUID: (MTLBuffer, MTLPixelFormat)] = [:]
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        for id in nodes {
            let t = try XCTUnwrap(evaluator.resultTexture(for: id)).texture
            let bytes = t.pixelFormat == .rgba32Float ? 16 : 8
            let buffer = try XCTUnwrap(gpu.device.makeBuffer(length: size * size * bytes, options: .storageModeShared))
            blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: size, height: size, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: size * bytes, destinationBytesPerImage: size * size * bytes)
            buffers[id] = (buffer, t.pixelFormat)
        }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        return buffers.mapValues { buffer, format in
            if format == .rgba32Float {
                let p = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: size * size)
                return (0..<size * size).map { p[$0] }
            }
            let p = buffer.contents().bindMemory(to: Float16.self, capacity: size * size * 4)
            return (0..<size * size).map { SIMD4(Float(p[$0 * 4]), Float(p[$0 * 4 + 1]), Float(p[$0 * 4 + 2]), Float(p[$0 * 4 + 3])) }
        }
    }

    // MARK: The same as in a layer

    private struct Case {
        let name: String
        let kind: NodeKind
        let params: [String: NodeValue]
    }

    /// An Image node shows its picture only while nothing is wired into Color.
    private func takesWire(_ kind: NodeKind, _ socket: String) -> Bool {
        socket != "Coords" && socket != "Pattern" && !(kind == .image && socket == "Color")
    }

    /// Every way a node can be set that takes another path through the code.
    private var cases: [Case] {
        var out: [Case] = []
        func add(_ kind: NodeKind, _ label: String = "", _ params: [String: NodeValue] = [:]) {
            out.append(Case(name: "\(kind) \(label)", kind: kind, params: params))
        }
        add(.uv)
        add(.value, "", ["value": .float(0.3)])
        add(.value, "whole", ["value": .float(2.6), "integer": .bool(true)])
        add(.color, "", ["color": .color(SIMD4(0.2, 0.5, 0.8, 0.5))])
        for op in NodeCatalog.mathOps { add(.math, op, ["op": .option(op)]) }
        for op in NodeCatalog.vectorOps { add(.vectorMath, op, ["op": .option(op)]) }
        add(.colorLerp)
        add(.mapRange, "", ["fromMin": .float(0.2), "fromMax": .float(0.7), "toMin": .float(1), "toMax": .float(-1)])
        add(.clamp, "", ["min": .float(0.3), "max": .float(0.6)])
        for kind in [NodeKind.splitColor, .splitVector, .combineColor, .combineVector, .invert] { add(kind) }
        for c in NodeCatalog.switchInputs { add(.switcher, c, ["choice": .option(c)]) }
        for mode in NodeCatalog.blendOptions { add(.blend, mode, ["mode": .option(mode), "factor": .float(0.8)]) }
        add(.levels, "", ["inLow": .float(0.2), "inHigh": .float(0.8), "gamma": .float(1.7), "outLow": .float(0.1), "outHigh": .float(0.9)])
        let stops = [RampStop(position: 0.1, color: SIMD4(1, 0, 0, 1)), RampStop(position: 0.5, color: SIMD4(0, 1, 0, 0.5)),
                     RampStop(position: 0.9, color: SIMD4(0, 0, 1, 1))]
        add(.colorRamp, "", ["ramp": .ramp(stops)])
        add(.hsvAdjust, "", ["hue": .float(0.3), "saturation": .float(1.4), "value": .float(0.7)])
        add(.threshold)
        add(.posterize, "", ["steps": .int(5)])
        add(.snapToPalette)
        for edge in NodeCatalog.edgeModes {
            add(.uvMapping, edge, ["edge": .option(edge), "scale": .vector(SIMD3(2, 3, 0)), "rotation": .float(30), "offset": .vector(SIMD3(0.2, -0.4, 0))])
        }
        add(.uvMapping, "polar", ["polar": .bool(true), "polarRepeat": .int(3)])
        for type in NodeCatalog.noiseTypes where type != "cells" {
            add(.noise, type, ["type": .option(type), "seed": .int(7), "octaves": .int(4), "offset": .vector(SIMD3(0.1, 0.2, 0.3))])
        }
        for c in NodeCatalog.cellOutputs { add(.noise, "cells " + c, ["type": .option("cells"), "cellOutput": .option(c), "jitter": .float(0.8)]) }
        for type in NodeCatalog.noiseTypes where type != "white" {
            add(.noise, type + " tiled", ["type": .option(type), "tile": .bool(true), "scale": .float(4.7), "lacunarity": .float(2.6), "seed": .int(7),
                                          "offset": .vector(SIMD3(0.1, 0.2, 0.3)), "cellOutput": .option("random")])
        }
        for type in NodeCatalog.gradientTypes {
            add(.gradient, type, ["type": .option(type), "angle": .float(35), "center": .vector(SIMD3(0.4, 0.6, 0)), "repeat": .int(2)])
            add(.gradient, type + " mirrored", ["type": .option(type), "repeat": .int(3), "mirror": .bool(true)])
        }
        add(.gradient, "often", ["repeat": .int(50), "angle": .float(20)])
        let own: [String: NodeValue] = ["corner": .float(0.15), "bevel": .float(0.3), "softness": .float(0.4), "roundness": .float(0.6),
                                        "fullness": .float(1.5), "sharpness": .float(2), "flatTop": .float(0.3), "midpoint": .float(0.3),
                                        "crescent": .float(0.5), "hole": .float(0.5), "rotation": .float(20)]
        for shape in NodeCatalog.shapes {
            add(.shape, shape, ["shape": .option(shape), "width": .float(0.7), "tiling": .int(2)])
            add(.shape, shape + " set", own.merging(["shape": .option(shape), "outline": .bool(true)]) { $1 })
            add(.splatter, shape, own.merging(["shape": .option(shape), "columns": .int(4), "rows": .int(3)]) { $1 })
        }
        let mixed: [String: NodeValue] = ["shape": .option("disc"), "sizeRandomX": .float(0.3), "sizeRandomY": .float(0.4), "scaleRandom": .float(0.5),
                                          "rotationRandom": .float(0.6), "valueRandom": .float(0.7), "positionRandom": .float(0.4), "seed": .int(5),
                                          "sizeX": .float(0.9), "sizeY": .float(0.6), "rotation": .float(15)]
        for layout in NodeCatalog.splatterLayouts {
            add(.splatter, layout + " mixed", mixed.merging(["layout": .option(layout), "count": .int(20)]) { $1 })
        }
        add(.splatter, "circle turned", mixed.merging(["layout": .option("circle"), "alignToCircle": .bool(false), "count": .int(9)]) { $1 })
        for type in NodeCatalog.offsetTypes {
            add(.splatter, type, ["offsetType": .option(type), "offset": .float(0.3), "columns": .int(5), "rows": .int(5), "shape": .option("star")])
        }
        add(.bricks, "", ["sizeJitter": .float(0.4), "seed": .int(3)])
        add(.hexTiles, "", ["seed": .int(3)])
        add(.checker)
        for type in ["sharp", "sine", "zigzag"] {
            add(.stripes, type, ["type": .option(type), "count": .int(5), "angle": .float(25), "width": .float(0.3)])
        }
        for wrap in TextureMapping.Wrap.allCases {
            add(.image, wrap.rawValue, ["wrap": .option(wrap.rawValue), "tileU": .float(1.7), "tileV": .float(2.2), "angle": .float(12), "offsetU": .float(0.3)])
        }
        return out
    }

    private func picture() throws -> Data {
        var bytes: [UInt8] = []
        for i in 0..<64 {
            let x = i % 8, y = i / 8, mixed = (i * 37) % 256
            bytes += [UInt8(x * 32), UInt8(y * 32), UInt8(mixed), UInt8(255)]
        }
        return try XCTUnwrap(Exporter.png(Exporter.Image(name: "", width: 8, height: 8, rgba: bytes, hasAlpha: false)))
    }

    func testNodesGiveWhatTheyGiveInALayer() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 64
        let palette = [SIMD4<Float>(0.1, 0.1, 0.2, 1), SIMD4(0.9, 0.3, 0.2, 1), SIMD4(0.4, 0.8, 0.5, 1)]
        let id = UUID(), data = try picture()
        let map = LiveShader.textures([ShaderCode.Picture(source: .image(id), data: false, name: "Map")], [id: data])[0]
        var report: [String] = []
        // A few of one kind at a time, so a mistake in one doesn't hide the others.
        var groups: [[Case]] = []
        for (_, all) in Dictionary(grouping: cases, by: \.kind).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            groups += stride(from: 0, to: all.count, by: 8).map { Array(all[$0..<min($0 + 8, all.count)]) }
        }
        // Compiling takes longest by far, and can be done side by side.
        var made: [(group: [Case], graph: NodeGraph, ids: [UUID], code: ShaderCode)] = []
        for group in groups {
            let kind = group[0].kind
            var b = Build()
            let first = b.add(.noise, ["scale": .float(5), "seed": .int(1)]), second = b.add(.noise, ["scale": .float(7), "seed": .int(2), "type": .option("value")])
            let third = b.add(.gradient, ["type": .option("radial")])
            let colorA = b.add(.combineColor), colorB = b.add(.combineColor), vectorA = b.add(.combineVector), vectorB = b.add(.combineVector)
            for (node, parts) in [(colorA, [first, second, third]), (colorB, [third, first, second, third])] {
                for (source, pin) in zip(parts, ["R", "G", "B", "A"]) { try b.wire(source, "Value", node, pin) }
            }
            for (node, parts) in [(vectorA, [first, second, third]), (vectorB, [third, first, second])] {
                for (source, pin) in zip(parts, ["X", "Y", "Z"]) { try b.wire(source, "Value", node, pin) }
            }
            var ids: [UUID] = []
            for c in group {
                let node = b.add(kind, c.params)
                if kind == .image { b.edit(node) { $0.params["image"] = .image(id) } }
                ids.append(node)
                var used = 0
                for socket in NodeSockets.visibleInputs(b.graph.node(node)!) where takesWire(kind, socket.name) {
                    switch socket.type {
                    case .value: try b.wire([first, second, third][used % 3], "Value", node, socket.name)
                    case .color: try b.wire([colorA, colorB][used % 2], "Color", node, socket.name)
                    case .vector: try b.wire([vectorA, vectorB][used % 2], "Vector", node, socket.name)
                    }
                    used += 1
                }
            }
            b.graph.images[id] = data
            made.append((group, b.graph, ids, ShaderCode(b.graph, palette: palette, linear: false, every: true)))
        }
        let builds = sideBySide(made.count) { self.compile(made[$0].code, "\(made[$0].group[0].kind)", nodes: true, passes: [.numbers]) }
        for (i, (group, graph, ids, code)) in made.enumerated() {
            guard let build = builds[i] else { continue }
            let expected = try evaluate(graph, ids, inputs: NodeInputs(images: [id: map], palette: palette), size: size)
            let outputs = try XCTUnwrap(code.pieces[.nodes]).outputs
            let places = ids.map { id in outputs.firstIndex { $0.ref.node == id }! }
            let got = try draw(code, ready(code, build, images: graph.images), places, size: size)
            for (c, (node, place)) in zip(group, zip(ids, places)) {
                let type = outputs[place].type
                let wanted = expected[node]!, shown = got[place]!
                var wrong = 0, worst: Float = 0, at = 0
                for i in wanted.indices {
                    var d = abs(wanted[i] - shown[i])
                    if type != .color { d.w = 0 }
                    if type == .value { d.y = 0; d.z = 0 }
                    let most = d.max()
                    // Halves have ten bits, so larger numbers are kept less exactly.
                    if !(most <= 0.006 + 0.002 * abs(wanted[i]).max()) { wrong += 1 }
                    if !(most <= worst) { worst = most; at = i }
                }
                // Hard edges can fall on the other side of a pixel.
                if wrong > wanted.count / 100 {
                    report.append("\(c.name): \(wrong) of \(wanted.count) differ, most at \(at % size), \(at / size): layer \(wanted[at]), shader \(shown[at])")
                }
            }
        }
        print("NODES " + (report.isEmpty ? "all the same" : report.joined(separator: "\nNODES ")))
        XCTAssertEqual(report, [])
    }

    /// What's wired into an Image node: a layer draws it flat first, a shader works it out at the projected place.
    func testProjectedColorsLookLikeInALayer() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 64
        var b = Build()
        let slope = b.add(.gradient, ["angle": .float(30)]), round = b.add(.gradient, ["type": .option("radial")])
        let color = b.add(.combineColor)
        try b.wire(slope, "Value", color, "R")
        try b.wire(round, "Value", color, "G")
        var ids: [UUID] = []
        for wrap in TextureMapping.Wrap.allCases {
            let node = b.add(.image, ["wrap": .option(wrap.rawValue), "tileU": .float(1.7), "tileV": .float(0.8), "angle": .float(12), "offsetU": .float(0.3)])
            try b.wire(color, "Color", node, "Color")
            ids.append(node)
        }
        let code = ShaderCode(b.graph, linear: false, every: true)
        guard let build = compile(code, "Projected", nodes: true, passes: [.numbers]) else { return }
        let expected = try evaluate(b.graph, ids + [color], inputs: NodeInputs(), size: size)
        let outputs = try XCTUnwrap(code.pieces[.nodes]).outputs
        let places = try ids.map { id in try XCTUnwrap(outputs.firstIndex { $0.ref.node == id }) }
        let got = try draw(code, ready(code, build), places, size: size)
        for (wrap, (node, place)) in zip(TextureMapping.Wrap.allCases, zip(ids, places)) {
            let wanted = try XCTUnwrap(expected[node]), shown = try XCTUnwrap(got[place])
            XCTAssertNotEqual(wanted, expected[color], "It's moved")
            XCTAssertGreaterThan(wanted.map(\.x).max() ?? 0, 0.5, wrap.rawValue)
            // The layer reads the nearest pixel, so they're only as close as two pixels are.
            let wrong = wanted.indices.filter { !(abs(wanted[$0] - shown[$0]).max() <= 0.06) }
            XCTAssertLessThan(wrong.count, wanted.count / 12, "\(wrap.rawValue): most at \(wrong.prefix(3).map { (wanted[$0], shown[$0]) })")
        }
    }

    // MARK: Compiling

    /// A small graph around every node a shader can have.
    static func examples() throws -> [(name: String, graph: NodeGraph)] {
        var out: [(name: String, graph: NodeGraph)] = []
        let hidden: Set<NodeKind> = [.group, .groupInputs, .groupOutputs, .frame, .hlsl, .materialOutput]
        for kind in NodeKind.allCases where kind.unusable(in: .material) == nil && !hidden.contains(kind) {
            var b = Build.shader()
            let node = b.add(kind)
            for (socket, pin) in zip(kind.spec.outputs, ["Base color", "Roughness", "Emissive", "AO", "Metallic", "Opacity", "Specular", "Normal"]) {
                try b.wire(node, socket.name, b.out, kind == .positionOffset ? "Position offset" : pin)
            }
            if let socket = kind.spec.inputs.first(where: { $0.type == .color }) { try b.wire(b.layers, "Base color", node, socket.name) }
            out.append(("node " + kind.rawValue, b.graph))
        }
        for source in NodeCatalog.textureSources {
            var b = Build.shader()
            let pan = b.add(.pan), node = b.add(.textureRead, ["source": .option(source), "wrap": .option("Clip")])
            try b.wire(pan, "Coords", node, "Coords")
            try b.wire(node, "Color", b.out, "Emissive")
            try b.wire(node, "Color", b.out, "Position offset")
            out.append(("texture " + source, b.graph))
        }
        for type in NodeCatalog.noiseTypes where type != "white" {
            var b = Build.shader()
            let node = b.add(.noise, ["type": .option(type), "tile": .bool(true)])
            try b.wire(node, "Value", b.out, "Roughness")
            out.append(("tiled " + type, b.graph))
        }
        for type in ["sine", "zigzag"] {
            var b = Build.shader()
            let node = b.add(.stripes, ["type": .option(type), "angle": .float(30)])
            try b.wire(node, "Value", b.out, "Roughness")
            out.append(("stripes " + type, b.graph))
        }
        for projection in TextureMapping.Projection.allCases {
            var b = Build.shader()
            let node = b.add(.image, ["projection": .option(projection.rawValue), "turn": .vector(SIMD3(20, 30, 40))])
            try b.wire(node, "Color", b.out, "Base color")
            out.append(("image " + projection.rawValue, b.graph))
        }
        let wraps = TextureMapping.Wrap.allCases
        for (i, projection) in TextureMapping.Projection.allCases.enumerated() {
            var b = Build.shader()
            let dots = b.add(.noise), tint = b.add(.colorRamp)
            let node = b.add(.image, ["projection": .option(projection.rawValue), "wrap": .option(wraps[i % wraps.count].rawValue), "tileU": .float(3)])
            try b.wire(dots, "Value", tint, "Value")
            try b.wire(tint, "Color", node, "Color")
            try b.wire(node, "Color", b.out, "Base color")
            try b.wire(node, "Alpha", b.out, "Roughness")
            out.append(("projected " + projection.rawValue, b.graph))
        }
        var painted = Build.shader()
        let packed = painted.add(.combineColor), all = painted.add(.image, ["projection": .option("Triplanar")])
        let turned = painted.add(.image, ["projection": .option("Box"), "wrap": .option("Mirror")])
        for (pin, part) in [("Roughness", "R"), ("AO", "G"), ("Metallic", "B"), ("Height", "A")] { try painted.wire(painted.layers, pin, packed, part) }
        try painted.wire(packed, "Color", all, "Color")
        try painted.wire(painted.layers, "Normal", turned, "Color")
        try painted.wire(all, "Color", painted.out, "Emissive")
        try painted.wire(turned, "Color", painted.out, "Base color")
        out.append(("projected layers", painted.graph))
        var normal = Build.shader()
        let bumps = normal.add(.noise), space = normal.add(.position, ["space": .option("World")]), rim = normal.add(.fresnel)
        let tilt = normal.add(.combineVector, typed: ["Z": .float(1)])
        try normal.wire(space, "Vector", bumps, "Coords")
        try normal.wire(bumps, "Value", tilt, "X")
        try normal.wire(rim, "Value", tilt, "Y")
        try normal.wire(tilt, "Vector", normal.out, "Normal")
        out.append(("normal", normal.graph))
        var moved = Build.shader()
        let push = moved.add(.positionOffset, ["along": .option("A direction")])
        try moved.wire(moved.layers, "Height", push, "Amount")
        try moved.wire(push, "Offset", moved.out, "Position offset")
        out.append(("moved by height", moved.graph))
        for s in ShaderStarters.materials { out.append((s.name, s.graph)) }
        for (name, graph) in try typed() { out.append(("typed " + name, graph)) }
        return out
    }

    /// Ways to write HLSL that people bring along.
    private static func typed() throws -> [(String, NodeGraph)] {
        func one(_ code: String, _ result: SocketType = .vector, _ inputs: [GraphNode.CodeInput] = [], source: String? = nil) throws -> NodeGraph {
            var b = Build.shader()
            let node = b.add(.hlsl)
            for i in inputs {
                b.graph = GraphEditing.addCodeInput(b.graph, node: node, kind: i.kind)
                let made = b.graph.node(node)!.codeInputs.last { $0.kind == i.kind }!.name
                b.graph = GraphEditing.renameCodeInput(b.graph, node: node, from: made, to: i.name)
                if let source, i.kind == .texture { b.edit(node) { $0.params[GraphNode.textureKey(i.name)] = .option(source) } }
            }
            b.edit(node) { $0.code = code; $0.codeResult = result }
            try b.wire(node, "Result", b.out, "Emissive")
            return b.graph
        }
        typealias Input = GraphNode.CodeInput
        return [
            ("starter", try one(GraphNode.starterCode, .value)),
            ("one expression", try one("saturate(WorldNormal.z) * 2", .value)),
            ("numbers for vectors", try one("""
                float3 a = lerp(0, float3(1, 0.5, 0), saturate(UV.x));
                a = max(a, 0.1);
                a = pow(a, 2.2);
                a = clamp(a, 0, 1) + smoothstep(0, 1, UV.y);
                float2 c = frac(UV * 4) - 0.5;
                a.xy += abs(c) * 0.1;
                a *= step(0.1, length(c));
                return min(a, 1);
                """)),
            ("loops and functions", try one("""
                float total = 0;
                [unroll] for (int i = 0; i < 4; i++)
                {
                    const float s = sin(Time * (i + 1) + UV.x * 6.28318);
                    total += s / (i + 1);
                }
                [branch] if (total < 0) { total = -total; }
                float s, c;
                sincos(total, s, c);
                float2x2 turn = float2x2(c, -s, s, c);
                float2 p = mul(turn, UV - 0.5) + 0.5;
                return float3(p, fmod(total, 1.0));
                """)),
            ("struct", try one("""
                struct Helper
                {
                    float Wave(float x, float speed) { return sin(x * speed) * 0.5 + 0.5; }
                    void Both(float x, out float a, inout float b) { a = x * 2; b += a; }
                };
                Helper H;
                float a = 0;
                float b = 1;
                H.Both(UV.x, a, b);
                return H.Wave(UV.y + Time, 10) * float3(a, b, 0);
                """)),
            ("inputs", try one("return Tint * Amount + float4(Direction, 0);", .color,
                               [Input(name: "Amount", kind: .value), Input(name: "Tint", kind: .color), Input(name: "Direction", kind: .vector)])),
            ("texture", try one("""
                float2 at = UV + float2(sin(UV.y * 20 + Time) * 0.02, 0);
                float4 a = Texture2DSample(Tex, TexSampler, at);
                float4 b = Tex.Sample(TexSampler, at + 0.01);
                float4 c = Tex.SampleLevel(TexSampler, at, 0);
                return (a + b + c).rgb / 3;
                """, .vector, [Input(name: "Tex", kind: .texture)], source: "Base color")),
            ("packed texture", try one("return Texture2DSample(Rough, RoughSampler, UV).r;", .value, [Input(name: "Rough", kind: .texture)], source: "Roughness")),
            ("picture", try one("return Texture2DSample(Tex, TexSampler, UV);", .color, [Input(name: "Tex", kind: .texture)])),
            ("whole numbers", try one("""
                uint2 cell = uint2(UV * 16);
                uint h = cell.x * 73856093u ^ cell.y * 19349663u;
                h = (h ^ (h >> 13)) * 1274126177u;
                bool even = (cell.x + cell.y) % 2 == 0;
                half3 d = even ? half3(1, 1, 1) : half3(0, 0, 0);
                return float(h & 255u) / 255.0 * d;
                """)),
            ("everything given", try one("""
                float3 v = Position + WorldPosition + ModelPoint + WorldNormal + ObjectNormal + SurfaceDirection + CameraDirection;
                return v * CameraDistance / TextureSize.x + Time;
                """))
        ]
    }

    /// Also puts the export of every example where the build can pick it up, to compile it as HLSL.
    func testEveryNodeAndExampleCompiles() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var records: [[String: Any]] = []
        let all = try Self.examples()
        _ = sideBySide(all.count) { i -> Bool? in
            let (name, graph) = all[i], code = ShaderCode(graph)
            _ = self.compile(code, name, passes: code.offsets ? [.solid, .picking] : [.solid])
            if !name.hasPrefix("node ") {
                _ = self.compile(ShaderCode(graph, every: true), name + ", its nodes", nodes: true, passes: [.thumbnail])
            }
            return nil
        }
        for (name, graph) in all {
            let code = ShaderCode(graph)
            let export = ShaderExport(code, ShaderExport.Setup(name: name, prefix: "Test"))
            XCTAssertFalse(export.nodes.isEmpty && !graph.links.isEmpty && code.pins.values.contains(.changed), name)
            for node in export.nodes {
                XCTAssertFalse(node.text.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) }, name + " has a mark left in it")
                records.append(["name": name, "stage": "\(node.stage)", "code": node.code, "text": node.text,
                                "inputs": node.inputs.map { ["name": $0.name, "source": $0.source] },
                                "outputs": node.outputs.map { ["name": $0.name, "pin": $0.pin, "size": $0.kind.rawValue] }])
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PixelPaint-HLSL")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("shaders.json"))
    }

    func testEveryPassCompiles() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Build(ShaderStarters.all[3].graph)
        for kind in NodeKind.allCases where kind.unusable(in: .material) == nil && kind != .group && !kind.isOutput { _ = b.add(kind) }
        let code = ShaderCode(b.graph)
        _ = compile(code, "Waves", passes: [.solid, .blended, .picking, .hover, .selection, .normals])
        _ = compile(ShaderCode(b.graph, every: true), "Every node", nodes: true, passes: [.node, .nodeFlat, .thumbnail, .numbers])
        let live = ShaderProgram(code, live: true)
        do { _ = try GPU.shared.device.makeLibrary(source: live.source, options: nil) } catch { XCTFail("With live layers: \(error)") }
    }

    func testStarterLooksLikeTheLayers() {
        let starter = ShaderGraph.starter()
        XCTAssertTrue(starter.isPlain)
        let code = ShaderCode(starter.graph)
        XCTAssertTrue(code.pieces.isEmpty)
        XCTAssertEqual(code.pins["Base color"], .layer)
        XCTAssertEqual(code.pins["Specular"], .empty)
        XCTAssertFalse(code.usesTime)
        for s in ShaderStarters.all {
            XCTAssertFalse(ShaderGraph(graph: s.graph).isPlain, s.name)
            XCTAssertNil(s.graph.unusable(in: s.graph.isPost ? .post : .material), s.name)
            XCTAssertTrue(s.graph.nodes.contains { !$0.exposed.isEmpty }, s.name + " has nothing starred")
            // Everything in an example reaches the output, and goes into a socket that exists.
            XCTAssertEqual(Set(s.graph.evaluationOrder()), Set(s.graph.nodes.map(\.id)), s.name)
            for l in s.graph.links {
                XCTAssertTrue(s.graph.node(l.from)?.spec.outputs.contains { $0.name == l.fromSocket } == true, "\(s.name) \(l.fromSocket)")
                XCTAssertTrue(s.graph.node(l.to)?.spec.inputs.contains { $0.name == l.toSocket } == true, "\(s.name) \(l.toSocket)")
            }
        }
        XCTAssertTrue(ShaderCode(ShaderStarters.all[1].graph).usesTime)
        XCTAssertTrue(ShaderCode(ShaderStarters.all[3].graph).offsets)
    }

    func testFresnelIsBrightAtTheEdge() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Build.shader()
        let rim = b.add(.fresnel), distance = b.add(.cameraDistance), place = b.add(.position)
        let code = ShaderCode(b.graph, every: true)
        guard let build = compile(code, "Fresnel", nodes: true, passes: [.numbers]) else { return }
        let outputs = code.pieces[.nodes]!.outputs
        let picks = [rim, distance, place].map { id in outputs.firstIndex { $0.ref.node == id }! }
        let size = 65, middle = size / 2 * size + size / 2, edge = size / 2 * size + 3
        let got = try draw(code, ready(code, build), picks, size: size, on: ShaderStage.ball)
        XCTAssertLessThan(got[picks[0]]![middle].x, 0.01)
        XCTAssertGreaterThan(got[picks[0]]![edge].x, 0.3)
        XCTAssertEqual(got[picks[1]]![middle].x, 2.5, accuracy: 0.01)
        // Position goes from 0 to 1 over the object, with Z up as the app shows it.
        XCTAssertEqual(got[picks[2]]![middle].x, 0.5, accuracy: 0.03)
        XCTAssertGreaterThan(got[picks[2]]![6 * size + size / 2].z, 0.85)
        XCTAssertLessThan(got[picks[2]]![(size - 7) * size + size / 2].z, 0.15)
    }

    // MARK: Mistakes

    func testMistakesPointAtTheirLine() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let wrong: [(code: String, line: Int, says: String)] = [
            ("float a = 1.0;\nfloat b = Speeed * a;\nreturn b;", 2, "Speeed"),
            ("float a = 1.0;\nreturn a + ;", 2, ""),
            ("float3 a = float3(1, 0, 0)\nreturn a.x;", 1, ""),
            ("float a = 1.0;\nfloat b = a.xxx;\nreturn b;", 2, "float3"),
            ("float3 a = float3(0, 0, 1);\n\n// a comment\nreturn dot(a, float2(1, 0), 3);", 4, "")
        ]
        for w in wrong {
            var b = Build.shader()
            let node = b.add(.hlsl)
            b.edit(node) { $0.code = w.code }
            try b.wire(node, "Result", b.out, "Roughness")
            let program = ShaderProgram(ShaderCode(b.graph))
            XCTAssertThrowsError(try ShaderBuild(program, passes: [.solid]), w.code) { error in
                let report = (error as? ShaderBuild.Failure)?.report ?? ""
                let problems = program.problems(report)
                print("MISTAKE \(problems.first?.message ?? "none")")
                XCTAssertEqual(problems.first?.node, node, report)
                // A missing semicolon is noticed at the next word.
                XCTAssertTrue([w.line, w.line + 1].contains(problems.first?.line ?? 0), "\(problems) \(report)")
                if !w.says.isEmpty { XCTAssertTrue(problems.first?.message.contains(w.says) == true, "\(problems)") }
            }
        }
        var b = Build.shader()
        let node = b.add(.hlsl)
        b.edit(node) { $0.code = "return (1.0;" }
        try b.wire(node, "Result", b.out, "Roughness")
        XCTAssertEqual(ShaderCode(b.graph).problems.first?.line, 1, "Seen before a compiler gets it")
        let blur = b.add(.blur)
        try b.wire(blur, "Color", b.out, "Base color")
        XCTAssertTrue(ShaderCode(b.graph).problems.contains { $0.node == blur })
    }

    func testTooManyPictures() throws {
        var all = Build.shader()
        for _ in 0...ShaderCode.pictureLimit { _ = all.add(.textureRead, ["image": .image(UUID())]) }
        XCTAssertEqual(ShaderCode(all.graph).problems, [], "Only what's connected counts")
        var sum = all.add(.color)
        for _ in 0...ShaderCode.pictureLimit {
            let picture = all.add(.textureRead, ["image": .image(UUID())]), next = all.add(.blend)
            try all.wire(sum, "Color", next, "A")
            try all.wire(picture, "Color", next, "B")
            sum = next
        }
        try all.wire(sum, "Color", all.out, "Base color")
        XCTAssertEqual(ShaderCode(all.graph).problems.count, 1)
    }

    // MARK: Text

    func testNames() {
        XCTAssertEqual(ShaderText.identifier("Rim width"), "RimWidth")
        XCTAssertEqual(ShaderText.corrected("2nd rim width!"), "ndRimWidth")
        XCTAssertFalse(ShaderText.isValid("float3"))
        XCTAssertFalse(ShaderText.isValid("Texture2D"))
        XCTAssertTrue(ShaderText.isValid("Speed"))
        XCTAssertEqual(ShaderText.renaming("Tex", to: "Map", in: "Texture2DSample(Tex, TexSampler, UV); // Tex"),
                       "Texture2DSample(Map, MapSampler, UV); // Tex")
        XCTAssertEqual(ShaderText.mistake("a = (b;\nreturn a;")?.line, 1)
        XCTAssertNil(ShaderText.mistake("return 1.0; // (("))
        XCTAssertEqual(ShaderExport.literal(1), "1.0")
        XCTAssertEqual(ShaderExport.literal(0.1), "0.1")
        XCTAssertEqual(ShaderExport.literal(-0.00001), "-1e-05")
    }

    func testStarredValuesKeepTheirNames() throws {
        let rim = ShaderStarters.all[0]
        let code = ShaderCode(rim.graph)
        XCTAssertEqual(Set(code.values.compactMap(\.name)), ["FresnelWidth", "Color", "MathB"])
        let node = try XCTUnwrap(ShaderExport(code, ShaderExport.Setup(name: "Planet", prefix: "Planet")).nodes.first)
        XCTAssertTrue(node.inputs.contains { $0.name == "FresnelWidth" && $0.source == "Scalar Parameter, 0.5" }, "\(node.inputs)")
        // Unreal's Vector Parameter gives RGB and A apart.
        XCTAssertTrue(node.inputs.contains { $0.name == "Color" && $0.source.hasPrefix("Vector Parameter, its RGB: ") }, "\(node.inputs)")
        XCTAssertTrue(node.inputs.contains { $0.name == "ColorAlpha" && $0.source.hasPrefix("The same Vector Parameter, its A: ") }, "\(node.inputs)")
        XCTAssertTrue(node.code.contains("float4(Color, ColorAlpha)"), node.code)
        XCTAssertEqual(node.outputs.map(\.pin), ["Emissive"])
        XCTAssertTrue(node.text.hasPrefix("// Planet: a material shader"))
        print("EXPORT\n" + node.text)
    }

    /// The exported text of the examples, which was compiled in Unreal and by Microsoft's HLSL compiler.
    /// A change on purpose needs that again, and new files in Tests/Golden.
    func testExportsStayTheSame() throws {
        for s in ShaderStarters.all {
            let export = ShaderExport(ShaderCode(s.graph, for: s.graph.isPost ? .post : .material), ShaderExport.Setup(name: s.name, prefix: "Test"))
            let text = export.nodes.map(\.text).joined(separator: "\n")
            let url = try XCTUnwrap(Bundle(for: ShaderTests.self).url(forResource: s.name, withExtension: "txt"), s.name)
            let checked = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
            XCTAssertEqual(text, checked, s.name)
        }
    }

    // MARK: Typed code's inputs

    func testCodeInputsFollowTheirNames() throws {
        var b = Build.shader()
        let node = b.add(.hlsl), value = b.add(.value)
        b.graph = GraphEditing.addCodeInput(b.graph, node: node, kind: .value)
        b.edit(node) { $0.code = "return Amount * 2.0;" }
        try b.wire(value, "Value", node, "Amount")
        b.graph = GraphEditing.renameCodeInput(b.graph, node: node, from: "Amount", to: "rim width")
        XCTAssertEqual(b.graph.node(node)?.code, "return rimWidth * 2.0;")
        XCTAssertEqual(b.graph.link(into: node, socket: "rimWidth")?.from, value)
        b.graph = GraphEditing.addCodeInput(b.graph, node: node, kind: .texture)
        XCTAssertEqual(b.graph.node(node)?.codeInputs.map(\.name), ["rimWidth", "Tex"])
        b.graph = GraphEditing.setCodeInput(b.graph, node: node, name: "rimWidth", kind: .texture)
        XCTAssertNil(b.graph.link(into: node, socket: "rimWidth"))
        XCTAssertEqual(b.graph.node(node)?.textureNames, ["Tex", "rimWidth"])
        b.graph = GraphEditing.removeCodeInput(b.graph, node: node, name: "Tex")
        XCTAssertEqual(b.graph.node(node)?.textureNames, ["rimWidth"])
        let back = try JSONDecoder().decode(NodeGraph.self, from: JSONEncoder().encode(b.graph))
        XCTAssertEqual(back, b.graph)
    }
}
