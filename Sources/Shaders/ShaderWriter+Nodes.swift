import Foundation
import simd

/// What each kind of node becomes. The numbers match the kernels that run the same nodes in a layer.
extension ShaderWriter {
    /// Terms for the node's outputs.
    func write(_ n: GraphNode) -> [String: Term] {
        if let why = n.unusable(in: use) {
            problem(n, why)
            return [:]
        }
        switch n.kind {
        // Inputs
        case .uv: return ["Vector": given(.uv)]
        case .position: return ["Vector": given(option(n, "space") == "World" ? .worldPosition : .position)]
        case .normal: return ["Vector": given(.objectNormal)]
        case .value: return ["Value": constant(n)]
        case .color:
            var c = SIMD4<Float>(0, 0, 0, 1)
            if case .color(let picked) = n.value("color") { c = picked }
            let mark = value(n, "color", screenToGraph(c), .float4)
            return ["Color": isStarred(n, "color") ? Term(text: mark, kind: .float4) : bind(.float4, "Color", mark)]
        case .image: return image(n)
        // Math
        case .math: return ["Value": math(n)]
        case .vectorMath: return vectorMath(n)
        case .colorLerp: return mix(n)
        case .mapRange:
            return ["Value": bind(.float, "Range", call("MapRange", read(n, "Value", .float), number(n, "fromMin"),
                                                         number(n, "fromMax"), number(n, "toMin"), number(n, "toMax")))]
        case .clamp:
            return ["Value": bind(.float, "Clamped", "min(max(\(read(n, "Value", .float)), \(number(n, "min"))), \(number(n, "max")))")]
        case .splitColor:
            let c = readName(n, "Color", .float4)
            return ["R": part(c, "r"), "G": part(c, "g"), "B": part(c, "b"), "A": part(c, "a")]
        case .splitVector:
            let v = readName(n, "Vector", .float3)
            return ["X": part(v, "x"), "Y": part(v, "y"), "Z": part(v, "z")]
        case .combineColor:
            let parts = ["R", "G", "B", "A"].map { read(n, $0, .float) }.joined(separator: ", ")
            return ["Color": bind(.float4, "Combined", "float4(\(parts))")]
        case .combineVector:
            let parts = ["X", "Y", "Z"].map { read(n, $0, .float) }.joined(separator: ", ")
            return ["Vector": bind(.float3, "Combined", "float3(\(parts))")]
        case .switcher:
            let chosen = option(n, "choice")
            return ["Color": bind(.float4, "Switch", read(n, chosen.isEmpty ? "A" : chosen, .float4))]
        // Adjust
        case .blend: return ["Color": blend(n)]
        case .levels:
            return ["Color": bind(.float4, "Levels", call("Levels", read(n, "Color", .float4), number(n, "inLow"), number(n, "inHigh"),
                                                          number(n, "gamma"), number(n, "outLow"), number(n, "outHigh")))]
        case .colorRamp: return ["Color": ramp(n)]
        case .invert:
            let c = readName(n, "Color", .float4)
            return ["Color": bind(.float4, "Invert", "float4(1.0 - \(c).rgb, \(c).a)")]
        case .hsvAdjust:
            return ["Color": bind(.float4, "HSV", call("AdjustHSV", read(n, "Color", .float4), number(n, "hue"),
                                                       number(n, "saturation"), number(n, "value")))]
        case .threshold:
            return ["Value": bind(.float, "Threshold", "\(read(n, "Value", .float)) >= \(number(n, "threshold")) ? 1.0 : 0.0")]
        case .posterize:
            return ["Color": bind(.float4, "Posterize", call("Posterize", read(n, "Color", .float4), count(n, "steps")))]
        case .snapToPalette: return ["Color": snap(n)]
        case .uvMapping: return ["Coords": mapping(n)]
        // Patterns
        case .noise: return ["Value": noise(n)]
        case .gradient: return ["Value": gradient(n)]
        case .shape: return ["Value": shape(n)]
        case .bricks:
            return cells(n, "Bricks", call("Bricks", flat(coords(n)), count(n, "columns"), count(n, "rows"), number(n, "mortar"),
                                           number(n, "offset"), number(n, "sizeJitter"),
                                           hasFreeCoords(n) ? "false" : "true", seed(n)))
        case .hexTiles:
            return cells(n, "Tiles", call("HexTiles", flat(coords(n)), count(n, "columns"), count(n, "pairs"), number(n, "gap"),
                                          number(n, "bevel"), seed(n)))
        case .checker:
            return ["Value": bind(.float, "Checker", call("Checker", flat(coords(n)), count(n, "countX"), count(n, "countY")))]
        case .stripes:
            let at = flat(coords(n)), times = count(n, "count"), angle = "radians(\(number(n, "angle")))"
            switch option(n, "type") {
            case "sine": return ["Value": bind(.float, "Stripes", call("SineStripes", at, times, angle))]
            case "zigzag": return ["Value": bind(.float, "Stripes", call("ZigzagStripes", at, times, angle))]
            default: return ["Value": bind(.float, "Stripes", call("Stripes", at, times, angle, number(n, "width")))]
            }
        case .splatter: return ["Value": splatter(n)]
        // Shader
        case .shaderLayers:
            return Dictionary(uniqueKeysWithValues: NodeCatalog.layerPins.filter { isWanted(n, $0) }.map { ($0, layer($0)) })
        case .fresnel: return ["Value": fresnel(n)]
        case .textureRead: return texture(n)
        case .surfaceDirection: return ["Vector": given(.surfaceDirection)]
        case .cameraDirection: return ["Vector": given(.cameraDirection)]
        case .cameraDistance: return ["Value": given(.cameraDistance)]
        case .shaderTime: return ["Seconds": bind(.float, "Seconds", "\(given(.time).text) * \(read(n, "Speed", .float))")]
        case .pan:
            let c = coords(n)
            let by = "float2(\(number(n, "speedU")), \(number(n, "speedV"))) * \(clock(n))"
            if c.kind == .float2 { return ["Coords": bind(.float2, "Panned", "\(c.text) + \(by)")] }
            return ["Coords": bind(.float3, "Panned", "\(c.text) + float3(\(by), 0.0)")]
        case .spin:
            let c = coords(n)
            let middle = pair(n, "center")
            let turned = call("Turn", "\(flat(c)) - \(middle)", "radians(\(number(n, "speed"))) * \(clock(n))") + " + " + middle
            if c.kind == .float2 { return ["Coords": bind(.float2, "Spun", turned)] }
            return ["Coords": bind(.float3, "Spun", "float3(\(turned), \(c.text).z)")]
        case .positionOffset:
            let along = option(n, "along") == "A direction" ? vector(n, "direction") : given(.objectNormal).text
            return ["Offset": bind(.float3, "Offset", "\(along) * \(read(n, "Amount", .float))")]
        case .hlsl: return typedCode(n)
        // Post process
        case .sceneRead, .outline, .blur, .directionalBlur, .growShrink, .edgeDetect, .pixelate, .transform, .warp, .dither:
            return beside(n)
        default: return [:]
        }
    }

    private func part(_ name: String, _ component: String) -> Term { Term(text: name + "." + component, kind: .float) }

    private func clock(_ n: GraphNode) -> String {
        link(n, "Time") == nil ? given(.time).text : read(n, "Time", .float)
    }

    /// Two results in one: the pattern, and a random number for each of its cells.
    private func cells(_ n: GraphNode, _ label: String, _ text: String) -> [String: Term] {
        let name = bind(.float2, label, text).text
        return ["Value": part(name, "x"), "Cell": part(name, "y")]
    }

    private func constant(_ n: GraphNode) -> Term {
        let whole = flag(n, "integer")
        if isStarred(n, "value") {
            let mark = number(n, "value")
            return whole ? bind(.float, "Value", "floor(\(mark) + 0.5)") : Term(text: mark, kind: .float)
        }
        return bind(.float, "Value", value(n, "value", SIMD4(NodeMath.valueOutput(n), 0, 0, 0), .float))
    }

    // MARK: Math

    private func math(_ n: GraphNode) -> Term {
        let op = option(n, "op")
        let a = read(n, "A", .float)
        func b() -> String { read(n, "B", .float) }
        let text: String
        switch op {
        case "add": text = "\(a) + \(b())"
        case "subtract": text = "\(a) - \(b())"
        case "multiply": text = "\(a) * \(b())"
        case "divide": text = call("Divide", a, b())
        case "min": text = "min(\(a), \(b()))"
        case "max": text = "max(\(a), \(b()))"
        case "power": text = "pow(max(\(a), 0.0), \(b()))"
        case "abs": text = "abs(\(a))"
        case "floor": text = "floor(\(a))"
        case "modulo": text = call("Modulo", a, b())
        case "step": text = "\(a) >= \(b()) ? 1.0 : 0.0"
        case "smoothstep": text = call("SmoothTo", a, b())
        case "sin": text = "sin(\(a))"
        case "cos": text = "cos(\(a))"
        case "fraction": text = "frac(\(a))"
        case "lerp": text = "lerp(\(a), \(b()), \(read(n, "Factor", .float)))"
        case "sign": text = "float(sign(\(a)))"
        case "negate": text = "-1.0 * \(a)"
        case "clamp": text = "saturate(\(a))"
        default: text = a
        }
        let labels = ["add": "Sum", "subtract": "Difference", "multiply": "Product", "divide": "Quotient", "min": "Smaller",
                      "max": "Larger", "power": "Power", "abs": "Absolute", "floor": "Floored", "modulo": "Remainder",
                      "step": "Stepped", "smoothstep": "Smoothed", "sin": "Sine", "cos": "Cosine", "fraction": "Fraction",
                      "lerp": "Lerped", "sign": "Sign", "negate": "Negated", "clamp": "Clamped"]
        return bind(.float, labels[op] ?? "Number", text)
    }

    private func vectorMath(_ n: GraphNode) -> [String: Term] {
        let op = option(n, "op")
        let a = readName(n, "A", .float3)
        func b() -> String { read(n, "B", .float3) }
        func amount() -> String { read(n, "Amount", .float) }
        // These three give a number, and a vector with that number three times.
        let numbers = ["dot": ("Dot", "dot"), "length": ("Length", "length"), "distance": ("Distance", "distance")]
        if let (label, function) = numbers[op] {
            let s = bind(.float, label, op == "length" ? "length(\(a))" : "\(function)(\(a), \(b()))")
            return ["Value": s, "Vector": isWanted(n, "Vector") ? bind(.float3, label, convert(s, to: .float3)) : s]
        }
        let text: String
        switch op {
        case "add": text = "\(a) + \(b())"
        case "subtract": text = "\(a) - \(b())"
        case "multiply": text = "\(a) * \(b())"
        case "divide": text = call("DivideEach", a, b())
        case "cross": text = "cross(\(a), \(b()))"
        case "normalize": text = call("Normalized", a)
        case "scale": text = "\(a) * \(amount())"
        case "rotate": text = "float3(\(call("Turn", a + ".xy", "radians(\(amount()))")), \(a).z)"
        default: text = a
        }
        let v = bind(.float3, "Vector", text)
        return ["Vector": v, "Value": isWanted(n, "Value") ? bind(.float, "Length", "length(\(v.text))") : v]
    }

    private func mix(_ n: GraphNode) -> [String: Term] {
        let kind: Kind = n.mixType == .value ? .float : n.mixType == .vector ? .float3 : .float4
        let factor = read(n, "Factor", .float)
        return ["Color": bind(kind, "Mix", "lerp(\(read(n, "A", kind)), \(read(n, "B", kind)), "
                              + (flag(n, "clampFactor") ? "saturate(\(factor))" : factor) + ")")]
    }

    // MARK: Adjust

    private func blend(_ n: GraphNode) -> Term {
        let a = readName(n, "A", .float4), b = readName(n, "B", .float4)
        let opacity = number(n, "factor")
        let amount = link(n, "Factor") == nil ? opacity : "\(opacity) * \(read(n, "Factor", .float))"
        let mode = BlendMode.allCases.first { String(describing: $0) == option(n, "mode") } ?? .normal
        let mixed = ShaderLibrary.blend(mode).map { call($0, "saturate(\(a).rgb)", "saturate(\(b).rgb)") } ?? b + ".rgb"
        return bind(.float4, "Blend", call("Over", a, b, mixed, amount))
    }

    private func ramp(_ n: GraphNode) -> Term {
        guard case .ramp(let list) = n.value("ramp"), !list.isEmpty else {
            return bind(.float4, "Ramp", read(n, "Value", .float4))
        }
        let stops = NodeParams.rampData(list)
        let v = readName(n, "Value", .float)
        func color(_ k: Int) -> String { value(n, "stop\(k)", screenToGraph(stops[2 * k]), .float4) }
        func position(_ k: Int) -> String { value(n, "at\(k)", SIMD4(stops[2 * k + 1].x, 0, 0, 0), .float) }
        let ramp = bind(.float4, "Ramp", color(0))
        for k in 1..<max(stops.count / 2, 1) {
            add("\(ramp.text) = lerp(\(ramp.text), \(color(k)), \(call("RampStep", v, position(k - 1), position(k))));")
        }
        return ramp
    }

    private func snap(_ n: GraphNode) -> Term {
        let c = readName(n, "Color", .float4)
        var colors = palette
        if case .palette(let copy?) = n.value("palette") { colors = copy.colors }
        guard !colors.isEmpty else { return Term(text: c, kind: .float4) }
        // Colors are compared as they look on screen, so the result has the palette's own colors.
        let seen = linear ? call("ToScreen", c + ".rgb") : c + ".rgb"
        let from = bind(.float3, "Seen", seen).text
        let best = bind(.float4, "Nearest", "float4(0.0, 0.0, 0.0, 1000000.0)").text
        for (k, color) in colors.enumerated() {
            add("\(best) = \(call("Nearer", best, value(n, "color\(k)", color, .float3), from));")
        }
        let result = linear ? call("ToLinear", best + ".rgb") : best + ".rgb"
        return bind(.float4, "Snapped", "float4(\(result), \(c).a)")
    }

    private func mapping(_ n: GraphNode) -> Term {
        let c = flat(coords(n))
        var at = c
        if flag(n, "polar") {
            let size = given(.textureSize).text
            at = bind(.float2, "Polar", call("Polar", c, pair(n, "polarCenter"), "\(size).x / \(size).y", count(n, "polarRepeat"))).text
        }
        let moved = call("Turn", at + " - 0.5", "radians(\(number(n, "rotation")))") + " * \(pair(n, "scale")) + 0.5 + \(pair(n, "offset"))"
        let mapped = bind(.float2, "Mapped", moved)
        switch option(n, "edge") {
        case "repeat": return bind(.float2, "Mapped", "frac(\(mapped.text))")
        case "clamp": return bind(.float2, "Mapped", "saturate(\(mapped.text))")
        case "mirror": return bind(.float2, "Mapped", call("MirrorTile", mapped.text))
        default: return mapped
        }
    }

    // MARK: Patterns

    /// Coordinates that aren't laid over a texture, so there's no edge for a pattern to meet at (NodeEvaluator.coordsAreTexels).
    private func hasFreeCoords(_ n: GraphNode) -> Bool {
        link(n, "Coords") != nil && NodeEvaluator.coordsAreTexels(n, graph: graph, texelNodes: NodeEvaluator.texelNodes(in: graph))
    }

    private func noise(_ n: GraphNode) -> Term {
        let type = option(n, "type")
        if type == "white" {
            // One random number for each pixel of the texture.
            let cell = "int3(int2(floor(\(given(.uv).text) * \(given(.textureSize).text))), 0)"
            return bind(.float, "Noise", call("Random", cell, seed(n)) + ".x")
        }
        let from = "\(deep(coords(n))) + \(vector(n, "offset"))", scale = number(n, "scale")
        let names = ["perlin": "Perlin", "simplex": "Simplex", "value": "Value", "ridged": "Ridged", "billow": "Billow"]
        let function = (names[type] ?? "Perlin") + "Octaves"
        if flag(n, "tile"), !hasFreeCoords(n) {
            if type == "cells" {
                let show = NodeCatalog.cellOutputs.firstIndex(of: option(n, "cellOutput")) ?? 0
                return bind(.float, "Noise", call("TiledCells", from, scale, number(n, "jitter"), "\(show)", seed(n)))
            }
            return bind(.float, "Noise", call("Tiled" + function, from, scale, count(n, "octaves"),
                                              number(n, "roughness"), number(n, "lacunarity"), seed(n)))
        }
        let at = "(\(from)) * \(scale)"
        if type == "cells" {
            let q = bind(.float3, "NoiseCoords", at).text
            add("\(q).z = 0.5;")
            let show = NodeCatalog.cellOutputs.firstIndex(of: option(n, "cellOutput")) ?? 0
            return bind(.float, "Noise", call("Cells", q, number(n, "jitter"), "\(show)", seed(n)))
        }
        return bind(.float, "Noise", call(function, at + " + float3(0.0, 0.0, 0.5)", count(n, "octaves"),
                                          number(n, "roughness"), number(n, "lacunarity"), seed(n)))
    }

    private func gradient(_ n: GraphNode) -> Term {
        let c = flat(coords(n))
        let type = option(n, "type")
        let t: String
        if type == "linear" || type.isEmpty {
            let a = "radians(\(number(n, "angle")))"
            t = "dot(\(c) - 0.5, float2(cos(\(a)), sin(\(a)))) + 0.5"
        } else {
            let d = bind(.float2, "FromCenter", "\(c) - \(pair(n, "center"))").text
            switch type {
            case "radial": t = "2.0 * length(\(d))"
            case "angular": t = "atan2(\(d).y, \(d).x) / 6.2831853 + 0.5"
            case "diamond": t = "2.0 * (abs(\(d).x) + abs(\(d).y))"
            default: t = "2.0 * max(abs(\(d).x), abs(\(d).y))"
            }
        }
        return bind(.float, "Gradient", call("Repeats", t, count(n, "repeat"), flag(n, "mirror") ? "true" : "false"))
    }

    /// The function for the chosen shape and its own three settings, as NodeParams.packShapes hands them out.
    private func shapeSettings(_ n: GraphNode) -> (function: String, settings: String) {
        let name = option(n, "shape")
        let own: [String: (String?, String?, String?)] = [
            "square": ("corner", "bevel", nil), "disc": ("softness", nil, nil), "capsule": ("softness", nil, nil),
            "dome": ("roundness", nil, nil), "bell": ("fullness", nil, nil), "halfBell": ("fullness", nil, nil),
            "ridgedBell": ("fullness", nil, "ridges"), "cone": ("sharpness", "flatTop", nil), "pyramid": (nil, "flatTop", nil),
            "gradation": ("midpoint", nil, nil), "waves": (nil, nil, "waves"), "crescent": ("crescent", nil, nil),
            "ring": ("hole", nil, nil), "polygon": ("corner", nil, "sides"), "star": ("corner", nil, "sides")
        ]
        let known = own[name] == nil ? "square" : name
        let (a, b, c) = own[known] ?? (nil, nil, nil)
        return (ShaderLibrary.shape(known), [a.map { number(n, $0) } ?? "0.0", b.map { number(n, $0) } ?? "0.0",
                                             c.map { count(n, $0) } ?? "0"].joined(separator: ", "))
    }

    private func shape(_ n: GraphNode) -> Term {
        let q = bind(.float2, "ShapeCoords", call("Turn", call("Tile", flat(coords(n)), count(n, "tiling")) + " - 0.5",
                                                  "-1.0 * radians(\(number(n, "rotation")))")).text
        let (function, settings) = shapeSettings(n)
        let outline = flag(n, "outline") ? "max(\(number(n, "thickness")), 0.0001)" : "0.0"
        return bind(.float, "Shape", call(function, q, "float2(\(number(n, "width")), \(number(n, "height")))", settings, outline))
    }

    private func splatter(_ n: GraphNode) -> Term {
        if link(n, "Pattern") != nil {
            problem(n, "A wire into Splatter's Pattern needs a finished picture, so it only works in a layer. Pick one of its shapes here.")
        }
        let c = flat(coords(n))
        let (function, settings) = shapeSettings(n)
        let layout = option(n, "layout")
        let size = "float2(\(number(n, "sizeX")), \(number(n, "sizeY"))) * \(number(n, "scale"))"
        let sizeRandom = "float2(\(number(n, "sizeRandomX")), \(number(n, "sizeRandomY")))"
        let random = "float3(\(number(n, "scaleRandom")), \(number(n, "rotationRandom")), \(number(n, "valueRandom")))"
        let turn = "radians(\(number(n, "rotation")))"
        let spread = number(n, "positionRandom")
        if layout == "circle" {
            return bind(.float, "Splatter", call(function + "Circle", c, count(n, "count"), pair(n, "center"), number(n, "radius"),
                                                 flag(n, "alignToCircle") ? "true" : "false", spread, turn, size, sizeRandom,
                                                 random, settings, seed(n)))
        }
        if layout == "random" {
            let total = count(n, "count")
            let side = ShaderText.identifier("Splatter side")
            let grid = bind(.float, side, "ceil(sqrt(float(\(total))))").text
            // Spread by a cell more, so it never lines up as a grid.
            return bind(.float, "Splatter", call(function + "Grid", c, "int2(int(\(grid)), int(\(grid)))", total, "0.0", "0",
                                                 "min(\(spread) + 1.0, 10.0)", turn, size, sizeRandom, random, settings, seed(n)))
        }
        let kind = NodeCatalog.offsetTypes.firstIndex(of: option(n, "offsetType")) ?? 0
        return bind(.float, "Splatter", call(function + "Grid", c, "int2(\(count(n, "columns")), \(count(n, "rows")))", "0",
                                             number(n, "offset"), "\(kind)", spread, turn, size, sizeRandom, random, settings, seed(n)))
    }

    // MARK: Pictures

    private func wrapped(_ uv: String, _ wrap: String, _ map: String) -> (uv: String, inside: String?) {
        switch wrap {
        case "Mirror": return (call("Inset", map, call("MirrorTile", uv)), nil)
        case "Clamp": return (call("Inset", map, uv), nil)
        case "Clip": return (call("Inset", map, uv), call("Inside", uv))
        default: return (uv, nil)
        }
    }

    private func image(_ n: GraphNode) -> [String: Term] {
        // What's wired in takes the picture's place.
        let drawn = link(n, "Color") != nil
        var map = ""
        if !drawn {
            var source = ShaderCode.Picture.Source.none
            if case .image(let id?) = n.value("image") { source = .image(id) }
            map = picture(source, data: false, label: "Image")
        }
        let wrap = option(n, "wrap")
        let tiling = "float2(\(number(n, "tileU")), \(number(n, "tileV")))"
        let offset = "float2(\(number(n, "offsetU")), \(number(n, "offsetV")))"
        let angle = "radians(\(number(n, "angle")))"
        func read(_ plane: String) -> String {
            let uv = bind(.float2, "ImageCoords", call("Place", plane, tiling, offset, angle)).text
            if drawn { return projected(n, at: uv, wrap) }
            let (at, inside) = wrapped(uv, wrap, map)
            return sample(map, at) + (inside.map { " * " + $0 } ?? "")
        }
        let projection = TextureMapping.Projection(rawValue: option(n, "projection")) ?? .uv
        if use == .post && projection != .uv {
            problem(n, "This picture is projected onto the model, and the post process works on the finished picture. Set its projection to UV.")
        }
        let result: Term
        if projection == .uv {
            result = bind(.float4, "Image", read(flat(coords(n)) + " - 0.5"))
        } else {
            let mapping = TextureMapping(n)
            let turn = value(n, "_turn", mapping.rotation.inverse.vector, .float4)
            // From the axes the handles show, where Z is up, to the ones pictures are laid out in.
            let p = given(.modelPoint).text, d = given(.worldNormal).text
            let q = bind(.float3, "ImagePoint", call("TurnBy", turn, "float3(\(p).x, \(p).z, -1.0 * \(p).y) - "
                                                     + value(n, "_place", SIMD4(mapping.place, 0), .float3))
                         + " / " + value(n, "_stretch", SIMD4(simd_max(mapping.stretch, SIMD3(repeating: 1e-6)), 0), .float3)).text
            let facing = bind(.float3, "ImageFacing", call("TurnBy", turn, "float3(\(d).x, \(d).z, -1.0 * \(d).y)")).text
            let front = "float2(\(q).x, -1.0 * \(q).y)", side = "float2(\(q).z, -1.0 * \(q).y)", top = "\(q).xz"
            switch projection {
            case .side: result = bind(.float4, "Image", read(side))
            case .top: result = bind(.float4, "Image", read(top))
            case .box: result = bind(.float4, "Image", read(call("BoxPlane", q, facing)))
            case .cylinder: result = bind(.float4, "Image", read(call("CylinderPlane", q, facing)))
            case .sphere: result = bind(.float4, "Image", read(call("SpherePlane", q)))
            case .triplanar:
                let w = bind(.float3, "Weights", call("SideWeights", facing, number(n, "sharpness"))).text
                let x = read(side), y = read(top), z = read(front)
                result = bind(.float4, "Image", "\(w).x * \(x) + \(w).y * \(y) + \(w).z * \(z)")
            default: result = bind(.float4, "Image", read(front))
            }
        }
        return ["Color": result, "Alpha": part(result.text, "a")]
    }

    /// What's wired into an Image node, worked out at a place on the picture it stands for.
    private func projected(_ n: GraphNode, at uv: String, _ wrap: String) -> String {
        let place: String
        switch wrap {
        case "Mirror": place = bind(.float2, "At", call("MirrorTile", uv)).text
        case "Clamp": place = bind(.float2, "At", "saturate(\(uv))").text
        case "Clip": place = uv
        default: place = bind(.float2, "At", "frac(\(uv))").text
        }
        let color = reading(at: place) { read(n, "Color", .float4) }
        return bind(.float4, "Projected", wrap == "Clip" ? "\(color) * \(call("Inside", uv))" : color).text
    }

    /// What the layers give at another place than the pixel's own, from their maps.
    func layerMap(_ pin: String) -> Term {
        let read = sample(picture(.map(pin), data: false, label: pin), given(.uv).text)
        switch pin {
        case "Base color", "Emissive": return bind(.float4, "Layers", read)
        case "Normal": return bind(.float3, "Layers", call("UnpackNormal", read))
        default: return bind(.float, "Layers", read + ShaderCode.mark(part: pin))
        }
    }

    private func texture(_ n: GraphNode) -> [String: Term] {
        let from = option(n, "source")
        let uv = flat(coords(n)), wrap = option(n, "wrap")
        if from == "Picture" || !NodeCatalog.layerPins.contains(from) {
            var source = ShaderCode.Picture.Source.none
            if case .image(let id?) = n.value("image") { source = .image(id) }
            let map = picture(source, data: flag(n, "data"), label: "Texture")
            let (at, inside) = wrapped(uv, wrap, map)
            let t = bind(.float4, "Texture", sample(map, at) + (inside.map { " * " + $0 } ?? ""))
            return ["Color": t, "Alpha": part(t.text, "a")]
        }
        if use == .post { problem(n, Self.noLayers) }
        let map = picture(.map(from), data: false, label: from)
        let (at, inside) = wrapped(uv, wrap, map)
        let read = sample(map, at), fade = inside.map { " * " + $0 } ?? ""
        switch from {
        case "Base color", "Emissive":
            let t = bind(.float4, "Texture", read + fade)
            return ["Color": t, "Alpha": part(t.text, "a")]
        case "Normal":
            let t = bind(.float4, "Texture", "float4(\(call("UnpackNormal", read)), 1.0)" + fade)
            return ["Color": t, "Alpha": part(t.text, "a")]
        default:
            let v = bind(.float, "Texture", read + ShaderCode.mark(part: from) + fade)
            return ["Color": Term(text: convert(v, to: .float4), kind: .float4, isName: false),
                    "Alpha": Term(text: "1.0", kind: .float, isName: false)]
        }
    }

    // MARK: Shader nodes

    private func fresnel(_ n: GraphNode) -> Term {
        // The painted normal wired straight in means the direction it gives, which is what's used anyway.
        let painted = link(n, "Normal").map { l in graph.node(l.from)?.kind == .shaderLayers && l.fromSocket == "Normal" } ?? true
        let facing = painted ? given(.surfaceDirection).text : read(n, "Normal", .float3)
        return bind(.float, "Fresnel", "pow(1.0 - saturate(dot(\(facing), \(given(.cameraDirection).text))), "
                    + "lerp(7.0, 1.0, saturate(\(read(n, "Width", .float)))))")
    }

    private func typedCode(_ n: GraphNode) -> [String: Term] {
        let kinds: [SocketType: Kind] = [.value: .float, .vector: .float3, .color: .float4]
        let result = kinds[n.codeResult] ?? .float
        let code = n.code
        if let (message, line) = ShaderText.mistake(code) {
            problem(n, message, line: line)
            return ["Result": Term(text: ShaderWriter.zero(result), kind: result, isName: false)]
        }
        var parameters: [String] = [], arguments: [String] = []
        for pin in n.pins {
            let kind = kinds[pin.type] ?? .float
            parameters.append("\(kind.text) \(pin.name)")
            arguments.append(read(n, pin.name, kind))
        }
        for name in n.textureNames {
            var source = ShaderCode.Picture.Source.none
            switch n.params[GraphNode.textureKey(name)] {
            case .image(let id?)?: source = .image(id)
            case .option(let map)? where NodeCatalog.layerPins.contains(map):
                if use == .post { problem(n, Self.noLayers) } else { source = .map(map) }
            default: break
            }
            parameters.append("Texture2D \(name), SamplerState \(name)Sampler")
            arguments.append(picture(source, data: false, label: Self.title(n) + " " + name, whole: true))
        }
        // Names the app gives can be used without making an input for them.
        let own = Set(n.pins.map(\.name) + n.textureNames)
        let used = ShaderText.names(in: code)
        for g in Given.allCases where used.contains(g.rawValue) && !own.contains(g.rawValue) {
            if use == .post && g.needsModel {
                problem(n, "\(g.rawValue) belongs to a point of the model, and the post process works on the finished picture. It has UV, Time and TextureSize, and SceneColor(UV), SceneDepth(UV) and SceneNormal(UV).")
                continue
            }
            parameters.append("\(g.kind.text) \(g.rawValue)")
            arguments.append(given(g).text)
        }
        if use == .post { for f in ShaderLibrary.scene where used.contains(f) { needsFunction(f) } }
        let body = used.contains("return") ? code : "return " + code + "\n;"
        let name = typed(n, header: { "\(result.text) \($0)(\(parameters.joined(separator: ", ")))" }, body: body)
        return ["Result": bind(result, Self.title(n), "Paint.\(name)(\(arguments.joined(separator: ", ")))")]
    }

    private static let noLayers = "The painted layers belong to a material, and the post process works on the finished picture. Read a picture of its own instead."

    static func zero(_ kind: Kind) -> String {
        kind == .float ? "0.0" : "\(kind.text)(\(Array(repeating: "0.0", count: kind.rawValue).joined(separator: ", ")))"
    }
}
