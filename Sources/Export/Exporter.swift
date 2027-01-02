import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

/// Which maps to write, and how they're packed, for each target engine.
enum ExportPreset: String, CaseIterable, Identifiable {
    case separate, gltf, unity, unreal, godot, specGloss
    var id: Self { self }

    var label: String {
        switch self {
        case .separate: return "One PNG per channel"
        case .gltf: return "glTF (base color, ORM, normal)"
        case .unity: return "Unity (albedo, metallic/smoothness)"
        case .unreal: return "Unreal (base color, ORM, DirectX normal)"
        case .godot: return "Godot (albedo, ORM)"
        case .specGloss: return "Specular / glossiness"
        }
    }
}

/// Final per-texel values of every channel of one material, read back from the GPU.
struct MaterialMaps {
    let width: Int
    let height: Int
    /// RGBA8 per channel: layers composited over the fill, alpha 255.
    var channels: [Channel: [UInt8]]
    /// Tangent-space normal map in the app's convention (green points down the texture).
    var normal: [UInt8]
    /// The same two with 16 bits, if the material has them: one number for each pixel, and three.
    var deepHeight: [UInt16]? = nil
    var deepNormal: [UInt16]? = nil

    func gray(_ c: Channel, _ i: Int) -> UInt8 { channels[c]![i * 4] }
}

enum Exporter {
    // MARK: GPU readback

    /// Composites every channel (if needed) and reads the results back. Main thread.
    static func readMaps(_ doc: PaintDocument, material index: Int) -> MaterialMaps? {
        let m = doc.materials[index]
        m.compositeDirty = true
        guard let commands = GPU.shared.queue.makeCommandBuffer() else { return nil }
        doc.prepareFrame(commands, evaluateNodes: false)
        let w = m.width, h = m.height
        var buffers: [Channel: MTLBuffer] = [:]
        var formats: [Channel: MTLPixelFormat] = [:]
        var normalBuffer: MTLBuffer?
        var pictures: [Channel: MTLTexture] = [:]
        for ch in Channel.allCases {
            guard let painted = m.existingComposite(ch) else { continue }
            // A smooth material's colors go on past the edges of its UV islands.
            let tex = m.smooth ? m.finished[ch] ?? painted : painted
            pictures[ch] = ch.isGray ? Compositor.shared.plain(tex, commands) : tex
        }
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        for ch in Channel.allCases {
            guard let tex = pictures[ch],
                  let buf = GPU.shared.device.makeBuffer(length: w * h * 8, options: .storageModeShared) else {
                if m.layers.usesChannel(ch) { blit.endEncoding(); return nil }
                continue
            }
            let pixel = tex.pixelFormat == .rgba8Unorm ? 4 : 8
            blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
                      destinationBytesPerRow: w * pixel, destinationBytesPerImage: w * h * pixel)
            buffers[ch] = buf
            formats[ch] = tex.pixelFormat
        }
        let normalSize = m.normalTexture?.pixelFormat == .rgba16Unorm ? 8 : 4
        if let nt = m.normalTexture, let buf = GPU.shared.device.makeBuffer(length: w * h * normalSize, options: .storageModeShared) {
            blit.copy(from: nt, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
                      destinationBytesPerRow: w * normalSize, destinationBytesPerImage: w * h * normalSize)
            normalBuffer = buf
        }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, m.normalTexture == nil || normalBuffer != nil else { return nil }

        func byte(_ f: Float) -> UInt8 { UInt8(max(0, min(255, (f * 255).rounded()))) }
        var channels: [Channel: [UInt8]] = [:]
        var deepHeight = m.deep ? [UInt16](repeating: UInt16.near(m.fillValue(.height).x * 65535), count: w * h) : nil
        for ch in Channel.allCases {
            let fill = m.fillValue(ch)
            let fc = !ch.isGray ? SIMD3(fill.x, fill.y, fill.z) : SIMD3(repeating: fill.x)
            var out = [UInt8](repeating: 255, count: w * h * 4)
            /// Puts the layers over the fill.
            func over<T>(_ buf: MTLBuffer, _: T.Type, _ value: (T) -> Float) {
                let src = buf.contents().bindMemory(to: T.self, capacity: w * h * 4)
                for i in 0..<(w * h) {
                    let clear = 1 - value(src[i * 4 + 3])
                    out[i * 4] = byte(fc.x * clear + value(src[i * 4]))
                    out[i * 4 + 1] = byte(fc.y * clear + value(src[i * 4 + 1]))
                    out[i * 4 + 2] = byte(fc.z * clear + value(src[i * 4 + 2]))
                }
            }
            if let buf = buffers[ch], let format = formats[ch] {
                switch format {
                case .rgba8Unorm: over(buf, UInt8.self) { Float($0) / 255 }
                case .rgba16Unorm: over(buf, UInt16.self) { Float($0) / 65535 }
                case .rgba16Snorm: over(buf, Int16.self) { Float($0) / 32767 }
                default: over(buf, Float16.self) { Float($0) }
                }
                if ch == .height, format == .rgba16Unorm {
                    let src = buf.contents().bindMemory(to: UInt16.self, capacity: w * h * 4)
                    for i in 0..<(w * h) {
                        deepHeight?[i] = UInt16.near(fc.x * (65535 - Float(src[i * 4 + 3])) + Float(src[i * 4]))
                    }
                }
            } else {
                let b = SIMD3(byte(fc.x), byte(fc.y), byte(fc.z))
                for i in 0..<(w * h) {
                    out[i * 4] = b.x; out[i * 4 + 1] = b.y; out[i * 4 + 2] = b.z
                }
            }
            channels[ch] = out
        }
        var normal = [UInt8](repeating: 255, count: w * h * 4)
        var deepNormal = m.deep ? [UInt16](repeating: 32768, count: w * h * 3) : nil
        if let buf = normalBuffer, normalSize == 8 {
            let src = buf.contents().bindMemory(to: SIMD4<UInt16>.self, capacity: w * h)
            for i in 0..<(w * h) {
                let c = src[i], b = flattened(c)
                normal[i * 4] = b.x; normal[i * 4 + 1] = b.y; normal[i * 4 + 2] = b.z
                deepNormal?[i * 3] = c.x; deepNormal?[i * 3 + 1] = c.y; deepNormal?[i * 3 + 2] = c.z
            }
        } else if let buf = normalBuffer {
            let src = buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4)
            for i in 0..<(w * h * 4) { normal[i] = src[i] }
            for i in 0..<(w * h) { normal[i * 4 + 3] = 255 }
        } else {
            for i in 0..<(w * h) {
                normal[i * 4] = 128; normal[i * 4 + 1] = 128; normal[i * 4 + 2] = 255
                deepNormal?[i * 3 + 2] = 65535
            }
        }
        return MaterialMaps(width: w, height: h, channels: channels, normal: normal, deepHeight: deepHeight, deepNormal: deepNormal)
    }

    // MARK: Packing

    struct Image {
        var name: String
        var width: Int
        var height: Int
        var rgba: [UInt8]
        var hasAlpha: Bool
        /// The same with 16 bits, one number for each pixel or three. What's written, if it's there.
        var deep: [UInt16]? = nil

        /// True when any alpha is neither empty nor full.
        var hasPartialAlpha: Bool {
            hasAlpha && stride(from: 3, to: rgba.count, by: 4).contains { rgba[$0] > 0 && rgba[$0] < 255 }
        }
    }

    /// Builds the images a preset asks for. `opacityInAlpha` adds the opacity channel to
    /// base color where the preset expects it.
    static func pack(_ maps: MaterialMaps, preset: ExportPreset, prefix: String) -> [Image] {
        let w = maps.width, h = maps.height, n = w * h
        func make(_ suffix: String, alpha: Bool = false, _ f: (Int, inout [UInt8]) -> Void) -> Image {
            var out = [UInt8](repeating: 255, count: n * 4)
            for i in 0..<n { f(i, &out) }
            return Image(name: "\(prefix)_\(suffix).png", width: w, height: h, rgba: out, hasAlpha: alpha)
        }
        func copyRGB(_ c: Channel, _ i: Int, _ o: inout [UInt8]) {
            let s = maps.channels[c]!
            o[i * 4] = s[i * 4]; o[i * 4 + 1] = s[i * 4 + 1]; o[i * 4 + 2] = s[i * 4 + 2]
        }
        func grayImage(_ suffix: String, _ c: Channel, invert: Bool = false) -> Image {
            make(suffix) { i, o in
                let v = invert ? 255 - maps.gray(c, i) : maps.gray(c, i)
                o[i * 4] = v; o[i * 4 + 1] = v; o[i * 4 + 2] = v
            }
        }
        let usesOpacity = maps.channels[.opacity]!.enumerated().contains { $0.offset % 4 == 0 && $0.element < 255 }
        func baseColor(_ suffix: String, withAlpha: Bool) -> Image {
            make(suffix, alpha: withAlpha && usesOpacity) { i, o in
                copyRGB(.baseColor, i, &o)
                if withAlpha { o[i * 4 + 3] = maps.gray(.opacity, i) }
            }
        }
        var height: Image {
            var image = grayImage("Height", .height)
            image.deep = maps.deepHeight
            return image
        }
        func normal(_ suffix: String, directX: Bool) -> Image {
            var image = make(suffix) { i, o in
                o[i * 4] = maps.normal[i * 4]
                // The app stores green pointing down the texture (DirectX style).
                o[i * 4 + 1] = directX ? maps.normal[i * 4 + 1] : 255 - maps.normal[i * 4 + 1]
                o[i * 4 + 2] = maps.normal[i * 4 + 2]
            }
            image.deep = maps.deepNormal
            if !directX, image.deep != nil {
                for i in 0..<n { image.deep![i * 3 + 1] = 65535 - image.deep![i * 3 + 1] }
            }
            return image
        }
        let orm = make("ORM") { i, o in
            o[i * 4] = maps.gray(.ao, i); o[i * 4 + 1] = maps.gray(.roughness, i); o[i * 4 + 2] = maps.gray(.metallic, i)
        }
        let emissive = make("Emissive") { i, o in copyRGB(.emissive, i, &o) }

        switch preset {
        case .separate:
            return [baseColor("BaseColor", withAlpha: false), grayImage("Roughness", .roughness),
                    grayImage("Metallic", .metallic), grayImage("Opacity", .opacity), height,
                    normal("Normal", directX: false), emissive, grayImage("AO", .ao)]
        case .gltf:
            return [baseColor("BaseColor", withAlpha: true), orm, normal("Normal", directX: false), emissive]
        case .unity:
            let ms = make("MetallicSmoothness", alpha: true) { i, o in
                let mt = maps.gray(.metallic, i)
                o[i * 4] = mt; o[i * 4 + 1] = mt; o[i * 4 + 2] = mt
                o[i * 4 + 3] = 255 - maps.gray(.roughness, i)
            }
            var em = emissive
            em.name = "\(prefix)_Emission.png"
            return [baseColor("Albedo", withAlpha: true), ms, normal("Normal", directX: false),
                    grayImage("Occlusion", .ao), em, height]
        case .unreal:
            return [baseColor("BaseColor", withAlpha: false), orm, normal("Normal", directX: true), emissive,
                    grayImage("Opacity", .opacity)]
        case .godot:
            var em = emissive
            em.name = "\(prefix)_Emission.png"
            return [baseColor("Albedo", withAlpha: true), orm, normal("Normal", directX: false), em,
                    height]
        case .specGloss:
            let diffuse = make("Diffuse", alpha: usesOpacity) { i, o in
                let s = maps.channels[.baseColor]!
                let mt = Float(maps.gray(.metallic, i)) / 255
                for k in 0..<3 { o[i * 4 + k] = UInt8((Float(s[i * 4 + k]) * (1 - mt)).rounded()) }
                o[i * 4 + 3] = maps.gray(.opacity, i)
            }
            let spec = make("SpecularGlossiness", alpha: true) { i, o in
                let s = maps.channels[.baseColor]!
                let mt = Float(maps.gray(.metallic, i)) / 255
                for k in 0..<3 { o[i * 4 + k] = UInt8((10.2 * (1 - mt) + Float(s[i * 4 + k]) * mt).rounded()) }
                o[i * 4 + 3] = 255 - maps.gray(.roughness, i)
            }
            return [diffuse, spec, normal("Normal", directX: false), emissive, grayImage("AO", .ao)]
        }
    }

    /// Nearest-neighbor upscale by a whole factor (keeps pixels hard).
    static func upscale(_ img: Image, _ k: Int) -> Image {
        guard k > 1 else { return img }
        let w = img.width * k, h = img.height * k
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let sy = y / k
            for x in 0..<w {
                let s = (sy * img.width + x / k) * 4, d = (y * w + x) * 4
                out[d] = img.rgba[s]; out[d + 1] = img.rgba[s + 1]; out[d + 2] = img.rgba[s + 2]; out[d + 3] = img.rgba[s + 3]
            }
        }
        var big = Image(name: img.name, width: w, height: h, rgba: out, hasAlpha: img.hasAlpha)
        if let deep = img.deep {
            let each = deep.count / (img.width * img.height)
            var out = [UInt16](repeating: 0, count: w * h * each)
            for y in 0..<h {
                for x in 0..<w {
                    let s = (y / k * img.width + x / k) * each, d = (y * w + x) * each
                    for c in 0..<each { out[d + c] = deep[s + c] }
                }
            }
            big.deep = out
        }
        return big
    }

    /// A PNG with 16 bits for each number: gray, or colors.
    private static func deepPNG(_ values: [UInt16], _ width: Int, _ height: Int) -> Data? {
        let each = values.count / (width * height), data = values.withUnsafeBytes { Data($0) }
        let space = each == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: each * 16,
                               bytesPerRow: width * each * 2, space: space, bitmapInfo: info, provider: provider,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return file(cg)
    }

    static func png(_ img: Image) -> Data? {
        if let deep = img.deep { return deepPNG(deep, img.width, img.height) }
        let bpr = img.width * 4
        guard let provider = CGDataProvider(data: Data(img.rgba) as CFData) else { return nil }
        let info: CGImageAlphaInfo = img.hasAlpha ? .last : .noneSkipLast
        guard let cg = CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: bpr, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: info.rawValue), provider: provider,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return file(cg)
    }

    private static func file(_ cg: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func safeName(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let cleaned = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Material" : cleaned
    }

    // MARK: Whole export

    struct Options {
        var preset: ExportPreset
        var scale: Int
        var includeGLB: Bool
        var preserveParts = true
        var reducedDetail = false
        /// The shaders to add, by ExportedShader's id, and how.
        var shaders: Set<String> = []
        var form = ShaderForm.hlsl
    }

    /// What each material's files start with.
    static func names(_ doc: PaintDocument) -> [String] {
        let model = safeName(doc.modelName.isEmpty ? "Model" : doc.modelName)
        var used = Set<String>()
        return doc.materials.enumerated().map { (i, m) -> String in
            var name = doc.materials.count == 1 ? model : safeName(m.name)
            while used.contains(name) { name += "_\(i)" }
            used.insert(name)
            return name
        }
    }

    /// Reads every material on the main thread, then packs and encodes in the background.
    static func export(_ doc: PaintDocument, options: Options,
                       completion: @escaping (Result<FileWrapper, Error>) -> Void) {
        waitForNodes(doc, options, ProcessInfo.processInfo.systemUptime + 60, completion)
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func waitForNodes(_ doc: PaintDocument, _ options: Options, _ deadline: TimeInterval,
                                     _ completion: @escaping (Result<FileWrapper, Error>) -> Void) {
        doc.nodes.observe(doc)
        if doc.nodes.hasPendingWork {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let commands = GPU.shared.queue.makeCommandBuffer() else {
                completion(.failure(Failure(message: "Node layers did not finish. No files were exported.")))
                return
            }
            doc.nodes.tick(doc, commands: commands)
            commands.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                waitForNodes(doc, options, deadline, completion)
            }
            return
        }
        if let name = doc.nodes.failedExportLayer(in: doc) {
            completion(.failure(Failure(message: "Node evaluation failed for \(name). Recalculate it before exporting.")))
            return
        }
        let model = safeName(doc.modelName.isEmpty ? "Model" : doc.modelName)
        var mapsList: [(name: String, maps: MaterialMaps, emissiveStrength: Float, smooth: Bool)] = []
        let shaders = options.shaders.isEmpty ? [] : doc.exportedShaders().filter { options.shaders.contains($0.id) }
        if let shader = shaders.first(where: { $0.problem != nil }), let problem = shader.problem {
            completion(.failure(Failure(message: "The shader of \(shader.name) has a mistake: \(problem) Fix it, or switch the shader off here. No files were exported.")))
            return
        }
        let names = Self.names(doc)
        for i in doc.materials.indices {
            guard let maps = readMaps(doc, material: i) else {
                completion(.failure(Failure(message: "Could not read texture maps for \(doc.materials[i].name). Export cancelled.")))
                return
            }
            mapsList.append((names[i], maps, doc.materials[i].emissiveStrength, doc.materials[i].smooth))
        }
        let mesh = doc.mesh
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                func encode(_ image: Image, scale: Int = 1) throws -> Data {
                    guard let bytes = png(upscale(image, scale)) else {
                        throw Failure(message: "Could not encode \(image.name). Export cancelled.")
                    }
                    return bytes
                }
                var files: [String: FileWrapper] = [:]
                func add(_ name: String, _ data: Data) {
                    let fw = FileWrapper(regularFileWithContents: data)
                    fw.preferredFilename = name
                    files[name] = fw
                }
                for shader in shaders {
                    for file in shader.files(options.form) { add(file.name, Data(file.text.utf8)) }
                    for picture in shader.pictures { add(picture.name, picture.data) }
                    let own = shader.ownMaps
                    guard let i = shader.material, !own.isEmpty else { continue }
                    for img in pack(mapsList[i].maps, preset: .separate, prefix: mapsList[i].name) where own.contains(img.name) {
                        add(img.name, try encode(img, scale: mapsList[i].smooth ? 1 : options.scale))
                    }
                }
                var glbMaterials: [GLBWriter.MaterialImages] = []
                for entry in mapsList {
                    for img in pack(entry.maps, preset: options.preset, prefix: entry.name) {
                        add(img.name, try encode(img, scale: entry.smooth ? 1 : options.scale))
                    }
                    if options.includeGLB {
                        // Not every viewer reads 16 bits, so these always have 8.
                        var maps = entry.maps
                        maps.deepNormal = nil
                        let g = pack(maps, preset: .gltf, prefix: entry.name)
                        glbMaterials.append(GLBWriter.MaterialImages(
                            name: entry.name,
                            baseColor: try encode(g[0]), orm: try encode(g[1]), normal: try encode(g[2]),
                            emissive: entry.maps.channels[.emissive]!.enumerated()
                                .contains { $0.offset % 4 != 3 && $0.element > 0 } ? try encode(g[3]) : nil,
                            alphaMask: g[0].hasAlpha,
                            alphaBlend: g[0].hasPartialAlpha,
                            emissiveStrength: entry.emissiveStrength, smooth: entry.smooth))
                    }
                }
                if options.includeGLB {
                    let glb = try GLBWriter.write(mesh: mesh.deliveryMesh(reduced:options.reducedDetail), materials: glbMaterials, preserveParts: options.preserveParts)
                    add("\(model).glb", glb)
                }
                let folder = FileWrapper(directoryWithFileWrappers: files)
                folder.preferredFilename = "\(model) textures"
                DispatchQueue.main.async { completion(.success(folder)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
