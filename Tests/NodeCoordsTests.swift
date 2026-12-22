import XCTest
import Metal
import simd
@testable import PixelPaint

/// Texel-vs-UV coordinate flag (info.z bit 8): CPU tracing and the generator kernels' use of it.
final class NodeCoordsTests: XCTestCase {
    private func texels(_ kind: NodeKind, through middle: NodeKind? = nil, graph g: inout NodeGraph,
                        source: NodeKind?) throws -> Bool {
        let target = g.add(kind, at: .zero)
        if let source {
            var from = g.add(source, at: .zero, legacy:true)
            var fromSocket = source.spec.outputs[0].name
            if let middle {
                let m = g.add(middle, at: .zero)
                try g.connect(NodeLink(from: from, fromSocket: fromSocket, to: m,
                                       toSocket: middle.spec.inputs[0].name))
                from = m
                fromSocket = middle.spec.outputs[0].name
            }
            try g.connect(NodeLink(from: from, fromSocket: fromSocket, to: target, toSocket: "Coords"))
        }
        return NodeEvaluator.coordsAreTexels(try XCTUnwrap(g.node(target)), graph: g)
    }

    func testPositionIntoNoiseIsTexels() throws {
        var g = NodeGraph.empty()
        XCTAssertTrue(try texels(.noise, graph: &g, source: .position))
    }

    func testPositionThroughTransformAndWarpIsTexels() throws {
        var g = NodeGraph.empty()
        XCTAssertTrue(try texels(.noise, through: .transform, graph: &g, source: .position))
        var h = NodeGraph.empty()
        XCTAssertTrue(try texels(.noise, through: .warp, graph: &h, source: .position))
    }

    func testUVAndUnconnectedAreNotTexels() throws {
        var g = NodeGraph.empty()
        XCTAssertFalse(try texels(.noise, graph: &g, source: nil))
        var h = NodeGraph.empty()
        XCTAssertFalse(try texels(.noise, graph: &h, source: .uv))
        var k = NodeGraph.empty()
        XCTAssertFalse(try texels(.noise, through: .transform, graph: &k, source: .uv))
    }

    private func vectorMath(_ g: inout NodeGraph, op: String) -> UUID {
        let id = g.add(.vectorMath, at: .zero)
        let i = g.nodes.firstIndex { $0.id == id }!
        g.nodes[i].params = ["op": .option(op)]
        return id
    }

    func testLongVectorMathChainIsLinearAndUV() throws {
        var g = NodeGraph.empty()
        let uv = g.add(.uv, at: .zero)
        var prev = uv
        for _ in 0..<40 {
            let m = vectorMath(&g, op: "add")
            try g.connect(NodeLink(from: prev, fromSocket: "Vector", to: m, toSocket: "A"))
            try g.connect(NodeLink(from: prev, fromSocket: "Vector", to: m, toSocket: "B"))
            prev = m
        }
        let noise = g.add(.noise, at: .zero)
        try g.connect(NodeLink(from: prev, fromSocket: "Vector", to: noise, toSocket: "Coords"))
        XCTAssertFalse(NodeEvaluator.coordsAreTexels(try XCTUnwrap(g.node(noise)), graph: g))
    }

    func testVectorMathOpsDecideTexelPassThrough() throws {
        for (op, expected) in [("add", true), ("multiply", true), ("normalize", false)] {
            var g = NodeGraph.empty()
            let pos = g.add(.position, at: .zero, legacy:true)
            let m = vectorMath(&g, op: op)
            try g.connect(NodeLink(from: pos, fromSocket: "Vector", to: m, toSocket: "A"))
            let noise = g.add(.noise, at: .zero)
            try g.connect(NodeLink(from: m, fromSocket: "Vector", to: noise, toSocket: "Coords"))
            XCTAssertEqual(NodeEvaluator.coordsAreTexels(try XCTUnwrap(g.node(noise)), graph: g), expected, op)
        }
    }

    func testPolarOutputIsNotTexel() throws {
        for (polar, expected) in [(true, false), (false, true)] {
            var g = NodeGraph.empty()
            let pos = g.add(.position, at: .zero, legacy:true)
            let map = g.add(.uvMapping, at: .zero)
            let i = g.nodes.firstIndex { $0.id == map }!
            g.nodes[i].params = ["polar": .bool(polar)]
            try g.connect(NodeLink(from: pos, fromSocket: "Vector", to: map, toSocket: "Coords"))
            let shape = g.add(.shape, at: .zero)
            try g.connect(NodeLink(from: map, fromSocket: "Coords", to: shape, toSocket: "Coords"))
            XCTAssertEqual(NodeEvaluator.coordsAreTexels(try XCTUnwrap(g.node(shape)), graph: g), expected,
                           "polar \(polar)")
        }
    }

    // MARK: - GPU

    private func mapData(size: Int) -> ModelMapData {
        let n = size * size
        var pos = [SIMD3<Float>](repeating: .zero, count: n)
        for y in 0..<size {
            for x in 0..<size { pos[y * size + x] = SIMD3<Float>(Float(x) + 0.5, Float(y) + 0.5, 0) }
        }
        return ModelMapData(width: size, height: size, positionTexels: pos,
                            normals: [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: n),
                            curvature: [Float](repeating: 0.5, count: n),
                            ao: [Float](repeating: 1, count: n),
                            island: [Float](repeating: 0, count: n),
                            covered: [Bool](repeating: true, count: n))
    }

    private func roughness(_ graph: NodeGraph, size: Int, inputs: NodeInputs) throws -> [UInt8] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let ev = NodeEvaluator(width: size, height: size)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(ev.evaluate(graph: graph, inputs: inputs, dirty: [], commands: cb))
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

    private func checkerGraph(positionWired: Bool) throws -> NodeGraph {
        var g = NodeGraph.empty()
        let c = g.add(.checker, at: .zero)
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == c })
        g.nodes[i].params = ["count": .int(4)]
        if positionWired {
            let pos = g.add(.position, at: .zero, legacy:true)
            try g.connect(NodeLink(from: pos, fromSocket: "Vector", to: c, toSocket: "Coords"))
        }
        try g.connect(NodeLink(from: c, fromSocket: "Value", to: g.outputNode!.id, toSocket: "Roughness"))
        return g
    }

    func testPositionCheckerMatchesUVCheckerWhenPositionIsTexelGrid() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let size = 16
        let maps = try XCTUnwrap(ModelMaps(data: mapData(size: size)))
        let viaPosition = try roughness(checkerGraph(positionWired: true), size: size,
                                        inputs: NodeInputs(maps: maps))
        let viaUV = try roughness(checkerGraph(positionWired: false), size: size, inputs: NodeInputs())
        XCTAssertEqual(viaPosition.count, size * size * 4)
        XCTAssertEqual(viaPosition, viaUV)
        let reds = Set(stride(from: 0, to: viaUV.count, by: 4).map { viaUV[$0] })
        XCTAssertEqual(reds.count, 2)   // the pattern really alternates
    }
}
