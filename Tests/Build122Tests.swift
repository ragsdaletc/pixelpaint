import Metal
import simd
import XCTest
@testable import PixelPaint

/// Projects named after their file, patterns and filters that meet at the texture's edges, waves, and three ways to warp.
final class Build122Tests: XCTestCase {
    // MARK: Help

    /// One node, with what's wired into it.
    private struct Setup {
        var graph = NodeGraph.empty()

        mutating func add(_ kind: NodeKind, _ params: [String: NodeValue] = [:]) -> UUID {
            let id = graph.add(kind, at: .zero)
            graph.nodes[graph.nodes.firstIndex { $0.id == id }!].params.merge(params) { $1 }
            return id
        }

        mutating func wire(_ from: UUID, _ output: String, _ to: UUID, _ input: String) throws {
            try graph.connect(NodeLink(from: from, fromSocket: output, to: to, toSocket: input))
        }
    }

    /// The graph's result in one channel, row by row, 0 to 255. Only the first of a color's numbers.
    private func result(_ graph: NodeGraph, _ channel: Channel, _ size: Int, _ inputs: NodeInputs = NodeInputs()) throws -> [Int] {
        let gpu = try XCTUnwrap(NodeGPU.shared), evaluator = NodeEvaluator(width: size, height: size)
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: inputs, dirty: [], commands: commands))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let done = expectation(description: "bytes")
        var bytes: [UInt8] = []
        evaluator.outputBytes { channels, _ in
            bytes = channels[channel] ?? []
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(bytes.count, size * size * 4)
        return stride(from: 0, to: bytes.count, by: 4).map { Int(bytes[$0]) }
    }

    private func pattern(_ kind: NodeKind, _ params: [String: NodeValue], size: Int = 48, output: String = "Value") throws -> [Int] {
        var s = Setup()
        let node = s.add(kind, params)
        try s.wire(node, output, try XCTUnwrap(s.graph.outputNode?.id), "Roughness")
        return try result(s.graph, .roughness, size)
    }

    /// A gray picture.
    private func picture(_ size: Int, _ gray: (Int, Int) -> Int) throws -> MTLTexture {
        var bytes: [UInt8] = []
        for y in 0..<size {
            for x in 0..<size { let v = UInt8(gray(x, y)); bytes += [v, v, v, 255] }
        }
        return try bytes.withUnsafeBytes { raw in
            try XCTUnwrap(NodeGPU.shared?.makeTexture(width: size, height: size, format: .rgba8Unorm, bytes: raw, bytesPerRow: size * 4))
        }
    }

    /// A picture through one filter.
    private func filtered(_ kind: NodeKind, _ params: [String: NodeValue], _ size: Int, _ gray: (Int, Int) -> Int,
                          direction: ((inout Setup) -> (UUID, String))? = nil) throws -> [Int] {
        let id = UUID(), texture = try picture(size, gray)
        var s = Setup()
        let image = s.add(.image, ["image": .image(id)]), node = s.add(kind, params)
        let isColor = kind.spec.inputs[0].type == .color
        try s.wire(image, "Color", node, kind.spec.inputs[0].name)
        if let direction {
            let (from, socket) = direction(&s)
            try s.wire(from, socket, node, "Direction")
        }
        try s.wire(node, kind.spec.outputs[0].name, try XCTUnwrap(s.graph.outputNode?.id), isColor ? "Color" : "Roughness")
        return try result(s.graph, isColor ? .baseColor : .roughness, size, NodeInputs(images: [id: texture]))
    }

    private func differing(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).filter { abs($0 - $1) > 2 }.count }

    // MARK: The project's name

    func testAProjectIsCalledWhatItsFileIsCalled() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RecentProjects.directoryOverride = folder.appendingPathComponent("Recent")
        defer {
            RecentProjects.directoryOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let doc = PaintDocument()
        addTeardownBlock { doc.autosaveWork?.cancel() }
        doc.newModelProject()
        XCTAssertEqual(doc.modelName, "Untitled")
        let data = try doc.projectData()

        // Save and Save As.
        doc.projectSettled(at: folder.appendingPathComponent("Lighthouse.pxpaint"), id: nil)
        XCTAssertEqual(doc.modelName, "Lighthouse")
        doc.projectSettled(at: folder.appendingPathComponent("Lighthouse v1.2.pxpaint"), id: nil)
        XCTAssertEqual(doc.modelName, "Lighthouse v1.2")

        // Opening a file that was written before it had a name.
        doc.apply(try ProjectFile.decode(data))
        XCTAssertEqual(doc.modelName, "Untitled")
        let file = folder.appendingPathComponent("Harbor.pxpaint")
        try data.write(to: file)
        doc.projectSettled(at: file, id: nil)
        XCTAssertEqual(doc.modelName, "Harbor")

        // The last session comes back.
        let id = try XCTUnwrap(RecentProjects.note(file))
        doc.apply(try ProjectFile.decode(data))
        doc.resume(ProjectFile.SessionRec(project: id, unsaved: true))
        XCTAssertEqual(doc.modelName, "Harbor")
        XCTAssertTrue(doc.unsaved)
        doc.newModelProject()
        XCTAssertEqual(doc.modelName, "Untitled")
        doc.resume(ProjectFile.SessionRec(project: nil, unsaved: true))
        XCTAssertEqual(doc.modelName, "Untitled", "Never saved to a file")
    }

    // MARK: Patterns

    func testTiledNoiseStartsOverAtTheEdge() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var kinds = NodeCatalog.noiseTypes.filter { $0 != "white" && $0 != "cells" }.map { ($0, "distance") }
        kinds += NodeCatalog.cellOutputs.map { ("cells", $0) }
        for (type, cells) in kinds {
            func noise(_ offset: SIMD3<Float>, tile: Bool = true) throws -> [Int] {
                try pattern(.noise, ["type": .option(type), "cellOutput": .option(cells), "scale": .float(4.6), "lacunarity": .float(2.4),
                                     "tile": .bool(tile), "offset": .vector(offset), "seed": .int(3)])
            }
            let here = try noise(.zero), name = type + " " + cells
            // One texture further on it's the same picture. Cells have a few hard edges.
            for offset in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(-1, -2, 0)] {
                XCTAssertLessThan(differing(here, try noise(offset)), here.count / 50, "\(name) \(offset)")
            }
            XCTAssertGreaterThan(differing(here, try noise(SIMD3(0.5, 0, 0))), here.count / 4, name)
            let plain = try noise(.zero, tile: false)
            XCTAssertGreaterThan(differing(plain, try noise(SIMD3(1, 0, 0), tile: false)), here.count / 4, name)
            XCTAssertGreaterThan(Set(here).count, 8, name + " isn't flat")
        }
    }

    func testTileDoesNothingOnTheModel() throws {
        var s = Setup()
        let noise = s.add(.noise, ["tile": .bool(true)]), bricks = s.add(.bricks), place = s.add(.position), scale = s.add(.vectorMath, ["op": .option("scale")])
        func node(_ id: UUID) throws -> GraphNode { try XCTUnwrap(s.graph.node(id)) }
        XCTAssertFalse(s.graph.isIdle("tile", of: try node(noise)))
        try s.wire(place, "Vector", scale, "A")
        for id in [noise, bricks] { try s.wire(scale, "Vector", id, "Coords") }
        XCTAssertTrue(s.graph.isIdle("tile", of: try node(noise)))
        XCTAssertTrue(s.graph.followsModel(try node(bricks)))
        XCTAssertFalse(s.graph.isIdle("scale", of: try node(noise)))
        let mapped = s.add(.uvMapping)
        s.graph.links.removeAll { $0.to == noise }
        try s.wire(mapped, "Coords", noise, "Coords")
        XCTAssertFalse(s.graph.isIdle("tile", of: try node(noise)), "That's still on the texture")
    }

    func testABrickOnTheEdgeIsOneBrick() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 64, settings: [String: NodeValue] = ["columns": .int(4), "rows": .int(4), "sizeJitter": .float(1), "seed": .int(5)]
        let cells = try pattern(.bricks, settings, size: size, output: "Cell"), bricks = try pattern(.bricks, settings, size: size)
        for y in 16..<32 {
            XCTAssertEqual(cells[y * size], cells[y * size + size - 1], "Row \(y)")
            // It's as long to the left of its middle as to the right.
            let left = (0..<8).filter { bricks[y * size + $0] > 0 }.count, right = (0..<8).filter { bricks[y * size + size - 1 - $0] > 0 }.count
            XCTAssertEqual(left, right, "Row \(y)")
        }
        XCTAssertGreaterThan(Set(cells).count, 8, "The others differ")
    }

    func testStripesCanBeWaves() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 32
        let sine = try pattern(.stripes, ["type": .option("sine"), "count": .int(2)], size: size)
        let zigzag = try pattern(.stripes, ["type": .option("zigzag"), "count": .int(2)], size: size)
        for x in 0..<size {
            let t = (Double(x) + 0.5) / Double(size) * 2, part = (t + 0.25).truncatingRemainder(dividingBy: 1)
            XCTAssertEqual(Double(sine[x]), (0.5 + 0.5 * sin(2 * .pi * t)) * 255, accuracy: 2, "\(x)")
            XCTAssertEqual(Double(zigzag[x]), (1 - abs(part * 2 - 1)) * 255, accuracy: 2, "\(x)")
        }
        XCTAssertGreaterThan(sine[1], sine[0], "It rises first")
        XCTAssertGreaterThan(zigzag[1], zigzag[0])
        // Turned a quarter, they run down instead.
        let down = try pattern(.stripes, ["type": .option("sine"), "count": .int(2), "angle": .float(90)], size: size)
        for i in 0..<size { XCTAssertEqual(down[i * size + 7], sine[i], accuracy: 2) }

        let width = try XCTUnwrap(NodeKind.stripes.spec.params.first { $0.name == "width" })
        var node = GraphNode(id: UUID(), kind: .stripes, position: .zero, params: [:], exposed: [])
        XCTAssertTrue(width.isVisible(in: node), "Stripes start sharp")
        node.params["type"] = .option("sine")
        XCTAssertFalse(width.isVisible(in: node))
    }

    func testAGradientRepeatsMoreThan32Times() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 256, bands = try pattern(.gradient, ["repeat": .int(64)], size: size)
        for x in 0..<size { XCTAssertEqual(Double(bands[x]), (Double(x % 4) + 0.5) / 4 * 255, accuracy: 2, "\(x)") }
    }

    // MARK: Filters

    func testFiltersGoOnAtTheOtherSide() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        // One white pixel in the corner.
        func dot(_ x: Int, _ y: Int) -> Int { x == 0 && y == 0 ? 255 : 0 }
        for tile in [true, false] {
            let soft = try filtered(.blur, ["radius": .float(1), "tile": .bool(tile)], 8, dot)
            XCTAssertEqual(soft[7 * 8 + 7], tile ? 28 : 0, accuracy: 1)
            XCTAssertEqual(soft[7], tile ? 28 : 0, accuracy: 1)
            XCTAssertEqual(soft[9], 28, accuracy: 1)
            // Black on the left, white on the right.
            let edges = try filtered(.edgeDetect, ["tile": .bool(tile)], 8) { x, _ in x < 4 ? 0 : 255 }
            XCTAssertEqual(Array(edges[0..<8]), tile ? [255, 0, 0, 255, 255, 0, 0, 255] : [0, 0, 0, 255, 255, 0, 0, 0])
        }
        for kind in [NodeKind.blur, .edgeDetect, .warp] {
            XCTAssertEqual(kind.spec.params.last?.name, "tile")
            XCTAssertEqual(kind.spec.params.last?.defaultValue, .bool(false), "Everything looks as before until it's switched on")
        }
    }

    // MARK: Warp

    private func ramp(_ x: Int, _ y: Int) -> Int { x * 10 }

    func testAValuePushesAlongTheAngle() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        func warped(_ value: Float, _ params: [String: NodeValue]) throws -> [Int] {
            try filtered(.warp, params.merging(["amount": .float(2)]) { $1 }, 8, { $0 * 10 + $1 }) { s in (s.add(.value, ["value": .float(value)]), "Value") }
        }
        let still = try warped(0.5, [:]), right = try warped(1, [:]), down = try warped(1, ["angle": .float(90)]), left = try warped(0, ["tile": .bool(true)])
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * 8 + x
                XCTAssertEqual(still[i], x * 10 + y, "Mid gray stays in place")
                XCTAssertEqual(right[i], min(x + 2, 7) * 10 + y)
                XCTAssertEqual(down[i], x * 10 + min(y + 2, 7))
                XCTAssertEqual(left[i], (x + 6) % 8 * 10 + y, "On from the other side")
            }
        }
    }

    func testASlopePushesAwayFromWhite() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        // The height goes from black on the left to white on the right, an eighth of it in an eighth of the texture.
        func warped(_ angle: Float) throws -> [Int] {
            try filtered(.warp, ["push": .option("slope"), "amount": .float(16)], 8, { $0 * 10 + $1 }) { s in (s.add(.gradient, ["angle": .float(angle)]), "Value") }
        }
        let across = try warped(0), down = try warped(90)
        for y in 1..<6 {
            for x in 1..<6 {
                // What was two pixels nearer to white is here now.
                XCTAssertEqual(across[y * 8 + x], (x + 2) * 10 + y)
                XCTAssertEqual(down[y * 8 + x], x * 10 + y + 2)
            }
        }
        // A flat height moves nothing, and a step moves by the amount at most.
        let flat = try filtered(.warp, ["push": .option("slope"), "amount": .float(16)], 8, ramp) { s in (s.add(.value, ["value": .float(0.9)]), "Value") }
        XCTAssertEqual(flat, (0..<64).map { ramp($0 % 8, 0) })
        let step = try filtered(.warp, ["push": .option("slope"), "amount": .float(2)], 16, ramp) { s in (s.add(.stripes, ["count": .int(1)]), "Value") }
        for x in 0..<16 { XCTAssertLessThanOrEqual(abs(step[x] - ramp(x, 0)), 20, "\(x)") }
        XCTAssertEqual(step[7], ramp(5, 0), "White is on the left, so it moves to the right")
    }

    func testAColorOrVectorStillPushesBothWays() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        // Neither the angle nor the choice counts.
        for push in ["angle", "slope"] {
            let moved = try filtered(.warp, ["push": .option(push), "angle": .float(45), "amount": .float(1)], 8, { $0 * 10 + $1 }) { s in
                (s.add(.color, ["color": .color(SIMD4(1, 0, 0.5, 1))]), "Color")
            }
            for y in 1..<7 { for x in 1..<7 { XCTAssertEqual(moved[y * 8 + x], (x + 1) * 10 + y - 1) } }
        }
    }

    func testWarpShowsOnlyTheSettingsThatCount() throws {
        var s = Setup()
        let warp = s.add(.warp), value = s.add(.value), color = s.add(.color)
        func idle() throws -> [String] {
            let n = try XCTUnwrap(s.graph.node(warp))
            return n.spec.params.map(\.name).filter { s.graph.isIdle($0, of: n) }
        }
        let stars = Set(["push", "angle", "amount"].map { GraphEditing.exposedKey(node: warp, param: $0) })
        s.graph.nodes[s.graph.nodes.firstIndex { $0.id == warp }!].exposed = stars
        XCTAssertEqual(try idle(), [], "Its own brightness pushes")
        try s.wire(value, "Value", warp, "Direction")
        XCTAssertEqual(try idle(), [])
        XCTAssertEqual(ExposedParams.entries(s.graph).map(\.param), ["push", "amount", "angle"])
        s.graph.links.removeAll { $0.to == warp }
        try s.wire(color, "Color", warp, "Direction")
        XCTAssertEqual(try idle(), ["push", "angle"])
        XCTAssertEqual(ExposedParams.entries(s.graph).map(\.param), ["amount"])
        // One part of a color is a value.
        s.graph.links.removeAll { $0.to == warp }
        s.graph.splitPin(color, "Color", isInput: false)
        try s.wire(color, "Color.r", warp, "Direction")
        XCTAssertEqual(try idle(), [])
        s.graph.splitPin(warp, "Direction", isInput: true)
        XCTAssertEqual(try idle(), ["push", "angle"], "Its parts are a vector")

        let angle = try XCTUnwrap(NodeKind.warp.spec.params.first { $0.name == "angle" })
        var node = GraphNode(id: UUID(), kind: .warp, position: .zero, params: [:], exposed: [])
        XCTAssertTrue(angle.isVisible(in: node))
        node.params["push"] = .option("slope")
        XCTAssertFalse(angle.isVisible(in: node))
    }
}
