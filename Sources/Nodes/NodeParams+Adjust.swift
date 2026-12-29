import Foundation
import simd

/// Param packing for adjust kinds and Image (Task 8). Slot rules: NodeCommon.h.
/// `NodeParams.packGeneric(node)` gives the standard layout (floats/vectors/colors to f,
/// ints/bools/options to int slots, in spec order; seed to info.w).
/// Blend is packed in NodeGPU.swift (its kernel is in NodeKernels.metal).
extension NodeParams {
    /// Most ramp stops a Color ramp node sends to the GPU.
    static let maxRampStops = 16

    static func packAdjust(_ node: GraphNode) -> NodeParams {
        var p = packGeneric(node)
        if node.kind == .dither {
            p.setInt(0, Int32(ditherRawValue(node)))
        }
        if node.kind == .image {
            let mapping = TextureMapping(node)
            p.f[6] = SIMD4(mapping.place, 0)
            p.f[8] = SIMD4(mapping.stretch, 0)
            p.f[9] = mapping.rotation.inverse.vector
        }
        return p
    }

    /// DitherPattern raw value for a Dither node. The brush-only "off" and "pressure"
    /// patterns, and unknown names, fall back to checker.
    static func ditherRawValue(_ node: GraphNode) -> Int {
        if case .option(let name) = node.value("pattern"),
           let pattern = DitherPattern.allCases.first(where: { String(describing: $0) == name }),
           pattern != .off, pattern != .pressure {
            return pattern.rawValue
        }
        return DitherPattern.checker.rawValue
    }

    /// buffer(1) data for adjust kinds (color ramp stops, palette colors — the active
    /// palette is `inputs.palette`); element count goes to the extra-count slot automatically.
    static func adjustExtraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        switch node.kind {
        case .colorRamp:
            guard case .ramp(let stops) = node.value("ramp") else { return [] }
            return rampData(stops)
        case .snapToPalette:
            if case .palette(let copy?) = node.value("palette") { return copy.colors }
            return inputs.palette
        default:
            return []
        }
    }

    /// Stops sorted by position (stable), at most 16, as pairs: color, then position in .x.
    static func rampData(_ stops: [RampStop]) -> [SIMD4<Float>] {
        let indexed = stops.enumerated().sorted {
            $0.element.position != $1.element.position
                ? $0.element.position < $1.element.position : $0.offset < $1.offset
        }
        var out: [SIMD4<Float>] = []
        for item in indexed.prefix(maxRampStops) {
            out.append(item.element.color)
            out.append(SIMD4<Float>(item.element.position, 0, 0, 0))
        }
        return out
    }
}
