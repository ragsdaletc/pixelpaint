import Foundation
import Metal

/// A shader that can be drawn with, and the numbers and pictures it reads.
struct ReadyShader {
    let build: ShaderBuild
    /// The graph's own. Another graph with the same code may share the build.
    let code: ShaderCode
    let values: MTLBuffer?
    let pictures: [MTLTexture]

    /// The layers' own maps are set apart from these, with the material (PaintMaterial.maps).
    func bind(_ enc: MTLRenderCommandEncoder, _ uniforms: ShaderUniforms) {
        var u = uniforms
        enc.setFragmentBuffer(values, offset: 0, index: 7)
        enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 8)
        for (i, picture) in pictures.enumerated() { enc.setFragmentTexture(picture, index: 24 + i) }
    }

    /// The same for the half that moves the model. It reads the material's fills and maps too.
    func bindMovement(_ enc: MTLRenderCommandEncoder, _ uniforms: ShaderUniforms, _ material: MaterialUniforms, _ maps: [MTLTexture]) {
        guard code.offsets else { return }
        var u = uniforms, m = material
        enc.setVertexBytes(&m, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
        enc.setVertexBuffer(values, offset: 0, index: 7)
        enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 8)
        for (i, map) in maps.enumerated() { enc.setVertexTexture(map, index: i) }
        for (i, picture) in pictures.enumerated() { enc.setVertexTexture(picture, index: 24 + i) }
    }
}

extension MTLCommandBuffer {
    /// The graphics chip stopped working on it, as with code that never ends.
    var gaveUp: Bool {
        guard status == .error, let error = error as? MTLCommandBufferError else { return false }
        return error.code != .notPermitted && error.code != .outOfMemory
    }
}

/// Keeps one graph's shader compiled. While a new version compiles, or when it can't be, the last one that
/// worked stays. A changed number doesn't need compiling.
final class LiveShader {
    /// The last version that worked.
    private var built: ReadyShader?
    /// That version, where it's made for the samples the 3D view draws with now.
    var ready: ReadyShader? {
        guard let built else { return nil }
        if built.build.samples == SmoothOutlines.samples { return built }
        if !compiling, let program, failed != Self.key(program, SmoothOutlines.samples) { follow() }
        return self.built?.build.samples == SmoothOutlines.samples ? self.built : nil
    }
    private(set) var problems: [ShaderCode.Problem] = []
    private var program: ShaderProgram?
    private var code: ShaderCode?
    private var images: [UUID: Data] = [:]
    private var passes: [ShaderBuild.Pass] = []
    private var compiling = false
    /// The version that couldn't be compiled last.
    private var failed: NSString?
    var isWorking: Bool { compiling }
    /// Programs that took too long to draw.
    private var stopped: Set<String> = []
    /// A compile ended.
    private let finished: () -> Void

    init(finished: @escaping () -> Void) { self.finished = finished }

    private static let queue = DispatchQueue(label: "shaders", qos: .userInitiated, attributes: .concurrent)
    /// So undo doesn't have to compile again.
    private static let builds: NSCache<NSString, ShaderBuild> = {
        let cache = NSCache<NSString, ShaderBuild>()
        cache.countLimit = 32
        return cache
    }()

    /// Shows this version as soon as it's compiled.
    func show(_ code: ShaderCode, images: [UUID: Data], passes: [ShaderBuild.Pass], nodes: Bool = false, live: Bool = false) {
        self.code = code
        self.images = images
        self.passes = passes
        program = ShaderProgram(code, nodes: nodes, live: live)
        follow()
    }

    private static func key(_ program: ShaderProgram, _ samples: Int) -> NSString { "\(samples) \(program.key)" as NSString }

    private func follow() {
        guard let code, let program else { return }
        let samples = SmoothOutlines.samples
        guard code.problems.isEmpty else { problems = code.problems; return }
        guard !stopped.contains(program.key) else { return }
        var known = Self.builds.object(forKey: Self.key(program, samples))
        if let build = built?.build, build.program.key == program.key, build.samples == samples { known = build }
        if let known {
            use(known)
            if passes.allSatisfy({ known[$0] != nil }) { return }
        }
        guard !compiling else { return }
        compiling = true
        // The same code can be drawn in another way now. What it could do before stays.
        let wanted = passes + (known?.passes ?? []).filter { !passes.contains($0) }
        Self.queue.async { [weak self] in
            let result = Result { try ShaderBuild(program, passes: wanted, samples: samples) }
            DispatchQueue.main.async { self?.compiled(program, samples, result) }
        }
    }

    private func use(_ build: ShaderBuild) {
        guard let code else { return }
        problems = []
        built = ReadyShader(build: build, code: code, values: Self.buffer(code.values), pictures: Self.textures(code.pictures, images))
    }

    private func compiled(_ done: ShaderProgram, _ samples: Int, _ result: Result<ShaderBuild, Error>) {
        compiling = false
        if case .success(let build) = result { Self.builds.setObject(build, forKey: Self.key(done, samples)) }
        let missing = (try? result.get()).map { build in passes.contains { build[$0] == nil } } ?? false
        if program?.key != done.key || samples != SmoothOutlines.samples || missing {
            // The graph or the view changed in the meantime, or it has to draw in more ways than it did then.
            follow()
        } else {
            switch result {
            case .success(let build):
                failed = nil
                use(build)
            case .failure(let error):
                failed = Self.key(done, samples)
                problems = done.problems((error as? ShaderBuild.Failure)?.report ?? "")
            }
        }
        finished()
    }

    /// Switches off what's being drawn until it changes.
    func stop(_ message: String) {
        guard let key = built?.build.program.key else { return }
        stopped.insert(key)
        built = nil
        problems = [ShaderCode.Problem(node: nil, line: nil, message: message)]
    }

    // MARK: What it reads

    private static func buffer(_ values: [ShaderCode.Value]) -> MTLBuffer? {
        let numbers = values.isEmpty ? [SIMD4<Float>.zero] : values.map(\.number)
        return GPU.shared.device.makeBuffer(bytes: numbers, length: numbers.count * 16, options: .storageModeShared)
    }

    /// Decoded once per picture.
    private static let decoded: NSCache<NSString, MTLTexture> = {
        let cache = NSCache<NSString, MTLTexture>()
        cache.countLimit = 48
        return cache
    }()

    private static func texture(width: Int, height: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        return GPU.shared.device.makeTexture(descriptor: desc)
    }

    /// One for each place a shader has, empty where it reads nothing.
    static func textures(_ pictures: [ShaderCode.Picture], _ images: [UUID: Data]) -> [MTLTexture] {
        (0..<ShaderCode.pictureLimit).map { i in
            guard pictures.indices.contains(i), case .image(let id) = pictures[i].source, let data = images[id] else { return GPU.transparent }
            let key = "\(id) \(data.count)" as NSString
            if let known = decoded.object(forKey: key) { return known }
            guard let picture = PixelImage.decodeRGBA(data), let made = texture(width: picture.width, height: picture.height) else { return GPU.transparent }
            made.replace(region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0,
                         withBytes: picture.bytes, bytesPerRow: picture.width * 4)
            // The Smooth style reads the smaller versions from further away.
            if made.mipmapLevelCount > 1, let commands = GPU.shared.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: made)
                blit.endEncoding()
                commands.commit()
            }
            decoded.setObject(made, forKey: key)
            return made
        }
    }
}
