import Metal
import simd

/// A material's textures with the Smooth style, ready to be filtered and exported: color goes on past the edges of
/// the UV islands, and there are smaller versions for when the model is far away. What's painted isn't touched.
final class FinishedMaps {
    /// The triangles that show a texture.
    struct Surface {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        /// Parts of `indices`.
        let ranges: [Range<Int>]
    }

    private var channels: [Channel: MTLTexture] = [:]
    private(set) var normal: MTLTexture?
    /// For every pixel, the nearest one that's on an island.
    private var nearest: MTLTexture?
    /// What `nearest` was made for.
    private var vertices: MTLBuffer?
    private var size = SIMD2(0, 0)

    subscript(channel: Channel) -> MTLTexture? { channels[channel] }

    func clear() {
        channels = [:]
        normal = nil
        nearest = nil
        vertices = nil
        size = SIMD2(0, 0)
    }

    /// The UVs or the size changed since.
    func isOutdated(_ surface: Surface?, width: Int, height: Int) -> Bool {
        size != SIMD2(width, height) || vertices !== surface?.vertices
    }

    /// Brings the changed channels up to date. `painted`: the composites there are.
    func encode(_ painted: [Channel: MTLTexture], changed: Set<Channel>, surface: Surface?, width: Int, height: Int,
                heightFill: Float, strength: Float, _ commands: MTLCommandBuffer) {
        guard let stages = Stages.shared else { return }
        var changed = changed
        if isOutdated(surface, width: width, height: height) {
            changed = Set(Channel.allCases)
            size = SIMD2(width, height)
            vertices = surface?.vertices
            nearest = surface.flatMap { stages.spread($0, width: width, height: height, commands) }
        }
        var fresh: [MTLTexture] = []
        guard let enc = commands.makeComputeCommandEncoder() else { return }
        func run(_ stage: MTLComputePipelineState, _ from: MTLTexture, _ to: MTLTexture) {
            var padded: UInt32 = nearest == nil ? 0 : 1
            enc.setComputePipelineState(stage)
            enc.setTexture(from, index: 0)
            enc.setTexture(to, index: 1)
            enc.setTexture(nearest ?? stages.nothing, index: 2)
            enc.setBytes(&padded, length: 4, index: 0)
            stages.dispatch(enc, stage, width, height)
            fresh.append(to)
        }
        for channel in Channel.allCases where changed.contains(channel) && channel != .normal {
            guard let from = painted[channel] else { channels[channel] = nil; continue }
            // Height has more than 256 steps.
            let format: MTLPixelFormat = channel == .height ? .rgba16Float : .rgba8Unorm
            guard let to = Self.target(channels[channel], width, height, format) else { continue }
            channels[channel] = to
            run(stages.channel, from, to)
        }
        if changed.contains(.height) || changed.contains(.normal) {
            if painted[.height] != nil || painted[.normal] != nil, let to = Self.target(normal, width, height, .rgba8Unorm) {
                normal = to
                var params = SIMD4<Float>(heightFill, strength, 0, 0)
                enc.setBytes(&params, length: 16, index: 1)
                enc.setTexture(painted[.normal] ?? GPU.transparent, index: 3)
                run(stages.normal, painted[.height] ?? GPU.transparent, to)
            } else { normal = nil }
        }
        enc.endEncoding()
        guard fresh.contains(where: { $0.mipmapLevelCount > 1 }), let blit = commands.makeBlitCommandEncoder() else { return }
        for texture in fresh where texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
    }

    private static func target(_ old: MTLTexture?, _ width: Int, _ height: Int, _ format: MTLPixelFormat) -> MTLTexture? {
        if let old, old.width == width, old.height == height { return old }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        return GPU.shared.device.makeTexture(descriptor: desc)
    }

    /// The pipelines, made the first time a material is smooth.
    final class Stages {
        static let shared = Stages()

        let channel: MTLComputePipelineState
        let normal: MTLComputePipelineState
        private let jump: MTLComputePipelineState
        private let cover: MTLRenderPipelineState
        /// Stands in where there's nothing to look up.
        let nothing: MTLTexture

        private init?() {
            let gpu = GPU.shared
            func stage(_ name: String) -> MTLComputePipelineState? {
                gpu.library.makeFunction(name: name).flatMap { try? gpu.device.makeComputePipelineState(function: $0) }
            }
            guard let channel = stage("finish_channel"), let normal = stage("finish_normal"), let jump = stage("finish_spread"),
                  let nothing = Self.lookup(1, 1) else { return nil }
            self.channel = channel
            self.normal = normal
            self.jump = jump
            self.nothing = nothing
            cover = gpu.makePipeline(vertex: "cover_vertex", fragment: "cover_fragment", colorFormats: [.rg16Uint])
        }

        private static func lookup(_ width: Int, _ height: Int) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Uint, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
            desc.storageMode = .private
            return GPU.shared.device.makeTexture(descriptor: desc)
        }

        func dispatch(_ enc: MTLComputeCommandEncoder, _ stage: MTLComputePipelineState, _ width: Int, _ height: Int) {
            let w = stage.threadExecutionWidth, h = max(1, stage.maxTotalThreadsPerThreadgroup / w)
            enc.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        }

        /// Draws the islands, then lets every other pixel find the nearest one.
        func spread(_ surface: Surface, width: Int, height: Int, _ commands: MTLCommandBuffer) -> MTLTexture? {
            guard var from = Self.lookup(width, height), var to = Self.lookup(width, height) else { return nil }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = from
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 65535, green: 65535, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            guard let draw = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            draw.setRenderPipelineState(cover)
            draw.setCullMode(.none)
            draw.setVertexBuffer(surface.vertices, offset: 0, index: 0)
            for range in surface.ranges where !range.isEmpty {
                draw.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                           indexBuffer: surface.indices, indexBufferOffset: range.lowerBound * 4)
            }
            draw.endEncoding()
            var jumps: [Int32] = []
            var step = 1
            while step * 2 < max(width, height) { step *= 2 }
            while step >= 1 { jumps.append(Int32(step)); step /= 2 }
            // A second round of the smallest jump catches the few pixels that got the second nearest.
            jumps.append(1)
            guard let enc = commands.makeComputeCommandEncoder() else { return nil }
            enc.setComputePipelineState(jump)
            for var distance in jumps {
                enc.setTexture(from, index: 0)
                enc.setTexture(to, index: 1)
                enc.setBytes(&distance, length: 4, index: 0)
                dispatch(enc, jump, width, height)
                swap(&from, &to)
            }
            enc.endEncoding()
            return from
        }
    }
}

extension PaintDocument {
    /// The triangles that show a material's texture, with modifiers.
    func finishedSurface(_ material: Int) -> FinishedMaps.Surface? {
        guard let vertices = generated?.vertices ?? vertexBuffer, let indices = generated?.indices ?? indexBuffer else { return nil }
        let ranges = paintMesh.submeshes.filter { $0.materialIndex == material && $0.indexCount > 0 }
            .map { $0.indexStart..<($0.indexStart + $0.indexCount) }
        return FinishedMaps.Surface(vertices: vertices, indices: indices, ranges: ranges)
    }
}
