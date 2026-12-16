import Foundation
import simd

/// CPU-side per-material maps that model-input nodes read. Position is measured in texels
/// (world position divided by the texel's world size). Everything is on the material's
/// texel grid; uncovered texels are neutral.
struct ModelMapData {
    let width: Int
    let height: Int
    var positionTexels: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var curvature: [Float]
    var ao: [Float]
    var island: [Float]
    var covered: [Bool]

    /// AO levels used for the node input (finer than the one-shot Quick AO layer).
    static let aoLevels = 16

    /// CPU only; safe to call off the main thread.
    static func build(mesh: MeshData, positionMap pm: PositionMap) -> ModelMapData {
        let n = pm.width * pm.height
        let tws = pm.texelWorldSize
        let inv: Float = tws > 0 ? 1 / tws : 1
        var pos = [SIMD3<Float>](repeating: .zero, count: n)
        var isl = [Float](repeating: 0, count: n)
        let positions = pm.positions
        let islands = pm.islands
        for i in 0..<n where pm.covered[i] {
            pos[i] = positions[i] * inv
            isl[i] = islandValue(islands[i])
        }
        let curvature = CurvatureBaker.bake(pm)
        let bytes = AOBaker.bake(mesh: mesh, positionMap: pm, levels: aoLevels)
        var ao = [Float](repeating: 1, count: n)
        for i in 0..<n where pm.covered[i] {
            ao[i] = Float(bytes[i]) / 255
        }
        return ModelMapData(width: pm.width, height: pm.height, positionTexels: pos,
                            normals: pm.normals, curvature: curvature, ao: ao,
                            island: isl, covered: pm.covered)
    }

    /// Deterministic hash of an island id to 0...1 (-1, no island, gives 0).
    static func islandValue(_ id: Int32) -> Float {
        if id < 0 { return 0 }
        var h = UInt32(bitPattern: id) &+ 1
        h = h &* 2654435761
        h ^= h >> 15
        h = h &* 2246822519
        h ^= h >> 13
        return Float(h >> 8) / 16777215
    }
}
