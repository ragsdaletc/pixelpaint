import Foundation
import simd

/// Param packing for generator kinds (Task 7). Slot rules: NodeCommon.h.
/// `NodeParams.packGeneric(node)` gives the standard layout (floats/vectors/colors to f,
/// ints/bools/options to int slots, in spec order; seed to info.w).
extension NodeParams {
    static func packGenerator(_ node: GraphNode) -> NodeParams {
        packGeneric(node)
    }

    /// buffer(1) data for generator kinds; element count goes to i[1].w automatically.
    static func generatorExtraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        []
    }
}
