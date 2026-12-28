import Metal
import UIKit
import XCTest
import simd
@testable import PixelPaint

final class Build108MoreTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "viewport.lighting")
        super.tearDown()
    }

    // MARK: Lighting

    /// One pixel of a surface facing the camera and the light head on.
    private func lit(_ lighting: ViewportLighting, base: Float = 0.5, rough: Float = 0.5, metal: Float = 0,
                     normal: SIMD3<Float> = [0, 0, 1]) throws -> SIMD3<Int> {
        let gpu = GPU.shared
        let material = PaintMaterial(name: "Lit", width: 16, height: 16)
        material.fill[.baseColor] = SIMD4(base, base, base, 1)
        material.fill[.roughness] = SIMD4(repeating: rough)
        material.fill[.metallic] = SIMD4(repeating: metal)
        material.fill[.ao] = SIMD4(repeating: 1)
        material.fill[.opacity] = SIMD4(repeating: 1)
        material.fill[.emissive] = SIMD4(0, 0, 0, 1)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false)
        desc.usage = .renderTarget
        let target = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let enc = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        enc.setRenderPipelineState(gpu.makePipeline(vertex: "mesh_vertex", fragment: "mesh_fragment", colorFormats: [.rgba8Unorm]))
        let corners: [SIMD3<Float>] = [[-1, -1, 0.5], [3, -1, 0.5], [-1, 3, 0.5]]
        let vertices = corners.map { Vertex(position: $0, normal: normal, uv: [0, 0]) }
        vertices.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
        var frame = FrameUniforms(viewProj: matrix_identity_float4x4, cameraPos: [0, 0, 1000, 1], lightDir: [0, 0, 1, 0], params: .zero)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        let empty = try XCTUnwrap(NodeGPU.shared?.constant(.zero))
        for i in 0..<8 { enc.setFragmentTexture(empty, index: i) }
        enc.setFragmentTexture(try XCTUnwrap(NodeGPU.shared?.constant([0.5, 0.5, 1, 1])), index: 4)
        SurfaceProgram().bind(enc, frame: nil, empty: empty)
        lighting.bind(enc)
        enc.setFrontFacing(.counterClockwise)
        var u = MaterialUniforms(material: material, index: 0, viewMode: .lit)
        enc.setFragmentBytes(&u, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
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
        let p = buffer.contents().advanced(by: 8*256+8*4).assumingMemoryBound(to: UInt8.self)
        return SIMD3(Int(p[0]), Int(p[1]), Int(p[2]))
    }

    func testSimpleAndOriginalLookLikeBefore() throws {
        var s = ViewportLighting()
        s.environment = .simple
        s.tone = .original
        // Build 107's formula, worked out by hand for this pixel.
        let base = pow(Float(0.5), 2.2)
        let direct = (0.96*base/Float.pi+0.04/(4*Float.pi*0.0625))*2.2
        let ambient = Float(0.315)*(base+0.04)
        let c = direct+ambient
        XCTAssertEqual(try lit(s).x, Int(255*pow(c/(1+c), 1/2.2)), accuracy: 2)
    }

    func testEveryLightingControlChangesThePicture() throws {
        let start = ViewportLighting()
        let normal = try lit(start)
        func changed(_ change: (inout ViewportLighting) -> Void) throws -> SIMD3<Int> {
            var s = start
            change(&s)
            return try lit(s)
        }
        XCTAssertGreaterThan(try changed { $0.strength = 2 }.x, normal.x+10)
        XCTAssertGreaterThan(try changed { $0.environmentStrength = 3 }.x, normal.x+10)
        XCTAssertGreaterThan(try changed { $0.exposure = 1 }.x, normal.x+10)
        XCTAssertLessThan(try changed { $0.exposure = -2 }.x, normal.x-10)
        XCTAssertNotEqual(try changed { $0.tone = .original }, normal)
        let red = try changed { $0.color = [1, 0, 0] }
        XCTAssertGreaterThan(red.x, red.y+30)
        let dark = try changed { $0.strength = 0; $0.environmentStrength = 0 }
        XCTAssertLessThanOrEqual(dark.max(), 1)
        var looks = Set<SIMD3<Int>>()
        for e in ViewportLighting.Environment.allCases { looks.insert(try changed { $0.environment = e }) }
        XCTAssertEqual(looks.count, 4)
    }

    func testDarkMaterialsStayDarkAndPolishShowsTheRoom() throws {
        var old = ViewportLighting()
        old.environment = .simple
        old.tone = .original
        XCTAssertLessThan(try lit(ViewportLighting(), base: 0.05, rough: 1).x, try lit(old, base: 0.05, rough: 1).x-15)
        XCTAssertGreaterThan(try lit(ViewportLighting(), base: 0.95).x, try lit(old, base: 0.95).x)
        // Turning the room past polished metal changes it far more than past rough metal.
        func range(_ rough: Float) throws -> Int {
            let all = try stride(from: Float(0), to: 360, by: 30).map { angle -> Int in
                var s = ViewportLighting()
                s.strength = 0
                s.rotation = angle
                return try lit(s, base: 0.8, rough: rough, metal: 1, normal: simd_normalize([0, 0.2, 1])).x
            }
            return all.max()!-all.min()!
        }
        XCTAssertGreaterThan(try range(0.1), try range(1)+40)
    }

    func testLightingIsRememberedAndResets() {
        let doc = PaintDocument()
        doc.lighting = ViewportLighting()
        doc.lighting.environment = .outdoor
        doc.lighting.color = [0.2, 0.4, 0.6]
        doc.lighting.exposure = -1.5
        XCTAssertEqual(PaintDocument().lighting, doc.lighting)
        doc.lighting = ViewportLighting()
        XCTAssertEqual(PaintDocument().lighting, ViewportLighting())
    }

    // MARK: New geometry

    private func cube(slotted: Bool = false) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        if slotted {
            // The front is its own slot with a second material.
            doc.changeScene { s in
                s.createMaterial("Front")
                s.active = 0
                s.mesh.updateSlot(0, PointGroup(name: "Front", corners: Set(0..<6), material: 1))
            }
        }
        return doc
    }

    private func triangles(_ mesh: MeshData, _ slot: Int) -> Int {
        mesh.submeshes.filter { $0.materialIndex == slot }.reduce(0) { $0+$1.indexCount/3 }
    }

    func testToolsNeverCreateMaterials() {
        for tool in [SurfaceTool.extrude, .inset, .bevel] {
            let doc = cube(slotted: true)
            let e = ModelEdit(doc)
            e.mode = tool == .bevel ? .edge : .face
            e.select(0)
            let before = triangles(doc.mesh, 1), slots = doc.mesh.objectSlots(0).count
            e.beginSurface(tool)
            e.update(0.1)
            XCTAssertNil(e.issue)
            e.finish(true)
            XCTAssertEqual(doc.materials.count, 2, tool.rawValue)
            XCTAssertGreaterThan(doc.mesh.indices.count, 36, tool.rawValue)
            XCTAssertTrue(doc.mesh.submeshes.allSatisfy { (0...1).contains($0.materialIndex) }, tool.rawValue)
            if tool != .bevel { XCTAssertEqual(triangles(doc.mesh, 1), before+8, tool.rawValue) }
            // The new faces join the slot, rather than showing up as another one.
            XCTAssertEqual(doc.mesh.objectSlots(0).count, slots, tool.rawValue)
        }
    }

    func testUnassignedStaysUnassigned() {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addPrimitive(.cube, size: 1, segments: 4)
        let i = doc.mesh.objects.count-1
        e.releaseIdle()
        e.switchEditing()
        e.mode = .face
        e.selection = [doc.mesh.objects[i].indices.lowerBound/3]
        let materials = doc.materials.count
        e.beginSurface(.extrude)
        e.update(0.2)
        e.finish(true)
        XCTAssertEqual(doc.materials.count, materials)
        let range = doc.mesh.objects[i].indices
        XCTAssertGreaterThan(range.count, 36)
        XCTAssertTrue(doc.mesh.submeshes.filter { range.contains($0.indexStart) }.allSatisfy { $0.materialIndex == Submesh.unassigned })
    }

    func testExtrudedSidesContinueTheEdgeInTheTexture() throws {
        let doc = cube()
        let mesh = doc.mesh, t = EditTopology(mesh)
        let r = try t.extrude(mesh, mode: .face, selected: [0], distance: 0.5, axis: nil, individual: false)
        let out = r.mesh, topo = EditTopology(out)
        let chart = UVChart(out, material: 0, topo: topo)
        let front = mesh.indices[0..<6].map { mesh.vertices[Int($0)].uv }
        let sides = (12..<out.indices.count/3).map { $0 }
        XCTAssertEqual(sides.count, 8)
        for t in sides {
            for i in 3*t..<3*t+3 {
                let uv = out.vertices[Int(out.indices[i])].uv
                XCTAssertLessThan(front.map { simd_distance($0, uv) }.min()!, 2e-5)
                // A hair inside the front's own square, never on the texel next door.
                XCTAssertTrue(uv.x > 0.25 && uv.x < 0.5 && uv.y > 0.25 && uv.y < 0.5)
            }
            XCTAssertEqual(chart.island[t], chart.island[0], "No seam where it grew")
        }
    }

    func testSidesCanStillBeTapped() throws {
        let mesh = cube().mesh
        let out = try EditTopology(mesh).extrude(mesh, mode: .face, selected: [0], distance: 0.5, axis: nil, individual: false).mesh
        for t in 12..<out.indices.count/3 {
            let v = (3*t..<3*t+3).map { out.vertices[Int(out.indices[$0])] }
            let at = (v[0].position+v[1].position+v[2].position)/3, uv = (v[0].uv+v[1].uv+v[2].uv)/3
            XCTAssertEqual(TriangleFill.triangle(in: out, material: 0, uv: uv, position: at), t)
            XCTAssertEqual(TriangleFill.triangle(in: out, material: 0, uv: uv, position: at, preferring: 0), t)
        }
    }

    func testBevelStripsUseOnlyTheRoomTheFacesGaveUp() throws {
        let mesh = cube().mesh, t = EditTopology(mesh)
        // Front and right share this edge, in the texture too.
        let edge = try XCTUnwrap(t.edges.firstIndex { e in
            [e.x, e.y].allSatisfy { mesh.vertices[$0].position.x > 0.4 && mesh.vertices[$0].position.z > 0.4 }
        })
        let r = try t.bevel(mesh, selected: [edge], width: 0.1, segments: 2, profile: 0.42)
        let topo = EditTopology(r.mesh)
        let strips = r.selection.filter { topo.boundary($0).count == 4 }
        XCTAssertEqual(strips.count, 2)
        for f in strips {
            let uv = topo.boundary(f).map { r.mesh.vertices[Int(r.mesh.indices[$0])].uv }
            XCTAssertTrue(uv.allSatisfy { abs($0.x-0.5) < 0.0251 && $0.y > 0.249 && $0.y < 0.501 })
            XCTAssertGreaterThan(abs(uvCross(uv[1]-uv[0], uv[2]-uv[0])), 0.001)
        }
    }

    func testFillingAHoleGivesTheFaceItsTextureBack() throws {
        for (face, whole) in [(0, true), (4, false)] {
            let doc = cube(slotted: true)
            let e = ModelEdit(doc)
            e.mode = .face
            e.select(face)
            e.performMesh { try e.deleteComponents() }
            XCTAssertEqual(doc.mesh.indices.count, 30)
            e.mode = .edge
            e.selection = Set(e.topology.sideMap().enumerated().filter { $0.element.count == 1 }.map(\.offset))
            XCTAssertEqual(e.selection.count, 4)
            e.performMesh { try e.fillLoop() }
            XCTAssertNil(doc.errorMessage)
            XCTAssertEqual(doc.mesh.indices.count, 36)
            XCTAssertEqual(doc.materials.count, 2)
            let uv = doc.mesh.indices[30...].map { doc.mesh.vertices[Int($0)].uv }
            let area = abs(uvCross(uv[1]-uv[0], uv[2]-uv[0]))
            if whole { XCTAssertEqual(area, 0.0625, accuracy: 0.0001) }
            else { XCTAssertEqual(area, 0, "Its old place isn't known, so it can't cover anything else") }
        }
    }

    // MARK: UV view

    func testTwoFingersPanAndZoomTheLayoutTogether() throws {
        let edit = UVEditor(cube())
        let sheet = UVSheetView(edit)
        let all = sheet.gestureRecognizers ?? []
        let pinch = try XCTUnwrap(all.first { $0 is UIPinchGestureRecognizer })
        let finger = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = try XCTUnwrap(all.first { $0 is UIPanGestureRecognizer && $0.allowedTouchTypes == finger })
        XCTAssertTrue(pan.delegate === sheet && pinch.delegate === sheet)
        XCTAssertTrue(sheet.gestureRecognizer(pan, shouldRecognizeSimultaneouslyWith: pinch))
        XCTAssertTrue(sheet.gestureRecognizer(pinch, shouldRecognizeSimultaneouslyWith: pan))
        for other in all where other !== pan && other !== pinch {
            XCTAssertFalse(sheet.gestureRecognizer(pan, shouldRecognizeSimultaneouslyWith: other))
            XCTAssertFalse(sheet.gestureRecognizer(pinch, shouldRecognizeSimultaneouslyWith: other))
        }
    }

    func testVertexGroupsWorkInTheUVView() throws {
        let doc = cube()
        doc.changeScene { $0.mesh.objects[0].vertexGroups = [PointGroup(name: "Group", corners: Set(0..<6))] }
        let uv = UVEditor(doc)
        let group = try XCTUnwrap(doc.mesh.objects[0].vertexGroups?.first)
        uv.model.groupSelection(0, group: group, remove: false)
        XCTAssertEqual(uv.mode, .vertex)
        XCTAssertEqual(uv.selected, Set((0..<6).map { uv.chart.vertex[$0] }))
        XCTAssertEqual(uv.model.selection.count, 4)
        // Changing the object's data keeps the selection.
        let kept = uv.selected
        uv.model.changeData { $0.mesh.objects[0].vertexGroups?[0].name = "Renamed" }
        XCTAssertEqual(uv.selected, kept)
        XCTAssertEqual(doc.mesh.objects[0].vertexGroups?.first?.name, "Renamed")
        uv.model.groupSelection(0, group: group, remove: true)
        XCTAssertTrue(uv.selected.isEmpty)
    }

    func testNormalsAndSlotsWorkInTheUVView() throws {
        let doc = cube(slotted: true)
        let uv = UVEditor(doc)
        let slot = try XCTUnwrap(doc.mesh.objectSlots(0).first { $0.name == "Front" })
        uv.choose([], mode: .face)
        uv.model.selectSlot(0, slot)
        XCTAssertEqual(uv.selected, [0])
        uv.choose([], mode: .vertex)
        uv.model.selectSlot(0, slot)
        XCTAssertEqual(uv.model.selection.count, 4)
        uv.choose([0], mode: .face)
        let normal = doc.mesh.vertices[Int(doc.mesh.indices[0])].normal
        uv.model.changeNormals(.flip)
        XCTAssertNil(doc.errorMessage)
        XCTAssertLessThan(simd_distance(doc.mesh.vertices[Int(doc.mesh.indices[0])].normal, -normal), 0.001)
        XCTAssertEqual(uv.selected, [0])
        XCTAssertEqual(uv.revision, doc.geometryRevision)
        uv.choose([uv.chart.topo.sides[6]], mode: .edge)
        uv.model.changeNormals(.sharp)
        uv.choose([], mode: .face)
        uv.model.selectSharpEdges()
        XCTAssertEqual(uv.mode, .edge)
        XCTAssertEqual(uv.selected, [uv.chart.topo.sides[6]])
    }

    // MARK: Tapping another object

    func testTappingAnotherObjectClearsTheSelection() throws {
        let doc = cube()
        var state = SceneState(doc)
        state.duplicate(0)
        for i in state.mesh.objects[1].vertices { state.mesh.vertices[i].position.x += 1.5 }
        doc.installScene(state)
        func view(_ edit: ModelEdit) -> ViewportView {
            let v = ViewportView(doc: doc, preview: true)
            v.configureEditor(edit)
            v.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
            v.contentScaleFactor = 1
            v.autoResizeDrawable = false
            v.drawableSize = CGSize(width: 300, height: 300)
            v.updateCamera()
            return v
        }
        func spot(_ v: ViewportView, _ object: Int) throws -> CGPoint {
            // Find the object on screen, away from its outline.
            for y in stride(from: 20, to: 280, by: 10) {
                for x in stride(from: 20, to: 280, by: 10) {
                    let p = CGPoint(x: x, y: y)
                    let near = [p, CGPoint(x: x-8, y: y), CGPoint(x: x+8, y: y), CGPoint(x: x, y: y-8), CGPoint(x: x, y: y+8)]
                    if near.allSatisfy({ v.pick(at: $0)?.objectIndex == object }) { return p }
                }
            }
            throw XCTSkip("This GPU can't pick")
        }
        let model = ModelEdit(doc)
        model.selection = [0]
        model.switchEditing()
        model.mode = .face
        model.selection = [0]
        let v = view(model)
        v.selectElement(try spot(v, 1), model)
        XCTAssertTrue(model.selection.isEmpty)
        XCTAssertEqual(model.scope, [doc.mesh.objects[0].id], "Still editing the same object")
        v.selectElement(try spot(v, 0), model)
        XCTAssertEqual(model.selection.count, 1)

        let uv = UVEditor(doc)
        uv.show([0])
        uv.choose([0], mode: .face)
        let w = view(uv.model)
        w.selectElement(try spot(w, 1), uv.model)
        XCTAssertEqual(uv.shownObjects, [1])
        XCTAssertTrue(uv.selected.isEmpty)
    }
}
