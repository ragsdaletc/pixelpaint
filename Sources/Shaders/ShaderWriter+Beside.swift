import Foundation
import simd

/// The nodes that read the finished picture, or what's wired into them at other places than their own pixel. Only a
/// post process can do that: its pixels lie side by side, as those of a layer do. They match the kernels that run the
/// same nodes in a layer (AdjustKernels.metal), except that something wide is read at a limited number of places.
extension ShaderWriter {
    /// How many places a node reads, by itself and when another one like it comes before or after it. Both make even
    /// patterns (ShaderLibrary's BoxPlace), because they're Fibonacci numbers.
    private static let places = 55, fewerPlaces = 21

    func beside(_ n: GraphNode) -> [String: Term] {
        if n.kind.readsNeighbors && row(n.id) > 2 {
            problem(n, "\(Self.title(n)) is the third node in a row that reads its neighbors, which is too much work for every pixel of the screen. Two in a row is the most.")
            return [:]
        }
        switch n.kind {
        case .sceneRead: return scene(n)
        case .outline:
            return ["Value": bind(.float, "Outline", call("Outline", given(.uv).text, given(.textureSize).text,
                                                          read(n, "Width", .float), read(n, "Sensitivity", .float)))]
        case .dither:
            let pattern = DitherPattern.allCases.first { String(describing: $0) == option(n, "pattern") } ?? .checker
            return ["Value": bind(.float, "Dither", call("Dither", read(n, "Value", .float), "floor(\(given(.uv).text) * \(given(.textureSize).text))",
                                                         "\(pattern.rawValue)"))]
        case .transform: return ["Color": moved(n)]
        case .warp: return ["Color": warped(n)]
        default: break
        }
        // Without a wire, every place is the same.
        let color = n.kind != .growShrink && n.kind != .edgeDetect
        guard link(n, color ? "Color" : "Value") != nil else {
            if n.kind == .edgeDetect { return ["Value": Term(text: "0.0", kind: .float, isName: false)] }
            return color ? ["Color": bind(.float4, Self.title(n), read(n, "Color", .float4))]
                : ["Value": bind(.float, "Grown", read(n, "Value", .float))]
        }
        switch n.kind {
        case .blur: return ["Color": blurred(n)]
        case .directionalBlur: return ["Color": streaked(n)]
        case .growShrink: return ["Value": grown(n)]
        case .edgeDetect: return ["Value": edges(n)]
        default: return ["Color": blocks(n)]
        }
    }

    // MARK: The picture

    private func scene(_ n: GraphNode) -> [String: Term] {
        let at = flat(coords(n))
        var out: [String: Term] = [:]
        if isWanted(n, "Color") { out["Color"] = bind(.float4, "Picture", call("SceneColor", at)) }
        if isWanted(n, "Depth") { out["Depth"] = bind(.float, "Depth", call("SceneDepth", at)) }
        if isWanted(n, "Normal") { out["Normal"] = bind(.float3, "Facing", call("SceneNormal", at)) }
        return out
    }

    // MARK: One other place

    /// The name of a new place, kept on the picture or, past its edge, back at the other side.
    private func place(_ text: String, wraps: Bool = false) -> String {
        bind(.float2, "At", wraps ? "frac(\(text))" : call("Stay", text, given(.textureSize).text)).text
    }

    private func moved(_ n: GraphNode) -> Term {
        let from = link(n, "Coords") == nil ? given(.uv).text : flat(coords(n))
        let at = place(call("Moved", from, given(.textureSize).text, pair(n, "offset"), "radians(\(number(n, "rotation")))",
                            "float2(\(number(n, "scaleX")), \(number(n, "scaleY")))"), wraps: flag(n, "tile"))
        let color = reading(at: at) { read(n, "Color", .float4) }
        let sides = ["cropLeft", "cropRight", "cropTop", "cropBottom"]
        guard sides.contains(where: { isStarred(n, $0) || Self.number(n.value($0)) != 0 }) else { return bind(.float4, "Transform", color) }
        let crop = sides.map { number(n, $0) }.joined(separator: ", ")
        return bind(.float4, "Transform", "\(call("Uncropped", at, "float4(\(crop))")) ? \(color) : float4(0.0, 0.0, 0.0, 1.0)")
    }

    private func warped(_ n: GraphNode) -> Term {
        let shift: String, wraps = flag(n, "tile")
        if !graph.warpsByValue(n) {
            shift = "(\(readName(n, "Direction", .float3)).xy - 0.5) * 2.0 * \(number(n, "amount"))"
        } else if option(n, "push") == "slope" {
            shift = downhill(n, wraps: wraps)
        } else {
            let angle = "radians(\(number(n, "angle")))"
            let push = link(n, "Direction") == nil ? read(n, "Color", .float) : "(\(read(n, "Direction", .float)) - 0.5) * 2.0"
            shift = "float2(cos(\(angle)), sin(\(angle))) * (\(push) * \(number(n, "amount")))"
        }
        let at = place("\(given(.uv).text) + floor(\(shift) + 0.5) / \(given(.textureSize).text)", wraps: wraps)
        return bind(.float4, "Warp", reading(at: at) { read(n, "Color", .float4) })
    }

    /// The value, or without one the picture's brightness, is a height: where to read so that everything moves downhill.
    private func downhill(_ n: GraphNode, wraps: Bool) -> String {
        let here = given(.uv).text, size = given(.textureSize).text
        let side = bind(.float, "Side", "min(\(size).x, \(size).y)").text
        let reach = bind(.float, "Reach", "max(floor(\(side) / 128.0), 1.0)").text
        let socket = link(n, "Direction") == nil ? "Color" : "Direction"
        func height(_ away: String) -> String {
            reading(at: place("\(here) + \(away) / \(size)", wraps: wraps)) { bind(.float, "Height", read(n, socket, .float)).text }
        }
        let right = height("float2(\(reach), 0.0)"), left = height("float2(-1.0 * \(reach), 0.0)")
        let low = height("float2(0.0, \(reach))"), high = height("float2(0.0, -1.0 * \(reach))")
        let slope = bind(.float2, "Slope", "float2(\(right) - \(left), \(low) - \(high)) * (\(side) / (16.0 * \(reach)))").text
        return "\(slope) * (\(number(n, "amount")) / max(length(\(slope)), 1.0))"
    }

    // MARK: Many other places

    private func limit(_ n: GraphNode) -> String { "\(row(n.id) > 1 || isInLoop ? Self.fewerPlaces : Self.places)" }

    private func pixels(_ n: GraphNode, _ param: String) -> String {
        whole(Self.title(n) + " size", "int(floor(clamp(\(number(n, param)), 1.0, 64.0) + 0.5))")
    }

    /// The average of Color at `reads` places. What's see-through counts for less.
    private func average(_ n: GraphNode, _ reads: String, wraps: Bool = false, _ at: (String) -> String) -> Term {
        let sum = bind(.float4, Self.title(n), Self.zero(.float4))
        loop(reads) { i in
            let color = reading(at: place(at(i), wraps: wraps)) { readName(n, "Color", .float4) }
            add("\(sum.text) += float4(\(color).rgb * \(color).a, \(color).a);")
        }
        add("\(sum.text) = \(call("Averaged", sum.text, reads));")
        return sum
    }

    private func blurred(_ n: GraphNode) -> Term {
        let here = given(.uv).text, size = given(.textureSize).text, most = limit(n)
        let radius = pixels(n, "radius")
        let reads = whole("Reads", call("BoxReads", radius, most))
        return average(n, reads, wraps: flag(n, "tile")) { "\(here) + \(self.call("BoxPlace", $0, radius, most)) / \(size)" }
    }

    private func streaked(_ n: GraphNode) -> Term {
        let here = given(.uv).text, size = given(.textureSize).text
        let both = flag(n, "oneSided") ? "false" : "true"
        let radius = whole(Self.title(n) + " size", "clamp(\(count(n, "radius")), 0, 128)")
        let reads = whole("Reads", call("LineReads", radius, both, limit(n)))
        let angle = "radians(\(number(n, "angle")))"
        return average(n, reads, wraps: flag(n, "tile")) {
            "\(here) + \(self.call("LinePlace", $0, radius, both, reads, angle)) / \(size)"
        }
    }

    private func blocks(_ n: GraphNode) -> Term {
        let here = given(.uv).text, size = given(.textureSize).text
        let block = whole("Block", "max(\(count(n, "size")), 1)")
        guard option(n, "pick") == "average" else {
            let at = bind(.float2, "At", call("BlockMiddle", here, size, block)).text
            return bind(.float4, "Pixelate", reading(at: at) { read(n, "Color", .float4) })
        }
        let most = row(n.id) > 1 || isInLoop ? "4" : "8"
        let side = whole("Side", call("BlockReads", block, most))
        return average(n, "\(side) * \(side)") { self.call("BlockPlace", $0, here, size, block, most) }
    }

    private func grown(_ n: GraphNode) -> Term {
        let here = given(.uv).text, size = given(.textureSize).text, most = limit(n), wraps = flag(n, "tile")
        let radius = whole("Grow size", "clamp(\(count(n, "radius")), -64, 64)")
        // Shrinking what's light is growing what's dark.
        let way = bind(.float, "Way", "\(radius) < 0 ? -1.0 : 1.0").text
        let reads = whole("Reads", call("BoxReads", "abs(\(radius))", most))
        let best = bind(.float, "Grown", "-1000000.0")
        loop(reads) { i in
            let at = place("\(here) + \(call("DiskPlace", i, "abs(\(radius))", most)) / \(size)", wraps: wraps)
            let value = reading(at: at) { read(n, "Value", .float) }
            add("\(best.text) = max(\(best.text), \(way) * \(value));")
        }
        add("\(best.text) *= \(way);")
        return best
    }

    private func edges(_ n: GraphNode) -> Term {
        let here = given(.uv).text, size = given(.textureSize).text, most = limit(n)
        let width = pixels(n, "width")
        let reads = whole("Reads", call("BoxReads", width, most))
        let own = bind(.float, "Own", read(n, "Value", .float)).text
        let edge = bind(.float, "Edge", "0.0")
        loop(reads) { i in
            let step = bind(.float2, "Away", call("EdgePlace", i, width, most)).text
            let value = reading(at: place("\(here) + \(step) / \(size)", wraps: flag(n, "tile"))) { read(n, "Value", .float) }
            add("\(edge.text) = max(\(edge.text), \(call("Differs", own, value, step)));")
        }
        return edge
    }
}
