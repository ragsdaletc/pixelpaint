import Metal
import XCTest
import simd
@testable import PixelPaint

final class Build101Tests:XCTestCase {
    func testStackTransformedAndMirroredIslands() throws {
        var mesh = PrimitiveShape.plane.mesh(size:1,segments:4)
        mesh.ensureScene("Panel")
        let chart = UVChart(mesh,material:mesh.submeshes[0].materialIndex,topo:EditTopology(mesh))
        let corners = try XCTUnwrap(chart.groups.values.first)
        let vertices = Set(corners.map { chart.vertex[$0] }).sorted()
        XCTAssertEqual(vertices.count,4)
        var points = chart.coordinates
        points[vertices[0]] += UVPoint(0.11,0.27)
        let base = try XCTUnwrap(IslandShape(chart,corners,points))
        let rotated = points.map { UVPoint(-$0.y,$0.x)*3+UVPoint(0.1,0.3) }
        let aligned = try XCTUnwrap(IslandShape(chart,corners,rotated))
        XCTAssertNotNil(aligned.mapping(to:base,mirror:false))
        let mirror = try XCTUnwrap(IslandShape(chart,corners,rotated.map { UVPoint(-$0.x,$0.y) }))
        XCTAssertNil(mirror.mapping(to:base,mirror:false))
        XCTAssertNotNil(mirror.mapping(to:base,mirror:true))
        points[vertices[1]].x += 0.2
        XCTAssertNil(IslandShape(chart,corners,points)?.mapping(to:base,mirror:true))
    }

    func testHierarchyOrderParentAndCycleGuard() throws {
        let doc = PaintDocument()
        doc.changeScene { state in
            state.duplicate(0)
            state.duplicate(0)
        }
        var mesh = doc.mesh
        mesh.placeObjects([1,2],by:0,zone:-1)
        XCTAssertEqual(mesh.objects.map(\.hierarchyRank),[2,0,1])
        mesh.placeObjects([1,2],by:0,zone:0)
        XCTAssertEqual(mesh.branch([0]),[0,1,2])
        mesh.placeObjects([0],by:1,zone:0)
        XCTAssertNil(mesh.objects[0].parent)
        XCTAssertTrue(mesh.validScene())
        XCTAssertEqual(mesh.indices,doc.mesh.indices)
    }

    func testPrimitiveKeepsTransformWhileAdjusting() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.plane,size:1,segments:4)
        let id = try XCTUnwrap(edit.creation?.id)
        XCTAssertTrue(edit.armed)
        edit.setDetail(id,.move,axis:0,value:3)
        edit.setDetail(id,.scale,axis:0,value:2,uniform:true)
        edit.adjustPrimitive(id:id,size:2,segments:4,options:ShapeOptions(divisions:3))
        let item = try XCTUnwrap(doc.mesh.objects.last)
        XCTAssertEqual(item.indices.count,54)
        XCTAssertEqual(ObjectDetails(item).position.x,3,accuracy:0.001)
        XCTAssertEqual(ObjectDetails(item).scale,SIMD3<Float>(repeating:2))
        XCTAssertEqual(try XCTUnwrap(doc.mesh.vertices[item.vertices].map { $0.position.x }.max()),5,accuracy:0.001)
    }

    func testMixedProfileAndFileReplacement() throws {
        var profile = CurvePath(points:[[0,0],[1,0],[1,1]],smooth:false)
        XCTAssertEqual(try profile.samples().count,3)
        profile.handleOverrides = [1]
        XCTAssertGreaterThan(try profile.samples().count,3)
        profile.shiftHandles(at:0,by:1)
        XCTAssertTrue(profile.automatic(2))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try Data([0]).write(to:url)
        try ProjectFile.overwrite(JSONEncoder().encode(profile),at:url)
        XCTAssertEqual(try JSONDecoder().decode(CurvePath.self,from:Data(contentsOf:url)),profile)
    }
}

extension Build101Tests {
    func testOccludedOutlineAndActiveColor() throws {
        let gpu = GPU.shared
        let ids = gpu.makePipeline(vertex:"mesh_vertex",fragment:"selection_id",colorFormats:[.r32Float],depth:.depth32Float)
        let edges = gpu.makePipeline(vertex:"outline_vertex",fragment:"selection_outline",colorFormats:[.rgba8Unorm])
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less
        dd.isDepthWriteEnabled = true
        let ds = try XCTUnwrap(gpu.device.makeDepthStencilState(descriptor:dd))
        func texture(_ format:MTLPixelFormat)throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:16,height:16,mipmapped:false)
            d.usage = [.renderTarget,.shaderRead]
            d.storageMode = .private
            return try XCTUnwrap(gpu.device.makeTexture(descriptor:d))
        }
        let mask = try texture(.r32Float), depth = try texture(.depth32Float), output = try texture(.rgba8Unorm)
        let read = try XCTUnwrap(gpu.device.makeBuffer(length:4096,options:.storageModeShared))
        func sample(_ mode:ModelEdit.Display,active:Bool = true)throws -> [UInt8] {
            let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = mask
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            let enc = try XCTUnwrap(cb.makeRenderCommandEncoder(descriptor:pass))
            enc.setRenderPipelineState(ids)
            enc.setDepthStencilState(ds)
            var frame = FrameUniforms(viewProj:matrix_identity_float4x4,cameraPos:.zero,lightDir:.zero,params:.zero)
            enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
            // A nearer, unselected triangle completely hides the selected triangle.
            for i in [0,1] {
                guard var key = outlineKey(i,selected:[1],active:active ? 1 : nil,display:mode) else { continue }
                let z:Float = i == 0 ? 0.25 : 0.75
                let v = [Vertex(position:[-0.5,-1,z],normal:[0,0,1],uv:.zero),
                         Vertex(position:[1,-1,z],normal:[0,0,1],uv:.zero),
                         Vertex(position:[-0.5,1,z],normal:[0,0,1],uv:.zero)]
                v.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!,length:$0.count,index:0) }
                enc.setFragmentBytes(&key,length:4,index:0)
                enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            }
            enc.endEncoding()
            pass.colorAttachments[0].texture = output
            pass.depthAttachment.texture = nil
            let post = try XCTUnwrap(cb.makeRenderCommandEncoder(descriptor:pass))
            post.setRenderPipelineState(edges)
            var radius:Float = 1
            post.setFragmentTexture(mask,index:0)
            post.setFragmentBytes(&radius,length:4,index:0)
            post.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            post.endEncoding()
            let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
            blit.copy(from:output,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                      sourceSize:MTLSize(width:16,height:16,depth:1),to:read,destinationOffset:0,
                      destinationBytesPerRow:256,destinationBytesPerImage:4096)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertNil(cb.error)
            let line = read.contents().advanced(by:12*256).assumingMemoryBound(to:UInt8.self)
            return [line[16],line[17],line[24]]
        }
        XCTAssertEqual(try sample(.solid),[0,0,0])
        XCTAssertEqual(try sample(.material),[0,0,0])
        let active = try sample(.wire)
        XCTAssertEqual(active[0],255)
        XCTAssertEqual(active[2],0)
        XCTAssertGreaterThan(active[1],try sample(.wire,active:false)[1])
    }
}
