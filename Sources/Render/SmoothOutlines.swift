import Foundation
import Metal

/// The View menu's Smooth outlines: each dot of the 3D view looks at the model in four places, so its edges have no steps.
enum SmoothOutlines {
    static let key = "view.smoothOutlines"
    /// The post process needs the depth in one place per dot again, which older chips can't give.
    static let isSupported = GPU.shared.device.supportsTextureSampleCount(4) && GPU.shared.device.supportsFamily(.apple3)

    private(set) static var samples = isSupported && (UserDefaults.standard.object(forKey: key) as? Bool ?? true) ? 4 : 1

    static var isOn: Bool {
        get { samples > 1 }
        set {
            samples = newValue && isSupported ? 4 : 1
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
}

/// What draws into the 3D view, for a number of samples per dot.
final class ViewportPipelines {
    let main, step, xray, wire, hover, selection, stencil, backdrop, outline: MTLRenderPipelineState

    private static var made: [Int: ViewportPipelines] = [:]

    static func with(samples: Int) -> ViewportPipelines {
        if let known = made[samples] { return known }
        let fresh = ViewportPipelines(samples)
        made[samples] = fresh
        return fresh
    }

    private init(_ samples: Int) {
        func pipeline(_ vertex: String, _ fragment: String, blending: Bool = true) -> MTLRenderPipelineState {
            GPU.shared.makePipeline(vertex: vertex, fragment: fragment, colorFormats: [.bgra8Unorm], depth: .depth32Float,
                                    blending: blending, samples: samples)
        }
        main = pipeline("mesh_vertex", "mesh_fragment", blending: false)
        step = pipeline("mesh_vertex", "mesh_override_fragment", blending: false)
        xray = pipeline("mesh_vertex", "mesh_fragment")
        wire = pipeline("wire3d_vertex", "wire3d_fragment")
        hover = pipeline("mesh_vertex", "hover_mesh_fragment")
        selection = pipeline("mesh_vertex", "selection_mesh_fragment")
        stencil = pipeline("stencil_vertex", "stencil_fragment")
        backdrop = pipeline("uv_quad_vertex", "backdrop_fragment")
        outline = pipeline("outline_vertex", "selection_outline")
    }
}
