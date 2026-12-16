import XCTest
import simd
@testable import PixelPaint

final class NodeGraphTests: XCTestCase {
    private func link(_ a: UUID, _ s: String, _ b: UUID, _ t: String) -> NodeLink {
        NodeLink(from: a, fromSocket: s, to: b, toSocket: t)
    }

    func testEmptyGraphHasOneOutput() {
        XCTAssertEqual(NodeGraph.empty().nodes.map(\.kind), [.output])
    }

    func testConnectReplacesExistingInput() throws {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let a = g.add(.value, at: .zero), b = g.add(.value, at: .zero)
        try g.connect(link(a, "Value", out, "Roughness"))
        try g.connect(link(b, "Value", out, "Roughness"))
        XCTAssertEqual(g.links.count, 1)
        XCTAssertEqual(g.links[0].from, b)
    }

    func testConnectRejectsCycle() throws {
        var g = NodeGraph.empty()
        let m1 = g.add(.math, at: .zero), m2 = g.add(.math, at: .zero)
        try g.connect(link(m1, "Value", m2, "A"))
        XCTAssertThrowsError(try g.connect(link(m2, "Value", m1, "A")))
        XCTAssertThrowsError(try g.connect(link(m1, "Value", m1, "B")))
        XCTAssertEqual(g.links.count, 1)
    }

    func testUnknownSocketRejected() {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let a = g.add(.value, at: .zero)
        XCTAssertThrowsError(try g.connect(link(a, "Value", out, "Nope"))) { err in
            XCTAssertEqual(err as? NodeGraphError, .unknownSocket)
        }
        XCTAssertThrowsError(try g.connect(link(a, "Nope", out, "Color")))
    }

    private func noiseRampGraph() throws -> (NodeGraph, UUID, UUID, UUID, UUID) {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let noise = g.add(.noise, at: .zero), ramp = g.add(.colorRamp, at: .zero)
        let stray = g.add(.value, at: .zero)
        try g.connect(link(noise, "Value", ramp, "Value"))
        try g.connect(link(ramp, "Color", out, "Color"))
        return (g, noise, ramp, out, stray)
    }

    func testEvaluationOrderDependenciesFirstAndOnlyReachable() throws {
        let (g, noise, ramp, out, _) = try noiseRampGraph()
        XCTAssertEqual(g.evaluationOrder(), [noise, ramp, out])
    }

    func testRemoveNodeRemovesLinks() throws {
        var (g, _, ramp, out, _) = try noiseRampGraph()
        g.remove(ramp)
        XCTAssertTrue(g.links.allSatisfy { $0.from != ramp && $0.to != ramp })
        XCTAssertEqual(g.evaluationOrder(), [out])
    }

    func testGraphWithoutOutputEvaluatesEmpty() throws {
        var (g, _, _, out, _) = try noiseRampGraph()
        g.remove(out)
        XCTAssertTrue(g.evaluationOrder().isEmpty)
    }

    func testSecondOutputReturnsExisting() {
        var g = NodeGraph.empty()
        let existing = g.outputNode!.id
        XCTAssertEqual(g.add(.output, at: SIMD2<Float>(5, 5)), existing)
        XCTAssertEqual(g.nodes.count, 1)
    }

    func testConversions() {
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(0.5, 0, 0, 0), from: .value, to: .color),
                       SIMD4<Float>(0.5, 0.5, 0.5, 1))
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(1, 1, 1, 1), from: .color, to: .value).x, 1, accuracy: 1e-4)
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(0.3, 0.6, 0.9, 0), from: .vector, to: .value).x,
                       0.6, accuracy: 1e-4)
    }

    func testEveryKindHasSpecAndStableRawValue() {
        for k in NodeKind.allCases {
            XCTAssertEqual(k.spec.kind, k)
            XCTAssertEqual(NodeKind(rawValue: k.rawValue), k)
        }
        XCTAssertEqual(NodeKind.output.spec.inputs.map(\.name),
                       ["Color", "Roughness", "Metal", "Opacity", "Height", "Emissive", "AO", "Mask"])
        XCTAssertEqual(NodeKind.allCases.count, 43)
    }

    func testOptionParamDefaultsAreListed() {
        for k in NodeKind.allCases {
            for p in k.spec.params where !p.options.isEmpty {
                guard case .option(let name) = p.defaultValue else { return XCTFail("\(k) \(p.name)") }
                XCTAssertTrue(p.options.contains(name), "\(k) \(p.name)")
            }
        }
        XCTAssertEqual(NodeKind.math.spec.params[0].options.count, 12)
    }

    func testGraphCodableRoundTrip() throws {
        var (g, noise, ramp, _, _) = try noiseRampGraph()
        g.nodes[g.nodes.firstIndex { $0.id == noise }!].params["scale"] = .float(16)
        g.nodes[g.nodes.firstIndex { $0.id == noise }!].exposed = ["scale"]
        g.nodes[g.nodes.firstIndex { $0.id == ramp }!].params["ramp"] =
            .ramp([RampStop(position: 0.25, color: SIMD4<Float>(1, 0, 0, 1))])
        let pal = g.add(.snapToPalette, at: .zero)
        g.nodes[g.nodes.firstIndex { $0.id == pal }!].params["palette"] =
            .palette(PaletteCopy(name: "P", colors: [SIMD4<Float>(0, 1, 0, 1)]))
        g.images[UUID()] = Data([1, 2, 3])
        let data = try JSONEncoder().encode(g)
        let back = try JSONDecoder().decode(NodeGraph.self, from: data)
        XCTAssertEqual(back, g)
    }

    func testDownstream() throws {
        let (g, noise, ramp, out, stray) = try noiseRampGraph()
        XCTAssertEqual(g.downstream(of: noise), [noise, ramp, out])
        XCTAssertEqual(g.downstream(of: stray), [stray])
    }
}
