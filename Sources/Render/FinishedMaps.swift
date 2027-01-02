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

    private var channels: [Channel: Map] = [:]
    private var normals: Map?
    var normal: MTLTexture? { normals?.read }

    /// One of the textures. A gray one holds one value and its alpha, and reads as if it had all four.
    private final class Map {
        let write: MTLTexture
        let read: MTLTexture
        let gray: Bool
        /// Each of the smaller versions by itself.
        lazy var levels: [MTLTexture] = (0..<write.mipmapLevelCount).compactMap {
            write.makeTextureView(pixelFormat: write.pixelFormat, textureType: .type2D, levels: $0..<($0 + 1), slices: 0..<1)
        }

        init?(_ width: Int, _ height: Int, _ format: MTLPixelFormat) {
            func make(_ format: MTLPixelFormat) -> MTLTexture? {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
                desc.usage = [.shaderRead, .shaderWrite]
                desc.storageMode = .private
                return GPU.shared.device.makeTexture(descriptor: desc)
            }
            if [.rg8Unorm, .rg16Float, .rg16Unorm].contains(format), let two = make(format),
               let all = two.makeTextureView(pixelFormat: two.pixelFormat, textureType: .type2D, levels: 0..<two.mipmapLevelCount, slices: 0..<1,
                                             swizzle: MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .green)) {
                write = two
                read = all
                self.gray = true
                return
            }
            guard let four = make(format) else { return nil }
            write = four
            read = four
            self.gray = false
        }
    }

    /// Channels that are only right where the last stroke went.
    private var rough: Set<Channel> = []
    var isRough: Bool { !rough.isEmpty }
    /// For every pixel, the nearest one that's on an island.
    private var nearest: MTLTexture?
    /// What `nearest` was made for.
    private var vertices: MTLBuffer?
    private var size = SIMD2(0, 0)

    subscript(channel: Channel) -> MTLTexture? { channels[channel]?.read }

    func clear() {
        channels = [:]
        normals = nil
        rough = []
        nearest = nil
        vertices = nil
        size = SIMD2(0, 0)
    }

    /// The UVs or the size changed since.
    func isOutdated(_ surface: Surface?, width: Int, height: Int) -> Bool {
        size != SIMD2(width, height) || vertices !== surface?.vertices
    }

    /// Brings the changed channels up to date. `painted`: the composites there are. `areas`: channels where only a part
    /// changed. While painting only that and what's close to it is done, the rest follows after the stroke.
    /// `deep`: Height and Normal have 16 bits.
    func encode(_ painted: [Channel: MTLTexture], changed: Set<Channel>, areas: [Channel: PixelBox] = [:], painting: Bool = false, surface: Surface?, width: Int, height: Int,
                heightFill: Float, strength: Float, deep: Bool = false, _ commands: MTLCommandBuffer) {
        guard let stages = Stages.shared else { return }
        var changed = changed, areas = areas
        if !painting {
            changed.formUnion(areas.keys)
            changed.formUnion(rough)
            areas = [:]
            rough = []
        }
        if isOutdated(surface, width: width, height: height) {
            changed = Set(Channel.allCases)
            areas = [:]
            rough = []
            size = SIMD2(width, height)
            vertices = surface?.vertices
            nearest = surface.flatMap { stages.spread($0, width: width, height: height, commands) }
        }
        var fresh: [MTLTexture] = []
        guard let enc = commands.makeComputeCommandEncoder() else { return }
        func run(_ stage: MTLComputePipelineState, _ from: MTLTexture, _ to: Map, _ area: PixelBox?) {
            // x: whether `nearest` counts. y: whether only two values are kept. z, w: where to begin.
            let box = area ?? PixelBox.whole(width, height)
            var setup = SIMD4<UInt32>(nearest == nil ? 0 : 1, to.gray ? 1 : 0, UInt32(box.x0), UInt32(box.y0))
            enc.setComputePipelineState(stage)
            enc.setTexture(from, index: 0)
            enc.setTexture(to.write, index: 1)
            enc.setTexture(nearest ?? stages.nothing, index: 2)
            enc.setBytes(&setup, length: 16, index: 0)
            stages.dispatch(enc, stage, box.width, box.height)
            guard area != nil else { fresh.append(to.write); return }
            enc.setComputePipelineState(stages.smaller)
            for level in 1..<max(1, to.levels.count) {
                let small = box.smaller(level)
                var start = SIMD2<UInt32>(UInt32(small.x0), UInt32(small.y0))
                enc.setTexture(to.levels[level - 1], index: 0)
                enc.setTexture(to.levels[level], index: 1)
                enc.setBytes(&start, length: 8, index: 0)
                stages.dispatch(enc, stages.smaller, small.width, small.height)
            }
        }
        // Far enough that the smaller versions are right next to the stroke too.
        areas = areas.compactMapValues { $0.grown(32, width, height) }
        rough.formUnion(areas.keys)
        for channel in Channel.allCases where channel != .normal && (changed.contains(channel) || areas[channel] != nil) {
            guard let from = painted[channel] else { channels[channel] = nil; continue }
            let old = Self.fitting(channels[channel], width, height)
            // Height has more than 256 steps.
            let bumpy: MTLPixelFormat = deep ? .rg16Unorm : .rg16Float
            guard let to = old ?? Map(width, height, channel == .height ? bumpy : channel.isGray ? .rg8Unorm : .rgba8Unorm) else { continue }
            channels[channel] = to
            run(stages.channel, from, to, old == nil ? nil : areas[channel])
        }
        let bumps = changed.contains(.height) || changed.contains(.normal)
        if bumps || areas[.height] != nil || areas[.normal] != nil {
            let old = Self.fitting(normals, width, height)
            if painted[.height] != nil || painted[.normal] != nil, let to = old ?? Map(width, height, deep ? .rgba16Unorm : .rgba8Unorm) {
                normals = to
                let both = areas[.height]?.union(areas[.normal]) ?? areas[.normal]
                let area: PixelBox? = bumps || old == nil ? nil : both
                var params = SIMD4<Float>(heightFill, strength, 0, 0)
                enc.setBytes(&params, length: 16, index: 1)
                enc.setTexture(painted[.normal] ?? GPU.transparent, index: 3)
                run(stages.normal, painted[.height] ?? GPU.transparent, to, area)
            } else { normals = nil }
        }
        enc.endEncoding()
        guard fresh.contains(where: { $0.mipmapLevelCount > 1 }), let blit = commands.makeBlitCommandEncoder() else { return }
        for texture in fresh where texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
    }

    private static func fitting(_ old: Map?, _ width: Int, _ height: Int) -> Map? {
        old.flatMap { $0.write.width == width && $0.write.height == height ? $0 : nil }
    }

    /// The pipelines, made the first time a material is smooth.
    final class Stages {
        static let shared = Stages()

        let channel: MTLComputePipelineState
        let normal: MTLComputePipelineState
        let smaller: MTLComputePipelineState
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
                  let smaller = stage("finish_smaller"), let nothing = Self.lookup(1, 1) else { return nil }
            self.channel = channel
            self.normal = normal
            self.smaller = smaller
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
