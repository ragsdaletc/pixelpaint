import XCTest
import Metal
import simd
@testable import PixelPaint

final class Build98Tests:XCTestCase {
    // Disjoint screen triangles with identical UVs, facing opposite local directions.
    private func fixture()->MeshData {
        var mesh = MeshData()
        for x:Float in [-1,0] {
            let n:SIMD3<Float> = x == 0 ? [1,0,0] : [-1,0,0]
            mesh.vertices.append(Vertex(position:[x,-1,0.5],normal:n,uv:[0,0]))
            mesh.vertices.append(Vertex(position:[x+1,-1,0.5],normal:n,uv:[1,0]))
            mesh.vertices.append(Vertex(position:[x,1,0.5],normal:n,uv:[0,1]))
        }
        mesh.indices = [0,1,2,3,4,5]
        mesh.objects = [SceneItem(name:"Pair",vertices:0..<6,indices:0..<6)]
        mesh.submeshes = [Submesh(indexStart:0,indexCount:6,materialIndex:0)]
        return mesh
    }

    func testLocalFrameFollowsObjectAndMeshEdits() {
        var mesh = fixture()
        let initial = SurfaceFrame(mesh,mesh.objects[0])
        let linear = simd_float3x3(columns:([0,2,0],[-3,0,0],[0,0,4]))
        let offset:SIMD3<Float> = [7,-4,3]
        mesh.objects[0].transform = ObjectTransform(linear,offset)
        for i in mesh.vertices.indices {
            mesh.vertices[i].position = linear * mesh.vertices[i].position + offset
        }
        let transformed = SurfaceFrame(mesh,mesh.objects[0])
        for k in 0..<3 {
            let before = simd_dot(initial.rows[k],SIMD4<Float>(0,-1,0.5,1))
            let after = simd_dot(transformed.rows[k],SIMD4(mesh.vertices[3].position,1))
            XCTAssertEqual(before,after,accuracy:0.00001)
        }
        XCTAssertEqual(transformed.rows[3],[0,2,0,0])
        XCTAssertEqual(transformed.rows[4],[0,0,-4,0])
        XCTAssertEqual(transformed.rows[5],[-3,0,0,0])
        mesh.vertices[4].position.y += 4
        let edited = SurfaceFrame(mesh,mesh.objects[0])
        XCTAssertEqual(simd_dot(edited.rows[0],SIMD4(mesh.vertices[3].position,1)),0.25,accuracy:0.0001)
    }

    func testLegacyAndLiveNodesSurviveSaveTogether() throws {
        var graph = NodeGraph.empty()
        let old = graph.add(.position,at:.zero,legacy:true)
        let fresh = graph.add(.position,at:.zero)
        let normal = graph.add(.normal,at:.zero)
        let read = try JSONDecoder().decode(NodeGraph.self,from:JSONEncoder().encode(graph))
        XCTAssertEqual(NodeEvaluator.texelNodes(in:read),[old])
        XCTAssertEqual(Set(read.nodes.filter(\.isSurfaceInput).map(\.id)),[fresh,normal])
    }

    func testUnsupportedNeighborhoodIsReported() throws {
        var graph = NodeGraph.empty()
        let input = graph.add(.normal,at:.zero)
        let blur = graph.add(.blur,at:.zero)
        try graph.connect(NodeLink(from:input,fromSocket:"Vector",to:blur,toSocket:"Color"))
        let surface = try XCTUnwrap(SurfaceGraph(graph.expandedForEvaluation(),texture:{ _ in nil }))
        XCTAssertThrowsError(try SurfaceProgram().inspect(surface,NodeInspect(layer:UUID(),node:blur))) { error in
            guard case SurfaceProgram.Failure.unsupported("Blur") = error else { return XCTFail("Expected UV fallback") }
        }
    }

    private func render(_ program:SurfaceProgram, material:PaintMaterial? = nil)throws -> [UInt8] {
        try renderSurfacePixels(program,mesh:fixture(),material:material)
    }

    func testOverlappingUVsHaveDistinctPositionAndNormalPreviews() throws {
        for kind in [NodeKind.position,.normal] {
            var g = NodeGraph.empty()
            let id = g.add(kind,at:.zero)
            let s = try XCTUnwrap(SurfaceGraph(g.expandedForEvaluation(),texture:{ _ in nil }))
            let program = SurfaceProgram()
            try program.inspect(s,NodeInspect(layer:UUID(),node:id))
            let pixels = try render(program)
            if kind == .normal {
                XCTAssertEqual(pixels[0],0)
                XCTAssertEqual(pixels[3],255)
            } else {
                XCTAssertEqual(Int(pixels[0]),24,accuracy:1)
                XCTAssertEqual(Int(pixels[3]),151,accuracy:1)
            }
            XCTAssertEqual(Int(pixels[1]),128,accuracy:1)
        }
    }

    func testMixedUVAndSurfaceBranchesReachMaterial() throws {
        let material = PaintMaterial(name:"Hybrid",width:16,height:16)
        var g = NodeGraph.empty()
        let pos = g.add(.position,at:.zero)
        let grad = g.add(.gradient,at:.zero)
        let color = g.add(.color,at:.zero)
        let blend = g.add(.blend,at:.zero)
        try g.connect(NodeLink(from:pos,fromSocket:"Vector",to:grad,toSocket:"Coords"))
        try g.connect(NodeLink(from:grad,fromSocket:"Value",to:blend,toSocket:"Factor"))
        try g.connect(NodeLink(from:color,fromSocket:"Color",to:blend,toSocket:"B"))
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == blend })
        g.nodes[i].inputValues["A"] = .color([0,0,0,1])
        try g.connect(NodeLink(from:blend,fromSocket:"Color",to:XCTUnwrap(g.outputNode).id,toSocket:"Color"))
        var layer = LayerNode.paint(name:"Mixed",width:16,height:16)
        layer.nodeGraph = g
        material.layers = [layer]
        let s = try XCTUnwrap(SurfaceGraph(g.expandedForEvaluation(),texture:{ _ in
            NodeGPU.shared?.constant([1,0,0,1])
        }))
        let program = SurfaceProgram()
        try program.compose(material,[layer.id:s])
        let pixels = try render(program,material:material)
        XCTAssertEqual(program.textures.count,1)
        if pixels[0] == 0 {
            for i in stride(from:0,to:program.code.count,by:8) {
                print("Material step",i/8,program.code[i],program.code[i+1],program.code[i+3])
            }
        }
        for target in [grad,blend] {
            let preview = SurfaceProgram()
            try preview.inspect(s,NodeInspect(layer:layer.id,node:target))
            let values = try render(preview)
            XCTAssertEqual(Int(values[0]),24,accuracy:1,"Stage \(target == grad ? "gradient" : "blend") \(values)")
            XCTAssertEqual(Int(values[3]),151,accuracy:1)
        }
        XCTAssertEqual(Int(pixels[0]),24,accuracy:1)
        XCTAssertEqual(Int(pixels[3]),151,accuracy:1)
        XCTAssertEqual(pixels[4],0)
    }
}

func renderSurfacePixels(_ program:SurfaceProgram, mesh:MeshData, material:PaintMaterial? = nil, scene:MTLBuffer? = nil)throws -> [UInt8] {
    let gpu = GPU.shared
    let fragment = material == nil ? "mesh_override_fragment" : "mesh_fragment"
    let pipe = gpu.makePipeline(vertex:"mesh_vertex",fragment:fragment,colorFormats:[.rgba8Unorm])
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:16,height:16,mipmapped:false)
    desc.usage = .renderTarget
    let target = try XCTUnwrap(gpu.device.makeTexture(descriptor:desc))
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
    let enc = try XCTUnwrap(cb.makeRenderCommandEncoder(descriptor:pass))
    enc.setRenderPipelineState(pipe)
    var frame = FrameUniforms(viewProj:matrix_identity_float4x4,cameraPos:.zero,lightDir:.zero,params:.zero)
    mesh.vertices.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!,length:$0.count,index:0) }
    enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
    enc.setFragmentBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
    let empty = try XCTUnwrap(NodeGPU.shared?.constant(.zero))
    for i in 0..<8 { enc.setFragmentTexture(empty,index:i) }
    if let material {
        var u = MaterialUniforms(material:material,index:0,viewMode:.baseColor)
        u.view.y = 0
        enc.setFragmentBytes(&u,length:MemoryLayout<MaterialUniforms>.stride,index:2)
    }
    program.bind(enc,frame:SurfaceFrame(mesh,mesh.objects[0]),empty:empty,scene:scene)
    ViewportLighting().bind(enc)
    enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6)
    enc.endEncoding()
    let buffer = try XCTUnwrap(gpu.device.makeBuffer(length:4096,options:.storageModeShared))
    let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
    blit.copy(from:target,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
              sourceSize:MTLSize(width:16,height:16,depth:1),to:buffer,destinationOffset:0,
              destinationBytesPerRow:256,destinationBytesPerImage:4096)
    blit.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    XCTAssertEqual(cb.status,.completed)
    let row = buffer.contents().advanced(by:12*256).assumingMemoryBound(to:UInt8.self)
    return [row[4],row[5],row[6],row[36],row[37],row[38]]
}
