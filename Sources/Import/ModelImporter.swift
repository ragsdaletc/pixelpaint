import Foundation

enum ImportError: LocalizedError {
    case unsupported(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let msg): return msg
        case .invalid(let msg): return msg
        }
    }
}

enum ModelImporter {
    static let modelExtensions: Set<String> = ["gltf", "glb", "obj", "fbx"]

    /// Loads the first model file among `urls`. Other selected files (e.g. a glTF's .bin)
    /// are available to the loader by file name.
    static func load(urls: [URL]) throws -> (MeshData, String) {
        var files: [String: Data] = [:]
        var primary: URL?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            files[url.lastPathComponent.lowercased()] = data
            if primary == nil && modelExtensions.contains(url.pathExtension.lowercased()) {
                primary = url
            }
        }
        guard let model = primary, let data = files[model.lastPathComponent.lowercased()] else {
            throw ImportError.unsupported("Pick a .glb, .gltf, .obj or .fbx file.")
        }

        var mesh: MeshData
        switch model.pathExtension.lowercased() {
        case "obj":
            mesh = try OBJLoader.load(data)
        case "gltf", "glb":
            mesh = try GLTFLoader.load(data, sidecars: files)
        default:
            throw ImportError.unsupported("FBX import arrives in the next build. Use .glb or .obj for now.")
        }
        mesh.computeNormalsIfMissing()
        guard !mesh.indices.isEmpty else {
            throw ImportError.invalid("No triangles were found in \(model.lastPathComponent).")
        }
        return (mesh, model.deletingPathExtension().lastPathComponent)
    }
}
