import Metal
import simd

/// Shared Metal device, queue and shader library.
final class GPU {
    static let shared = GPU()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else {
            fatalError("Metal is not available")
        }
        self.device = device
        self.queue = queue
        self.library = library
    }

    func makePipeline(vertex: String, fragment: String, colorFormats: [MTLPixelFormat],
                      depth: MTLPixelFormat = .invalid, blending: Bool = false, samples: Int = 1) -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: vertex)
        desc.fragmentFunction = library.makeFunction(name: fragment)
        for (i, format) in colorFormats.enumerated() {
            Self.set(desc.colorAttachments[i], format, blending: blending)
        }
        desc.depthAttachmentPixelFormat = depth
        desc.rasterSampleCount = samples
        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            fatalError("Pipeline \(vertex)/\(fragment) failed: \(error)")
        }
    }
}

extension GPU {
    /// What an unused channel reads, and a surface without bumps.
    static let transparent = solid([0, 0, 0, 0])
    static let flatNormal = solid([128, 128, 255, 255])

    /// A texture of one pixel.
    static func solid(_ bytes: [UInt8]) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: bytes, bytesPerRow: 4)
        return tex
    }

    static func set(_ attachment: MTLRenderPipelineColorAttachmentDescriptor, _ format: MTLPixelFormat, blending: Bool) {
        attachment.pixelFormat = format
        guard blending else { return }
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
}

// MARK: - Matrix helpers (right-handed, Metal clip depth 0...1)

func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1 / tan(fovY * 0.5)
    let x = y / aspect
    let z = far / (near - far)
    return simd_float4x4(columns: (
        SIMD4(x, 0, 0, 0),
        SIMD4(0, y, 0, 0),
        SIMD4(0, 0, z, -1),
        SIMD4(0, 0, z * near, 0)))
}

func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
    let f = simd_normalize(center - eye)
    let s = simd_normalize(simd_cross(f, up))
    let u = simd_cross(s, f)
    return simd_float4x4(columns: (
        SIMD4(s.x, u.x, -f.x, 0),
        SIMD4(s.y, u.y, -f.y, 0),
        SIMD4(s.z, u.z, -f.z, 0),
        SIMD4(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)))
}
