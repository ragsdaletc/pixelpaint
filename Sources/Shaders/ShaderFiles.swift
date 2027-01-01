import Foundation
import simd

/// Which way a shader goes to Unreal.
enum ShaderForm: String, CaseIterable {
    /// The code, and the same code as one finished Custom node.
    case hlsl
    /// The graph as separate nodes.
    case nodes
}

/// A shader that does more than pass on what it starts from, ready to be written to files.
struct ExportedShader: Identifiable {
    /// The material's id, or "post".
    let id: String
    let name: String
    /// What its files are called, before the ending.
    var file: String
    let graph: NodeGraph
    let palette: [SIMD4<Float>]
    let code: ShaderCode
    let setup: ShaderExport.Setup
    /// Its place among the materials. The post process has none.
    let material: Int?
    /// Why it can't be exported.
    let problem: String?

    struct File {
        var name: String
        var text: String
    }

    private var pieces: [ShaderExport.Node] { ShaderExport(code, setup).nodes }

    private func title(_ piece: ShaderExport.Node) -> String { file + (piece.suffix.isEmpty ? "" : " " + piece.suffix.lowercased()) + ".hlsl" }

    func names(_ form: ShaderForm) -> [String] {
        form == .nodes ? [file + " nodes.txt"] : pieces.map(title) + [file + " node.txt"]
    }

    func files(_ form: ShaderForm) -> [File] {
        guard form == .hlsl else {
            return [File(name: file + " nodes.txt", text: UnrealGraph.paste(graph, code, setup, palette: palette).text)]
        }
        let export = ShaderExport(code, setup)
        return export.nodes.map { File(name: title($0), text: $0.text) } + [File(name: file + " node.txt", text: UnrealPaste(export).text)]
    }

    /// The pictures that only the shader reads.
    var pictures: [(name: String, data: Data)] {
        code.pictures.compactMap { picture in
            guard case .image(let id) = picture.source, let data = graph.images[id] else { return nil }
            return (ShaderExport.file(picture, setup), data)
        }
    }

    /// The files of the maps it reads that the Unreal preset packs together or leaves out.
    var ownMaps: Set<String> { Set(ShaderExport.ownMaps(code).map { "\(setup.prefix)_\($0).png" }) }
}

extension PaintDocument {
    private var shaderPalette: [SIMD4<Float>] { activePalette?.colors.map(MaterialShaders.color) ?? [] }

    /// What the material's files start with, as in the Export sheet.
    func exportPrefix(_ m: PaintMaterial) -> String {
        let names = Exporter.names(self)
        return materials.firstIndex { $0 === m }.map { names[$0] } ?? Exporter.safeName(m.name)
    }

    private func exported(_ m: PaintMaterial, file: String) -> ExportedShader? {
        guard let shader = m.shader, !shader.isPlain else { return nil }
        let palette = shaderPalette
        let code = ShaderCode(shader.graph, palette: palette)
        let setup = ShaderExport.Setup(name: m.name, prefix: exportPrefix(m), size: SIMD2(Float(m.width), Float(m.height)),
                                       emissiveStrength: m.emissiveStrength, smooth: m.smooth)
        return ExportedShader(id: m.id.uuidString, name: m.name, file: file, graph: shader.graph, palette: palette, code: code, setup: setup,
                              material: materials.firstIndex { $0 === m },
                              problem: (code.problems.first ?? shaders.problems[m.id]?.first)?.message)
    }

    private func exportedPost(file: String) -> ExportedShader? {
        guard let post = postProcess, !post.isPlain else { return nil }
        let palette = shaderPalette
        let code = ShaderCode(post.graph, for: .post, palette: palette)
        let name = (modelName.isEmpty ? "Model" : modelName) + " post process"
        return ExportedShader(id: "post", name: "Post process", file: file, graph: post.graph, palette: palette, code: code,
                              setup: ShaderExport.Setup(name: name, prefix: Exporter.safeName(name)), material: nil,
                              problem: (code.problems.first ?? shaders.post.problems.first)?.message)
    }

    /// Every shader that changes something, for the Export sheet.
    func exportedShaders() -> [ExportedShader] {
        var used: Set<String> = []
        func file(_ name: String) -> String {
            let base = Exporter.safeName(name)
            var out = base, n = 2
            // Files doesn't tell capitals apart.
            while !used.insert(out.lowercased()).inserted {
                out = "\(base) \(n)"
                n += 1
            }
            return out
        }
        var out: [ExportedShader] = []
        for m in materials {
            guard var shader = exported(m, file: ""), !shader.code.pieces.isEmpty || shader.problem != nil else { continue }
            shader.file = file(m.name)
            out.append(shader)
        }
        if var post = exportedPost(file: ""), !post.code.pieces.isEmpty || post.problem != nil {
            post.file = file("Post process")
            out.append(post)
        }
        return out
    }

    // MARK: Share HLSL

    /// A material's shader as files to share: the code, and the pictures it reads beside the layers' textures.
    func shaderFiles(_ m: PaintMaterial) throws -> [URL] {
        guard let shader = exported(m, file: Exporter.safeName(m.name)) else {
            throw Exporter.Failure(message: "This shader passes the layers straight through, so there’s no code to share yet. Change its graph first.")
        }
        if let problem = shader.problem { throw Exporter.Failure(message: "Fix the shader before sharing it. " + problem) }
        return try share(shader, empty: "Nothing in this graph reaches Material output, apart from the layers. Connect a node to it first.")
    }

    /// The post process as files to share: the code, and the pictures it reads.
    func postFiles() throws -> [URL] {
        let name = Exporter.safeName((modelName.isEmpty ? "Model" : modelName) + " post process")
        guard let post = exportedPost(file: name) else {
            throw Exporter.Failure(message: "This post process shows the picture as it is, so there’s no code to share yet. Change its graph first.")
        }
        if let problem = post.problem { throw Exporter.Failure(message: "Fix the post process before sharing it. " + problem) }
        return try share(post, empty: "Nothing in this graph reaches Post output. Connect a node to it first.")
    }

    private func share(_ shader: ExportedShader, empty: String) throws -> [URL] {
        guard !shader.code.pieces.isEmpty else { throw Exporter.Failure(message: empty) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shared HLSL", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for file in shader.files(.hlsl) where file.name.hasSuffix(".hlsl") {
            let url = folder.appendingPathComponent(file.name)
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            urls.append(url)
        }
        for picture in shader.pictures {
            let url = folder.appendingPathComponent(picture.name)
            try picture.data.write(to: url)
            urls.append(url)
        }
        return urls
    }
}
