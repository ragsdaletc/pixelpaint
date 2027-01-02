import Foundation
import Metal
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
    var unit:Float = 1
    var owners: [Int32] = []
    var frames: [SIMD4<Float>] = []

    /// AO levels used for the node input (finer than the one-shot Quick AO layer).
    static let aoLevels = 16

    /// CPU only; safe to call off the main thread.
    static func build(mesh: MeshData, positionMap pm: PositionMap) -> ModelMapData {
        let n = pm.width * pm.height
        let tws = pm.texelWorldSize
        let inv: Float = tws > 0 ? 1 / tws : 1
        var pos = [SIMD3<Float>](repeating: .zero, count: n)
        var isl = [Float](repeating: 0, count: n)
        var nor = [SIMD3<Float>](repeating: .zero, count: n)
        for i in 0..<n {
            guard let here = pm.spot(i) else { continue }
            pos[i] = here.position * inv
            nor[i] = here.normal
            isl[i] = islandValue(pm.island(i))
        }
        let curvature = CurvatureBaker.bake(pm)
        let bytes = AOBaker.bake(mesh: mesh, positionMap: pm, levels: aoLevels)
        var ao = [Float](repeating: 1, count: n)
        for i in 0..<n where pm.isCovered(i) {
            ao[i] = Float(bytes[i]) / 255
        }
        return ModelMapData(width: pm.width, height: pm.height, positionTexels: pos,
                            normals: nor, curvature: curvature, ao: ao,
                            island: isl, covered: Array(pm.covered), unit:tws, owners: Array(pm.owners),
                            frames: mesh.objects.flatMap { SurfaceFrame(mesh,$0,unit:tws).rows })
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

/// `ModelMapData` uploaded for node kernels, on `NodeGPU.shared`'s device:
/// `position` rgba32Float (xyz in texels), `normal` rgba16Float (xyz),
/// `scalar` rgba16Float (r curvature, g AO, b island value, a covered 0/1).
final class ModelMaps {
    let width: Int
    let height: Int
    let position: MTLTexture
    let normal: MTLTexture
    let scalar: MTLTexture
    let unit:Float
    let frames: [SIMD4<Float>]

    init?(data: ModelMapData) {
        guard let gpu = NodeGPU.shared else { return nil }
        unit = data.unit
        frames = data.frames
        let w = data.width, h = data.height
        let n = w * h
        guard n > 0, data.positionTexels.count == n, data.normals.count == n, data.curvature.count == n,
              data.ao.count == n, data.island.count == n, data.covered.count == n else { return nil }
        var pos = [Float](repeating: 0, count: n * 4)
        var nrm = [UInt16](repeating: 0, count: n * 4)
        var sca = [UInt16](repeating: 0, count: n * 4)
        for i in 0..<n {
            let p = data.positionTexels[i]
            pos[i * 4] = p.x
            pos[i * 4 + 1] = p.y
            pos[i * 4 + 2] = p.z
            if data.owners.indices.contains(i) { pos[i*4+3] = Float(data.owners[i]+1) }
            let q = data.normals[i]
            nrm[i * 4] = NodeGPU.halfBits(q.x)
            nrm[i * 4 + 1] = NodeGPU.halfBits(q.y)
            nrm[i * 4 + 2] = NodeGPU.halfBits(q.z)
            sca[i * 4] = NodeGPU.halfBits(data.curvature[i])
            sca[i * 4 + 1] = NodeGPU.halfBits(data.ao[i])
            sca[i * 4 + 2] = NodeGPU.halfBits(data.island[i])
            sca[i * 4 + 3] = NodeGPU.halfBits(data.covered[i] ? 1 : 0)
        }
        let posTex = pos.withUnsafeBytes {
            gpu.makeTexture(width: w, height: h, format: .rgba32Float, bytes: $0, bytesPerRow: w * 16)
        }
        let nrmTex = nrm.withUnsafeBytes {
            gpu.makeTexture(width: w, height: h, format: .rgba16Float, bytes: $0, bytesPerRow: w * 8)
        }
        let scaTex = sca.withUnsafeBytes {
            gpu.makeTexture(width: w, height: h, format: .rgba16Float, bytes: $0, bytesPerRow: w * 8)
        }
        guard let posTex, let nrmTex, let scaTex else { return nil }
        width = w
        height = h
        position = posTex
        normal = nrmTex
        scalar = scaTex
    }
}
