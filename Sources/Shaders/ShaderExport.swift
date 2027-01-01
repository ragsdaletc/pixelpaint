import Foundation
import simd

/// A material's shader or the post process as text for Unreal: the code of a Custom node, with what to connect to it in front.
/// The steps in the middle are the ones the view runs. What's added turns Unreal's axes and centimeters into the
/// app's, and reads the textures the way the Unreal preset packs them.
/// UnrealPaste.swift makes nodes to paste out of it, UnrealGraph.swift keeps the graph's nodes apart.
struct ShaderExport {
    /// The code of one Custom node.
    struct Node: Equatable {
        var stage: ShaderCode.Stage
        /// What to call its file, after the material's name. Empty for the main one.
        var suffix: String
        var inputs: [Input]
        /// The first is what the node returns. The rest are additional outputs.
        var outputs: [Output]
        /// Everything that goes into the node's Code.
        var code: String
        /// The same, below lines that say how to set the node up.
        var text: String
    }

    struct Input: Equatable {
        var name: String
        var from: Source
        /// What to connect to it.
        var source: String { from.text }
    }

    /// The nodes of Unreal's that an input can come from.
    enum Source: Equatable {
        case uv, time, cameraPosition, cameraVector, vertexNormal, pixelNormal, worldPosition, localPosition
        /// The low or the far corner of the object.
        case bounds(far: Bool)
        case number(Float, whole: Bool)
        case color(SIMD4<Float>)
        /// The fourth number of the color with this name.
        case alpha(of: String, SIMD4<Float>)
        case texture(file: String, settings: String, normal: Bool)
        /// One of Unreal's own pictures of the scene.
        case scene(String)

        var text: String {
            let excluding = "Absolute World Position (Excluding Material Offsets)"
            switch self {
            case .uv: return "Texture Coordinate"
            case .time: return "Time"
            case .cameraPosition: return "Camera Position"
            case .cameraVector: return "Camera Vector"
            case .vertexNormal: return "VertexNormalWS"
            case .pixelNormal: return "PixelNormalWS"
            case .worldPosition: return excluding
            case .localPosition: return excluding + ", through Transform Position, Absolute World Space to Local Space"
            case .bounds(let far): return "Object Local Bounds, " + (far ? "Max" : "Min")
            case .number(let x, let whole): return "Scalar Parameter, " + (whole ? ShaderExport.whole(x) : ShaderExport.literal(x))
            case .color(let c):
                return "Vector Parameter, its RGB: " + [c.x, c.y, c.z].map(ShaderExport.literal).joined(separator: ", ")
            case .alpha(_, let c): return "The same Vector Parameter, its A: " + ShaderExport.literal(c.w)
            case .texture(let file, let settings, _): return "Texture Object of \(file)" + settings
            case .scene(let id): return "Scene Texture, set to \(id). The code reads it by itself, and only needs the node to be there"
            }
        }
    }

    struct Output: Equatable {
        var pin: String
        var name: String
        var kind: ShaderCode.Kind
    }

    /// How the material's textures are called, and what can't be seen from the graph.
    struct Setup {
        var name: String
        /// What the names of the exported textures start with.
        var prefix: String
        var size: SIMD2<Float> = SIMD2(512, 512)
        var emissiveStrength: Float = 1
        /// The material's texture style is Smooth.
        var smooth = false

        /// How to set the Filter of its textures in Unreal. The default there blends, with smaller versions for afar.
        func filter(_ which: String) -> String {
            smooth ? "Leave the Filter of \(which) at the default." : "Set the Filter of \(which) to Nearest."
        }
    }

    private(set) var nodes: [Node] = []
    let code: ShaderCode
    let setup: Setup

    init(_ code: ShaderCode, _ setup: Setup) {
        self.code = code
        self.setup = setup
        for stage in [ShaderCode.Stage.post, .surface, .normal, .offset] {
            if let piece = code.pieces[stage], !piece.results.isEmpty { nodes.append(Self.node(stage, piece, code, setup)) }
        }
    }

    // MARK: One node

    private static func node(_ stage: ShaderCode.Stage, _ piece: ShaderCode.Piece, _ code: ShaderCode, _ setup: Setup) -> Node {
        let body = Self.body(stage, piece, Tables(values: code.values, pictures: code.pictures), setup, pushes: stage == .offset)
        let suffix = stage == .offset ? "Position offset" : stage == .normal && code.pieces[.surface] != nil ? "Normal" : ""
        return Node(stage: stage, suffix: suffix, inputs: body.inputs, outputs: body.outputs, code: body.text,
                    text: head(stage, body.inputs, body.outputs, code, setup) + "\n" + body.text)
    }

    /// The numbers and pictures that pieces of code share.
    struct Tables {
        var values: [ShaderCode.Value]
        var pictures: [ShaderCode.Picture]
    }

    /// What goes into a Custom node.
    struct Body {
        var inputs: [Input]
        var outputs: [Output]
        var text: String
    }

    /// `pushes`: the result moves the model, so it's turned into Unreal's directions and centimeters.
    static func body(_ stage: ShaderCode.Stage, _ piece: ShaderCode.Piece, _ code: Tables, _ setup: Setup, pushes: Bool) -> Body {
        var inputs: [Input] = []
        func need(_ name: String, _ source: Source) {
            if !inputs.contains(where: { $0.name == name }) { inputs.append(Input(name: name, from: source)) }
        }
        var lines: [String] = []

        // The shared functions, and the typed code.
        let functions = ShaderLibrary.closure(piece.functions)
        if !functions.isEmpty || !piece.typed.isEmpty {
            lines.append("struct PixelPaint")
            lines.append("{")
            var blocks = functions.map(\.text)
            for typed in piece.typed { blocks.append(typed.header + "\n{\n" + typed.body + "\n}") }
            for (i, block) in blocks.enumerated() {
                if i > 0 { lines.append("") }
                // Typed code can have comments and text of any shape, so its lines only move to the right.
                lines += block.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { $0.isEmpty ? "" : "    " + $0 }
            }
            lines.append("};")
            lines.append("PixelPaint Paint;")
            lines.append("")
        }

        let start = lines.count
        lines += stage == .post ? given(piece, functions.map(\.name), need) : given(piece, stage, setup, pushes, need)
        for pin in NodeCatalog.layerPins where piece.layers.contains(pin) {
            let (map, part) = texture(pin)
            need(map, source(pin, setup))
            let read = stage == .offset ? "Texture2DSampleLevel(\(map), \(map)Sampler, UV, 0.0)" : "Texture2DSample(\(map), \(map)Sampler, UV)"
            let name = ShaderWriter.layerName(pin)
            switch pin {
            case "Base color": lines.append("float4 \(name) = float4(\(read).rgb, 1.0);")
            case "Emissive":
                let strength = setup.emissiveStrength == 1 ? "" : " * " + literal(setup.emissiveStrength)
                lines.append("float4 \(name) = float4(\(read).rgb\(strength), 1.0);")
            case "Normal":
                // Unreal keeps two of a normal map's three numbers. The third follows from them.
                lines.append("float3 \(name) = float3(\(read).xy * 2.0 - 1.0, 0.0);")
                lines.append("\(name).z = sqrt(saturate(1.0 - dot(\(name).xy, \(name).xy)));")
            default: lines.append("float \(name) = \(read)\(part);")
            }
        }
        for pin in NodeCatalog.layerPins where piece.maps.contains(pin) { need(texture(pin).map, source(pin, setup)) }
        for pin in NodeCatalog.layerPins where piece.wholeMaps.contains(pin) {
            need(ShaderWriter.mapName(pin), wholeSource(pin, setup))
        }
        for i in piece.pictures.sorted() where code.pictures.indices.contains(i) {
            let picture = code.pictures[i]
            // A post process works with colors as they look on screen, so nothing may make them linear.
            need(picture.name, .texture(file: file(picture, setup), settings: ", sRGB " + (picture.data || stage == .post ? "off" : "on"),
                                        normal: false))
        }
        for i in piece.values.sorted() where code.values.indices.contains(i) {
            guard let name = code.values[i].name else { continue }
            need(name, parameter(code.values[i]))
            // Unreal's Vector Parameter has no output with all four numbers.
            if code.values[i].form == .float4 {
                need(alpha(name, code), .alpha(of: name, code.values[i].number))
            }
        }
        if lines.count > start { lines.append("") }

        let dialect = ShaderCode.Dialect(value: { _, v in number(v, code) }, map: { pin, whole in
            let name = whole ? ShaderWriter.mapName(pin) : texture(pin).map
            return name + ", " + name + "Sampler"
        }, part: { texture($0).part })
        for line in piece.lines { lines.append(ShaderCode.text(line.text, dialect, code.values)) }

        // Unreal has no way to leave the first one out, so it's what comes back from the code.
        let outputs = piece.results.map { Output(pin: $0.pin, name: ShaderText.identifier($0.pin), kind: $0.kind) }
        if piece.results.count > 1, !piece.lines.isEmpty { lines.append("") }
        for (result, output) in zip(piece.results, outputs).dropFirst() {
            lines.append("\(output.name) = \(ShaderCode.text(result.text, dialect, code.values));")
        }
        let first = ShaderCode.text(piece.results[0].text, dialect, code.values)
        if pushes {
            // The app measures a push in the object's largest size, along its axes.
            need("BoundsMin", .bounds(far: false))
            need("BoundsMax", .bounds(far: true))
            lines.append("float3 PushSize = BoundsMax - BoundsMin;")
            lines.append("PushSize.x = length(TransformLocalVectorToWorld(Parameters, float3(PushSize.x, 0.0, 0.0)));")
            lines.append("PushSize.y = length(TransformLocalVectorToWorld(Parameters, float3(0.0, PushSize.y, 0.0)));")
            lines.append("PushSize.z = length(TransformLocalVectorToWorld(Parameters, float3(0.0, 0.0, PushSize.z)));")
            lines.append("return mul((\(first)) * float3(1.0, -1.0, 1.0), ObjectTurn) * max(PushSize.x, max(PushSize.y, PushSize.z));")
        } else {
            lines.append("return \(first);")
        }

        return Body(inputs: inputs, outputs: outputs, text: lines.joined(separator: "\n") + "\n")
    }

    // MARK: What the code is told about the point

    private static func given(_ piece: ShaderCode.Piece, _ stage: ShaderCode.Stage, _ setup: Setup, _ pushes: Bool,
                              _ need: (String, Source) -> Void) -> [String] {
        let has = piece.given
        var lines: [String] = []
        let flip = " * float3(1.0, -1.0, 1.0)"
        if has.contains(.uv) || !piece.layers.isEmpty { need("UV", .uv) }
        if has.contains(.time) { need("Time", .time) }
        if has.contains(.textureSize) {
            lines.append("float2 TextureSize = float2(\(literal(setup.size.x)), \(literal(setup.size.y)));")
        }
        if has.contains(.position) || has.contains(.modelPoint) {
            need("LocalPosition", .localPosition)
            need("BoundsMin", .bounds(far: false))
            need("BoundsMax", .bounds(far: true))
            lines.append("float3 BoundsSize = BoundsMax - BoundsMin;")
        }
        if has.contains(.position) {
            // A side without any depth counts as its middle.
            lines.append("float3 Position = saturate((LocalPosition - BoundsMin + 0.00005) / (BoundsSize + 0.0001));")
            lines.append("Position.y = 1.0 - Position.y;")
        }
        if has.contains(.modelPoint) {
            lines.append("float3 ModelPoint = (LocalPosition - 0.5 * (BoundsMin + BoundsMax))\(flip)"
                         + " / max(BoundsSize.x, max(BoundsSize.y, max(BoundsSize.z, 0.0001)));")
        }
        if has.contains(.cameraDistance) {
            need("CameraPosition", .cameraPosition)
            need("WorldPosition", .worldPosition)
            lines.append("float CameraDistance = distance(CameraPosition, WorldPosition) / 100.0;")
        }
        // Unreal has no Camera Vector while it moves the model's points.
        if has.contains(.cameraDirection), stage == .offset {
            need("CameraPosition", .cameraPosition)
            need("WorldPosition", .worldPosition)
            lines.append("float3 CameraDirection = normalize(CameraPosition - WorldPosition);")
        }
        if has.contains(.worldPosition) {
            need("WorldPosition", .worldPosition)
            lines.append("WorldPosition = WorldPosition\(flip) / 100.0;")
        }
        // A picture projected onto the model turns with it.
        let turnsNormal = has.contains(.worldNormal) && has.contains(.modelPoint)
        if pushes || turnsNormal || !has.isDisjoint(with: [.objectNormal, .surfaceDirection, .cameraDirection]) {
            // Unreal's own way from world to local divides by the object's scale, which bends directions.
            // Its normals are turned with the object and never scaled.
            lines.append("float3x3 ObjectTurn = float3x3(normalize(TransformLocalVectorToWorld(Parameters, float3(1.0, 0.0, 0.0))),")
            lines.append("                               normalize(TransformLocalVectorToWorld(Parameters, float3(0.0, 1.0, 0.0))),")
            lines.append("                               normalize(TransformLocalVectorToWorld(Parameters, float3(0.0, 0.0, 1.0))));")
        }
        if has.contains(.worldNormal) {
            need("WorldNormal", .vertexNormal)
            lines.append("WorldNormal = " + (turnsNormal ? "mul(ObjectTurn, WorldNormal)" : "WorldNormal") + "\(flip);")
        }
        if has.contains(.objectNormal) {
            need("ObjectNormal", .vertexNormal)
            lines.append("ObjectNormal = mul(ObjectTurn, ObjectNormal)\(flip);")
        }
        if has.contains(.surfaceDirection) {
            // Unreal knows the painted normal only after the Normal pin is done.
            need("SurfaceDirection", stage == .surface ? .pixelNormal : .vertexNormal)
            lines.append("SurfaceDirection = mul(ObjectTurn, SurfaceDirection)\(flip);")
        }
        if has.contains(.cameraDirection) {
            if stage != .offset { need("CameraDirection", .cameraVector) }
            lines.append("CameraDirection = mul(ObjectTurn, CameraDirection)\(flip);")
        }
        return lines
    }

    /// The same for a post process.
    private static func given(_ piece: ShaderCode.Piece, _ functions: [String], _ need: (String, Source) -> Void) -> [String] {
        var lines: [String] = []
        // Unreal only lets code read the picture when one of its own nodes for that is part of the material.
        if functions.contains("SceneColor") { need("ColorNode", .scene("PostProcessInput0")) }
        if functions.contains("SceneDepth") { need("DepthNode", .scene("SceneDepth")) }
        if functions.contains("SceneNormal") { need("NormalNode", .scene("WorldNormal")) }
        if piece.given.contains(.uv) { lines.append("float2 UV = GetViewportUV(Parameters);") }
        if piece.given.contains(.time) { need("Time", .time) }
        if piece.given.contains(.textureSize) {
            lines.append("float2 TextureSize = GetSceneTextureViewSize(PPI_PostProcessInput0).xy;")
        }
        return lines
    }

    // MARK: Textures

    /// Where a layer's map is in the Unreal preset's files: the input it comes in by, and the part of it.
    static func texture(_ pin: String) -> (map: String, part: String) {
        switch pin {
        case "AO": return ("ORMMap", ".r")
        case "Roughness": return ("ORMMap", ".g")
        case "Metallic": return ("ORMMap", ".b")
        case "Opacity", "Height": return (ShaderWriter.mapName(pin), ".r")
        default: return (ShaderWriter.mapName(pin), "")
        }
    }

    static func source(_ pin: String, _ setup: Setup) -> Source {
        func map(_ suffix: String, _ settings: String = "", normal: Bool = false) -> Source {
            .texture(file: "\(setup.prefix)_\(suffix).png", settings: settings, normal: normal)
        }
        switch pin {
        case "AO", "Roughness", "Metallic": return map("ORM", ", sRGB off")
        case "Base color": return map("BaseColor")
        case "Emissive": return map("Emissive")
        case "Normal": return map("Normal", ", Compression Normalmap", normal: true)
        default: return map(pin, ", sRGB off")
        }
    }

    /// Typed code reads a whole texture, so it needs one with nothing else packed into it.
    private static func wholeSource(_ pin: String, _ setup: Setup) -> Source {
        switch pin {
        case "Base color", "Emissive", "Opacity", "Height": return source(pin, setup)
        case "Normal":
            return .texture(file: "\(setup.prefix)_Normal.png", settings: ", Compression VectorDisplacementmap, which keeps its blue", normal: false)
        default: return .texture(file: "\(setup.prefix)_\(pin).png", settings: ", sRGB off", normal: false)
        }
    }

    /// The maps that the Unreal preset packs or leaves out, and the code reads by themselves. The export adds them.
    static func ownMaps(_ code: ShaderCode) -> [String] {
        NodeCatalog.layerPins.filter { pin in
            code.pieces.contains { stage, piece in
                guard stage != .nodes else { return false }
                if pin == "Height" { return piece.layers.contains(pin) || piece.maps.contains(pin) || piece.wholeMaps.contains(pin) }
                return ["AO", "Roughness", "Metallic"].contains(pin) && piece.wholeMaps.contains(pin)
            }
        }
    }

    static func file(_ picture: ShaderCode.Picture, _ setup: Setup) -> String { "\(setup.prefix)_\(picture.name).png" }

    // MARK: Numbers

    private static func parameter(_ v: ShaderCode.Value) -> Source {
        switch v.form {
        case .float: return .number(v.number.x, whole: false)
        case .int, .uint: return .number(v.number.x, whole: true)
        case .float2, .float3, .float4: return .color(v.number)
        }
    }

    /// The input for the fourth number of a starred color.
    private static func alpha(_ name: String, _ code: Tables) -> String {
        var out = name + "Alpha"
        while code.values.contains(where: { $0.name == out }) || code.pictures.contains(where: { $0.name == out }) { out += "_" }
        return out
    }

    private static func number(_ v: ShaderCode.Value, _ code: Tables) -> String {
        let n = v.number
        if let name = v.name {
            switch v.form {
            case .int: return "int(round(\(name)))"
            case .uint: return "uint(round(\(name)))"
            case .float4: return "float4(\(name), \(alpha(name, code)))"
            default: return name
            }
        }
        switch v.form {
        case .float: return literal(n.x)
        case .float2: return "float2(\(literal(n.x)), \(literal(n.y)))"
        case .float3: return "float3(\(literal(n.x)), \(literal(n.y)), \(literal(n.z)))"
        case .float4: return "float4(\(literal(n.x)), \(literal(n.y)), \(literal(n.z)), \(literal(n.w)))"
        case .int: return whole(n.x)
        case .uint: return whole(n.x) + "u"
        }
    }

    fileprivate static func whole(_ x: Float) -> String { x.isFinite ? String(Int(max(-1e9, min(1e9, x)).rounded())) : "0" }

    /// Six digits, and always a point, so nothing is taken for a whole number.
    static func literal(_ x: Float) -> String {
        guard x.isFinite else { return "0.0" }
        let text = String(format: "%.6g", Double(x))
        if text == "-0" { return "0.0" }
        return text.contains(".") || text.contains("e") ? text : text + ".0"
    }

    // MARK: The lines in front

    private static func type(_ kind: ShaderCode.Kind) -> String { "CMOT Float \(kind.rawValue)" }

    private static func head(_ stage: ShaderCode.Stage, _ inputs: [Input], _ outputs: [Output], _ code: ShaderCode, _ setup: Setup) -> String {
        var out = [setup.name.replacingOccurrences(of: "\n", with: " ") + (stage == .offset ? ", position offset" : stage == .normal ? ", normal" : "")
                   + (stage == .post ? ": a post process" : ": a material shader") + " made in PixelPaint, for Unreal Engine", ""]
        var step = 0
        func add(_ text: String) {
            step += 1
            out.append("\(step). \(text)")
        }
        if stage == .post {
            add("Make a material. Set its Material Domain to Post Process and its Blendable Location to Scene Color After Tonemapping.")
        }
        add("Add a Custom node to \(stage == .post ? "it" : "a material") and copy this whole file into its Code.")
        let first = outputs[0]
        switch stage {
        case .offset:
            add("Output Type: \(type(first.kind)). Connect it to World Position Offset.")
        default:
            add("Output Type: \(type(first.kind)). Connect it to \(unreal(first.pin)).")
        }
        if outputs.count > 1 {
            add("Additional Outputs, by name. Connect each to the pin after it.")
            out += columns(outputs.dropFirst().map { ($0.name, "\(type($0.kind)), to \(unreal($0.pin))") })
        }
        if !inputs.isEmpty {
            add("Inputs, by name, and what to connect to them.")
            out += columns(inputs.map { ($0.name, $0.source) })
        }
        if stage != .offset {
            let layers = NodeCatalog.materialPins.filter { code.pins[$0] == .layer }
            if !layers.isEmpty, stage == .surface || code.pieces[.surface] == nil {
                add("These come straight from the exported textures: " + layers.map(unreal).joined(separator: ", ") + ".")
            }
        }
        if inputs.contains(where: { $0.name.hasSuffix("Map") }) {
            add("Export the painted textures with the Unreal preset. " + setup.filter("every texture here"))
        }
        if stage == .post {
            add("Add the material to a camera or a Post Process Volume, under Post Process Materials.")
            if inputs.contains(where: { $0.name == "DepthNode" || $0.name == "NormalNode" }) {
                out += ["", flicker]
            }
        }
        return out.map { $0.isEmpty ? "//" : "// " + $0 }.joined(separator: "\n") + "\n"
    }

    static let flicker = "If lines flicker, that's from Unreal's anti-aliasing, which moves the scene a little in every frame. FXAA doesn't."

    static func columns(_ rows: [(String, String)]) -> [String] {
        let width = (rows.map { $0.0.count }.max() ?? 0) + 2
        return rows.map { "   " + $0.0.padding(toLength: width, withPad: " ", startingAt: 0) + $0.1 }
    }

    /// The pin's name in Unreal's material.
    static func unreal(_ pin: String) -> String {
        switch pin {
        case "Base color": return "Base Color"
        case "Emissive", "Color": return "Emissive Color"
        case "AO": return "Ambient Occlusion"
        case "Opacity": return "Opacity or Opacity Mask"
        case "Position offset": return "World Position Offset"
        default: return pin
        }
    }
}
