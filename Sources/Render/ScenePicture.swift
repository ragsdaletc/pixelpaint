import Metal
import simd

/// Must match PostUniforms in ShaderPost.h.
struct PostUniforms {
    /// Seconds, nothing, the picture's size in pixels.
    var info: SIMD4<Float>
    var lens: SIMD4<Float>
}

/// What a 3D view draws before its post process: the picture, how deep everything lies, and which way it faces.
struct ScenePicture {
    let color: MTLTexture
    let depth: MTLTexture
    /// What `color` and `depth` are made of where each dot has several samples.
    var samples: (color: MTLTexture, depth: MTLTexture)?
    /// Only while the post process asks for it.
    let normal: MTLTexture?
    /// The normals are drawn apart, with a depth of their own.
    let normalDepth: MTLTexture?
    /// Turns depth into distance.
    var lens = SIMD4<Float>(0, 1, 1, 0)

    static let colorFormat = MTLPixelFormat.bgra8Unorm, normalFormat = MTLPixelFormat.rgb10a2Unorm, depthFormat = MTLPixelFormat.depth32Float

    init?(width: Int, height: Int, normals: Bool, samples count: Int = 1) {
        func texture(_ format: MTLPixelFormat, _ count: Int = 1) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead]
            if count > 1 {
                desc.textureType = .type2DMultisample
                desc.sampleCount = count
                desc.usage = .renderTarget
            }
            desc.storageMode = .private
            return GPU.shared.device.makeTexture(descriptor: desc)
        }
        guard let color = texture(Self.colorFormat), let depth = texture(Self.depthFormat) else { return nil }
        self.color = color
        self.depth = depth
        if count > 1 {
            guard let colors = texture(Self.colorFormat, count), let depths = texture(Self.depthFormat, count) else { return nil }
            samples = (colors, depths)
        }
        normal = normals ? texture(Self.normalFormat) : nil
        normalDepth = normals ? texture(Self.depthFormat) : nil
        if normals && (normal == nil || normalDepth == nil) { return nil }
    }

    func fits(width: Int, height: Int, normals: Bool, samples count: Int = 1) -> Bool {
        color.width == width && color.height == height && (normal != nil) == normals && (samples?.color.sampleCount ?? 1) == count
    }

    /// The numbers that turn depth back into the distance along the view: (x - d y) / (z - d w).
    static func lens(_ projection: simd_float4x4) -> SIMD4<Float> {
        SIMD4(projection.columns.3.z, projection.columns.3.w, projection.columns.2.z, projection.columns.2.w)
    }

    func uniforms(time: Float) -> PostUniforms {
        PostUniforms(info: SIMD4(time, 0, Float(color.width), Float(color.height)), lens: lens)
    }

    /// Draws `shader` over all of what's being drawn on. `part`: the part of the picture that shows, as origin and size.
    /// `pick`: one output of one node instead of the whole graph. The pipeline is set already.
    func draw(_ enc: MTLRenderCommandEncoder, _ shader: ReadyShader, time: Float, part: SIMD4<Float> = SIMD4(0, 0, 1, 1),
              pick: SIMD4<Int32>? = nil) {
        var part = part, u = uniforms(time: time)
        enc.setCullMode(.none)
        enc.setVertexBytes(&part, length: 16, index: 0)
        enc.setFragmentTexture(color, index: 0)
        enc.setFragmentTexture(depth, index: 1)
        enc.setFragmentTexture(normal ?? GPU.transparent, index: 2)
        for (i, picture) in shader.pictures.enumerated() { enc.setFragmentTexture(picture, index: 24 + i) }
        enc.setFragmentBuffer(shader.values, offset: 0, index: 7)
        enc.setFragmentBytes(&u, length: MemoryLayout<PostUniforms>.stride, index: 8)
        if var pick { enc.setFragmentBytes(&pick, length: 16, index: 9) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
