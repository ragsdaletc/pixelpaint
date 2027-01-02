import Foundation

extension LayerNode {
    var parameterLayers: [LayerNode] {
        if let graph = nodeGraph, !ExposedParams.entries(graph).isEmpty { return [self] }
        return children.flatMap { $0.parameterLayers }
    }
}

extension SmartMaterial {
    static let categories = ["Unfiled", "Metal", "Stone", "Organic", "Fabric", "Other"]
    var builtIn: Bool { id.deletingLastPathComponent().lastPathComponent == "Starters" }
    var key: String { id.lastPathComponent }
    var category: String {
        get { UserDefaults.standard.string(forKey: "category." + key) ?? "Unfiled" }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "category." + key) }
    }
    var favorite: Bool {
        get { UserDefaults.standard.bool(forKey: "favorite." + key) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "favorite." + key) }
    }

    static func importFile(_ url: URL, in folder: URL = directory) throws {
        guard url.pathExtension.lowercased() == "ppmat" else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Data(contentsOf: url)
        let decoded = try ProjectFile.decode(data)
        guard decoded.materials.count == 1, decoded.materials.first?.layers.count == 1 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let raw = url.deletingPathExtension().lastPathComponent
        let title = UUID(uuidString: String(raw.prefix(36))) == nil ? raw : String(raw.dropFirst(37))
        let name = title.isEmpty ? "Imported" : title
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(UUID().uuidString + "-" + name + ".ppmat"), options: .atomic)
    }

    static func starters(_ doc: PaintDocument, in folder: URL = directory) throws -> [SmartMaterial] {
        let dir = folder.appendingPathComponent("Starters", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recipes: [(String, String, SIMD4<UInt8>, SIMD4<UInt8>)] = [
            ("Chipped enamel", "Metal", SIMD4(28,81,103,255), SIMD4(186,183,167,255)),
            ("Dusty sandstone", "Stone", SIMD4(201,154,101,255), SIMD4(92,53,39,255)),
            ("Mossy slate", "Organic", SIMD4(67,76,82,255), SIMD4(122,148,62,255)),
            ("Jade tiles", "Stone", SIMD4(49,52,52,255), SIMD4(58,163,141,255))
        ]
        let size = 64
        return try recipes.enumerated().map { index, recipe in
            let (name, category, base, accent) = recipe
            let names = ["Edge wear", "Crevice dirt", "Moss on top faces", "Tile grid"]
            guard let preset = NodeStarters.all.first(where: { $0.name == names[index] && $0.graph.hasMaskOutput }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let url = dir.appendingPathComponent(preset.id.uuidString + "-" + name + ".ppmat")
            let item = SmartMaterial(id: url)
            if FileManager.default.fileExists(atPath: url.path) { return item }
            func fill(_ title: String, _ color: SIMD4<UInt8>, _ rough: Float, _ metal: Float) -> LayerNode {
                var brush = BrushMaterial(name: title)
                brush.channels = [.baseColor, .roughness, .metallic]
                brush.color = color
                brush.roughness = rough
                brush.metallic = metal
                var n = LayerNode.fill(name: title, material: brush, width: size, height: size)
                n.mask = PixelImage(width: size, height: size, fill: SIMD4(repeating: 255), gray: true)
                return n
            }
            let bottom = fill("Surface", base, index == 0 ? 0.26 : 0.8, 0)
            var top = fill(preset.name, accent, index == 3 ? 0.18 : 0.6, index == 0 ? 1 : 0)
            // Representative mask until the graph runs against the destination model.
            let mask = PixelImage(width: size, height: size, gray: true)
            for y in 0..<size {
                for x in 0..<size {
                    let noise = (x * 79 + y * 31 + x * y * 17) % 41
                    let on: Bool
                    switch index {
                    case 0: on = (x % 16 < 2 || y % 32 < 2) && noise < 30
                    case 1: on = noise < 8
                    case 2: on = y + noise / 2 < 34
                    default: on = x % 8 != 0 && y % 8 != 0
                    }
                    mask.set(x, y, SIMD4(repeating: on ? 255 : 0))
                }
            }
            top.procedural = ProceduralMask(generated: mask, corrections: PixelImage(width: size, height: size, gray: true))
            top.nodeGraph = preset.maskGraph()
            let group = LayerNode.group(name: name, children: [top, bottom])
            let snapshot = ProjectFile.snapshot(doc, preset: group, presetSize: size)
            try ProjectFile.encode(snapshot).write(to: url, options: .atomic)
            item.category = category
            return item
        }
    }
}
