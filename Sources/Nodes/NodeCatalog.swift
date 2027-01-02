import Foundation
import simd

enum NodeCategory: String, CaseIterable {
    case inputs, generators, shader, math, adjust, output, group
}

/// Raw values are the stable names saved to disk.
enum NodeKind: String, Codable, CaseIterable {
    case paint, paintMask, materialFill
    case uv, position, texel, normal, curvature, ambientOcclusion, islandID
    case layerInput, everythingBelow, value, color, image
    /// Reads an anchor of another layer (Anchors.swift). It's added from the list of anchors.
    case anchorInput
    case noise, gradient
    case shape, bricks, hexTiles, checker, stripes, splatter, uvMapping
    case math, vectorMath, colorLerp, mapRange, clamp, splitColor, combineColor, splitVector, combineVector
    case blend, levels, colorRamp, invert, hsvAdjust, threshold
    case transform, warp, blur, directionalBlur, growShrink, edgeDetect, posterize, snapToPalette, dither
    case pixelate, switcher, partMask
    case output
    case group, groupInputs, groupOutputs
    /// A labelled box behind the nodes. It takes no part in the result.
    case frame
    // Only in shaders (ShaderNodes.swift)
    case shaderLayers, fresnel, textureRead, surfaceDirection
    case shaderTime, cameraDirection, cameraDistance
    case pan, spin, positionOffset
    case hlsl
    case sceneRead, outline
    case materialOutput, postOutput
}

struct SocketSpec {
    let name: String
    let label: String
    let type: SocketType
    /// The value an unconnected input holds until the user types one in.
    let defaultValue: SIMD4<Float>
    /// False for sockets that never take a typed-in value (Coords: unconnected means mesh UV).
    let editable: Bool
    /// Hides the input while another param of the node has none of these values.
    /// A hidden input keeps any wire already on it, but isn't drawn or connectable.
    let visibleWhen: VisibleWhen?

    init(_ name: String, _ type: SocketType, default def: SIMD4<Float>? = nil, editable: Bool = true,
         visibleWhen: VisibleWhen? = nil, label: String? = nil) {
        self.label = label ?? name
        self.name = name
        self.type = type
        self.editable = editable
        self.visibleWhen = visibleWhen
        if let def = def {
            defaultValue = def
        } else {
            defaultValue = type == .color ? SIMD4<Float>(0, 0, 0, 1) : .zero
        }
    }
}

/// Shows a param only while another param of the same node has one of these values.
/// Matches an option's name, or "true"/"false" for a bool.
struct VisibleWhen {
    let param: String
    let values: [String]
    /// Other conditions that must hold too.
    var also: [VisibleWhen] = []

    func isMet(by node: GraphNode) -> Bool {
        guard also.allSatisfy({ $0.isMet(by: node) }) else { return false }
        switch node.value(param) {
        case .option(let o): return values.contains(o)
        case .bool(let b): return values.contains(b ? "true" : "false")
        default: return false
        }
    }
}

extension SocketSpec {
    func isVisible(in node: GraphNode) -> Bool {
        visibleWhen?.isMet(by: node) ?? true
    }
}

struct ParamSpec {
    let name: String
    let label: String
    let defaultValue: NodeValue
    let range: ClosedRange<Float>?
    let options: [String]
    /// False lets typed or scrubbed values go beyond `range`.
    var clamp: Bool = true
    var visibleWhen: VisibleWhen? = nil
    /// The furthest a typed or dragged value may go, when that's beyond `range`.
    var limits: ClosedRange<Float>? = nil

    func isVisible(in node: GraphNode) -> Bool {
        visibleWhen?.isMet(by: node) ?? true
    }

    /// `range` stays the everyday range (fill bar, drag speed); values may go out to `limits`.
    func upTo(_ limits: ClosedRange<Float>) -> ParamSpec {
        var spec = self
        spec.limits = limits
        return spec
    }

    /// Any value may be typed or dragged.
    func open() -> ParamSpec {
        var spec = self
        spec.clamp = false
        return spec
    }
}

struct NodeSpec {
    let kind: NodeKind
    let label: String
    let category: NodeCategory
    let inputs: [SocketSpec]
    let outputs: [SocketSpec]
    let params: [ParamSpec]
    /// False hides the kind from the add-node library (hidden helper nodes).
    var listed: Bool = true
}

enum NodeCatalog {
    static let outputChannels = ["Color", "Roughness", "Metal", "Opacity", "Height", "Emissive", "AO", "Normal", "Mask"]
    /// Channels that hold more than one number.
    static let colorChannels: Set<String> = ["Color", "Emissive", "Normal"]
    static let mathOps = ["add", "subtract", "multiply", "divide", "min", "max", "power",
                          "abs", "floor", "modulo", "step", "smoothstep",
                          "sin", "cos", "fraction", "lerp", "sign", "negate", "clamp"]
    static let vectorOps = ["add", "subtract", "multiply", "divide", "dot", "cross", "length", "distance",
                            "normalize", "scale", "rotate"]
    static let noiseTypes = ["perlin", "simplex", "value", "cells", "white", "ridged", "billow"]
    static let cellOutputs = ["distance", "second", "edge", "random"]
    static let gradientTypes = ["linear", "radial", "angular", "diamond", "square"]
    static let switchInputs = ["A", "B", "C", "D"]
    static let edgeModes = ["none", "repeat", "clamp", "mirror"]
    /// The order matches genShapeValue in GeneratorKernels.metal.
    static let shapes = ["square", "disc", "dome", "bell", "cone", "pyramid", "gradation", "waves", "halfBell",
                         "ridgedBell", "crescent", "capsule", "polygon", "star", "ring"]
    /// Shapes with an edge to outline. The others fade all the way across.
    static let outlinedShapes = ["square", "disc", "crescent", "capsule", "polygon", "star", "ring"]
    /// Quincunx shifts every other row or column; global shifts each one further than the last.
    static let offsetTypes = ["horizontalQuincunx", "verticalQuincunx", "horizontalGlobal", "verticalGlobal"]
    /// Projections that sit around the model.
    static let placedProjections = TextureMapping.Projection.allCases.filter { $0 != .uv }.map { $0.rawValue }
    static let splatterLayouts = ["random", "grid", "circle"]
    /// Layer blend modes except replace and passthrough (they only make sense in the stack).
    /// The Blend node packs the option index in i[0].x and the BlendMode raw value in i[0].y.
    static var blendOptions: [String] {
        BlendMode.allCases.filter { $0 != .replace && $0 != .passthrough }.map { String(describing: $0) }
    }
    /// Brush patterns only: "off" and "pressure" are brush options and make no sense on a node.
    static var ditherOptions: [String] {
        DitherPattern.allCases.filter { $0 != .off && $0 != .pressure }.map { String(describing: $0) }
    }

    private static func v(_ n: String) -> SocketSpec { SocketSpec(n, .value) }
    private static func vec(_ n: String) -> SocketSpec { SocketSpec(n, .vector) }
    private static func col(_ n: String) -> SocketSpec { SocketSpec(n, .color) }

    private static func p(_ name: String, _ label: String, _ def: NodeValue,
                          range: ClosedRange<Float>? = nil, options: [String] = []) -> ParamSpec {
        ParamSpec(name: name, label: label, defaultValue: def, range: range, options: options)
    }

    private static func f(_ name: String, _ label: String, _ def: Float,
                          _ range: ClosedRange<Float>? = nil) -> ParamSpec {
        p(name, label, .float(def), range: range)
    }

    /// A param shown only while another param of the node has one of `values`.
    private static func pv(_ name: String, _ label: String, _ def: NodeValue, _ range: ClosedRange<Float>?,
                           when param: String, _ values: [String]) -> ParamSpec {
        ParamSpec(name: name, label: label, defaultValue: def, range: range, options: [],
                  clamp: true, visibleWhen: VisibleWhen(param: param, values: values))
    }

    /// Each shape's own settings, shared by Shape and Splatter. Packed by NodeParams.shapeSettings.
    private static func shapeSettings() -> [ParamSpec] {
        func of(_ name: String, _ label: String, _ def: NodeValue, _ range: ClosedRange<Float>,
                _ shapes: String...) -> ParamSpec {
            pv(name, label, def, range, when: "shape", shapes)
        }
        return [of("sides", "Sides", .int(5), 3...12, "polygon", "star").upTo(3...128),
                of("corner", "Corner", .float(0), 0...0.5, "square", "polygon", "star"),
                of("bevel", "Bevel", .float(0), 0...1, "square"),
                of("softness", "Softness", .float(0), 0...1, "disc", "capsule"),
                of("roundness", "Roundness", .float(1), 0...1, "dome"),
                of("fullness", "Fullness", .float(1), 0.2...3, "bell", "halfBell", "ridgedBell").upTo(0.05...20),
                of("sharpness", "Sharpness", .float(1), 1...8, "cone").upTo(0.1...64),
                of("flatTop", "Flat top", .float(0), 0...0.95, "cone", "pyramid"),
                of("midpoint", "Midpoint", .float(0.5), 0.05...0.95, "gradation"),
                of("waves", "Waves", .int(3), 1...16, "waves").upTo(1...256),
                of("ridges", "Ridges", .int(3), 1...16, "ridgedBell").upTo(1...256),
                of("crescent", "Thickness", .float(0.45), 0.05...1, "crescent"),
                of("hole", "Hole size", .float(0.7), 0...0.99, "ring")]
    }

    private static func seed() -> ParamSpec { p("seed", "Seed", .int(0), range: 0...999).upTo(0...1_000_000) }

    private static let layerChannels: [SocketSpec] = [
        col("Color"), v("Roughness"), v("Metal"), v("Opacity"), v("Height"), col("Emissive"), v("AO"), col("Normal"),
        v("Coverage")
    ]

    static func make(_ kind: NodeKind) -> NodeSpec {
        func s(_ label: String, _ cat: NodeCategory, _ ins: [SocketSpec], _ outs: [SocketSpec],
               _ params: [ParamSpec] = []) -> NodeSpec {
            NodeSpec(kind: kind, label: label, category: cat, inputs: ins, outputs: outs, params: params)
        }
        /// Internal helper kinds the evaluator inserts for split pins; not in the library.
        func hidden(_ label: String, _ ins: [SocketSpec], _ outs: [SocketSpec]) -> NodeSpec {
            NodeSpec(kind: kind, label: label, category: .math, inputs: ins, outputs: outs, params: [], listed: false)
        }
        let coords = SocketSpec("Coords", .vector, editable: false)
        switch kind {
        case .materialFill:
            return s("Material fill", .inputs, [], NodeKind.paint.spec.outputs,
                     [p("color", "Base color", .color(SIMD4<Float>(0.5, 0.5, 0.5, 1))),
                      f("roughness", "Roughness", 0.6, 0...1), f("metal", "Metallic", 0, 0...1),
                      f("opacity", "Opacity", 1, 0...1), f("height", "Height", 0.5, 0...1),
                      p("emissive", "Emissive", .color(SIMD4<Float>(0, 0, 0, 1))), f("ao", "AO", 1, 0...1)])
        case .paint:
            return NodeSpec(kind: kind, label: "Paint", category: .inputs, inputs: [],
                            outputs: outputChannels.dropLast().map { colorChannels.contains($0) ? col($0) : v($0) },
                            params: [], listed: false)
        case .paintMask:
            return NodeSpec(kind: kind, label: "Paint mask", category: .inputs, inputs: [SocketSpec("Base", .value, editable: false)],
                            outputs: [v("Value")], params: [], listed: false)
        case .uv:
            // Coords already reads the mesh UVs when nothing is connected. Split pins still use this one.
            return NodeSpec(kind: kind, label: "UV", category: .inputs, inputs: [], outputs: [vec("Vector")],
                            params: [], listed: false)
        case .position:
            // Layers only know the object's own box.
            return s("Position", .inputs, [], [vec("Vector")],
                     [ParamSpec(name: "space", label: "Measured in", defaultValue: .option("Object"), range: nil,
                                options: ["Object", "World"], visibleWhen: VisibleWhen(param: "_shader", values: ["true"]))])
        case .texel: return s("Texel", .inputs, [], [vec("Vector")])
        case .normal: return s("Normal", .inputs, [], [vec("Vector")])
        case .curvature:
            return s("Curvature", .inputs, [], [v("Value"),v("Convex"),v("Concave")],
                     [f("radius","Radius (%)",2,0.1...20),f("intensity","Intensity",1,0...4).upTo(0...50),f("contrast","Contrast",1,0.1...4).upTo(0.01...50)])
        case .ambientOcclusion:
            return s("Ambient occlusion", .inputs, [], [v("Value")],
                     [f("strength","Strength",1,0...3).upTo(0...50),f("contrast","Contrast",1,0.1...4).upTo(0.01...50)])
        case .islandID: return s("Island ID", .inputs, [], [v("Value")])
        case .partMask:
            // "part" holds a name from the model, so its choices come from the model and not from here.
            return s("Part mask", .inputs, [], [v("Value")],
                     [p("by", "Mask by", .option(PartMask.Kind.object.rawValue), options: PartMask.Kind.allCases.map { $0.rawValue }),
                      p("part", "Part", .option(""), options: [""])])
        case .layerInput:
            return s("Layer input", .inputs, [], layerChannels + [v("Mask")],
                     [p("layer", "Layer", .layer(nil)),
                      p("source", "Source", .option("Raw"), options: ["Raw", "Processed"])])
        case .everythingBelow:
            return s("Everything below", .inputs, [], layerChannels)
        case .anchorInput:
            // The name and type are those of the anchor (`GraphNode.spec`).
            return NodeSpec(kind: kind, label: "Anchor", category: .inputs, inputs: [], outputs: [SocketSpec("Out", .color)],
                            params: [], listed: false)
        case .value:
            return s("Value", .inputs, [], [v("Value")],
                     [ParamSpec(name: "value", label: "Value", defaultValue: .float(0.5), range: nil, options: [],
                                clamp: false),
                      p("integer", "Integer", .bool(false))])
        case .color:
            return s("Color", .inputs, [], [col("Color")],
                     [p("color", "Color", .color(SIMD4<Float>(0.5, 0.5, 0.5, 1)))])
        case .image:
            return s("Image", .inputs, [SocketSpec("Coords", .vector, editable: false,
                     visibleWhen: VisibleWhen(param: "projection", values: ["UV"])),
                     SocketSpec("Color", .color, editable: false)], [col("Color"), v("Alpha")],
                     [p("image", "Image", .image(nil)),
                      p("projection", "Projection", .option("UV"), options: TextureMapping.Projection.allCases.map { $0.rawValue }),
                      p("wrap", "Wrap", .option("Repeat"), options: TextureMapping.Wrap.allCases.map { $0.rawValue }),
                      f("tileU", "Tiling U", 1, 0.01...64).upTo(0.001...4096), f("tileV", "Tiling V", 1, 0.01...64).upTo(0.001...4096),
                      f("angle", "Rotation", 0, -180...180).open(),
                      f("offsetU", "Offset U", 0, -2...2).open(), f("offsetV", "Offset V", 0, -2...2).open(),
                      pv("sharpness", "Sharpness", .float(4), 1...16, when: "projection", ["Triplanar"]).upTo(1...64),
                      pv("position", "Position", .vector(.zero), nil, when: "projection", placedProjections),
                      pv("turn", "Angle", .vector(.zero), nil, when: "projection", placedProjections),
                      pv("size", "Size", .vector(SIMD3<Float>(repeating: 1)), nil, when: "projection", placedProjections),
                      p("normals", "Normal map", .option("No"), options: ["No", "Green up", "Green down"])])
        case .noise:
            let fractal = ["perlin", "simplex", "value", "ridged", "billow"]
            let notWhite = noiseTypes.filter { $0 != "white" }
            func gated(_ name: String, _ label: String, _ def: NodeValue, _ range: ClosedRange<Float>?,
                       _ values: [String], clamp: Bool = true) -> ParamSpec {
                ParamSpec(name: name, label: label, defaultValue: def, range: range, options: [],
                          clamp: clamp, visibleWhen: VisibleWhen(param: "type", values: values))
            }
            return s("Noise", .generators, [coords], [v("Value")],
                     [p("type", "Type", .option("perlin"), options: noiseTypes),
                      gated("scale", "Scale", .float(8), 1...256, notWhite, clamp: false),
                      gated("offset", "Offset", .vector(SIMD3<Float>(0, 0, 0)), nil, notWhite),
                      gated("octaves", "Octaves", .int(3), 1...12, fractal),
                      gated("roughness", "Roughness", .float(0.5), 0...1, fractal),
                      gated("lacunarity", "Lacunarity", .float(2), 1...4, fractal).upTo(1...16),
                      gated("jitter", "Jitter", .float(1), 0...1, ["cells"]),
                      ParamSpec(name: "cellOutput", label: "Cell output", defaultValue: .option("distance"),
                                range: nil, options: cellOutputs, clamp: true,
                                visibleWhen: VisibleWhen(param: "type", values: ["cells"])),
                      gated("tile", "Tile", .bool(false), nil, notWhite),
                      seed()])
        case .gradient:
            return s("Gradient", .generators, [coords], [v("Value")],
                     [p("type", "Type", .option("linear"), options: gradientTypes),
                      ParamSpec(name: "angle", label: "Angle", defaultValue: .float(0), range: 0...360,
                                options: [], clamp: false,
                                visibleWhen: VisibleWhen(param: "type", values: ["linear"])),
                      ParamSpec(name: "center", label: "Center",
                                defaultValue: .vector(SIMD3<Float>(0.5, 0.5, 0)), range: nil,
                                options: [], clamp: true,
                                visibleWhen: VisibleWhen(param: "type",
                                                         values: ["radial", "angular", "diamond", "square"])),
                      p("repeat", "Repeat", .int(1), range: 1...32).upTo(1...4096),
                      p("mirror", "Mirror", .bool(false))])
        case .shape:
            return s("Shape", .generators, [coords], [v("Value")],
                     [p("shape", "Shape", .option("square"), options: shapes),
                      f("width", "Width", 0.5, 0...1).upTo(0...16), f("height", "Height", 0.5, 0...1).upTo(0...16)]
                     + shapeSettings()
                     + [f("rotation", "Rotation", 0, 0...360).open(),
                        p("tiling", "Tiling", .int(1), range: 1...16).upTo(1...4096),
                        pv("outline", "Outline", .bool(false), nil, when: "shape", outlinedShapes),
                        ParamSpec(name: "thickness", label: "Outline width", defaultValue: .float(0.05), range: 0...0.5,
                                  options: [], visibleWhen: VisibleWhen(param: "outline", values: ["true"],
                                      also: [VisibleWhen(param: "shape", values: outlinedShapes)]))])
        case .bricks:
            return s("Bricks", .generators, [coords], [v("Value"), v("Cell")],
                     [p("columns", "Columns", .int(4), range: 1...64).upTo(1...4096), p("rows", "Rows", .int(8), range: 1...64).upTo(1...4096),
                      f("mortar", "Mortar", 0.05, 0...0.5), f("offset", "Offset", 0.5, 0...1),
                      f("sizeJitter", "Size jitter", 0, 0...1), seed()])
        case .hexTiles:
            return s("Hex tiles", .generators, [coords], [v("Value"), v("Cell")],
                     [p("columns", "Columns", .int(10), range: 1...128).upTo(1...4096),
                      p("pairs", "Row pairs", .int(6), range: 1...64).upTo(1...4096),
                      f("gap", "Gap", 0.08, 0...1), f("bevel", "Bevel", 0.1, 0...1), seed()])
        case .checker:
            return s("Checker", .generators, [coords], [v("Value")],
                     [p("countX", "Count X", .int(8), range: 1...128).upTo(1...4096),
                      p("countY", "Count Y", .int(8), range: 1...128).upTo(1...4096)])
        case .stripes:
            return s("Stripes", .generators, [coords], [v("Value")],
                     [p("type", "Type", .option("sharp"), options: ["sharp", "sine", "zigzag"]),
                      p("count", "Count", .int(8), range: 1...128).upTo(1...4096),
                      ParamSpec(name: "angle", label: "Angle", defaultValue: .float(0), range: 0...360,
                                options: [], clamp: false),
                      pv("width", "Width", .float(0.5), 0.01...1, when: "type", ["sharp"])])
        case .splatter:
            var offsetType = p("offsetType", "Offset type", .option("horizontalQuincunx"), options: offsetTypes)
            offsetType.visibleWhen = VisibleWhen(param: "layout", values: ["grid"])
            return s("Splatter", .generators, [coords, SocketSpec("Pattern", .value, editable: false)], [v("Value")],
                     [p("layout", "Layout", .option("grid"), options: splatterLayouts),
                      pv("count", "Count", .int(32), 1...1024, when: "layout", ["random", "circle"]),
                      pv("columns", "Columns", .int(8), 1...64, when: "layout", ["grid"]).upTo(1...256),
                      pv("rows", "Rows", .int(8), 1...64, when: "layout", ["grid"]).upTo(1...256),
                      pv("radius", "Radius", .float(0.35), 0...1, when: "layout", ["circle"]),
                      pv("center", "Center", .vector(SIMD3<Float>(0.5, 0.5, 0)), nil, when: "layout", ["circle"]),
                      pv("alignToCircle", "Align to circle", .bool(true), nil, when: "layout", ["circle"]),
                      p("shape", "Default pattern", .option("square"), options: shapes)]
                     + shapeSettings()
                     + [f("sizeX", "Size X", 1, 0...1).upTo(0...16), f("sizeY", "Size Y", 1, 0...1).upTo(0...16),
                        f("sizeRandomX", "Size random X", 0, 0...1), f("sizeRandomY", "Size random Y", 0, 0...1),
                        f("scale", "Scale", 0.8, 0...2).upTo(0...10), f("scaleRandom", "Scale random", 0, 0...1),
                        f("positionRandom", "Position random", 0, 0...1).upTo(0...10),
                        pv("offset", "Offset", .float(0), 0...1, when: "layout", ["grid"]), offsetType,
                        f("rotation", "Rotation", 0, 0...360).open(),
                        f("rotationRandom", "Rotation random", 0, 0...1),
                        f("valueRandom", "Brightness random", 0, 0...1), seed()])
        case .uvMapping:
            func polarOnly(_ name: String, _ label: String, _ def: NodeValue,
                           _ range: ClosedRange<Float>?) -> ParamSpec {
                ParamSpec(name: name, label: label, defaultValue: def, range: range, options: [],
                          clamp: true, visibleWhen: VisibleWhen(param: "polar", values: ["true"]))
            }
            return s("UV mapping", .adjust, [coords], [vec("Coords")],
                     [ParamSpec(name: "scale", label: "Scale", defaultValue: .vector(SIMD3<Float>(1, 1, 0)),
                                range: nil, options: [], clamp: false),
                      p("offset", "Offset", .vector(SIMD3<Float>(0, 0, 0))),
                      ParamSpec(name: "rotation", label: "Rotation", defaultValue: .float(0), range: 0...360,
                                options: [], clamp: false),
                      p("edge", "Edge", .option("none"), options: edgeModes),
                      p("polar", "Polar", .bool(false)),
                      polarOnly("polarCenter", "Polar center", .vector(SIMD3<Float>(0.5, 0.5, 0)), nil),
                      polarOnly("polarRepeat", "Polar repeat", .int(1), 1...64).upTo(1...4096)])
        case .math:
            return s("Math", .math, [v("A"), SocketSpec("B", .value, default: SIMD4<Float>(repeating: 0.5),
                                     visibleWhen: VisibleWhen(param: "op", values: ["add","subtract","multiply","divide","min","max","power","modulo","step","smoothstep","lerp"])),
                                     SocketSpec("Factor", .value, default: SIMD4<Float>(repeating: 0.5),
                                                visibleWhen: VisibleWhen(param: "op", values: ["lerp"]))],
                     [v("Value")], [p("op", "Operation", .option("add"), options: mathOps)])
        case .vectorMath:
            return s("Vector math", .math, [vec("A"), SocketSpec("B", .vector, default: SIMD4<Float>(1, 1, 1, 0),
                                     visibleWhen: VisibleWhen(param: "op", values: ["add","subtract","multiply","divide","dot","cross","distance"])),
                                     SocketSpec("Amount", .value, default: SIMD4<Float>(repeating: 1),
                                                visibleWhen: VisibleWhen(param: "op", values: ["scale", "rotate"]))],
                     [vec("Vector"), v("Value")],
                     [p("op", "Operation", .option("add"), options: vectorOps)])
        case .colorLerp:
            // Blend covers this. Kept for graphs that already use it, but no longer offered.
            return NodeSpec(kind: kind, label: "Mix", category: .math,
                            inputs: [col("A"), SocketSpec("B", .color, default: SIMD4<Float>(repeating: 1)),
                                     SocketSpec("Factor", .value, default: SIMD4<Float>(repeating: 0.5))],
                            outputs: [col("Color")], params: [p("clampFactor", "Clamp factor", .bool(true))], listed: false)
        case .switcher:
            return s("Switch", .math, switchInputs.map { col($0) }, [col("Color")],
                     [p("choice", "Use", .option("A"), options: switchInputs)])
        case .mapRange:
            return s("Map range", .math, [v("Value")], [v("Value")],
                     [f("fromMin", "From min", 0), f("fromMax", "From max", 1),
                      f("toMin", "To min", 0), f("toMax", "To max", 1)])
        case .clamp:
            // Math covers this. Kept for graphs that already use it, but no longer offered.
            return NodeSpec(kind: kind, label: "Clamp", category: .math, inputs: [v("Value")], outputs: [v("Value")],
                            params: [f("min", "Min", 0), f("max", "Max", 1)], listed: false)
        case .splitColor:
            return hidden("Split color", [col("Color")], [v("R"), v("G"), v("B"), v("A")])
        case .combineColor:
            return hidden("Combine color", [v("R"), v("G"), v("B"), SocketSpec("A", .value, default: SIMD4<Float>(repeating: 1))],
                          [col("Color")])
        case .splitVector:
            return hidden("Split vector", [vec("Vector")], [v("X"), v("Y"), v("Z")])
        case .combineVector:
            return hidden("Combine vector", [v("X"), v("Y"), v("Z")], [vec("Vector")])
        case .blend:
            return s("Blend", .adjust, [col("A"), col("B"), SocketSpec("Factor", .value, default: SIMD4<Float>(repeating: 1), editable: false, label: "Mask")],
                     [col("Color")],
                     [p("mode", "Mode", .option(String(describing: BlendMode.normal)), options: blendOptions),
                      f("factor", "Opacity", 1, 0...1)])
        case .levels:
            return s("Levels", .adjust, [col("Color")], [col("Color")],
                     [f("inLow", "In low", 0, 0...1), f("inHigh", "In high", 1, 0...1),
                      f("gamma", "Gamma", 1, 0.1...4).upTo(0.01...50), f("outLow", "Out low", 0, 0...1),
                      f("outHigh", "Out high", 1, 0...1)])
        case .colorRamp:
            let ramp = [RampStop(position: 0, color: SIMD4<Float>(0, 0, 0, 1)),
                        RampStop(position: 1, color: SIMD4<Float>(1, 1, 1, 1))]
            return s("Color ramp", .adjust, [v("Value")], [col("Color")], [p("ramp", "Ramp", .ramp(ramp))])
        case .invert: return s("Invert", .adjust, [col("Color")], [col("Color")])
        case .hsvAdjust:
            return s("HSV adjust", .adjust, [col("Color")], [col("Color")],
                     [f("hue", "Hue", 0, -0.5...0.5), f("saturation", "Saturation", 1, 0...2).upTo(0...50),
                      f("value", "Value", 1, 0...2).upTo(0...50)])
        case .threshold:
            return s("Threshold", .adjust, [v("Value")], [v("Value")], [f("threshold", "Threshold", 0.5, 0...1)])
        case .transform:
            return s("Transform", .adjust, [col("Color"), coords], [col("Color")],
                     [p("offset", "Offset", .vector(SIMD3<Float>(0, 0, 0)), range: -64...64), f("rotation", "Rotation", 0, 0...360).open(),
                      f("scaleX", "Scale X", 1, 0.1...8).upTo(0.001...4096), f("scaleY", "Scale Y", 1, 0.1...8).upTo(0.001...4096),
                      p("tile", "Tile", .bool(true)),
                      f("cropLeft", "Crop left", 0, 0...1), f("cropRight", "Crop right", 0, 0...1),
                      f("cropTop", "Crop top", 0, 0...1), f("cropBottom", "Crop bottom", 0, 0...1)])
        case .warp:
            return s("Warp", .adjust, [col("Color"), SocketSpec("Direction", .vector, default: SIMD4<Float>(0.5, 0.5, 0.5, 0), editable: false)],
                     [col("Color")],
                     [p("push", "Push along", .option("angle"), options: ["angle", "slope"]),
                      f("amount", "Amount", 4, 0...64).upTo(-4096...4096),
                      ParamSpec(name: "angle", label: "Angle", defaultValue: .float(0), range: 0...360,
                                options: [], clamp: false, visibleWhen: VisibleWhen(param: "push", values: ["angle"])),
                      p("tile", "Tile", .bool(false))])
        case .blur:
            return s("Blur", .adjust, [col("Color")], [col("Color")], [f("radius", "Radius", 1, 1...64), p("tile", "Tile", .bool(false))])
        case .directionalBlur:
            return s("Directional blur", .adjust, [col("Color")], [col("Color")],
                     [p("radius", "Radius", .int(4), range: 0...128),
                      f("angle", "Angle", 0, 0...360).open(), p("tile", "Tile", .bool(true)),
                      p("oneSided", "One direction", .bool(false))])
        case .growShrink:
            return s("Grow / shrink", .adjust, [v("Value")], [v("Value")],
                     [p("radius", "Signed radius", .int(1), range: -64...64),
                      p("tile", "Tile", .bool(true))])
        case .edgeDetect:
            return s("Edge detect", .adjust, [v("Value")], [v("Value")],
                     [f("width", "Width", 1, 1...64), p("tile", "Tile", .bool(false))])
        case .posterize:
            return s("Posterize", .adjust, [col("Color")], [col("Color")],
                     [p("steps", "Steps", .int(4), range: 2...32).upTo(2...256)])
        case .pixelate:
            return s("Pixelate", .adjust, [col("Color")], [col("Color")],
                     [p("size", "Block size", .int(4), range: 1...64).upTo(1...1024),
                      p("pick", "Block color", .option("middle"), options: ["middle", "average"])])
        case .snapToPalette:
            return s("Snap to palette", .adjust, [col("Color")], [col("Color")],
                     [p("palette", "Palette", .palette(nil))])
        case .dither:
            return s("Dither", .adjust, [v("Value")], [v("Value")],
                     [p("pattern", "Pattern", .option(String(describing: DitherPattern.checker)),
                        options: ditherOptions)])
        case .output:
            // Unwired Output channels mean "don't write this channel": no typed-in values.
            let ins = outputChannels.map { SocketSpec($0, colorChannels.contains($0) ? .color : .value, editable: false) }
            return s("Output", .output, ins, [], [p("preserveAlpha", "Adjust existing pixels", .bool(false))])
        case .frame:
            return s("Frame", .group, [], [], [p("color", "Color", .color(NodeFrame.color))])
        case .group, .groupInputs, .groupOutputs:
            // Sockets come from `GraphNode.spec` (the group's pins), not the catalog.
            return NodeSpec(kind: kind, label: kind == .group ? "Group" : kind == .groupInputs ? "Group inputs" : "Group outputs",
                            category: .group, inputs: [], outputs: [], params: [], listed: false)
        case .shaderLayers, .fresnel, .textureRead, .surfaceDirection, .shaderTime, .cameraDirection, .cameraDistance,
             .pan, .spin, .positionOffset, .hlsl, .sceneRead, .outline, .materialOutput, .postOutput:
            return shaderSpec(kind)
        }
    }
}

extension NodeKind {
    var spec: NodeSpec { NodeCatalog.make(self) }
}
