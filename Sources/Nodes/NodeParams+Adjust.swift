import Foundation
import simd

/// Param packing for adjust kinds and Image (Task 8). Slot rules: NodeCommon.h.
/// `NodeParams.packGeneric(node)` gives the standard layout (floats/vectors/colors to f,
/// ints/bools/options to int slots, in spec order; seed to info.w).
/// Blend is packed in NodeGPU.swift (its kernel is in NodeKernels.metal).
extension NodeParams {
    static func packAdjust(_ node: GraphNode) -> NodeParams {
        infoOnly(node)
    }

    /// buffer(1) data for adjust kinds (color ramp stops, palette colors — the active
    /// palette is `inputs.palette`); element count goes to i[1].w automatically.
    static func adjustExtraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        []
    }
}
