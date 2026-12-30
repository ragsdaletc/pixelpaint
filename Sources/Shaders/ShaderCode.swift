import Foundation
import simd

/// A shader graph as code. It's written once, in HLSL that Metal takes too (ShaderBridge), so what the view
/// shows is what gets exported. Numbers stay out of the text as marks: the view reads them from a buffer, which
/// lets them change without compiling again, and the export writes them in (ShaderCode.Dialect).
struct ShaderCode {
    /// Unreal runs each of these apart from the others, so each is a piece of code of its own.
    enum Stage: Int, CaseIterable {
        case offset, normal, surface
        /// Every node's result, for the pictures on the nodes and the preview.
        case nodes
        /// The finished picture of the whole view.
        case post
    }

    enum Kind: Int {
        case float = 1, float2, float3, float4
        var text: String { ["float", "float2", "float3", "float4"][rawValue - 1] }
    }

    /// What the code is told about the point it runs for. The names are the ones typed code can use.
    enum Given: String, CaseIterable {
        case uv = "UV", time = "Time", position = "Position", worldPosition = "WorldPosition"
        /// Pictures projected onto a model are measured from the middle of the whole model, not of one object.
        case modelPoint = "ModelPoint", worldNormal = "WorldNormal", objectNormal = "ObjectNormal"
        case surfaceDirection = "SurfaceDirection", cameraDirection = "CameraDirection", cameraDistance = "CameraDistance"
        case textureSize = "TextureSize"

        var kind: Kind {
            switch self {
            case .uv, .textureSize: return .float2
            case .time, .cameraDistance: return .float
            default: return .float3
            }
        }
        /// Differs over the model in a way a flat square can't show.
        var needsModel: Bool { self != .uv && self != .time && self != .textureSize }
        /// The names typed code can use there. A post process doesn't know points of the model.
        static func names(in use: GraphUse) -> [String] {
            allCases.filter { use != .post || !$0.needsModel }.map(\.rawValue)
        }
    }

    /// A number the code reads.
    struct Value: Equatable {
        enum Form { case float, float2, float3, float4, int, uint }
        var number: SIMD4<Float>
        var form: Form
        /// Its name in exported code when it's starred.
        var name: String?
    }

    /// A picture of the graph's own, beside the layers' maps.
    struct Picture: Equatable {
        enum Source: Equatable {
            case none
            case image(UUID)
            /// One of the painted layers' maps, by the name in NodeCatalog.layerPins.
            case map(String)
        }
        var source: Source
        /// Read as numbers instead of colors.
        var data: Bool
        var name: String
    }

    struct Line {
        var text: String
        var node: UUID?
    }

    /// Typed code, as a function next to the shared ones.
    struct Typed {
        var node: UUID
        var name: String
        var header: String
        var body: String
    }

    struct Result {
        var pin: String
        var text: String
        var kind: Kind
    }

    struct Problem: Equatable {
        /// The node's id in the flattened graph.
        var node: UUID?
        /// The line of an HLSL node's code.
        var line: Int?
        var message: String
    }

    /// The code of one stage.
    struct Piece {
        var lines: [Line] = []
        var results: [Result] = []
        var functions: Set<String> = []
        var typed: [Typed] = []
        var given: Set<Given> = []
        /// Which of the painted layers' values it starts from.
        var layers: Set<String> = []
        /// The layers' maps it reads at places of its own.
        var maps: Set<String> = []
        /// The ones that typed code reads. It gets the whole texture, whatever is packed into it.
        var wholeMaps: Set<String> = []
        var pictures: Set<Int> = []
        var values: Set<Int> = []
        /// For `.nodes`: what each result needs to know, and which output it shows.
        var outputs: [NodeOutput] = []
    }

    struct NodeOutput {
        var ref: OutputRef
        var type: SocketType
        var needs: Set<Given>
    }

    enum Pin: Equatable {
        /// What the graph starts from, unchanged: the painted layers, or the finished picture.
        case layer
        /// Nothing is connected or typed.
        case empty
        case changed
    }

    private(set) var pieces: [Stage: Piece] = [:]
    private(set) var pins: [String: Pin] = [:]
    private(set) var values: [Value] = []
    private(set) var pictures: [Picture] = []
    private(set) var problems: [Problem] = []
    /// Where the graph runs.
    let use: GraphUse
    /// Material shaders work in linear light, so pictures are made linear as they're read. A post process gets
    /// colors as they're shown on screen.
    let linear: Bool

    /// Pictures of its own a shader can read, beside the layers' maps.
    static let pictureLimit = 6

    /// `every` writes a stage with the result of every node, for the node workspace.
    init(_ graph: NodeGraph, for use: GraphUse = .material, palette: [SIMD4<Float>] = [], linear: Bool? = nil, every: Bool = false) {
        self.use = use
        let light = linear ?? (use != .post)
        self.linear = light
        let expanded = graph.expandedForEvaluation()
        let writer = ShaderWriter(expanded.graph, for: use, labels: ShaderCode.labels(graph), linear: light, palette: palette)
        if let out = expanded.graph.outputNode, use == .post, out.kind == .postOutput {
            let state = writer.state("Color", of: out)
            pins["Color"] = state
            if state == .changed { pieces[.post] = writer.write(.post, out, ["Color"]) }
        } else if let out = expanded.graph.outputNode, use != .post, out.kind == .materialOutput {
            for pin in NodeCatalog.materialPins { pins[pin] = writer.state(pin, of: out) }
            func changed(_ wanted: (String) -> Bool) -> [String] {
                NodeCatalog.materialPins.filter { pins[$0] == .changed && wanted($0) }
            }
            for stage in [Stage.offset, .normal, .surface] {
                let list = changed { ShaderCode.stage(of: $0) == stage }
                if !list.isEmpty { pieces[stage] = writer.write(stage, out, list) }
            }
        }
        if every { pieces[.nodes] = writer.writeAll() }
        values = writer.values
        pictures = writer.pictures
        problems = writer.problems
        if pictures.count > Self.pictureLimit {
            problems.append(Problem(node: nil, line: nil,
                                    message: "A shader can read up to \(Self.pictureLimit) pictures of its own."))
        }
    }

    static func stage(of pin: String) -> Stage { pin == "Position offset" ? .offset : pin == "Normal" ? .normal : .surface }

    static func kind(of pin: String) -> Kind {
        ["Base color", "Emissive", "Normal", "Position offset", "Color"].contains(pin) ? .float3 : .float
    }

    /// Changes by itself, so the view has to keep drawing.
    var usesTime: Bool { pieces.contains { $0.value.given.contains(.time) } }
    /// Moves what's drawn of the model.
    var offsets: Bool { pieces[.offset] != nil }
    /// The model's movement follows what's painted.
    var offsetReadsLayers: Bool { pieces[.offset].map { !$0.layers.isEmpty || !$0.maps.isEmpty } ?? false }
    /// Asks which way the things in the picture face, which the view only keeps when it's needed.
    var readsNormals: Bool {
        let called = pieces.reduce(into: Set<String>()) { $0.formUnion($1.value.functions) }
        return ShaderLibrary.closure(called).contains { $0.name == "SceneNormal" }
    }
    /// Nodes that hold typed code.
    var hasTypedCode: Bool { pieces.contains { !$0.value.typed.isEmpty } }

    // MARK: Starred values

    /// A name for each starred value, by the flattened node that holds it and the setting's name.
    static func labels(_ graph: NodeGraph) -> [UUID: [String: String]] {
        var out: [UUID: [String: String]] = [:]
        func visit(_ g: NodeGraph, _ path: [UUID]) {
            for n in g.nodes {
                if n.kind == .group, let sub = n.subgraph { visit(sub, path + [n.id]) }
                guard !n.exposed.isEmpty else { continue }
                let spec = n.spec
                let title = n.kind == .materialOutput ? "Material" : spec.label
                func set(_ id: UUID, _ param: String, _ label: String) {
                    let name = label == title ? title : title + " " + label
                    out[NodeGraph.flatID(id, path: path), default: [:]][param] = ShaderText.identifier(name)
                }
                for key in n.exposed {
                    guard let slash = key.firstIndex(of: "/") else { continue }
                    let param = String(key[key.index(after: slash)...])
                    guard param.hasPrefix("in:") else {
                        set(n.id, param, spec.params.first { $0.name == param }?.label ?? param)
                        continue
                    }
                    let socket = String(param.dropFirst(3))
                    // A pin's parts live on a hidden node, and so does what's typed into a group.
                    if let (pin, part) = NodeSockets.parent(of: socket) {
                        guard let type = spec.inputs.first(where: { $0.name == pin })?.type,
                              let i = NodeSockets.components(type).firstIndex(of: part) else { continue }
                        let hidden: NodeKind = type == .vector ? .combineVector : .combineColor
                        set(.derived(from: n.id, salt: "in:" + pin), "in:" + hidden.spec.inputs[i].name, pin + " " + part)
                    } else if n.kind == .group {
                        guard let type = spec.inputs.first(where: { $0.name == socket })?.type, type != .vector else { continue }
                        set(.derived(from: n.id, salt: "gin:" + socket), type == .value ? "value" : "color", socket)
                    } else {
                        set(n.id, param, socket)
                    }
                }
            }
        }
        visit(graph, [])
        return out
    }

    // MARK: Marks

    /// A mark in the code that stands for value `i`, or for one of the layers' maps.
    static func mark(_ i: Int) -> String { "\u{E000}\(i)\u{E001}" }
    static func mark(map: String, whole: Bool = false) -> String { "\u{E002}\(whole ? "!" : "")\(map)\u{E003}" }
    static func mark(part map: String) -> String { "\u{E004}\(map)\u{E005}" }

    /// What the marks become in one of the languages.
    struct Dialect {
        var value: (Int, Value) -> String
        /// The two words that name a layer map and how it's read: "RoughnessMap, RoughnessMapSampler".
        /// `whole`: for typed code, which can't be told about other maps packed into it.
        var map: (_ pin: String, _ whole: Bool) -> String
        /// Where a map with one number keeps it: ".r".
        var part: (String) -> String
    }

    func text(_ line: String, _ d: Dialect) -> String { Self.text(line, d, values) }

    static func text(_ line: String, _ d: Dialect, _ values: [Value]) -> String {
        guard line.unicodeScalars.contains(where: { (0xE000...0xE005).contains($0.value) }) else { return line }
        var out = "", held = ""
        var open = false
        for u in line.unicodeScalars {
            switch u.value {
            case 0xE000, 0xE002, 0xE004:
                open = true
                held = ""
            case 0xE001:
                open = false
                if let i = Int(held), values.indices.contains(i) { out += d.value(i, values[i]) }
            case 0xE003:
                open = false
                out += held.hasPrefix("!") ? d.map(String(held.dropFirst()), true) : d.map(held, false)
            case 0xE005:
                open = false
                out += d.part(held)
            default:
                if open { held.unicodeScalars.append(u) } else { out.unicodeScalars.append(u) }
            }
        }
        return out
    }
}
