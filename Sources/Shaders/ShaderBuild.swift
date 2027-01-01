import Foundation
import Metal

/// A compiled shader, and the pipelines that draw with it.
final class ShaderBuild {
    enum Pass: CaseIterable {
        /// The lit model, and its see-through parts.
        case solid, blended
        /// What the app draws of a model that its shader moves.
        case picking, hover, selection
        /// Single nodes: on the model, laid out as its UVs, as small pictures, and as plain numbers.
        case node, nodeFlat, thumbnail, numbers
        /// Which way the model faces, for a post process that asks.
        case normals
        /// The post process over the whole view, one of its nodes, that node as a small picture, and as plain numbers.
        case post, postNode, postThumbnail, postNumbers
    }

    struct Failure: Error {
        /// What the compiler said.
        let report: String
    }

    let program: ShaderProgram
    /// How many samples a dot of the 3D view has.
    let samples: Int
    private let pipelines: [Pass: MTLRenderPipelineState]

    /// Takes a moment, so it belongs on a queue of its own.
    init(_ program: ShaderProgram, passes: [Pass], samples: Int = 1, gpu: GPU = .shared) throws {
        self.program = program
        self.samples = samples
        let library: MTLLibrary
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        do { library = try gpu.device.makeLibrary(source: program.source, options: options) } catch {
            throw Failure(report: (error as NSError).localizedDescription)
        }
        var made: [Pass: MTLRenderPipelineState] = [:]
        for pass in passes {
            do { made[pass] = try Self.pipeline(pass, library, gpu, samples) } catch { throw Failure(report: (error as NSError).localizedDescription) }
        }
        pipelines = made
    }

    subscript(pass: Pass) -> MTLRenderPipelineState? { pipelines[pass] }
    var passes: [Pass] { Array(pipelines.keys) }

    /// The passes a material needs in the 3D view. `normals`: there's a post process that reads them.
    static func passes(for code: ShaderCode, normals: Bool = false) -> [Pass] {
        (code.pieces[.offset] == nil ? [.solid, .blended] : [.solid, .blended, .picking, .hover, .selection]) + (normals ? [.normals] : [])
    }

    private static func pipeline(_ pass: Pass, _ library: MTLLibrary, _ gpu: GPU, _ samples: Int) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        var formats: [MTLPixelFormat] = [.bgra8Unorm]
        var blending = false
        var vertex = "shader_vertex"
        desc.depthAttachmentPixelFormat = .depth32Float
        switch pass {
        case .solid, .blended:
            desc.fragmentFunction = library.makeFunction(name: "shader_fragment")
            blending = pass == .blended
        case .picking:
            desc.fragmentFunction = gpu.library.makeFunction(name: "pick_fragment")
            formats = [.rgba32Float, .rgba32Float]
        case .hover:
            desc.fragmentFunction = gpu.library.makeFunction(name: "hover_mesh_fragment")
            blending = true
        case .selection:
            desc.fragmentFunction = gpu.library.makeFunction(name: "selection_mesh_fragment")
            blending = true
        case .node, .nodeFlat, .thumbnail, .numbers:
            desc.fragmentFunction = library.makeFunction(name: "shader_node_fragment")
            if pass != .node { desc.depthAttachmentPixelFormat = .invalid }
            if pass == .nodeFlat { vertex = "shader_uv_vertex" }
            if pass == .thumbnail { formats = [.rgba8Unorm] }
            if pass == .numbers { formats = [.rgba32Float] }
        case .normals:
            desc.fragmentFunction = library.makeFunction(name: "shader_normal_fragment")
            formats = [ScenePicture.normalFormat]
        case .post, .postNode:
            vertex = "post_vertex"
            desc.fragmentFunction = library.makeFunction(name: pass == .post ? "post_fragment" : "post_node_fragment")
        case .postThumbnail, .postNumbers:
            vertex = "post_vertex"
            desc.fragmentFunction = library.makeFunction(name: "post_thumbnail_fragment")
            desc.depthAttachmentPixelFormat = .invalid
            formats = [pass == .postThumbnail ? .rgba8Unorm : .rgba32Float]
        }
        switch pass {
        case .solid, .blended, .hover, .selection, .node, .post, .postNode: desc.rasterSampleCount = samples
        case .picking, .nodeFlat, .thumbnail, .numbers, .normals, .postThumbnail, .postNumbers: break
        }
        desc.vertexFunction = library.makeFunction(name: vertex)
        for (i, format) in formats.enumerated() { GPU.set(desc.colorAttachments[i], format, blending: blending) }
        return try gpu.device.makeRenderPipelineState(descriptor: desc)
    }
}
