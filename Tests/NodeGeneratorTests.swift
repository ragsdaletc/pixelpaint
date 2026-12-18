import XCTest
import Metal
import simd
@testable import PixelPaint

final class NodeGeneratorTests: XCTestCase {
    private func node(_ kind: NodeKind, _ params: [String: NodeValue] = [:]) -> GraphNode {
        GraphNode(id: UUID(), kind: kind, position: .zero, params: params, exposed: [])
    }

    /// Runs one generator wired into the Roughness channel and returns its red bytes.
    private func roughnessBytes(_ kind: NodeKind, _ params: [String: NodeValue], size: Int,
                                socket: String = "Value") throws -> [UInt8] {
        var graph = NodeGraph.empty()
        let id = graph.add(kind, at: .zero)
        let i = graph.nodes.firstIndex { $0.id == id }!
        graph.nodes[i].params = params
        try graph.connect(NodeLink(from: id, fromSocket: socket, to: graph.outputNode!.id, toSocket: "Roughness"))
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let ev = NodeEvaluator(width: size, height: size)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(ev.evaluate(graph: graph, inputs: NodeInputs(), dirty: [], commands: cb))
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        let done = expectation(description: "bytes")
        var result: [UInt8] = []
        ev.outputBytes { channels, _ in
            result = channels[.roughness] ?? []
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    func testPackNoiseParams() {
        let p = NodeParams.pack(node(.noise, ["type": .option("ridged"), "scale": .float(16),
                                              "octaves": .int(4), "roughness": .float(0.25),
                                              "lacunarity": .float(3), "jitter": .float(0.5),
                                              "cellOutput": .option("edge"), "seed": .int(7)]))
        XCTAssertEqual(Int(p.i[0].x), NodeCatalog.noiseTypes.firstIndex(of: "ridged"))
        XCTAssertEqual(Int(p.i[0].y), 4)
        XCTAssertEqual(Int(p.i[0].z), NodeCatalog.cellOutputs.firstIndex(of: "edge"))
        XCTAssertEqual(p.f[0].x, 16)
        XCTAssertEqual(p.f[2].x, 0.25)
        XCTAssertEqual(p.f[3].x, 3)
        XCTAssertEqual(p.f[4].x, 0.5)
        XCTAssertEqual(p.info.w, 7)
    }

    func testPackShapeAndSplatterParams() {
        let s = NodeParams.pack(node(.shape, ["shape": .option("star"), "width": .float(0.8),
                                              "height": .float(0.6), "sides": .int(6), "corner": .float(0.1),
                                              "rotation": .float(45), "outline": .bool(true),
                                              "thickness": .float(0.2)]))
        XCTAssertEqual(Int(s.i[0].x), NodeCatalog.shapes.firstIndex(of: "star"))
        XCTAssertEqual(Int(s.i[0].y), 6)
        XCTAssertEqual(Int(s.i[0].z), 1)
        XCTAssertEqual(s.f[0].x, 0.8)
        XCTAssertEqual(s.f[1].x, 0.6)
        XCTAssertEqual(s.f[2].x, 0.1)
        XCTAssertEqual(s.f[3].x, 45)
        XCTAssertEqual(s.f[4].x, 0.2)
        let sp = NodeParams.pack(node(.splatter, ["layout": .option("circle"), "count": .int(50),
                                                  "shape": .option("circle")]))
        XCTAssertEqual(Int(sp.i[0].x), NodeCatalog.splatterLayouts.firstIndex(of: "circle"))
        XCTAssertEqual(Int(sp.i[0].y), 50)
        XCTAssertEqual(Int(sp.i[1].x), 1)   // alignToCircle default true
        XCTAssertEqual(Int(sp.i[1].y), NodeCatalog.shapes.firstIndex(of: "circle"))
        XCTAssertEqual(sp.f[0].x, 0.35)     // radius
        XCTAssertEqual(sp.f[1].x, 0.5)      // center
    }

    func testShapeHasWidthHeightNoSize() {
        let names = NodeKind.shape.spec.params.map { $0.name }
        XCTAssertEqual(names, ["shape", "width", "height", "sides", "corner", "rotation", "outline", "thickness"])
        XCTAssertFalse(names.contains("size"))
    }

    func testShapeThicknessVisibleOnlyWithOutline() throws {
        let spec = try XCTUnwrap(NodeKind.shape.spec.params.first { $0.name == "thickness" })
        XCTAssertFalse(spec.isVisible(in: node(.shape, ["outline": .bool(false)])))
        XCTAssertTrue(spec.isVisible(in: node(.shape, ["outline": .bool(true)])))
    }

    func testWhiteNoiseDeterministic() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let a = try roughnessBytes(.noise, ["type": .option("white"), "seed": .int(1)], size: 8)
        let b = try roughnessBytes(.noise, ["type": .option("white"), "seed": .int(1)], size: 8)
        let c = try roughnessBytes(.noise, ["type": .option("white"), "seed": .int(2)], size: 8)
        XCTAssertEqual(a.count, 8 * 8 * 4)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }

    func testNoiseDeterministicAndVaried() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let a = try roughnessBytes(.noise, ["seed": .int(3)], size: 16)
        let b = try roughnessBytes(.noise, ["seed": .int(3)], size: 16)
        XCTAssertEqual(a, b)
        let reds = Set(stride(from: 0, to: a.count, by: 4).map { a[$0] })
        XCTAssertGreaterThan(reds.count, 4)
    }

    func testCheckerAlternates() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let r = try roughnessBytes(.checker, ["countX": .int(8), "countY": .int(8)], size: 8)
        XCTAssertNotEqual(r[0], r[4])   // (0,0) vs (1,0)
        XCTAssertEqual(r[0], r[8])      // (0,0) vs (2,0)
    }

    private func paramNames(_ kind: NodeKind) -> [String] { kind.spec.params.map { $0.name } }

    func testCheckerHasCountXY() {
        let names = paramNames(.checker)
        XCTAssertEqual(names, ["countX", "countY"])
        XCTAssertEqual(NodeKind.checker.spec.params.first?.defaultValue, .int(8))
    }

    func testStripesHasWidth() throws {
        XCTAssertEqual(paramNames(.stripes), ["count", "angle", "width"])
        let width = try XCTUnwrap(NodeKind.stripes.spec.params.first { $0.name == "width" })
        XCTAssertEqual(width.defaultValue, .float(0.5))
        XCTAssertEqual(width.range, 0.01...1)
        let angle = try XCTUnwrap(NodeKind.stripes.spec.params.first { $0.name == "angle" })
        XCTAssertFalse(angle.clamp)
    }

    func testBricksHasSizeJitter() throws {
        let names = paramNames(.bricks)
        XCTAssertEqual(names, ["columns", "rows", "mortar", "offset", "sizeJitter", "seed"])
        let p = try XCTUnwrap(NodeKind.bricks.spec.params.first { $0.name == "sizeJitter" })
        XCTAssertEqual(p.defaultValue, .float(0))
        XCTAssertEqual(p.range, 0...1)
    }

    func testShapeHasHardEdges() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let r = try roughnessBytes(.shape, ["shape": .option("circle"), "width": .float(0.5), "height": .float(0.5)], size: 16)
        var inside = 0
        for t in 0..<(16 * 16) {
            XCTAssertTrue(r[t * 4] == 0 || r[t * 4] == 255)
            if r[t * 4] == 255 { inside += 1 }
        }
        XCTAssertGreaterThan(inside, 0)
        XCTAssertLessThan(inside, 16 * 16)
    }

    func testStripesAndBricksAreHardEdged() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let stripes = try roughnessBytes(.stripes, ["count": .int(4)], size: 16)
        let bricks = try roughnessBytes(.bricks, [:], size: 32)
        for r in [stripes, bricks] {
            for t in 0..<(r.count / 4) { XCTAssertTrue(r[t * 4] == 0 || r[t * 4] == 255) }
        }
        XCTAssertTrue(stripes.contains(0) && stripes.contains(255))
    }

    func testSplatterAndCellsRun() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let splat = try roughnessBytes(.splatter, ["count": .int(16), "scale": .float(0.3)], size: 32)
        XCTAssertTrue(stride(from: 0, to: splat.count, by: 4).contains { splat[$0] > 0 })
        let cellsA = try roughnessBytes(.noise, ["type": .option("cells"), "cellOutput": .option("random"),
                                                  "seed": .int(1)], size: 16)
        let cellsB = try roughnessBytes(.noise, ["type": .option("cells"), "cellOutput": .option("random"),
                                                  "seed": .int(1)], size: 16)
        XCTAssertEqual(cellsA, cellsB)
        XCTAssertGreaterThan(Set(stride(from: 0, to: cellsA.count, by: 4).map { cellsA[$0] }).count, 2)
    }

    func testCellsDistanceReachesZeroInUVMode() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        // 16x16 texels, scale 16: one cell per texel; with jitter 0 the feature point is at the
        // texel centre, so Distance is 0 there only if the sample plane passes through it.
        let r = try roughnessBytes(.noise, ["type": .option("cells"), "scale": .float(16), "jitter": .float(0)], size: 16)
        let minimum = stride(from: 0, to: r.count, by: 4).map { r[$0] }.min() ?? 255
        XCTAssertLessThan(Int(minimum), 13)   // < 0.05 of 255
    }

    func testLargeSplatterInstancesCoverEverything() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let r = try roughnessBytes(.splatter, ["count": .int(16), "scale": .float(1), "scaleJitter": .float(0),
                                               "rotationJitter": .float(0), "valueJitter": .float(0)], size: 16)
        for t in 0..<(16 * 16) { XCTAssertEqual(r[t * 4], 255) }
    }

    // MARK: - Gradient

    func testGradientRepeatSaw() {
        XCTAssertEqual(NodeMath.gradientRepeat(0.25, count: 2, mirror: false), 0.5, accuracy: 1e-6)
        XCTAssertEqual(NodeMath.gradientRepeat(1, count: 2, mirror: false), 1, accuracy: 1e-6)
    }

    func testGradientRepeatMirror() {
        XCTAssertEqual(NodeMath.gradientRepeat(0.75, count: 2, mirror: true), 0.5, accuracy: 1e-6)
        XCTAssertEqual(NodeMath.gradientRepeat(0.3, count: 1, mirror: true), 0.3, accuracy: 1e-6)
        XCTAssertEqual(NodeMath.gradientRepeat(0.3, count: 1, mirror: false), 0.3, accuracy: 1e-6)
    }

    func testGradientParamsVisibility() throws {
        let spec = NodeKind.gradient.spec
        let angle = try XCTUnwrap(spec.params.first { $0.name == "angle" })
        let center = try XCTUnwrap(spec.params.first { $0.name == "center" })
        XCTAssertFalse(angle.clamp)
        for type in NodeCatalog.gradientTypes {
            let n = node(.gradient, ["type": .option(type)])
            XCTAssertEqual(angle.isVisible(in: n), type == "linear", type)
            XCTAssertEqual(center.isVisible(in: n), type != "linear", type)
        }
        // Default type is linear.
        XCTAssertTrue(angle.isVisible(in: node(.gradient)))
        XCTAssertFalse(center.isVisible(in: node(.gradient)))
    }

    // MARK: - Noise

    private func noiseParam(_ name: String) throws -> ParamSpec {
        try XCTUnwrap(NodeKind.noise.spec.params.first { $0.name == name })
    }

    func testNoiseTypeOptions() throws {
        XCTAssertEqual(try noiseParam("type").options,
                       ["perlin", "simplex", "value", "cells", "white", "ridged", "billow"])
        XCTAssertEqual(try noiseParam("type").defaultValue, .option("perlin"))
        XCTAssertEqual(try noiseParam("cellOutput").options, ["distance", "second", "edge", "random"])
    }

    func testNoiseVisibility() throws {
        let jitter = try noiseParam("jitter"), octaves = try noiseParam("octaves")
        let scale = try noiseParam("scale")
        for type in NodeCatalog.noiseTypes {
            let n = node(.noise, ["type": .option(type)])
            XCTAssertEqual(jitter.isVisible(in: n), type == "cells", type)
            XCTAssertEqual(octaves.isVisible(in: n), !["cells", "white"].contains(type), type)
            XCTAssertEqual(scale.isVisible(in: n), type != "white", type)
        }
        XCTAssertTrue(octaves.isVisible(in: node(.noise)))
    }

    func testNoiseScaleUnclamped() throws {
        XCTAssertFalse(try noiseParam("scale").clamp)
    }

    func testCellsAndWhiteKindsGone() {
        XCTAssertNil(NodeKind(rawValue: "cells"))
        XCTAssertNil(NodeKind(rawValue: "whiteNoise"))
        XCTAssertNotNil(NodeKind(rawValue: "noise"))
    }

    func testOldGradientKindsGone() {
        for name in ["linearGradient", "radialGradient", "angularGradient"] {
            XCTAssertNil(NodeKind(rawValue: name), name)
        }
        XCTAssertNotNil(NodeKind(rawValue: "gradient"))
    }
}

extension NodeGeneratorTests {
    func testHexTileBodyAndCell() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let params: [String: NodeValue] = ["columns": .int(4), "pairs": .int(2), "gap": .float(0.2)]
        let body = try roughnessBytes(.hexTiles, params, size: 32)
        XCTAssertTrue(body.contains(0))
        XCTAssertTrue(body.contains(255))
        let cells = try roughnessBytes(.hexTiles, params, size: 32, socket: "Cell")
        XCTAssertEqual(cells.first, cells[(32 - 1) * 4])
        XCTAssertGreaterThan(Set(stride(from: 0, to: cells.count, by: 4).map { cells[$0] }).count, 3)
    }
}
