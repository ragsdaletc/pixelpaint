import Foundation
import simd

/// A material's shader or the post process as text for Unreal: the code of a Custom node, with what to connect to it in front.
/// The steps in the middle are the ones the view runs. What's added turns Unreal's axes and centimeters into the
/// app's, and reads the textures the way the Unreal preset packs them.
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
        /// What to connect to it.
        var source: String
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
    }

    private(set) var nodes: [Node] = []

    init(_ code: ShaderCode, _ setup: Setup) {
        for stage in [ShaderCode.Stage.post, .surface, .normal, .offset] {
            if let piece = code.pieces[stage], !piece.results.isEmpty { nodes.append(Self.node(stage, piece, code, setup)) }
        }
    }

    // MARK: One node

    private static func node(_ stage: ShaderCode.Stage, _ piece: ShaderCode.Piece, _ code: ShaderCode, _ setup: Setup) -> Node {
        var inputs: [Input] = []
        func need(_ name: String, _ source: String) {
            if !inputs.contains(where: { $0.name == name }) { inputs.append(Input(name: name, source: source)) }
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
        lines += stage == .post ? given(piece, functions.map(\.name), need) : given(piece, stage, setup, need)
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
            need(picture.name, "Texture Object of \(file(picture, setup)), sRGB " + (picture.data ? "off" : "on"))
        }
        for i in piece.values.sorted() where code.values.indices.contains(i) {
            guard let name = code.values[i].name else { continue }
            need(name, parameter(code.values[i]))
            // Unreal's Vector Parameter has no output with all four numbers.
            if code.values[i].form == .float4 {
                need(alpha(name, code), "The same Vector Parameter, its A: \(literal(code.values[i].number.w))")
            }
        }
        if lines.count > start { lines.append("") }

        let dialect = ShaderCode.Dialect(value: { _, v in number(v, code) }, map: { pin, whole in
            let name = whole ? ShaderWriter.mapName(pin) : texture(pin).map
            return name + ", " + name + "Sampler"
        }, part: { texture($0).part })
        for line in piece.lines { lines.append(code.text(line.text, dialect)) }

        // Unreal has no way to leave the first one out, so it's what comes back from the code.
        let outputs = piece.results.map { Output(pin: $0.pin, name: ShaderText.identifier($0.pin), kind: $0.kind) }
        if piece.results.count > 1, !piece.lines.isEmpty { lines.append("") }
        for (result, output) in zip(piece.results, outputs).dropFirst() {
            lines.append("\(output.name) = \(code.text(result.text, dialect));")
        }
        let first = code.text(piece.results[0].text, dialect)
        if stage == .offset {
            // The app measures a push in the object's largest size, along its axes.
            need("BoundsMin", bounds("Min"))
            need("BoundsMax", bounds("Max"))
            lines.append("float3 PushSize = BoundsMax - BoundsMin;")
            lines.append("PushSize.x = length(TransformLocalVectorToWorld(Parameters, float3(PushSize.x, 0.0, 0.0)));")
            lines.append("PushSize.y = length(TransformLocalVectorToWorld(Parameters, float3(0.0, PushSize.y, 0.0)));")
            lines.append("PushSize.z = length(TransformLocalVectorToWorld(Parameters, float3(0.0, 0.0, PushSize.z)));")
            lines.append("return mul((\(first)) * float3(1.0, -1.0, 1.0), ObjectTurn) * max(PushSize.x, max(PushSize.y, PushSize.z));")
        } else {
            lines.append("return \(first);")
        }

        let suffix = stage == .offset ? "Position offset" : stage == .normal && code.pieces[.surface] != nil ? "Normal" : ""
        let text = lines.joined(separator: "\n") + "\n"
        return Node(stage: stage, suffix: suffix, inputs: inputs, outputs: outputs, code: text,
                    text: head(stage, inputs, outputs, code, setup) + "\n" + text)
    }

    // MARK: What the code is told about the point

    private static func given(_ piece: ShaderCode.Piece, _ stage: ShaderCode.Stage, _ setup: Setup,
                              _ need: (String, String) -> Void) -> [String] {
        let has = piece.given
        var lines: [String] = []
        let excluding = "Absolute World Position (Excluding Material Offsets)"
        let flip = " * float3(1.0, -1.0, 1.0)"
        if has.contains(.uv) || !piece.layers.isEmpty { need("UV", "Texture Coordinate") }
        if has.contains(.time) { need("Time", "Time") }
        if has.contains(.textureSize) {
            lines.append("float2 TextureSize = float2(\(literal(setup.size.x)), \(literal(setup.size.y)));")
        }
        if has.contains(.position) || has.contains(.modelPoint) {
            need("LocalPosition", excluding + ", through Transform Position, Absolute World Space to Local Space")
            need("BoundsMin", bounds("Min"))
            need("BoundsMax", bounds("Max"))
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
            need("CameraPosition", "Camera Position")
            need("WorldPosition", excluding)
            lines.append("float CameraDistance = distance(CameraPosition, WorldPosition) / 100.0;")
        }
        if has.contains(.worldPosition) {
            need("WorldPosition", excluding)
            lines.append("WorldPosition = WorldPosition\(flip) / 100.0;")
        }
        // A picture projected onto the model turns with it.
        let turnsNormal = has.contains(.worldNormal) && has.contains(.modelPoint)
        if stage == .offset || turnsNormal || !has.isDisjoint(with: [.objectNormal, .surfaceDirection, .cameraDirection]) {
            // Unreal's own way from world to local divides by the object's scale, which bends directions.
            // Its normals are turned with the object and never scaled.
            lines.append("float3x3 ObjectTurn = float3x3(normalize(TransformLocalVectorToWorld(Parameters, float3(1.0, 0.0, 0.0))),")
            lines.append("                               normalize(TransformLocalVectorToWorld(Parameters, float3(0.0, 1.0, 0.0))),")
            lines.append("                               normalize(TransformLocalVectorToWorld(Parameters, float3(0.0, 0.0, 1.0))));")
        }
        if has.contains(.worldNormal) {
            need("WorldNormal", "VertexNormalWS")
            lines.append("WorldNormal = " + (turnsNormal ? "mul(ObjectTurn, WorldNormal)" : "WorldNormal") + "\(flip);")
        }
        if has.contains(.objectNormal) {
            need("ObjectNormal", "VertexNormalWS")
            lines.append("ObjectNormal = mul(ObjectTurn, ObjectNormal)\(flip);")
        }
        if has.contains(.surfaceDirection) {
            // Unreal knows the painted normal only after the Normal pin is done.
            need("SurfaceDirection", stage == .surface ? "PixelNormalWS" : "VertexNormalWS")
            lines.append("SurfaceDirection = mul(ObjectTurn, SurfaceDirection)\(flip);")
        }
        if has.contains(.cameraDirection) {
            need("CameraDirection", "Camera Vector")
            lines.append("CameraDirection = mul(ObjectTurn, CameraDirection)\(flip);")
        }
        return lines
    }

    /// The same for a post process.
    private static func given(_ piece: ShaderCode.Piece, _ functions: [String], _ need: (String, String) -> Void) -> [String] {
        var lines: [String] = []
        // Unreal only lets code read the picture when one of its own nodes for that is part of the material.
        let own = "Scene Texture, set to ", why = ". The code reads it by itself, and only needs the node to be there"
        if functions.contains("SceneColor") { need("ColorNode", own + "PostProcessInput0" + why) }
        if functions.contains("SceneDepth") { need("DepthNode", own + "SceneDepth" + why) }
        if functions.contains("SceneNormal") { need("NormalNode", own + "WorldNormal" + why) }
        if piece.given.contains(.uv) { lines.append("float2 UV = GetViewportUV(Parameters);") }
        if piece.given.contains(.time) { need("Time", "Time") }
        if piece.given.contains(.textureSize) {
            lines.append("float2 TextureSize = GetSceneTextureViewSize(PPI_PostProcessInput0).xy;")
        }
        return lines
    }

    private static func bounds(_ part: String) -> String { "Object Local Bounds, \(part)" }

    // MARK: Textures

    /// Where a layer's map is in the Unreal preset's files: the input it comes in by, and the part of it.
    private static func texture(_ pin: String) -> (map: String, part: String) {
        switch pin {
        case "AO": return ("ORMMap", ".r")
        case "Roughness": return ("ORMMap", ".g")
        case "Metallic": return ("ORMMap", ".b")
        case "Opacity", "Height": return (ShaderWriter.mapName(pin), ".r")
        default: return (ShaderWriter.mapName(pin), "")
        }
    }

    private static func source(_ pin: String, _ setup: Setup) -> String {
        let start = "Texture Object of \(setup.prefix)_"
        switch pin {
        case "AO", "Roughness", "Metallic": return start + "ORM.png, sRGB off"
        case "Base color": return start + "BaseColor.png"
        case "Emissive": return start + "Emissive.png"
        case "Normal": return start + "Normal.png, Compression Normalmap"
        case "Height": return wholeSource(pin, setup)
        default: return start + "\(pin).png, sRGB off"
        }
    }

    /// Typed code reads a whole texture, so it needs one with nothing else packed into it.
    private static func wholeSource(_ pin: String, _ setup: Setup) -> String {
        switch pin {
        case "Base color", "Emissive", "Opacity": return source(pin, setup)
        case "Normal": return "Texture Object of \(setup.prefix)_Normal.png, Compression VectorDisplacementmap, which keeps its blue"
        default: return "Texture Object of \(setup.prefix)_\(pin).png from the export preset One PNG per channel, sRGB off"
        }
    }

    static func file(_ picture: ShaderCode.Picture, _ setup: Setup) -> String { "\(setup.prefix)_\(picture.name).png" }

    // MARK: Numbers

    private static func parameter(_ v: ShaderCode.Value) -> String {
        let n = v.number
        switch v.form {
        case .float: return "Scalar Parameter, \(literal(n.x))"
        case .int, .uint: return "Scalar Parameter, \(whole(n.x))"
        case .float2, .float3, .float4: return "Vector Parameter, its RGB: \(literal(n.x)), \(literal(n.y)), \(literal(n.z))"
        }
    }

    /// The input for the fourth number of a starred color.
    private static func alpha(_ name: String, _ code: ShaderCode) -> String {
        var out = name + "Alpha"
        while code.values.contains(where: { $0.name == out }) || code.pictures.contains(where: { $0.name == out }) { out += "_" }
        return out
    }

    private static func number(_ v: ShaderCode.Value, _ code: ShaderCode) -> String {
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

    private static func whole(_ x: Float) -> String { x.isFinite ? String(Int(max(-1e9, min(1e9, x)).rounded())) : "0" }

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
            add("Export the painted textures with the Unreal preset. Set the Filter of every texture here to Nearest.")
        }
        if stage == .post {
            add("Add the material to a camera or a Post Process Volume, under Post Process Materials.")
            if inputs.contains(where: { $0.name == "DepthNode" || $0.name == "NormalNode" }) {
                out += ["", "If lines flicker, that's from Unreal's anti-aliasing, which moves the scene a little in every frame. FXAA doesn't."]
            }
        }
        return out.map { $0.isEmpty ? "//" : "// " + $0 }.joined(separator: "\n") + "\n"
    }

    private static func columns(_ rows: [(String, String)]) -> [String] {
        let width = (rows.map { $0.0.count }.max() ?? 0) + 2
        return rows.map { "   " + $0.0.padding(toLength: width, withPad: " ", startingAt: 0) + $0.1 }
    }

    /// The pin's name in Unreal's material.
    private static func unreal(_ pin: String) -> String {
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

extension PaintDocument {
    /// The name exported files start with, as in the Export sheet.
    func exportPrefix(_ m: PaintMaterial) -> String {
        if materials.count == 1 { return Exporter.safeName(modelName.isEmpty ? "Model" : modelName) }
        return Exporter.safeName(m.name)
    }

    /// A material's shader as files to share: the code, and the pictures it reads beside the layers' textures.
    func shaderFiles(_ m: PaintMaterial) throws -> [URL] {
        guard let shader = m.shader, !shader.isPlain else {
            throw Exporter.Failure(message: "This shader passes the layers straight through, so there’s no code to share yet. Change its graph first.")
        }
        let code = ShaderCode(shader.graph, palette: activePalette?.colors.map(MaterialShaders.color) ?? [])
        if let problem = code.problems.first ?? shaders.problems[m.id]?.first {
            throw Exporter.Failure(message: "Fix the shader before sharing it. " + problem.message)
        }
        let setup = ShaderExport.Setup(name: m.name, prefix: exportPrefix(m), size: SIMD2(Float(m.width), Float(m.height)),
                                       emissiveStrength: m.emissiveStrength)
        return try files(code, shader.graph, setup, name: m.name,
                         empty: "Nothing in this graph reaches Material output, apart from the layers. Connect a node to it first.")
    }

    /// The post process as files to share: the code, and the pictures it reads.
    func postFiles() throws -> [URL] {
        guard let post = postProcess, !post.isPlain else {
            throw Exporter.Failure(message: "This post process shows the picture as it is, so there’s no code to share yet. Change its graph first.")
        }
        let code = ShaderCode(post.graph, for: .post, palette: activePalette?.colors.map(MaterialShaders.color) ?? [])
        if let problem = code.problems.first ?? shaders.post.problems.first {
            throw Exporter.Failure(message: "Fix the post process before sharing it. " + problem.message)
        }
        let name = (modelName.isEmpty ? "Model" : modelName) + " post process"
        return try files(code, post.graph, ShaderExport.Setup(name: name, prefix: Exporter.safeName(name)), name: name,
                         empty: "Nothing in this graph reaches Post output. Connect a node to it first.")
    }

    private func files(_ code: ShaderCode, _ graph: NodeGraph, _ setup: ShaderExport.Setup, name: String, empty: String) throws -> [URL] {
        let export = ShaderExport(code, setup)
        guard !export.nodes.isEmpty else { throw Exporter.Failure(message: empty) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shared HLSL", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for node in export.nodes {
            let title = Exporter.safeName(name) + (node.suffix.isEmpty ? "" : " " + node.suffix.lowercased())
            let url = folder.appendingPathComponent(title + ".hlsl")
            try node.text.write(to: url, atomically: true, encoding: .utf8)
            urls.append(url)
        }
        for picture in code.pictures {
            guard case .image(let id) = picture.source, let data = graph.images[id] else { continue }
            let url = folder.appendingPathComponent(ShaderExport.file(picture, setup))
            try data.write(to: url)
            urls.append(url)
        }
        return urls
    }
}
