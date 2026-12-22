import Foundation
import simd

/// Param packing for generator kinds (Task 7). Slot rules: NodeCommon.h.
/// `NodeParams.packGeneric(node)` gives the standard layout (floats/vectors/colors to f,
/// ints/bools/options to int slots, in spec order; seed to info.w).
extension NodeParams {
    static func packGenerator(_ node: GraphNode) -> NodeParams {
        var p = packGeneric(node)
        if node.kind == .uvMapping, node.params["_maskOnly"] == .bool(true) {
            p.setInt(3,1)
            for (i,key) in ["cropLeft","cropRight","cropTop","cropBottom"].enumerated() {
                if case .float(let f) = node.value(key) { p.f[4+i].x = f }
            }
        }
        return p
    }

    /// buffer(1) data for generator kinds; element count goes to the extra-count slot automatically.
    static func generatorExtraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        []
    }
}
