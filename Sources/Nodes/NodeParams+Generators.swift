import Foundation
import simd

/// Param packing for generator kinds (Task 7). Slot rules: NodeCommon.h.
/// `NodeParams.packGeneric(node)` gives the standard layout (floats/vectors/colors to f,
/// ints/bools/options to int slots, in spec order; seed to info.w).
extension NodeParams {
    static func packGenerator(_ node: GraphNode) -> NodeParams {
        if node.kind == .shape || node.kind == .splatter { return packShapes(node) }
        var p = packGeneric(node)
        if node.kind == .uvMapping, node.params["_maskOnly"] == .bool(true) {
            p.setInt(3,1)
            for (i,key) in ["cropLeft","cropRight","cropTop","cropBottom"].enumerated() {
                if case .float(let f) = node.value(key) { p.f[4+i].x = f }
            }
        }
        return p
    }

    /// Shape and Splatter have more settings than there are slots, so only the chosen shape's are sent.
    /// The slots are listed above each kernel.
    private static func packShapes(_ node: GraphNode) -> NodeParams {
        var p = packGeneric(node) // For the seed.
        p.f = [SIMD4<Float>](repeating: .zero, count: 16)
        p.i = [SIMD4<Int32>](repeating: .zero, count: 4)
        func number(_ name: String) -> Float {
            switch node.value(name) {
            case .float(let x): return x
            case .int(let x): return Float(x)
            case .bool(let b): return b ? 1 : 0
            default: return 0
            }
        }
        func whole(_ name: String) -> Int32 { Int32(clamping: Int(max(-1e6, min(1e6, number(name))).rounded())) }
        func index(_ name: String, _ options: [String]) -> Int32 {
            guard case .option(let o) = node.value(name) else { return 0 }
            return Int32(options.firstIndex(of: o) ?? 0)
        }
        let shape = NodeCatalog.shapes[Int(index("shape", NodeCatalog.shapes))]
        var own = SIMD2<Float>.zero
        var count: Int32 = 0
        switch shape {
        case "square": own = SIMD2(number("corner"), number("bevel"))
        case "disc", "capsule": own.x = number("softness")
        case "dome": own.x = number("roundness")
        case "bell", "halfBell": own.x = number("fullness")
        case "ridgedBell": own.x = number("fullness"); count = whole("ridges")
        case "cone": own = SIMD2(number("sharpness"), number("flatTop"))
        case "pyramid": own.y = number("flatTop")
        case "gradation": own.x = number("midpoint")
        case "waves": count = whole("waves")
        case "crescent": own.x = number("crescent")
        case "ring": own.x = number("hole")
        default: own.x = number("corner"); count = whole("sides")
        }
        if node.kind == .shape {
            p.f[0] = SIMD4(number("width"), number("height"), own.x, own.y)
            p.f[1] = SIMD4(number("rotation"), number("thickness"), 0, 0)
            p.i[0] = SIMD4(index("shape", NodeCatalog.shapes), count, whole("outline"), whole("tiling"))
            return p
        }
        var center = SIMD2<Float>(0.5, 0.5)
        if case .vector(let c) = node.value("center") { center = SIMD2(c.x, c.y) }
        p.f[0] = SIMD4(center.x, center.y, number("radius"), number("offset"))
        p.f[1] = SIMD4(number("sizeX"), number("sizeY"), number("sizeRandomX"), number("sizeRandomY"))
        p.f[2] = SIMD4(number("scale"), number("scaleRandom"), number("positionRandom"), number("valueRandom"))
        p.f[3] = SIMD4(number("rotation"), number("rotationRandom"), own.x, own.y)
        p.i[0] = SIMD4(index("layout", NodeCatalog.splatterLayouts), whole("count"), whole("columns"), whole("rows"))
        p.i[1] = SIMD4(whole("alignToCircle"), index("shape", NodeCatalog.shapes), count,
                       index("offsetType", NodeCatalog.offsetTypes))
        return p
    }

    /// buffer(1) data for generator kinds; element count goes to the extra-count slot automatically.
    static func generatorExtraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        []
    }
}
