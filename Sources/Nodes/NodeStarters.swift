import Foundation
import simd

/// The built-in starter graphs. All ids are fixed so exposed keys stay stable.
enum NodeStarters {
    private struct Builder {
        var graph = NodeGraph(nodes: [], links: [], images: [:])
        let prefix: String

        func uuid(_ n: Int) -> UUID {
            let tail = String(format: "%012d", n)
            return UUID(uuidString: "\(prefix)-0000-0000-0000-\(tail)")!
        }

        @discardableResult
        mutating func add(_ n: Int, _ kind: NodeKind, _ x: Float, _ y: Float,
                          _ params: [String: NodeValue] = [:], exposed: [String] = []) -> UUID {
            let id = uuid(n)
            var keys = Set<String>()
            for name in exposed { keys.insert(id.uuidString + "/" + name) }
            graph.nodes.append(GraphNode(id: id, kind: kind, position: SIMD2<Float>(x, y),
                                         params: params, exposed: keys))
            if kind.requiresAnalysis { graph.nodes[graph.nodes.count-1].params["_surface"] = .bool(true) }
            return id
        }

        mutating func link(_ from: UUID, _ fromSocket: String, _ to: UUID, _ toSocket: String) {
            graph.links.append(NodeLink(from: from, fromSocket: fromSocket, to: to, toSocket: toSocket))
        }
    }

    private static func ramp(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> NodeValue {
        .ramp([RampStop(position: 0, color: a), RampStop(position: 1, color: b)])
    }

    private static func preset(_ id: String, _ name: String, _ graph: NodeGraph) -> NodePreset {
        NodePreset(id: UUID(uuidString: id)!, name: name, graph: graph, builtIn: true)
    }

    private static let steel = SIMD4<Float>(0.70, 0.72, 0.75, 1)
    private static let brown = SIMD4<Float>(0.20, 0.13, 0.08, 1)

    private static func edgeWear() -> NodePreset {
        var b = Builder(prefix: "A0000001")
        let out = b.add(1, .output, 900, 0)
        let curv = b.add(2, .curvature, 0, 0)
        let levels = b.add(3, .levels, 180, 0, ["inLow": .float(0.55), "inHigh": .float(0.7)])
        let pos = b.add(4, .position, 0, 160)
        let noise = b.add(5, .noise, 180, 160, ["scale": .float(6)], exposed: ["scale"])
        let mul = b.add(6, .math, 380, 60, ["op": .option("multiply")])
        let thr = b.add(7, .threshold, 560, 60, ["threshold": .float(0.3)], exposed: ["threshold"])
        let col = b.add(8, .color, 560, 200, ["color": .color(steel)], exposed: ["color"])
        let rough = b.add(9, .value, 560, 320, ["value": .float(0.35)])
        b.link(curv, "Value", levels, "Color")
        b.link(pos, "Vector", noise, "Coords")
        b.link(levels, "Color", mul, "A")
        b.link(noise, "Value", mul, "B")
        b.link(mul, "Value", thr, "Value")
        b.link(thr, "Value", out, "Mask")
        b.link(col, "Color", out, "Color")
        b.link(rough, "Value", out, "Roughness")
        return preset("B0000001-0000-0000-0000-000000000001", "Edge wear", b.graph)
    }

    private static func creviceDirt() -> NodePreset {
        var b = Builder(prefix: "A0000002")
        let out = b.add(1, .output, 900, 0)
        let curv = b.add(2, .curvature, 0, 0)
        let inv = b.add(3, .invert, 160, 0)
        let levels = b.add(4, .levels, 320, 0, ["inLow": .float(0.55), "inHigh": .float(0.75)],
                           exposed: ["inLow"])
        let ao = b.add(5, .ambientOcclusion, 0, 160)
        let aoInv = b.add(6, .invert, 160, 160)
        let mul = b.add(7, .math, 500, 60, ["op": .option("multiply")])
        let col = b.add(8, .color, 500, 220, ["color": .color(brown)], exposed: ["color"])
        let rough = b.add(9, .value, 500, 340, ["value": .float(0.9)])
        b.link(curv, "Value", inv, "Color")
        b.link(inv, "Color", levels, "Color")
        b.link(ao, "Value", aoInv, "Color")
        b.link(levels, "Color", mul, "A")
        b.link(aoInv, "Color", mul, "B")
        b.link(mul, "Value", out, "Mask")
        b.link(col, "Color", out, "Color")
        b.link(rough, "Value", out, "Roughness")
        return preset("B0000002-0000-0000-0000-000000000001", "Crevice dirt", b.graph)
    }

    private static func moss() -> NodePreset {
        var b = Builder(prefix: "A0000003")
        let out = b.add(1, .output, 1000, 0)
        let normal = b.add(2, .normal, 0, 0)
        b.graph.splitPin(normal, "Vector", isInput: false)
        let map = b.add(4, .mapRange, 320, 0, ["fromMin": .float(0.5), "fromMax": .float(0.9),
                                               "toMin": .float(0), "toMax": .float(1)])
        let pos = b.add(5, .position, 0, 180)
        let noise = b.add(6, .noise, 160, 180, ["scale": .float(10)], exposed: ["scale"])
        let mul = b.add(7, .math, 500, 60, ["op": .option("multiply")])
        let thr = b.add(8, .threshold, 680, 60, ["threshold": .float(0.4)], exposed: ["threshold"])
        let rampNode = b.add(9, .colorRamp, 500, 220,
                             ["ramp": ramp(SIMD4<Float>(0.18, 0.32, 0.12, 1), SIMD4<Float>(0.35, 0.50, 0.18, 1))],
                             exposed: ["ramp"])
        let rough = b.add(10, .value, 680, 340, ["value": .float(0.95)])
        b.link(normal, "Vector.y", map, "Value")
        b.link(pos, "Vector", noise, "Coords")
        b.link(map, "Value", mul, "A")
        b.link(noise, "Value", mul, "B")
        b.link(mul, "Value", thr, "Value")
        b.link(thr, "Value", out, "Mask")
        b.link(noise, "Value", rampNode, "Value")
        b.link(rampNode, "Color", out, "Color")
        b.link(rough, "Value", out, "Roughness")
        return preset("B0000003-0000-0000-0000-000000000001", "Moss on top faces", b.graph)
    }

    private static func islandColor() -> NodePreset {
        var b = Builder(prefix: "A0000004")
        let out = b.add(1, .output, 500, 0)
        let island = b.add(2, .islandID, 0, 0)
        let rampNode = b.add(3, .colorRamp, 220, 0,
                             ["ramp": ramp(SIMD4<Float>(0.55, 0.42, 0.28, 1), SIMD4<Float>(0.68, 0.53, 0.36, 1))],
                             exposed: ["ramp"])
        b.link(island, "Value", rampNode, "Value")
        b.link(rampNode, "Color", out, "Color")
        return preset("B0000004-0000-0000-0000-000000000001", "Per-island color variation", b.graph)
    }

    private static func pixelNoise() -> NodePreset {
        var b = Builder(prefix: "A0000005")
        let out = b.add(1, .output, 600, 0)
        let white = b.add(2, .noise, 0, 0, ["type": .option("white")])
        let post = b.add(3, .posterize, 200, 0, ["steps": .int(4)], exposed: ["steps"])
        let rampNode = b.add(4, .colorRamp, 400, 0, [:], exposed: ["ramp"])
        b.link(white, "Value", post, "Color")
        b.link(post, "Color", rampNode, "Value")
        b.link(rampNode, "Color", out, "Color")
        return preset("B0000005-0000-0000-0000-000000000001", "Pixel noise", b.graph)
    }

    private static func woodGrain() -> NodePreset {
        var b = Builder(prefix: "A0000006")
        let out = b.add(1, .output, 800, 0)
        let map = b.add(2, .uvMapping, 0, 0, ["scale": .vector(SIMD3<Float>(1, 12, 0))], exposed: ["scale"])
        let noise = b.add(3, .noise, 200, 0, ["type": .option("perlin"), "octaves": .int(4)], exposed: ["seed"])
        let rampNode = b.add(4, .colorRamp, 420, 0,
                             ["ramp": ramp(SIMD4<Float>(0.30, 0.18, 0.09, 1), SIMD4<Float>(0.55, 0.36, 0.18, 1))])
        let rough = b.add(5, .value, 420, 200, ["value": .float(0.7)])
        b.link(map, "Coords", noise, "Coords")
        b.link(noise, "Value", rampNode, "Value")
        b.link(rampNode, "Color", out, "Color")
        b.link(rough, "Value", out, "Roughness")
        return preset("B0000006-0000-0000-0000-000000000001", "Wood grain", b.graph)
    }

    private static func tileGrid() -> NodePreset {
        var b = Builder(prefix: "A0000007")
        let out = b.add(1, .output, 700, 0)
        let splat = b.add(2, .splatter, 0, 0,
                          ["layout": .option("grid"), "columns": .int(8), "rows": .int(8),
                           "positionJitter": .float(0), "scaleJitter": .float(0),
                           "rotationJitter": .float(0), "valueJitter": .float(0),
                           "shape": .option("square"), "scale": .float(0.1)],
                          exposed: ["columns", "rows"])
        let thr = b.add(3, .threshold, 280, 0)
        let col = b.add(4, .color, 280, 200, ["color": .color(SIMD4<Float>(0.62, 0.60, 0.56, 1))])
        b.link(splat, "Value", thr, "Value")
        b.link(thr, "Value", out, "Mask")
        b.link(col, "Color", out, "Color")
        return preset("B0000007-0000-0000-0000-000000000001", "Tile grid", b.graph)
    }

    private static func radialOrnament() -> NodePreset {
        var b = Builder(prefix: "A0000008")
        let out = b.add(1, .output, 560, 0)
        // Polar distance is the map's y; the offset moves the blobs' centre ring (shape centre y 0.5)
        // from distance 0.5 in to 0.28, so the band spans about 0.2-0.36 from the centre.
        let map = b.add(2, .uvMapping, 0, 0,
                        ["polar": .bool(true), "polarRepeat": .int(8),
                         "offset": .vector(SIMD3<Float>(0, 0.22, 0))],
                        exposed: ["polarRepeat"])
        let shape = b.add(3, .shape, 280, 0,
                          ["shape": .option("circle"), "width": .float(0.3), "height": .float(0.15)])
        b.link(map, "Coords", shape, "Coords")
        b.link(shape, "Value", out, "Color")
        return preset("B0000008-0000-0000-0000-000000000001", "Radial ornament", b.graph)
    }

    static let all: [NodePreset] = [edgeWear(), creviceDirt(), moss(), islandColor(), pixelNoise(),
                                    woodGrain(), tileGrid(), radialOrnament()]
}
