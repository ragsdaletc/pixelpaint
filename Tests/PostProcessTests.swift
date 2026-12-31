import Metal
import simd
import XCTest
@testable import PixelPaint

/// The post process: what its nodes give, and its place in the document.
extension ShaderTests {
    // MARK: Help

    /// A finished picture made up for the test. Depth is a distance, or nil where there's nothing.
    private func scene(_ size: Int, color: (Int, Int) -> SIMD3<Float> = { _, _ in .zero },
                       distance: (Int, Int) -> Float? = { _, _ in nil },
                       normal: (Int, Int) -> SIMD3<Float> = { _, _ in SIMD3(0, 0, 1) }) throws -> ScenePicture {
        var picture = try XCTUnwrap(ScenePicture(width: size, height: size, normals: true))
        let near: Float = 0.02, far: Float = 200
        let projection = perspective(fovY: 0.8, aspect: 1, near: near, far: far)
        picture.lens = ScenePicture.lens(projection)
        var colors: [UInt8] = [], depths: [Float] = [], normals: [UInt32] = []
        for y in 0..<size {
            for x in 0..<size {
                let c = color(x, y)
                for part in [c.z, c.y, c.x, 1] { colors.append(UInt8((simd_clamp(part, 0, 1) * 255).rounded())) }
                let away = distance(x, y)
                let clip = projection * SIMD4<Float>(0, 0, -(away ?? 1), 1)
                depths.append(away == nil ? 1 : clip.z / clip.w)
                let n = (normal(x, y) * 0.5 + 0.5) * 1023
                let r = UInt32(n.x.rounded()), g = UInt32(n.y.rounded()) << 10, b = UInt32(n.z.rounded()) << 20
                let packed: UInt32 = 0xC000_0000 | r | g | b
                normals.append(away == nil ? 0 : packed)
            }
        }
        let device = GPU.shared.device, commands = try XCTUnwrap(GPU.shared.queue.makeCommandBuffer())
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        func fill<T>(_ texture: MTLTexture, _ values: [T], bytes: Int) throws {
            let buffer = try XCTUnwrap(device.makeBuffer(bytes: values, length: size * size * bytes, options: .storageModeShared))
            blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: size * bytes, sourceBytesPerImage: size * size * bytes,
                      sourceSize: MTLSize(width: size, height: size, depth: 1), to: texture, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        try fill(picture.color, colors, bytes: 4)
        try fill(picture.depth, depths, bytes: 4)
        try fill(XCTUnwrap(picture.normal), normals, bytes: 4)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        return picture
    }

    /// Plain numbers for some of the outputs of a graph's nodes.
    private func draw(_ shader: ReadyShader, _ outputs: [Int], over scene: ScenePicture, time: Float = 0) throws -> [Int: [SIMD4<Float>]] {
        let pipeline = try XCTUnwrap(shader.build[.postNumbers])
        let commands = try XCTUnwrap(GPU.shared.queue.makeCommandBuffer())
        var targets: [Int: MTLTexture] = [:]
        for i in outputs {
            let target = try texture(scene.color.width), pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let enc = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
            enc.setRenderPipelineState(pipeline)
            scene.draw(enc, shader, time: time, pick: SIMD4(Int32(i), 5, 0, 0))
            enc.endEncoding()
            targets[i] = target
        }
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        return targets.mapValues(pixels)
    }

    private func place(_ code: ShaderCode, _ node: UUID, _ socket: String? = nil) throws -> Int {
        try XCTUnwrap(code.pieces[.nodes]?.outputs.firstIndex { $0.ref.node == node && (socket == nil || $0.ref.socket == socket) })
    }

    // MARK: The same as in a layer

    private struct Case {
        let name: String
        let kind: NodeKind
        let params: [String: NodeValue]
        /// A picture with hard edges goes in.
        var hard = false
        var wired: Set<String> = []
        /// It reads only some of the places it covers.
        var rough = false
    }

    private var cases: [Case] {
        var out: [Case] = []
        for r: Float in [1, 2, 3] { out.append(Case(name: "blur \(r)", kind: .blur, params: ["radius": .float(r)])) }
        out.append(Case(name: "blur 14", kind: .blur, params: ["radius": .float(14)], rough: true))
        for tile in [true, false] {
            let t = NodeValue.bool(tile)
            out.append(Case(name: "streak \(tile)", kind: .directionalBlur, params: ["radius": .int(6), "angle": .float(30), "tile": t]))
            out.append(Case(name: "streak one way \(tile)", kind: .directionalBlur,
                            params: ["radius": .int(20), "angle": .float(200), "tile": t, "oneSided": .bool(true)]))
            for r in [2, -2, 3] { out.append(Case(name: "grow \(r) \(tile)", kind: .growShrink, params: ["radius": .int(r), "tile": t], hard: true)) }
            out.append(Case(name: "transform \(tile)", kind: .transform, params: [
                "offset": .vector(SIMD3(3, -5, 0)), "rotation": .float(33), "scaleX": .float(1.6), "scaleY": .float(0.7), "tile": t]))
            out.append(Case(name: "crop \(tile)", kind: .transform, params: [
                "offset": .vector(SIMD3(20, 9, 0)), "cropLeft": .float(0.11), "cropBottom": .float(0.23), "tile": t]))
        }
        out.append(Case(name: "streak 60", kind: .directionalBlur, params: ["radius": .int(60), "angle": .float(45), "tile": .bool(true)], rough: true))
        for w: Float in [1, 2, 3] { out.append(Case(name: "edges \(w)", kind: .edgeDetect, params: ["width": .float(w)], hard: true)) }
        for size in [4, 5, 13] { out.append(Case(name: "blocks \(size)", kind: .pixelate, params: ["size": .int(size)])) }
        for size in [4, 7] { out.append(Case(name: "average \(size)", kind: .pixelate, params: ["size": .int(size), "pick": .option("average")])) }
        out.append(Case(name: "average 16", kind: .pixelate, params: ["size": .int(16), "pick": .option("average")], rough: true))
        out.append(Case(name: "warp", kind: .warp, params: ["amount": .float(9)], wired: ["Direction"]))
        out.append(Case(name: "warp by itself", kind: .warp, params: ["amount": .float(12), "angle": .float(70)]))
        out.append(Case(name: "warp by a value", kind: .warp, params: ["amount": .float(9), "angle": .float(70)], wired: ["Value"]))
        // The layer keeps heights in fewer bits, so some places come out a pixel apart.
        out.append(Case(name: "warp downhill", kind: .warp, params: ["amount": .float(20), "push": .option("slope")], wired: ["Value"], rough: true))
        out.append(Case(name: "warp downhill by itself", kind: .warp, params: ["amount": .float(20), "push": .option("slope")], rough: true))
        let on = NodeValue.bool(true)
        out.append(Case(name: "warp tiled", kind: .warp, params: ["amount": .float(20), "tile": on], wired: ["Direction"]))
        out.append(Case(name: "warp downhill tiled", kind: .warp, params: ["amount": .float(20), "push": .option("slope"), "tile": on], wired: ["Value"], rough: true))
        out.append(Case(name: "blur tiled", kind: .blur, params: ["radius": .float(3), "tile": on]))
        out.append(Case(name: "edges tiled", kind: .edgeDetect, params: ["width": .float(2), "tile": on], hard: true))
        for p in DitherPattern.allCases.map({ String(describing: $0) }) where NodeCatalog.ditherOptions.contains(p) {
            out.append(Case(name: "dither " + p, kind: .dither, params: ["pattern": .option(p)]))
        }
        return out
    }

    func testPostNodesGiveWhatTheyGiveInALayer() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 64, all = cases
        // A few at a time: compiling takes longest by far.
        let groups = stride(from: 0, to: all.count, by: 6).map { Array(all[$0..<min($0 + 6, all.count)]) }
        var made: [(graph: NodeGraph, ids: [UUID], code: ShaderCode)] = []
        for group in groups {
            var b = Build()
            let first = b.add(.noise, ["scale": .float(5), "seed": .int(1)]), second = b.add(.noise, ["scale": .float(7), "seed": .int(2)])
            let round = b.add(.gradient, ["type": .option("radial")]), color = b.add(.combineColor), vector = b.add(.combineVector)
            let hard = b.add(.shape, ["shape": .option("star"), "tiling": .int(2), "width": .float(0.7)])
            for (source, pin) in zip([first, second, round, second], ["R", "G", "B", "A"]) { try b.wire(source, "Value", color, pin) }
            for (source, pin) in zip([second, first, round], ["X", "Y", "Z"]) { try b.wire(source, "Value", vector, pin) }
            var ids: [UUID] = []
            for c in group {
                let node = b.add(c.kind, c.params), sockets = c.kind.spec.inputs.map(\.name)
                if sockets.contains("Color") { try b.wire(color, "Color", node, "Color") }
                if sockets.contains("Value") { try b.wire(c.hard ? hard : first, "Value", node, "Value") }
                if c.wired.contains("Direction") { try b.wire(vector, "Vector", node, "Direction") }
                if c.wired.contains("Value") { try b.wire(second, "Value", node, "Direction") }
                ids.append(node)
            }
            made.append((b.graph, ids, ShaderCode(b.graph, for: .post, every: true)))
        }
        let builds = sideBySide(made.count) { self.compile(made[$0].code, groups[$0][0].name, nodes: true, passes: [.postNumbers]) }
        let picture = try scene(size)
        var report: [String] = []
        for (i, (graph, ids, code)) in made.enumerated() {
            guard let build = builds[i] else { continue }
            let spots = try ids.map { try place(code, $0) }
            let expected = try evaluate(graph, ids, inputs: NodeInputs(), size: size)
            let drawn = try draw(ready(code, build), spots, over: picture)
            for (c, (id, spot)) in zip(groups[i], zip(ids, spots)) {
                let wanted = try XCTUnwrap(expected[id]), got = try XCTUnwrap(drawn[spot])
                if let line = difference(c, wanted, got, size) { report.append(line) }
            }
        }
        print("POST " + (report.isEmpty ? "all the same" : report.joined(separator: "\nPOST ")))
        XCTAssertEqual(report, [])
    }

    /// What's too far off, if anything.
    private func difference(_ c: Case, _ wanted: [SIMD4<Float>], _ got: [SIMD4<Float>], _ size: Int) -> String? {
        let isColor = c.kind.spec.outputs[0].type == .color
        var wrong = 0, sum: Float = 0, worst: Float = 0, at = 0
        for k in wanted.indices {
            var d = abs(wanted[k] - got[k])
            if !isColor { d = SIMD4(d.x, 0, 0, 0) }
            let most = d.max()
            sum += most
            if !(most <= 0.008) { wrong += 1 }
            if !(most <= worst) { worst = most; at = k }
        }
        let mean = sum / Float(wanted.count)
        // Hard edges can fall on the other side of a pixel.
        guard c.rough ? !(mean < 0.03 && worst < 0.25) : wrong > wanted.count / 100 else { return nil }
        return "\(c.name): \(wrong) of \(wanted.count) differ, \(mean) on average, most at \(at % size), \(at / size): layer \(wanted[at]), post process \(got[at])"
    }

    // MARK: The picture

    func testSceneGivesColorDistanceAndDirection() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let b = Build.post()
        let code = ShaderCode(b.graph, for: .post, every: true)
        XCTAssertTrue(code.readsNormals)
        XCTAssertFalse(ShaderCode(b.graph, for: .post).readsNormals, "Only its color is used")
        guard let build = compile(code, "Scene", nodes: true, passes: [.postNumbers]) else { return }
        let size = 16
        let picture = try scene(size, color: { x, y in SIMD3(Float(x) / 16, Float(y) / 16, 0.5) },
                                distance: { x, _ in x < 8 ? 0.5 + Float(x) : nil },
                                normal: { _, y in y < 8 ? SIMD3(0, 0, 1) : SIMD3(-0.6, 0, 0.8) })
        let spots = try ["Color", "Depth", "Normal"].map { try place(code, b.scene, $0) }
        let got = try draw(ready(code, build), spots, over: picture)
        func at(_ i: Int, _ x: Int, _ y: Int) -> SIMD4<Float> { got[spots[i]]![y * size + x] }
        // Row 0 is the top, as in the view.
        XCTAssertLessThan(simd_distance(at(0, 3, 9), SIMD4(3.0 / 16, 9.0 / 16, 0.5, 1)), 0.01)
        for x in 0..<8 { XCTAssertEqual(at(1, x, 5).x, 0.5 + Float(x), accuracy: 0.02 * (1 + Float(x))) }
        XCTAssertEqual(at(1, 12, 5).x, 100_000, accuracy: 1)
        XCTAssertLessThan(simd_distance(at(2, 2, 2), SIMD4(0, 0, 1, at(2, 2, 2).w)), 0.01)
        XCTAssertLessThan(simd_distance(at(2, 2, 12), SIMD4(-0.6, 0, 0.8, at(2, 2, 12).w)), 0.01)
        XCTAssertLessThan(simd_length(at(2, 12, 2) * SIMD4(1, 1, 1, 0)), 0.001, "Nothing there")
    }

    func testOutlineMarksTheNearerSide() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Build.post()
        let line = b.add(.outline, typed: ["Width": .float(2)])
        try b.wire(line, "Value", b.out, "Color")
        let code = ShaderCode(b.graph, for: .post, every: true)
        guard let build = compile(code, "Outline", nodes: true, passes: [.postNumbers]) else { return }
        let size = 40, spot = try place(code, line)
        // A box in front of a floor that gets further away, with a crease down its middle.
        func isBox(_ x: Int, _ y: Int) -> Bool { (10..<30).contains(x) && (10..<30).contains(y) }
        func distance(_ x: Int, _ y: Int) -> Float? { isBox(x, y) ? 1 : 3 + Float(y) * 0.02 }
        func normal(_ x: Int, _ y: Int) -> SIMD3<Float> {
            guard isBox(x, y) else { return SIMD3(0, 0, 1) }
            return SIMD3(x < 20 ? -0.707 : 0.707, 0, 0.707)
        }
        let picture = try scene(size, distance: distance, normal: normal)
        let got = try XCTUnwrap(draw(ready(code, build), [spot], over: picture)[spot])
        func on(_ x: Int, _ y: Int) -> Bool { got[y * size + x].x > 0.5 }
        XCTAssertTrue(on(10, 20) && on(11, 20), "Two pixels wide, on the box")
        XCTAssertFalse(on(13, 20) || on(9, 20) || on(8, 20), "None beside it")
        XCTAssertTrue(on(19, 20), "The crease")
        XCTAssertFalse(on(3, 5) || on(35, 35) || on(15, 20) || on(20, 5), "Nothing on what's flat")
        // Against nothing at all, too.
        let alone = try scene(size, distance: { x, _ in x < 20 ? 2 : nil })
        let edge = try XCTUnwrap(draw(ready(code, build), [spot], over: alone)[spot])
        XCTAssertGreaterThan(edge[20 * size + 19].x, 0.5)
        XCTAssertLessThan(edge[20 * size + 21].x, 0.5)
        XCTAssertLessThan(edge[20 * size + 10].x, 0.5)
    }

    /// The whole graph over a view, which also has to leave the model's depth for what's drawn afterwards.
    func testPostProcessCoversTheView() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var b = Build.post()
        let other = b.add(.invert)
        try b.wire(b.scene, "Color", other, "Color")
        try b.wire(other, "Color", b.out, "Color")
        let code = ShaderCode(b.graph, for: .post)
        guard let build = compile(code, "Invert", passes: [.post]) else { return }
        let size = 8, picture = try scene(size, color: { x, y in SIMD3(Float(x) / 8, Float(y) / 8, 1) }, distance: { x, _ in x < 4 ? 1 : nil })
        let device = GPU.shared.device
        func target(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            desc.usage = usage
            desc.storageMode = .private
            return try XCTUnwrap(device.makeTexture(descriptor: desc))
        }
        let color = try target(.bgra8Unorm, .renderTarget), depth = try target(.depth32Float, .renderTarget)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0.3
        pass.depthAttachment.storeAction = .store
        let commands = try XCTUnwrap(GPU.shared.queue.makeCommandBuffer())
        let enc = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        let cover = MTLDepthStencilDescriptor()
        cover.depthCompareFunction = .always
        cover.isDepthWriteEnabled = true
        enc.setDepthStencilState(try XCTUnwrap(device.makeDepthStencilState(descriptor: cover)))
        enc.setRenderPipelineState(try XCTUnwrap(build[.post]))
        picture.draw(enc, ready(code, build), time: 0)
        enc.endEncoding()
        let bytes = try XCTUnwrap(device.makeBuffer(length: size * size * 12, options: .storageModeShared))
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        for (i, texture) in [color, depth, picture.depth].enumerated() {
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: size, height: size, depth: 1), to: bytes, destinationOffset: i * size * size * 4,
                      destinationBytesPerRow: size * 4, destinationBytesPerImage: size * size * 4)
        }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let shown = bytes.contents().bindMemory(to: UInt8.self, capacity: size * size * 4)
        let depths = (bytes.contents() + size * size * 4).bindMemory(to: Float.self, capacity: size * size * 2)
        for (x, y) in [(0, 0), (7, 0), (0, 7), (5, 2)] {
            let i = y * size + x
            XCTAssertEqual(Int(shown[i * 4 + 2]), 255 - x * 32, accuracy: 2, "red at \(x), \(y)")
            XCTAssertEqual(Int(shown[i * 4 + 1]), 255 - y * 32, accuracy: 2, "green at \(x), \(y)")
            XCTAssertEqual(Int(shown[i * 4]), 0, accuracy: 2)
            XCTAssertEqual(depths[i], depths[size * size + i], accuracy: 1e-6)
        }
    }

    // MARK: Compiling

    static func postExamples() throws -> [(name: String, graph: NodeGraph)] {
        var out: [(name: String, graph: NodeGraph)] = []
        let hidden: Set<NodeKind> = [.group, .groupInputs, .groupOutputs, .frame, .hlsl, .postOutput]
        for kind in NodeKind.allCases where kind.unusable(in: .post) == nil && !hidden.contains(kind) {
            var b = Build.post()
            let node = b.add(kind)
            b.graph = b.graph.adapted(to: .post)
            if let socket = kind.spec.inputs.first(where: { $0.type == .color }) ?? kind.spec.inputs.first(where: { $0.editable }) {
                try b.wire(b.scene, "Color", node, socket.name)
            }
            // Everything it gives, one after the other.
            var last: UUID?
            for socket in kind.spec.outputs {
                let sum = b.add(.vectorMath)
                try b.wire(node, socket.name, sum, "A")
                if let last { try b.wire(last, "Vector", sum, "B") }
                last = sum
            }
            if let last { try b.wire(last, "Vector", b.out, "Color") }
            out.append(("post " + kind.rawValue, b.graph))
        }
        // Two that read their neighbors, both ways round, and one inside a place that moved.
        for (first, second) in [(NodeKind.blur, NodeKind.pixelate), (.pixelate, .blur), (.directionalBlur, .blur), (.blur, .directionalBlur)] {
            var b = Build.post()
            let one = b.add(first, first == .pixelate ? ["pick": .option("average"), "size": .int(9)] : [:]), two = b.add(second), sway = b.add(.warp), noise = b.add(.noise)
            try b.wire(b.scene, "Color", one, "Color")
            try b.wire(one, "Color", sway, "Color")
            try b.wire(noise, "Value", sway, "Direction")
            try b.wire(sway, "Color", two, "Color")
            try b.wire(two, "Color", b.out, "Color")
            out.append(("post \(first.rawValue) then \(second.rawValue)", b.graph))
        }
        // A picture that moves downhill, by a value or its own brightness, with and without going on at the other side.
        for (name, wired, tile) in [("by a value", true, false), ("by itself", false, false), ("tiled", true, true)] {
            var b = Build.post()
            let sway = b.add(.warp, ["push": .option("slope"), "tile": .bool(tile)]), noise = b.add(.noise, ["tile": .bool(tile)])
            let soft = b.add(.blur, ["tile": .bool(tile), "radius": .float(2)])
            try b.wire(b.scene, "Color", sway, "Color")
            if wired { try b.wire(noise, "Value", sway, "Direction") }
            try b.wire(sway, "Color", soft, "Color")
            try b.wire(soft, "Color", b.out, "Color")
            out.append(("post downhill " + name, b.graph))
        }
        var lines = Build.post()
        let depth = lines.scene, edges = lines.add(.edgeDetect, ["width": .float(3)]), grown = lines.add(.growShrink, ["radius": .int(-5)])
        try lines.wire(depth, "Depth", edges, "Value")
        try lines.wire(edges, "Value", grown, "Value")
        try lines.wire(grown, "Value", lines.out, "Color")
        out.append(("post lines of depth", lines.graph))
        for (name, code) in [
            ("own color", "return SceneColor(UV + float2(sin(UV.y * 40 + Time) * 0.01, 0));"),
            ("own fog", "float d = SceneDepth(UV);\nfloat3 n = SceneNormal(UV);\nreturn float4(lerp(SceneColor(UV).rgb, n * 0.5 + 0.5, saturate(d / 10)), 1);"),
            ("own sharpen", """
                float2 step = 1 / TextureSize;
                float3 sum = 0;
                for (int x = -1; x <= 1; x++)
                {
                    for (int y = -1; y <= 1; y++) { sum += SceneColor(UV + float2(x, y) * step).rgb; }
                }
                float3 own = SceneColor(UV).rgb;
                return float4(own + (own - sum / 9) * 2, 1);
                """)
        ] {
            var b = Build.post()
            let node = b.add(.hlsl)
            b.edit(node) { $0.code = code; $0.codeResult = .color }
            try b.wire(node, "Result", b.out, "Color")
            out.append(("post " + name, b.graph))
        }
        for s in ShaderStarters.posts { out.append((s.name, s.graph)) }
        return out
    }

    /// Also puts the export of every example where the build can pick it up, to compile it as HLSL.
    func testEveryPostNodeAndExampleCompiles() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let all = try Self.postExamples()
        _ = sideBySide(all.count) { i -> Bool? in
            let (name, graph) = all[i]
            _ = self.compile(ShaderCode(graph, for: .post), name, passes: [.post])
            _ = self.compile(ShaderCode(graph, for: .post, every: true), name + ", its nodes", nodes: true, passes: [.postNode, .postThumbnail])
            return nil
        }
        var records: [[String: Any]] = []
        for (name, graph) in all {
            let code = ShaderCode(graph, for: .post), export = ShaderExport(code, ShaderExport.Setup(name: name, prefix: "Test"))
            XCTAssertEqual(export.nodes.count, 1, name)
            for node in export.nodes {
                XCTAssertFalse(node.text.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) }, name + " has a mark left in it")
                XCTAssertFalse(node.code.contains("Scene.") || node.code.contains("AtPoint"), name + " has something of the app's in it")
                records.append(["name": name, "stage": "\(node.stage)", "code": node.code, "text": node.text,
                                "inputs": node.inputs.map { ["name": $0.name, "source": $0.source] },
                                "outputs": node.outputs.map { ["name": $0.name, "pin": $0.pin, "size": $0.kind.rawValue] }])
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PixelPaint-HLSL")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("posts.json"))
    }

    // MARK: What doesn't work

    func testPostProcessRefusesWhatItCantDo() throws {
        for kind in [NodeKind.shaderLayers, .fresnel, .positionOffset, .materialOutput, .position, .normal, .curvature, .layerInput, .output] {
            XCTAssertNotNil(kind.unusable(in: .post), "\(kind)")
        }
        for kind in [NodeKind.sceneRead, .outline, .postOutput] {
            XCTAssertNotNil(kind.unusable(in: .material), "\(kind)")
            XCTAssertNotNil(kind.unusable(in: .layer), "\(kind)")
        }
        for kind in [NodeKind.blur, .growShrink, .edgeDetect, .pixelate, .transform, .warp, .dither, .noise, .hlsl, .textureRead] {
            XCTAssertNil(kind.unusable(in: .post), "\(kind)")
        }

        // Two in a row are fine, three aren't.
        var b = Build.post()
        var last = b.scene
        var blurs: [UUID] = []
        for i in 0..<3 {
            let next = b.add(.blur)
            try b.wire(last, "Color", next, "Color")
            try b.wire(next, "Color", b.out, "Color")
            blurs.append(next)
            last = next
            let problems = ShaderCode(b.graph, for: .post).problems
            if i < 2 { XCTAssertEqual(problems, []) } else {
                XCTAssertEqual(problems.count, 1)
                XCTAssertTrue(blurs.contains(try XCTUnwrap(problems.first?.node)))
                XCTAssertTrue(problems[0].message.contains("Two in a row"), problems[0].message)
            }
        }

        // Typed code only gets what a pixel of the screen has.
        var typed = Build.post()
        let code = typed.add(.hlsl)
        typed.edit(code) { $0.code = "return Position.x;" }
        try typed.wire(code, "Result", typed.out, "Color")
        XCTAssertEqual(ShaderCode(typed.graph, for: .post).problems.first?.node, code)
        var layers = Build.post()
        let map = layers.add(.textureRead, ["source": .option("Roughness")])
        try layers.wire(map, "Color", layers.out, "Color")
        XCTAssertEqual(ShaderCode(layers.graph, for: .post).problems.first?.node, map)
    }

    func testTransformsDontRepeatTheScreen() {
        var g = ShaderGraph.starter(for: .post).graph
        let node = g.add(.transform, at: .zero)
        XCTAssertEqual(g.adapted(to: .post).node(node)?.value("tile"), .bool(false))
        XCTAssertEqual(g.adapted(to: .layer).node(node)?.value("tile"), .bool(true))
    }

    // MARK: The document

    private var outline: ShaderGraph { ShaderGraph(graph: ShaderStarters.posts[0].graph.withFreshIDs()) }

    func testPostProcessIsUndoneAndSaved() throws {
        let doc = PaintDocument()
        doc.postProcess = nil
        XCTAssertTrue(ShaderGraph.starter(for: .post).isPlain)
        XCTAssertFalse(outline.isPlain)
        var post = outline
        doc.setPost(post)
        let line = try XCTUnwrap(post.graph.nodes.first { $0.kind == .outline }?.id)
        for x: Float in [4, 5, 6] { doc.setPostValue(node: line, param: "in:Width", .float(x), live: true) }
        doc.endExposedParamDrag()
        XCTAssertEqual(doc.postProcess?.graph.node(line)?.inputValues["Width"], .float(6))
        doc.performUndo()
        XCTAssertEqual(doc.postProcess, post)
        doc.performUndo()
        XCTAssertNil(doc.postProcess)
        doc.performRedo()
        XCTAssertEqual(doc.postProcess, post)

        post.on = false
        doc.setPost(post)
        XCTAssertEqual(try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(doc))).postProcess, post)
        doc.setPost(nil)
        XCTAssertNil(try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(doc))).postProcess)
    }

    func testPostWorkspace() throws {
        let doc = PaintDocument()
        doc.postProcess = nil
        doc.openPostWorkspace()
        XCTAssertTrue(doc.editingPost)
        XCTAssertNil(doc.editingShader)
        XCTAssertNil(doc.editingNodeLayer)
        XCTAssertEqual(doc.postProcess?.isPlain, true)
        doc.closeNodeWorkspace()
        XCTAssertNil(doc.postProcess, "Looked at, and left as it was")
        XCTAssertNil(doc.editingNodes)

        doc.openPostWorkspace()
        let model = NodeWorkspaceModel(doc: doc, target: .post)
        XCTAssertEqual(model.use, .post)
        XCTAssertEqual(model.layerName, "Post process")
        let count = model.graph.nodes.count
        model.add(.fresnel, at: .zero)
        XCTAssertEqual(model.graph.nodes.count, count, "It belongs to a material")
        model.add(.pixelate, at: .zero)
        let blocks = try XCTUnwrap(model.selection), out = try XCTUnwrap(model.graph.outputNode?.id)
        let start = try XCTUnwrap(model.graph.nodes.first { $0.kind == .sceneRead }?.id)
        var g = model.graph
        g.links.removeAll { $0.to == out }
        try g.connect(NodeLink(from: start, fromSocket: "Color", to: blocks, toSocket: "Color"))
        try g.connect(NodeLink(from: blocks, fromSocket: "Color", to: out, toSocket: "Color"))
        model.apply(g, changed: [out])
        XCTAssertEqual(doc.postProcess?.graph, model.graph)
        // A material's shader can be opened right from there.
        doc.openShaderWorkspace(doc.activeMaterialObject)
        XCTAssertFalse(doc.editingPost)
        XCTAssertNotNil(doc.editingShader)
        doc.closeNodeWorkspace()
        XCTAssertEqual(doc.postProcess?.graph.link(into: out, socket: "Color")?.from, blocks)
        doc.performUndo()
        XCTAssertNil(doc.postProcess, "Everything done in the workspace is one step")
    }

    func testPostProcessInTheWheelAndLibrary() throws {
        let shader = NodeWheel.items(.shader, hasOutput: true, blocked: [], custom: [], wire: nil, use: .post)
        XCTAssertEqual(NodeWheel.sections(.shader, shader, use: .post).first?.items, [.kind(.sceneRead), .kind(.outline)])
        XCTAssertEqual(NodeWheel.sections(.shader, shader, use: .material).last?.items, [.kind(.sceneRead), .kind(.outline)])
        XCTAssertTrue(NodeWheel.items(.inputs, hasOutput: false, blocked: [], custom: [], wire: nil, use: .post).contains(.kind(.postOutput)))
        XCTAssertFalse(NodeLibrary.items(hasOutput: true, blocked: [], custom: [], wire: nil, use: .post).contains(.kind(.fresnel)))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("posts-" + UUID().uuidString)
        NodePresetStore.directoryOverride = folder
        LibraryFavorites.store = try XCTUnwrap(UserDefaults(suiteName: "library.test." + UUID().uuidString))
        defer {
            NodePresetStore.directoryOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let doc = PaintDocument(), m = doc.activeMaterialObject
        doc.postProcess = nil
        let item = try XCTUnwrap(doc.libraryItems(.shaders).first { $0.name == "Pixel screen" })
        try doc.use(item)
        XCTAssertEqual(doc.postProcess?.graph.nodes.contains { $0.kind == .pixelate }, true)
        XCTAssertEqual(doc.postProcess?.on, true)
        XCTAssertNil(m.shader)
        // The same name for one of each kind.
        doc.saveNodePreset(named: "Mine", graph: outline.graph, .shader)
        doc.saveNodePreset(named: "Mine", graph: ShaderStarters.materials[0].graph, .shader)
        XCTAssertEqual(try doc.libraryItems(.shaders).filter { $0.name == "Mine" }.count, 2)
        doc.saveNodePreset(named: "Mine", graph: outline.graph, .shader)
        XCTAssertEqual(try doc.libraryItems(.shaders).filter { $0.name == "Mine" }.count, 2)
        doc.performUndo()
        XCTAssertNil(doc.postProcess)
    }

    func testPostProcessIsShared() throws {
        let doc = PaintDocument()
        doc.postProcess = nil
        XCTAssertThrowsError(try doc.postFiles())
        doc.setPost(outline)
        let urls = try doc.postFiles()
        XCTAssertEqual(urls.map(\.pathExtension), ["hlsl"])
        let text = try String(contentsOf: urls[0], encoding: .utf8)
        XCTAssertTrue(text.contains("Material Domain to Post Process"), text)
        XCTAssertTrue(text.contains("DepthNode"), text)
        XCTAssertTrue(text.contains("Emissive Color"), text)
    }

    /// The view asks for it in every frame, and gets the last one that worked.
    func testPostProcessCompilesInTheBackground() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        func quiet(_ doc: PaintDocument) {
            doc.autosaveWork?.cancel()
            doc.autosaveWork = nil
        }
        let doc = PaintDocument(), post = doc.shaders.post
        doc.postProcess = nil
        XCTAssertNil(post.update())
        doc.setPost(.starter(for: .post))
        XCTAssertNil(post.update(), "Nothing to do for the picture alone")
        doc.setPost(outline)
        quiet(doc)
        XCTAssertNil(post.update(), "Not compiled yet")
        XCTAssertTrue(doc.shaders.keepsNormals)
        wait(for: [expectation(for: NSPredicate { _, _ in post.update()?.build[.post] != nil }, evaluatedWith: nil)], timeout: 60)
        var off = outline
        off.on = false
        doc.setPost(off)
        quiet(doc)
        XCTAssertNil(post.update())
        XCTAssertFalse(doc.shaders.keepsNormals)

        // A material is compiled again when a post process asks which way it faces, and drawn as before until then.
        doc.setPost(nil)
        let m = doc.activeMaterialObject
        doc.setShader(ShaderGraph(graph: ShaderStarters.materials[1].graph.withFreshIDs()), for: m)
        quiet(doc)
        wait(for: [expectation(for: NSPredicate { _, _ in doc.shaders.update(m, live: false) != nil }, evaluatedWith: nil)], timeout: 60)
        XCTAssertNil(doc.shaders.ready(m)?.build[.normals])
        doc.setPost(outline)
        quiet(doc)
        _ = post.update()
        XCTAssertNotNil(doc.shaders.update(m, live: false)?.build[.solid])
        wait(for: [expectation(for: NSPredicate { _, _ in doc.shaders.update(m, live: false)?.build[.normals] != nil }, evaluatedWith: nil)], timeout: 60)
        XCTAssertNotNil(doc.shaders.ready(m)?.build[.blended])
        XCTAssertNil(doc.autosaveWork, "Something else scheduled an autosave")
    }
}
