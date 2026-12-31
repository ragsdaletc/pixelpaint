import Foundation
import simd

/// Where a node graph is used. Not every node works in every place.
enum GraphUse {
    /// Makes the textures of a layer.
    case layer
    /// A material's own shader, which knows one point of the surface at a time.
    case material
    /// Changes the finished picture of the whole view.
    case post

    var title: String {
        switch self {
        case .layer: return "layer"
        case .material: return "material shader"
        case .post: return "post process"
        }
    }

    /// The node a graph of this kind ends at.
    var output: NodeKind {
        switch self {
        case .layer: return .output
        case .material: return .materialOutput
        case .post: return .postOutput
        }
    }
}

extension NodeKind {
    /// The kinds that only shaders have.
    static let shaderKinds: Set<NodeKind> = [
        .shaderLayers, .materialOutput, .postOutput, .fresnel, .textureRead, .surfaceDirection, .shaderTime, .cameraDirection,
        .cameraDistance, .pan, .spin, .positionOffset, .hlsl, .sceneRead, .outline
    ]

    /// Other words people may search for.
    var shaderWords: String {
        switch self {
        case .fresnel: return "Rim Edge Glow"
        case .textureRead: return "Sample Map Picture"
        case .shaderTime: return "Animate Clock Seconds"
        case .cameraDirection: return "View vector Eye"
        case .cameraDistance: return "Depth Fade"
        case .surfaceDirection: return "Normal"
        case .pan: return "Panner Scroll Move"
        case .spin: return "Rotator Rotate"
        case .positionOffset: return "Displace Wave Vertex World position offset"
        case .hlsl: return "Code Custom Script"
        case .sceneRead: return "Screen Picture Depth Normal"
        case .outline: return "Edge Ink Toon Line"
        default: return ""
        }
    }

    /// The node a graph ends at.
    var isOutput: Bool { self == .output || self == .materialOutput || self == .postOutput }

    /// Why this node can't be in a graph, in a sentence, or nil when it can.
    func unusable(in use: GraphUse) -> String? {
        let label = spec.label
        switch use {
        case .layer:
            return Self.shaderKinds.contains(self) ? label + " only works in a shader." : nil
        case .material:
            switch self {
            case .sceneRead, .outline, .postOutput:
                return label + " works on the finished picture, so it only works in the post process."
            case .blur, .directionalBlur, .growShrink, .edgeDetect, .pixelate, .transform, .warp, .dither:
                return label + " needs a finished picture, and a material shader only knows one point at a time. Use it in a layer instead."
            case .curvature, .ambientOcclusion, .partMask, .islandID, .texel:
                return label + " is measured from the model in this app, which a game engine can't repeat. Use it in a layer instead."
            case .paint, .paintMask, .materialFill, .layerInput, .everythingBelow, .anchorInput, .output:
                return label + " belongs to a layer. The Layers node brings the painted layers into a shader."
            default: return nil
            }
        case .post:
            switch self {
            case .shaderLayers, .fresnel, .positionOffset, .materialOutput:
                return label + " belongs to one material, and the post process works on the finished picture. Use it in a material shader instead."
            case .position, .normal, .surfaceDirection, .cameraDirection, .cameraDistance:
                return label + " belongs to a point of the model, and the post process works on the finished picture. The Scene node knows how far away things are and which way they face."
            case .curvature, .ambientOcclusion, .partMask, .islandID, .texel:
                return label + " is measured from the model, and the post process works on the finished picture. Use it in a layer instead."
            case .paint, .paintMask, .materialFill, .layerInput, .everythingBelow, .anchorInput, .output:
                return label + " belongs to a layer, and the post process works on the finished picture."
            default: return nil
            }
        }
    }

    /// Reads many places of its input for each one it makes. Too many of these in a row are more than the screen can take.
    var readsNeighbors: Bool {
        switch self {
        case .blur, .directionalBlur, .growShrink, .edgeDetect, .pixelate, .outline: return true
        default: return false
        }
    }
}

extension GraphNode {
    /// The kind's reason, plus settings that only work in a layer.
    func unusable(in use: GraphUse) -> String? { kind.unusable(in: use) }
}

extension NodeGraph {
    /// It ends at the finished picture instead of a material's pins.
    var isPost: Bool { outputNode?.kind == .postOutput }

    /// The first reason any node of the graph, groups included, can't be used there.
    func unusable(in use: GraphUse) -> String? {
        for n in flattenedNodes() { if let why = n.unusable(in: use) { return why } }
        return nil
    }

    /// Marks the nodes whose settings differ between layers and shaders, groups included.
    func adapted(to use: GraphUse) -> NodeGraph {
        var g = self
        for i in g.nodes.indices {
            if g.nodes[i].kind == .position { g.nodes[i].params["_shader"] = use == .layer ? nil : .bool(true) }
            // Textures repeat, the screen doesn't.
            if use == .post, g.nodes[i].params["tile"] == nil, [.transform, .directionalBlur, .growShrink].contains(g.nodes[i].kind) {
                g.nodes[i].params["tile"] = .bool(false)
            }
            // Anchors are for other layers.
            if use != .layer, g.nodes[i].routeRole == .anchor {
                g.nodes[i].params["routeRole"] = .option(RouteRole.declaration.rawValue)
                g.nodes[i].params["anchor"] = nil
            }
            if let sub = g.nodes[i].subgraph { g.nodes[i].subgraph = sub.adapted(to: use) }
        }
        return g
    }
}

// MARK: - Settings of the shader nodes

extension NodeCatalog {
    /// Material output's pins. An empty one means what an empty pin means in Unreal.
    static let materialPins = ["Base color", "Metallic", "Roughness", "Normal", "Opacity", "AO", "Specular",
                               "Emissive", "Position offset"]
    /// What the Layers node gives, in the same words.
    static let layerPins = ["Base color", "Metallic", "Roughness", "Normal", "Opacity", "AO", "Emissive", "Height"]
    /// What a Texture node can read.
    static let textureSources = ["Picture"] + layerPins
    static let shaderWraps = TextureMapping.Wrap.allCases.map(\.rawValue)

    static func shaderSpec(_ kind: NodeKind) -> NodeSpec {
        func v(_ n: String, _ d: Float = 0) -> SocketSpec { SocketSpec(n, .value, default: SIMD4(repeating: d)) }
        func color(_ n: String) -> SocketSpec { SocketSpec(n, .color) }
        func vector(_ n: String) -> SocketSpec { SocketSpec(n, .vector) }
        func wired(_ n: String, _ type: SocketType, _ d: SIMD4<Float>? = nil) -> SocketSpec {
            SocketSpec(n, type, default: d, editable: false)
        }
        func number(_ name: String, _ label: String, _ d: Float, _ range: ClosedRange<Float>) -> ParamSpec {
            ParamSpec(name: name, label: label, defaultValue: .float(d), range: range, options: [])
        }
        func choice(_ name: String, _ label: String, _ options: [String]) -> ParamSpec {
            ParamSpec(name: name, label: label, defaultValue: .option(options[0]), range: nil, options: options)
        }
        func s(_ label: String, _ ins: [SocketSpec], _ outs: [SocketSpec], _ params: [ParamSpec] = []) -> NodeSpec {
            NodeSpec(kind: kind, label: label, category: kind.isOutput ? .output : .shader,
                     inputs: ins, outputs: outs, params: params)
        }
        let coords = wired("Coords", .vector)
        switch kind {
        case .shaderLayers:
            return s("Layers", [], [color("Base color"), v("Metallic"), v("Roughness"), vector("Normal"), v("Opacity"),
                                    v("AO"), color("Emissive"), v("Height")])
        case .materialOutput:
            return s("Material output",
                     [color("Base color"), v("Metallic"), v("Roughness", 0.5), wired("Normal", .vector, SIMD4(0, 0, 1, 0)),
                      v("Opacity", 1), v("AO", 1), v("Specular", 0.5), color("Emissive"), wired("Position offset", .vector)], [])
        case .fresnel:
            return s("Fresnel", [v("Width", 0.5), wired("Normal", .vector)], [v("Value")])
        case .textureRead:
            var picture = ParamSpec(name: "image", label: "Picture", defaultValue: .image(nil), range: nil, options: [])
            picture.visibleWhen = VisibleWhen(param: "source", values: ["Picture"])
            var data = ParamSpec(name: "data", label: "Numbers, not colors", defaultValue: .bool(false), range: nil, options: [])
            data.visibleWhen = VisibleWhen(param: "source", values: ["Picture"])
            return s("Texture", [coords], [color("Color"), v("Alpha")],
                     [choice("source", "Read", textureSources), picture, choice("wrap", "Wrap", shaderWraps), data])
        case .surfaceDirection: return s("Surface direction", [], [vector("Vector")])
        case .shaderTime: return s("Time", [v("Speed", 1)], [v("Seconds")])
        case .cameraDirection: return s("Camera direction", [], [vector("Vector")])
        case .cameraDistance: return s("Camera distance", [], [v("Value")])
        case .pan:
            return s("Pan", [coords, wired("Time", .value)], [vector("Coords")],
                     [number("speedU", "Speed U", 0.1, -1...1).open(), number("speedV", "Speed V", 0, -1...1).open()])
        case .spin:
            return s("Spin", [coords, wired("Time", .value)], [vector("Coords")],
                     [number("speed", "Degrees a second", 45, -360...360).open(),
                      ParamSpec(name: "center", label: "Center", defaultValue: .vector(SIMD3(0.5, 0.5, 0)), range: nil, options: [])])
        case .positionOffset:
            var direction = ParamSpec(name: "direction", label: "Direction", defaultValue: .vector(SIMD3(0, 0, 1)), range: nil, options: [])
            direction.visibleWhen = VisibleWhen(param: "along", values: ["A direction"])
            return s("Position offset", [v("Amount", 0.05)], [vector("Offset")],
                     [choice("along", "Push along", ["The surface", "A direction"]), direction])
        case .sceneRead:
            return s("Scene", [coords], [color("Color"), v("Depth"), vector("Normal")])
        case .outline:
            return s("Outline", [v("Width", 2), v("Sensitivity", 0.5)], [v("Value")])
        case .postOutput:
            return s("Post output", [wired("Color", .color)], [])
        default: // .hlsl: its sockets come from the node (GraphNode.spec)
            return s("HLSL", [], [v("Result")], [])
        }
    }
}

// MARK: - The HLSL node

/// What typed code is given and gives back.
extension GraphNode {
    /// An input of an HLSL node. A texture has no socket: it's picked on the node.
    struct CodeInput: Equatable {
        enum Kind: String, CaseIterable { case value = "Value", vector = "Vector", color = "Color", texture = "Texture" }
        var name: String
        var kind: Kind
    }

    static let codeResults: [SocketType] = [.value, .vector, .color]
    static let starterCode = "// Return one number for a Value, three for a Vector, four for a Color.\nreturn frac(UV.x * 8.0);"

    var code: String {
        get { if case .option(let text)? = params["code"] { return text } else { return Self.starterCode } }
        set { params["code"] = .option(newValue) }
    }

    var codeResult: SocketType {
        get {
            if case .option(let raw)? = params["result"] { return SocketType(rawValue: raw) ?? .value }
            return .value
        }
        set { params["result"] = .option(newValue.rawValue) }
    }

    /// Sockets first, then textures, each in the order they were made.
    var codeInputs: [CodeInput] {
        pins.map { CodeInput(name: $0.name, kind: $0.type == .value ? .value : $0.type == .vector ? .vector : .color) }
            + textureNames.map { CodeInput(name: $0, kind: .texture) }
    }

    /// The names of the texture inputs. Kept in one setting so they keep their order.
    var textureNames: [String] {
        get {
            guard case .option(let list)? = params["textures"], !list.isEmpty else { return [] }
            return list.split(separator: ",").map(String.init)
        }
        set { params["textures"] = newValue.isEmpty ? nil : .option(newValue.joined(separator: ",")) }
    }

    /// The setting that holds what a texture input reads: a picture, or the name of one of the layers' maps.
    static func textureKey(_ name: String) -> String { "texture:" + name }

    var codeSpec: NodeSpec {
        NodeSpec(kind: .hlsl, label: name ?? "HLSL", category: .shader, inputs: pins.map(\.socket),
                 outputs: [SocketSpec("Result", codeResult)], params: [])
    }
}
