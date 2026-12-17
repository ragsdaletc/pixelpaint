import XCTest
import simd
@testable import PixelPaint

/// Swift mirrors of node kernel math (UV mapping).
final class NodeMathTests: XCTestCase {
    private func map(_ c: SIMD2<Float>, _ p: UVMapParams = UVMapParams(), aspect: Float = 1,
                     texel: Bool = false) -> (coords: SIMD2<Float>, inside: Bool) {
        NodeMath.uvMap(c, p, aspect: aspect, texel: texel)
    }

    func testUVMapIdentity() {
        let r = map(SIMD2<Float>(0.3, 0.7))
        XCTAssertEqual(r.coords.x, 0.3, accuracy: 1e-5)
        XCTAssertEqual(r.coords.y, 0.7, accuracy: 1e-5)
        XCTAssertTrue(r.inside)
    }

    func testUVMapScaleStretchesAboutCenter() {
        var p = UVMapParams()
        p.scale = SIMD2<Float>(1, 8)
        let r = map(SIMD2<Float>(0.5, 0.51), p)
        XCTAssertEqual(r.coords.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(r.coords.y, 0.58, accuracy: 1e-4)
    }

    func testUVMapCropLeft() {
        var p = UVMapParams()
        p.cropLeft = 0.25
        XCTAssertFalse(map(SIMD2<Float>(0.2, 0.5), p).inside)
        XCTAssertTrue(map(SIMD2<Float>(0.3, 0.5), p).inside)
    }

    func testUVMapPolarRepeat() {
        var p = UVMapParams()
        p.polar = true
        p.polarRepeat = 4
        let a = map(SIMD2<Float>(0.75, 0.5), p)
        XCTAssertEqual(a.coords.x, 0, accuracy: 1e-4)
        XCTAssertEqual(a.coords.y, 0.25, accuracy: 1e-5)
        let d = Float(0.25) * sqrtf(0.5)
        let b = map(SIMD2<Float>(0.5 + d, 0.5 + d), p)
        XCTAssertEqual(b.coords.x, 0.5, accuracy: 1e-4)
        XCTAssertEqual(b.coords.y, 0.25, accuracy: 1e-5)
    }

    func testUVMapPolarAspect() {
        var p = UVMapParams()
        p.polar = true
        let a = map(SIMD2<Float>(0.6, 0.5), p, aspect: 2)
        let b = map(SIMD2<Float>(0.5, 0.7), p, aspect: 2)
        XCTAssertEqual(a.coords.y, 0.2, accuracy: 1e-5)
        XCTAssertEqual(b.coords.y, 0.2, accuracy: 1e-5)
    }

    func testUVMapEdgeModes() {
        var p = UVMapParams()
        p.offset = SIMD2<Float>(0.25, 0)
        let expected: [(UVMapParams.Edge, Float)] = [(.wrap, 0.25), (.clamp, 1), (.mirror, 0.75), (.none, 1.25)]
        for (edge, x) in expected {
            p.edge = edge
            XCTAssertEqual(map(SIMD2<Float>(1, 0.5), p).coords.x, x, accuracy: 1e-5, "\(edge)")
        }
    }

    func testUVMapPolarWithTexelInputMatchesUV() {
        var p = UVMapParams()
        p.polar = true
        p.polarRepeat = 4
        let r = NodeMath.uvMap(SIMD2<Float>(48, 32), p, aspect: 1, texel: true, size: SIMD2<Float>(64, 64))
        XCTAssertEqual(r.coords.x, 0, accuracy: 1e-4)
        XCTAssertEqual(r.coords.y, 0.25, accuracy: 1e-5)
    }

    func testUVMapCropNormalisesTexelInput() {
        var p = UVMapParams()
        p.cropLeft = 0.25
        let size = SIMD2<Float>(64, 64)
        XCTAssertFalse(NodeMath.uvMap(SIMD2<Float>(12.8, 32), p, aspect: 1, texel: true, size: size).inside)
        XCTAssertTrue(NodeMath.uvMap(SIMD2<Float>(19.2, 32), p, aspect: 1, texel: true, size: size).inside)
    }

    func testUVMapMirrorHandlesNegative() {
        var p = UVMapParams()
        p.edge = .mirror
        XCTAssertEqual(map(SIMD2<Float>(-0.25, 0.5), p).coords.x, 0.25, accuracy: 1e-5)
    }

    func testUVMappingCatalog() {
        let spec = NodeKind.uvMapping.spec
        XCTAssertEqual(spec.category, .generators)
        XCTAssertEqual(spec.inputs.map(\.name), ["Coords"])
        XCTAssertEqual(spec.outputs.map(\.name), ["Coords", "Cropped"])
        XCTAssertEqual(spec.params.map(\.name), ["scale", "offset", "rotation", "edge", "cropLeft", "cropRight",
                                                 "cropTop", "cropBottom", "polar", "polarCenter", "polarRepeat"])
    }

    // MARK: - Math, Vector math, Value

    func testMathOpsIncludeNew() {
        for op in ["sin", "cos", "fraction", "lerp", "sign", "negate"] {
            XCTAssertTrue(NodeCatalog.mathOps.contains(op), op)
        }
        XCTAssertEqual(NodeCatalog.mathOps.count, 18)
    }

    func testVectorOpsList() {
        XCTAssertEqual(NodeCatalog.vectorOps, ["add", "subtract", "multiply", "divide", "dot", "cross", "length",
                                               "distance", "normalize", "scale", "rotate"])
        let spec = NodeKind.vectorMath.spec
        XCTAssertEqual(spec.inputs.map(\.name), ["A", "B", "Amount"])
        XCTAssertEqual(spec.inputs.map(\.type), [.vector, .vector, .value])
        XCTAssertEqual(spec.inputs[1].defaultValue, SIMD4<Float>(1, 1, 1, 0))
        XCTAssertEqual(spec.inputs[2].defaultValue.x, 1)
        XCTAssertEqual(spec.outputs.map(\.name), ["Vector", "Value"])
    }

    func testValueUnboundedAndInteger() {
        let spec = NodeKind.value.spec
        let value = spec.params.first { $0.name == "value" }
        XCTAssertNil(value?.range)
        XCTAssertEqual(value?.clamp, false)
        XCTAssertEqual(spec.params.first { $0.name == "integer" }?.defaultValue, .bool(false))

        func out(_ v: Float, integer: Bool) -> Float {
            let n = GraphNode(id: UUID(), kind: .value, position: .zero,
                              params: ["value": .float(v), "integer": .bool(integer)], exposed: [])
            return NodeMath.valueOutput(n)
        }
        XCTAssertEqual(out(-3.5, integer: false), -3.5)
        XCTAssertEqual(out(2.6, integer: true), 3)
        XCTAssertEqual(out(1000, integer: false), 1000)
        XCTAssertEqual(out(-2.6, integer: true), -3)
        // Integer reaches the kernel in i[0].x, the number in f[0].x.
        let p = NodeParams.pack(GraphNode(id: UUID(), kind: .value, position: .zero,
                                          params: ["value": .float(2.6), "integer": .bool(true)], exposed: []))
        XCTAssertEqual(p.f[0].x, 2.6)
        XCTAssertEqual(p.i[0].x, 1)
    }

    func testRotateIsTexelPassThrough() throws {
        for (op, expected) in [("rotate", true), ("scale", true), ("subtract", true), ("divide", true),
                               ("dot", false), ("cross", false), ("distance", false)] {
            var g = NodeGraph.empty()
            let pos = g.add(.position, at: .zero)
            let m = g.add(.vectorMath, at: .zero)
            let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == m })
            g.nodes[i].params = ["op": .option(op)]
            try g.connect(NodeLink(from: pos, fromSocket: "Vector", to: m, toSocket: "A"))
            let shape = g.add(.shape, at: .zero)
            try g.connect(NodeLink(from: m, fromSocket: "Vector", to: shape, toSocket: "Coords"))
            XCTAssertEqual(NodeEvaluator.coordsAreTexels(try XCTUnwrap(g.node(shape)), graph: g), expected, op)
        }
    }

    // MARK: - Splatter layouts

    func testSplatterGridCenters() {
        let c = NodeMath.splatterCenter(index: 5, layout: "grid", count: 8, columns: 4, rows: 2,
                                        radius: 0, center: .zero)
        XCTAssertEqual(c.x, 0.375, accuracy: 1e-5)
        XCTAssertEqual(c.y, 0.75, accuracy: 1e-5)
    }

    func testSplatterCircleCenters() {
        let c = NodeMath.splatterCenter(index: 1, layout: "circle", count: 4, columns: 1, rows: 1,
                                        radius: 0.25, center: SIMD2<Float>(0.5, 0.5))
        XCTAssertEqual(c.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(c.y, 0.75, accuracy: 1e-5)
    }

    func testSplatterRandomZeroJitterIsGrid() {
        let c = NodeMath.splatterCenter(index: 4, layout: "random", count: 9, columns: 1, rows: 1,
                                        radius: 0, center: .zero)
        XCTAssertEqual(c.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(c.y, 0.5, accuracy: 1e-5)
    }
}
