import Foundation
import Metal
import simd

/// A small mesh that shaders are shown on.
struct ShaderStage {
    let vertices: MTLBuffer
    let indices: MTLBuffer
    let count: Int
    let frame: FrameUniforms
    let uniforms: ShaderUniforms
    let isSolid: Bool

    private init?(_ source: MeshData, view: simd_float4x4, eye: SIMD3<Float>, isSolid: Bool) {
        var mesh = source
        mesh.ensureScene("Preview")
        mesh.computeTangents()
        guard let item = mesh.objects.first,
              let vb = GPU.shared.device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride, options: .storageModeShared),
              let ib = GPU.shared.device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * 4, options: .storageModeShared) else { return nil }
        vertices = vb
        indices = ib
        count = mesh.indices.count
        let box = mesh.bounds()
        uniforms = ShaderUniforms(SurfaceFrame(mesh, item), center: (box.min + box.max) / 2, extent: simd_reduce_max(box.max - box.min))
        frame = FrameUniforms(viewProj: view, cameraPos: SIMD4(eye, 1), lightDir: SIMD4(0, 0, 1, 0), params: .zero)
        self.isSolid = isSolid
    }

    static let ball: ShaderStage? = {
        let eye = SIMD3<Float>(0, 0, 3)
        let view = parallelProjection(height: 1.04, aspect: 1, near: 0.1, far: 10) * lookAt(eye: eye, center: .zero, up: SIMD3(0, 1, 0))
        return ShaderStage(PrimitiveShape.sphere.mesh(size: 1, segments: 64), view: view, eye: eye, isSolid: true)
    }()

    /// The whole texture, filling what it's drawn in.
    static let square: ShaderStage? = {
        let corners: [SIMD2<Float>] = [[0, 0], [0, 1], [1, 1], [1, 0]]
        let vertices = corners.map { Vertex(position: SIMD3($0.x * 2 - 1, 1 - $0.y * 2, 0), normal: SIMD3(0, 0, 1), uv: $0) }
        let mesh = MeshData.assemble(vertices: vertices, perMaterial: [[0, 1, 2, 0, 2, 3]], names: ["Preview"], hasUVs: true)
        return ShaderStage(mesh, view: matrix_identity_float4x4, eye: SIMD3(0, 0, 3), isSolid: false)
    }()

    /// Draws one output of one node. The pipeline and the place to draw at are set already. `place`: for a flat
    /// drawing in the UV view (ShaderUniforms.place).
    func draw(_ enc: MTLRenderCommandEncoder, _ shader: ReadyShader, _ material: PaintMaterial, pick: SIMD4<Int32>, time: Float,
              place: SIMD4<Float>? = nil) {
        var f = frame, p = pick, u = uniforms
        if let place {
            u.place = place
            enc.setVertexBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 8)
        }
        u.info = SIMD4(time, place == nil ? 0 : -1, Float(material.width), Float(material.height))
        var m = MaterialUniforms(material: material, index: 0, viewMode: .lit)
        enc.setCullMode(isSolid ? .back : .none)
        enc.setVertexBuffer(vertices, offset: 0, index: 0)
        enc.setVertexBytes(&f, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&f, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&m, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
        for (i, map) in material.maps.enumerated() { enc.setFragmentTexture(map, index: i) }
        shader.bind(enc, u)
        enc.setFragmentBytes(&p, length: 16, index: 9)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32, indexBuffer: indices, indexBufferOffset: 0)
    }
}

/// What shaders need to know about the objects of the model. Kept until its shape changes.
final class ShaderPlaces {
    private var known: [UUID: ShaderUniforms] = [:]
    private var box: (center: SIMD3<Float>, extent: Float)?
    private weak var vertices: MTLBuffer?

    func uniforms(_ mesh: MeshData, _ item: SceneItem, _ buffer: MTLBuffer) -> ShaderUniforms {
        if vertices !== buffer {
            known = [:]
            box = nil
            vertices = buffer
        }
        if let done = known[item.id] { return done }
        let whole = box ?? {
            let b = mesh.bounds()
            return ((b.min + b.max) / 2, max(simd_reduce_max(b.max - b.min), 0.000001))
        }()
        box = whole
        let made = ShaderUniforms(SurfaceFrame(mesh, item), center: whole.center, extent: whole.extent)
        known[item.id] = made
        return made
    }
}

extension PaintMaterial {
    /// What its layers add up to, in the order the shaders read them.
    var maps: [MTLTexture] {
        func map(_ channel: Channel) -> MTLTexture {
            guard let painted = existingComposite(channel) else { return GPU.transparent }
            return smooth ? finished[channel] ?? painted : painted
        }
        return [map(.baseColor), map(.roughness), map(.metallic), map(.opacity), normalTexture ?? GPU.flatNormal,
                map(.emissive), map(.ao), map(.height)]
    }
}
