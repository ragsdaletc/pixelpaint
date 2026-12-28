import XCTest
import Metal
import simd
@testable import PixelPaint

final class Build103Tests: XCTestCase {
    /// The two passes the viewport makes for a material, over a clear background. Returns red.
    private func draw(opacity: Float, mode: ViewMode, background: Double = 0) throws -> Int {
        let gpu = GPU.shared
        let material = PaintMaterial(name: "Glass", width: 16, height: 16)
        material.fill[.baseColor] = SIMD4(1, 1, 1, 1)
        material.fill[.opacity] = SIMD4(repeating: opacity)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false)
        desc.usage = .renderTarget
        let target = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: background, green: background, blue: background, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let enc = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        let corners: [SIMD3<Float>] = [[-1, -1, 0.5], [3, -1, 0.5], [-1, 3, 0.5]]
        let vertices = corners.map { Vertex(position: $0, normal: [0, 0, 1], uv: [0, 0]) }
        vertices.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
        var frame = FrameUniforms(viewProj: matrix_identity_float4x4, cameraPos: [0, 0, 5, 1],
                                  lightDir: [0, 0, 1, 0], params: .zero)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        let empty = try XCTUnwrap(NodeGPU.shared?.constant(.zero))
        for i in 0..<8 { enc.setFragmentTexture(empty, index: i) }
        SurfaceProgram().bind(enc, frame: nil, empty: empty)
        ViewportLighting().bind(enc)
        enc.setFrontFacing(.counterClockwise)
        for blended in [false, true] {
            enc.setRenderPipelineState(gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_fragment",
                                                        colorFormats: [.rgba8Unorm], blending: blended))
            var u = MaterialUniforms(material: material, index: 0, viewMode: mode, blended: blended)
            enc.setFragmentBytes(&u, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
        let buffer = try XCTUnwrap(gpu.device.makeBuffer(length: 4096, options: .storageModeShared))
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: 16, height: 16, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: 256, destinationBytesPerImage: 4096)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertEqual(commands.status, .completed)
        return Int(buffer.contents().load(fromByteOffset: 8 * 256 + 8 * 4, as: UInt8.self))
    }

    func testMaterialOpacityBlendsOnBothSidesOfHalf() throws {
        for (opacity, expected) in [(Float(0), 0), (0.25, 64), (0.49, 125), (0.51, 130), (0.75, 191), (1, 255)] {
            XCTAssertEqual(try draw(opacity: opacity, mode: .baseColor), expected, accuracy: 1, "opacity \(opacity)")
        }
        // The background shows through what's left.
        XCTAssertEqual(try draw(opacity: 0, mode: .baseColor, background: 0.5), 128, accuracy: 1)
    }

    func testLitViewUsesTheSameOpacity() throws {
        let solid = try draw(opacity: 1, mode: .lit)
        XCTAssertGreaterThan(solid, 40)
        XCTAssertEqual(try draw(opacity: 0.25, mode: .lit), solid / 4, accuracy: 2)
        XCTAssertEqual(try draw(opacity: 0.75, mode: .lit), solid * 3 / 4, accuracy: 2)
    }

    /// Channel views show data, so opacity never hides or doubles them.
    func testChannelViewsIgnoreOpacity() throws {
        XCTAssertEqual(try draw(opacity: 0.25, mode: .opacity), 64, accuracy: 1)
    }

    private func exportedAlphaMode(_ opacities: [UInt8]) throws -> String? {
        var channels: [Channel: [UInt8]] = [:]
        for c in Channel.allCases { channels[c] = [UInt8](repeating: 255, count: opacities.count * 4) }
        for (i, o) in opacities.enumerated() { for k in 0..<3 { channels[.opacity]![i * 4 + k] = o } }
        let maps = MaterialMaps(width: opacities.count, height: 1, channels: channels,
                                normal: [UInt8](repeating: 255, count: opacities.count * 4))
        let base = Exporter.pack(maps, preset: .gltf, prefix: "M")[0]
        let material = GLBWriter.MaterialImages(name: "M", alphaMask: base.hasAlpha, alphaBlend: base.hasPartialAlpha,
                                                emissiveStrength: 1)
        let glb = try GLBWriter.write(mesh: .sampleCube(), materials: [material])
        let length = glb[12..<16].enumerated().reduce(0) { $0 + Int($1.element) << (8 * $1.offset) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: glb[20..<(20 + length)]) as? [String: Any])
        return (json["materials"] as? [[String: Any]])?.first?["alphaMode"] as? String
    }

    func testGLBKeepsPartialOpacityAndHardCutouts() throws {
        XCTAssertNil(try exportedAlphaMode([255, 255]))
        XCTAssertEqual(try exportedAlphaMode([0, 255]), "MASK")
        XCTAssertEqual(try exportedAlphaMode([0, 128, 255]), "BLEND")
    }
}
