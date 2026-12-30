import Foundation
import simd

/// Must match ShaderUniforms in ShaderMaterial.h.
struct ShaderUniforms {
    typealias Rows = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// Seconds, how much of Position offset to use (-1: laid out flat), texture size.
    var info = SIMD4<Float>(0, 1, 1, 1)
    var box: Rows
    var turn: Rows
    var axes: Rows
    var model: SIMD4<Float>
    /// For the UV view: where the texture is drawn, as origin and size in the view's -1 to 1.
    var place = SIMD4<Float>(-1, 1, 2, -2)

    init(_ frame: SurfaceFrame, center: SIMD3<Float>, extent: Float) {
        let r = frame.rows
        box = (r[0], r[1], r[2])
        turn = (r[3], r[4], r[5])
        // The object's box, 0 to 1, grows by one over the box's size along each axis.
        let sizes = r[0..<3].map { row -> Float in
            let steep = simd_length(SIMD3(row.x, row.y, row.z))
            return steep > 1e-12 ? 1 / steep : 0
        }
        // The rows can be stretched with the object. Directions need them square and one long.
        func row(_ i: Int) -> SIMD3<Float> { SIMD3(r[i].x, r[i].y, r[i].z) }
        let x = Self.unit(row(3), [1, 0, 0])
        let y = Self.unit(row(4) - x * simd_dot(x, row(4)), Self.unit(simd_cross([0, 1, 0], x), [0, 0, -1]))
        var z = simd_cross(x, y)
        if simd_dot(z, row(5)) < 0 { z = -z }
        axes = (SIMD4(x, max(sizes[0], sizes[1], sizes[2])), SIMD4(y, 0), SIMD4(z, 0))
        model = SIMD4(center, extent)
    }

    private static func unit(_ v: SIMD3<Float>, _ other: SIMD3<Float>) -> SIMD3<Float> {
        let length = simd_length(v)
        return length > 1e-8 ? v / length : other
    }
}

/// A shader graph's code as Metal: one text with the app's lighting around it, ready to compile.
struct ShaderProgram {
    /// Where a line comes from, for showing a mistake in the right place.
    struct Origin {
        var node: UUID?
        /// The line of the node's typed code, counted from 1.
        var line: Int?
    }

    /// The part that depends on the graph. Programs with the same key are the same.
    let key: String
    private let template: Template
    /// By line of `key`, counted from 1.
    private let origins: [Int: Origin]

    /// `nodes`: shows single nodes instead of the whole material. `live`: the material has layers that read the model.
    init(_ code: ShaderCode, nodes: Bool = false, live: Bool = false) {
        let post = code.use == .post
        let stages: [ShaderCode.Stage] = post ? [nodes ? .nodes : .post] : nodes ? [.normal, .nodes] : [.offset, .normal, .surface]
        let has = Set(stages.filter { code.pieces[$0] != nil })
        let bends = !post && (has.contains(.normal) || code.pins["Normal"] == .empty)
        let colors = !post && (has.contains(.surface) || Self.fields.contains { code.pins[$0.pin] == .empty })
        var out = Lines(post: post)
        for (name, on) in [("LIVE_LAYERS", live), ("HAS_OFFSET", has.contains(.offset)), ("HAS_NORMAL", bends),
                           ("HAS_SURFACE", colors && !nodes), ("HAS_NODES", nodes)] {
            out.add("#define \(name) \(on ? 1 : 0)")
        }
        out.functions(code, stages.compactMap { code.pieces[$0] })
        if has.contains(.offset) { out.offset(code) }
        if bends { out.normal(code) }
        if colors && !nodes { out.surface(code) }
        if post && !nodes { out.post(code) }
        if nodes { out.nodes(code) }
        key = out.lines.joined(separator: "\n")
        origins = out.origins
        template = post ? .post : live ? .layered : .material
    }

    /// The switches, the app's lighting, the words HLSL has and Metal doesn't, the graph's code, and what draws with it.
    var source: String { [head, ShaderBridge.prelude, body, ShaderBridge.ending, template.text.1].joined(separator: "\n") }

    private static let switches = 5
    private var head: String {
        key.split(separator: "\n", maxSplits: Self.switches, omittingEmptySubsequences: false).prefix(Self.switches).joined(separator: "\n")
            + "\n" + template.text.0
    }
    private var body: String {
        String(key.split(separator: "\n", maxSplits: Self.switches, omittingEmptySubsequences: false).last ?? "")
    }
    private static func lines(_ text: String) -> Int { text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 } }

    /// What went wrong, at the nodes it came from.
    func problems(_ report: String) -> [ShaderCode.Problem] {
        let first = Self.lines(head) + 1
        let after = first + Self.lines(ShaderBridge.prelude)
        var out: [ShaderCode.Problem] = []
        for error in ShaderBridge.errors(report, prelude: first..<after) {
            let origin = origins[error.line - after + 1 + Self.switches]
            let problem = ShaderCode.Problem(node: origin?.node, line: origin?.line, message: ShaderBridge.explained(error.text))
            if !out.contains(where: { $0.node == problem.node && $0.line == problem.line }) { out.append(problem) }
        }
        // Mistakes in typed code cause the rest.
        let typed = out.filter { $0.line != nil }
        if !typed.isEmpty { return typed }
        return out.isEmpty ? [ShaderCode.Problem(node: nil, line: nil, message: Self.tooLarge)] : out
    }

    static let tooLarge = "This graph couldn’t be compiled. It may be too large."

    /// Where each pin of Material output goes in LitSurface, and what an empty one means, as in Unreal.
    fileprivate static let fields: [(pin: String, field: String, empty: String)] = [
        ("Base color", "base", "float3(0.0, 0.0, 0.0)"), ("Metallic", "metal", "0.0"), ("Roughness", "rough", "0.5"),
        ("Opacity", "opacity", "1.0"), ("AO", "ao", "1.0"), ("Specular", "specular", "0.5"),
        ("Emissive", "emissive", "float3(0.0, 0.0, 0.0)")
    ]

    // MARK: The app's own shader files

    /// What draws with the graph's code: a material, with or without layers that read the model, or the post process.
    private enum Template {
        case material, layered, post

        var text: (String, String) {
            switch self {
            case .material: return ShaderProgram.plainText
            case .layered: return ShaderProgram.layeredText
            case .post: return ShaderProgram.postText
            }
        }
    }
    private static let plainText = load("ShaderMaterial.h", without: ["BlendCommon.h", "SurfaceShader.h"])
    private static let layeredText = load("ShaderMaterial.h")
    private static let postText = load("ShaderPost.h")

    /// The file with everything it includes, cut in two where the graph's code goes.
    private static func load(_ file: String, without left: Set<String> = []) -> (String, String) {
        var seen = left
        let mark = "// the graph's code"
        func text(_ name: String) -> String {
            if name == "GeneratedShader.h" { return mark }
            guard seen.insert(name).inserted else { return "" }
            let parts = name.split(separator: ".").map(String.init)
            guard parts.count == 2, let url = Bundle.main.url(forResource: parts[0], withExtension: parts[1]),
                  let file = try? String(contentsOf: url, encoding: .utf8) else {
                assertionFailure("\(name) isn't in the app")
                return ""
            }
            return file.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { line in
                if line.hasPrefix("#pragma once") { return "" }
                guard line.hasPrefix("#include \"") else { return line }
                let path = line.dropFirst(10).prefix { $0 != "\"" }
                return text(String(path.split(separator: "/").last ?? ""))
            }.joined(separator: "\n")
        }
        let whole = text(file).components(separatedBy: mark)
        return (whole.first ?? "", whole.count > 1 ? whole[1] : "")
    }
}

/// The text as it's put together, with where its lines come from.
private struct Lines {
    let post: Bool
    private(set) var lines: [String] = []
    private(set) var origins: [Int: ShaderProgram.Origin] = [:]

    /// Text can hold more than one line. `first` is the line of typed code it starts at.
    mutating func add(_ text: String, node: UUID? = nil, first: Int? = nil) {
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            lines.append(line)
            if let node { origins[lines.count] = ShaderProgram.Origin(node: node, line: first.map { $0 + i }) }
        }
    }

    // MARK: Functions

    mutating func functions(_ code: ShaderCode, _ pieces: [ShaderCode.Piece]) {
        add("struct PixelPaint {")
        if post { add("SceneView Scene;") }
        for f in ShaderLibrary.closure(pieces.reduce(into: Set<String>()) { $0.formUnion($1.functions) }) {
            add(ShaderLibrary.scene.contains(f.name) ? ShaderLibrary.sceneText(f.name, for: .app) : f.text)
        }
        var done: Set<UUID> = []
        for method in pieces.flatMap(\.typed) where done.insert(method.node).inserted {
            add(method.header + " {", node: method.node)
            add(ShaderBridge.rewritten(method.body), node: method.node, first: 1)
            add("}", node: method.node)
        }
        add("};")
    }

    // MARK: Stages

    private var given: String {
        post ? "ShaderPoint AtPoint, ShaderMaps Maps, SceneView Scene, constant float4 *V"
            : "ShaderPoint AtPoint, ShaderLayers FromLayers, ShaderMaps Maps, constant float4 *V"
    }
    private static let sampler = "(filter::nearest, address::repeat);"

    /// Names for what the piece uses, then its lines.
    private mutating func begin(_ piece: ShaderCode.Piece, _ code: ShaderCode, _ dialect: ShaderCode.Dialect) {
        add(post ? "PixelPaint Paint = { Scene };" : "PixelPaint Paint;")
        for g in ShaderCode.Given.allCases where piece.given.contains(g) { add("\(g.kind.text) \(g.rawValue) = AtPoint.\(g.rawValue);") }
        for pin in NodeCatalog.layerPins {
            if piece.layers.contains(pin) {
                let kind = pin == "Base color" || pin == "Emissive" ? "float4" : pin == "Normal" ? "float3" : "float"
                let name = ShaderWriter.layerName(pin)
                add("\(kind) \(name) = FromLayers.\(name);")
            }
            if piece.maps.contains(pin) || piece.wholeMaps.contains(pin) {
                let name = ShaderWriter.mapName(pin)
                add("Texture2D \(name) = Maps.\(name); constexpr sampler \(name)Sampler\(Self.sampler)")
            }
        }
        for i in piece.pictures.sorted() where i < ShaderCode.pictureLimit {
            let picture = code.pictures[i]
            add("Texture2D \(picture.name) = Maps.Picture\(i); constexpr sampler \(picture.name)Sampler\(Self.sampler)")
            if !picture.data && code.linear { add("\(picture.name).curve = 2.2f;") }
        }
        for line in piece.lines { add(code.text(line.text, dialect), node: line.node) }
    }

    /// Numbers come from a buffer, four to a place.
    private static let dialect = ShaderCode.Dialect(value: { i, v in
        switch v.form {
        case .float: return "V[\(i)].x"
        case .float2: return "V[\(i)].xy"
        case .float3: return "V[\(i)].xyz"
        case .float4: return "V[\(i)]"
        case .int: return "int(V[\(i)].x)"
        case .uint: return "uint(V[\(i)].x)"
        }
    }, map: { pin, _ in ShaderWriter.mapName(pin) + ", " + ShaderWriter.mapName(pin) + "Sampler" }, part: { _ in ".r" })

    mutating func offset(_ code: ShaderCode) {
        guard let piece = code.pieces[.offset], let result = piece.results.first else { return }
        add("static float3 shaderOffset(\(given)) {")
        begin(piece, code, Self.dialect)
        add("return \(code.text(result.text, Self.dialect));")
        add("}")
    }

    mutating func normal(_ code: ShaderCode) {
        add("static float3 shaderNormal(\(given)) {")
        if let piece = code.pieces[.normal], let result = piece.results.first {
            begin(piece, code, Self.dialect)
            add("return \(code.text(result.text, Self.dialect));")
        } else {
            add("return float3(0.0, 0.0, 1.0);")
        }
        add("}")
    }

    mutating func surface(_ code: ShaderCode) {
        add("static void shaderSurface(\(given), thread LitSurface &Out) {")
        if let piece = code.pieces[.surface] {
            begin(piece, code, Self.dialect)
            for result in piece.results {
                guard let field = ShaderProgram.fields.first(where: { $0.pin == result.pin })?.field else { continue }
                add("Out.\(field) = \(code.text(result.text, Self.dialect));")
            }
        }
        for f in ShaderProgram.fields where code.pins[f.pin] == .empty { add("Out.\(f.field) = \(f.empty);") }
        add("}")
    }

    mutating func post(_ code: ShaderCode) {
        add("static float3 shaderPost(\(given)) {")
        if let piece = code.pieces[.post], let result = piece.results.first {
            begin(piece, code, Self.dialect)
            add("return \(code.text(result.text, Self.dialect));")
        } else {
            add("return Scene.Color(AtPoint.UV).rgb;")
        }
        add("}")
    }

    mutating func nodes(_ code: ShaderCode) {
        add("static float4 shaderNode(int Which, \(given)) {")
        if let piece = code.pieces[.nodes] {
            begin(piece, code, Self.dialect)
            add("switch (Which) {")
            for (i, result) in piece.results.enumerated() {
                let text = code.text(result.text, Self.dialect)
                switch result.kind {
                case .float: add("case \(i): { float nodeNumber = \(text); return float4(nodeNumber, nodeNumber, nodeNumber, 1.0); }")
                case .float4: add("case \(i): return \(text);")
                default: add("case \(i): return float4(\(text), 0.0);")
                }
            }
            add("}")
        }
        add("return float4(0.0, 0.0, 0.0, 0.0);")
        add("}")
    }
}
