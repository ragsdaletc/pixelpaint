import Metal
import XCTest
import simd
@testable import PixelPaint

final class Build111Tests: XCTestCase {
    private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ within: Float = 0.001, line: UInt = #line) {
        XCTAssertLessThan(simd_length(a - b), within, "\(a) is not \(b)", line: line)
    }

    private func cube(_ size: Int = 48) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: size, height: size)
        return doc
    }

    /// Every pixel different, so a wrong place shows.
    private func picture(_ size: Int = 8) -> PixelImage {
        let image = PixelImage(width: size, height: size)
        for y in 0..<size { for x in 0..<size { image.set(x, y, SIMD4(UInt8(20 + x * 24), UInt8(20 + y * 24), 90, 255)) } }
        return image
    }

    // MARK: Mapping

    func testCylinderAndSphere() {
        var t = TextureMapping()
        t.projection = .cylinder
        XCTAssertEqual(t.projected(SIMD3(0, 0.25, 1), normal: SIMD3(0, 0, 1)), SIMD2(0, -0.25))
        XCTAssertEqual(t.projected(SIMD3(1, 0, 0), normal: SIMD3(1, 0, 0)).x, 0.25, accuracy: 1e-5)
        XCTAssertEqual(t.projected(SIMD3(0.3, 1, 0.2), normal: SIMD3(0, 1, 0)), SIMD2(0.3, 0.2), "Flat ends")
        t.projection = .sphere
        XCTAssertEqual(t.projected(SIMD3(0, 1, 0), normal: SIMD3(0, 1, 0)).y, -0.5, accuracy: 1e-5)
        XCTAssertEqual(t.projected(SIMD3(0, -1, 0), normal: SIMD3(0, -1, 0)).y, 0.5, accuracy: 1e-5)
        XCTAssertEqual(t.projected(SIMD3(0, 0, 2), normal: SIMD3(0, 0, 1)).y, 0, accuracy: 1e-5)
    }

    func testHandlesRoundTripEveryProjection() throws {
        for p in TextureMapping.Projection.allCases where p != .uv {
            var t = TextureMapping()
            t.projection = p
            t.position = SIMD3(0.1, -0.2, 0.3)
            t.turn = SIMD3(20, -35, 110)
            t.size = SIMD3(0.5, 1.5, 0.8)
            let center = SIMD3<Float>(4, 5, 6)
            let shape = try XCTUnwrap(t.shape(center: center, extent: 2))
            var back = t
            back.position = nil
            back.turn = nil
            back.size = nil
            back.take(shape, center: center, extent: 2)
            close(try XCTUnwrap(back.position), SIMD3(0.1, -0.2, 0.3))
            close(try XCTUnwrap(back.turn), SIMD3(20, -35, 110), 0.05)
            close(try XCTUnwrap(back.size), SIMD3(0.5, 1.5, 0.8))
        }
        XCTAssertNil(TextureMapping().shape(center: .zero, extent: 1))
    }

    func testTurnSurvivesPointingStraightUp() {
        for turn in [SIMD3<Float>(0, 90, 40), SIMD3(30, -90, 0), SIMD3(0, 0, 180)] {
            var a = TextureMapping(), b = TextureMapping()
            a.turn = turn
            b.turn = TextureMapping.turn(a.rotation)
            for v in [SIMD3<Float>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] { close(a.rotation.act(v), b.rotation.act(v), 0.01) }
        }
    }

    func testMovingUpIsAlongTheAxisMarkedZ() {
        var t = TextureMapping()
        t.position = SIMD3(0, 0, 1)
        close(t.place, SIMD3(0, 1, 0))
        t.turn = SIMD3(0, 0, 90)
        close(t.rotation.act(TransformGizmo.axes[0]), TransformGizmo.axes[1])
    }

    /// The live preview (GPU) and the committed picture (CPU) must agree.
    func testPreviewMatchesTheResult() throws {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let doc = cube()
        doc.addTextureFill()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let source = picture()
        doc.assignSource(source, channel: .baseColor, layer: id)
        let layer = try XCTUnwrap(m.activeLayer)
        for p in TextureMapping.Projection.allCases {
            var t = TextureMapping()
            t.projection = p
            t.tileU = 1.3
            t.angle = 17
            t.offsetV = 0.21
            t.wrap = .mirror
            if p != .uv {
                t.position = SIMD3(0.1, 0.05, -0.15)
                t.turn = SIMD3(12, 25, 40)
                t.size = SIMD3(0.7, 1.1, 0.9)
            }
            doc.previewMapping(t, layer: id)
            let preview = try XCTUnwrap(m.mappingPreview)
            let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            let made = preview.pictures(layer, width: m.width, height: m.height, gpu: gpu, commands: cb) { image in
                image.pixels.withUnsafeBytes {
                    gpu.makeTexture(width: image.width, height: image.height, format: .rgba8Unorm, bytes: $0, bytesPerRow: image.width * 4)
                }
            }
            let texture = try XCTUnwrap(made[.baseColor])
            let row = 256, buffer = try XCTUnwrap(gpu.device.makeBuffer(length: row * m.height, options: .storageModeShared))
            let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: m.width, height: m.height, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: row, destinationBytesPerImage: row * m.height)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            doc.endMappingPreview(layer: id, commit: true)
            let result = try XCTUnwrap(m.activeLayer?.images[.baseColor])
            let map = doc.positionMap(for: doc.activeMaterial)
            var checked = 0, off = 0
            for y in 0..<m.height {
                for x in 0..<m.width where map.covered[y * m.width + x] {
                    let a = result.get(x, y), at = buffer.contents().advanced(by: y * row + x * 4).assumingMemoryBound(to: UInt8.self)
                    checked += 1
                    if abs(Int(a.x) - Int(at[0])) > 2 || abs(Int(a.y) - Int(at[1])) > 2 || abs(Int(a.w) - Int(at[3])) > 2 { off += 1 }
                }
            }
            XCTAssertGreaterThan(checked, 500)
            // A pixel right on an edge may round either way.
            XCTAssertLessThan(off, checked / 50, p.rawValue)
        }
    }

    func testLinkingAloneKeepsALayerPaintable() throws {
        let doc = cube()
        doc.addLayer()
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var t = TextureMapping()
        t.linked = true
        doc.setMapping(t, layer: id)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.requiresFlatten, false)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.mapping.linked, true)
        t.projection = .sphere
        doc.setMapping(t, layer: id)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.requiresFlatten, true)
    }

    func testOldMappingStillOpens() throws {
        let old = Data(#"{"projection":"Box","wrap":"Clip","tileU":2,"tileV":3,"angle":0,"offsetU":0,"offsetV":0}"#.utf8)
        let t = try JSONDecoder().decode(TextureMapping.self, from: old)
        XCTAssertEqual(t.projection, .box)
        XCTAssertNil(t.position)
        close(t.stretch, SIMD3(repeating: 1))
    }

    // MARK: The UV frame

    func testUVFrame() {
        var t = TextureMapping()
        t.tileU = 2
        t.tileV = 4
        let frame = ProjectionFrame(mapping: t)
        XCTAssertEqual(frame.corners[0], SIMD2(0.25, 0.375))
        XCTAssertEqual(frame.corners[2], SIMD2(0.75, 0.625))
        let moved = frame.dragged(.move, from: SIMD2(0.5, 0.5), to: SIMD2(0.6, 0.4))
        XCTAssertEqual(moved.offsetU, 0.1, accuracy: 1e-5)
        XCTAssertEqual(moved.offsetV, -0.1, accuracy: 1e-5)
        let turned = frame.dragged(.rotate, from: SIMD2(0.5, 0.2), to: SIMD2(0.8, 0.5))
        XCTAssertEqual(turned.angle, 90, accuracy: 0.01)
        // Twice as far from the middle: half the tiling.
        let scaled = frame.dragged(.corner(2), from: SIMD2(0.75, 0.625), to: SIMD2(1, 0.75))
        XCTAssertEqual(scaled.tileU, 1, accuracy: 1e-4)
        XCTAssertEqual(scaled.tileV, 2, accuracy: 1e-4)
        t.tileV = 2
        t.linked = true
        let both = ProjectionFrame(mapping: t).dragged(.corner(2), from: SIMD2(0.75, 0.75), to: SIMD2(1, 1))
        XCTAssertEqual(both.tileU, 1, accuracy: 1e-4)
        XCTAssertEqual(both.tileV, 1, accuracy: 1e-4)
    }

    /// The outline sits where the picture's own corners land.
    func testUVFrameSitsOnThePicture() throws {
        var t = TextureMapping()
        t.tileU = 2
        t.tileV = 2
        t.offsetU = 0.1
        t.angle = 30
        t.wrap = .clip
        let solid = PixelImage(width: 4, height: 4, fill: SIMD4(repeating: 255))
        let out = try XCTUnwrap(t.render([.baseColor: solid], width: 100, height: 100, map: nil, center: .zero, extent: 1)[.baseColor])
        let frame = ProjectionFrame(mapping: t)
        for corner in [SIMD2<Float>(-0.5, -0.5), SIMD2(0.5, -0.5), SIMD2(0.5, 0.5), SIMD2(-0.5, 0.5)] {
            let inside = frame.point(corner * 0.9), outside = frame.point(corner * 1.1)
            XCTAssertEqual(out.get(Int(inside.x * 100), Int(inside.y * 100)).w, 255)
            XCTAssertEqual(out.get(Int(outside.x * 100), Int(outside.y * 100)).w, 0)
        }
    }

    // MARK: What the tab changes

    func testTabFindsWhatCanBeProjected() throws {
        let doc = cube()
        doc.projectionOpen = true
        doc.addTextureFill()
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        XCTAssertNil(doc.projectionTarget, "A plain color has nothing to project")
        doc.assignSource(picture(), channel: .baseColor, layer: id)
        doc.assignSource(picture(), channel: .roughness, layer: id)
        XCTAssertEqual(doc.projectionTarget, ProjectionTarget(layer: id))
        var t = TextureMapping()
        t.projection = .cylinder
        doc.pickedProjection = ProjectionTarget(layer: id, channel: .roughness)
        doc.setProjection(t)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.overrides[.roughness], t)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.mapping, TextureMapping())
        XCTAssertEqual(doc.projectionMapping, t)
        doc.projectionOpen = false
        XCTAssertNil(doc.projectionMapping, "No handles while the tab is closed")
    }

    func testImageNodeDragIsOneUndoStep() throws {
        let doc = cube()
        doc.addNodeLayer(from: nil)
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var graph = try XCTUnwrap(doc.activeMaterialObject.activeLayer?.nodeGraph)
        let first = graph.add(.image, at: .zero), second = graph.add(.image, at: .zero)
        doc.setNodeGraph(graph, layer: id, changed: [], undoable: false)
        doc.undo.clear()
        doc.projectionOpen = true
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayer)
        XCTAssertEqual(doc.projectionChoices(layer).compactMap { $0.target.node }, [first, second])
        XCTAssertEqual(Set(doc.projectionChoices(layer).map { $0.name }).count, doc.projectionChoices(layer).count)
        doc.pickedProjection = ProjectionTarget(layer: id, node: second)
        func now() throws -> TextureMapping {
            TextureMapping(try XCTUnwrap(doc.activeMaterialObject.activeLayer?.nodeGraph?.node(second)))
        }
        let before = try now()
        for i in 1...10 {
            var t = try now()
            t.projection = .sphere
            t.position = SIMD3(Float(i) / 10, 0, 0)
            t.tileU = Float(i)
            doc.previewProjection(t)
        }
        doc.endProjection(commit: true)
        XCTAssertEqual(try now().tileU, 10)
        XCTAssertEqual(try now().projection, .sphere)
        doc.performUndo()
        XCTAssertEqual(try now(), before)
        XCTAssertFalse(doc.canUndo)
        var t = before
        t.tileU = 3
        doc.previewProjection(t)
        doc.endProjection(commit: false)
        XCTAssertEqual(try now(), before)
    }

    func testProjectsNeverOpenAsModels() {
        let project = URL(fileURLWithPath: "/a/Robot.PXPAINT"), model = URL(fileURLWithPath: "/a/Robot.glb")
        XCTAssertEqual(ImportMode.model.handling(project), .project)
        XCTAssertEqual(ImportMode.project.handling(project), .project)
        XCTAssertEqual(ImportMode.model.handling(model), .model)
        XCTAssertEqual(ImportMode.imageLayer(.height).handling(model), .imageLayer(.height))
    }

    // MARK: Color, light, nodes

    func testRecentColorsAreNewestFirstWithoutRepeats() {
        let recent = RecentColors()
        for i in 0..<20 { recent.note(RGB8(SIMD4<UInt8>(UInt8(i), 0, 0, 255))) }
        XCTAssertEqual(recent.colors.count, 16)
        XCTAssertEqual(recent.colors.first?.r, 19)
        recent.note(RGB8(SIMD4<UInt8>(10, 0, 0, 255)))
        XCTAssertEqual(recent.colors.first?.r, 10)
        XCTAssertEqual(recent.colors.filter { $0.r == 10 }.count, 1)
    }

    func testOldLightingWithOriginalOpens() throws {
        var s = ViewportLighting()
        s.exposure = 1.5
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json["tone"] = "Original"
        XCTAssertEqual(try JSONDecoder().decode(ViewportLighting.self, from: JSONSerialization.data(withJSONObject: json)), s)
    }

    func testUVNodeIsHiddenButStillWorks() {
        let n = GraphNode(id: UUID(), kind: .uv, position: .zero, params: [:], exposed: [])
        XCTAssertFalse(n.spec.listed)
        XCTAssertFalse(n.spec.outputs.isEmpty)
    }

    func testSplatterStartsAsAPlainGrid() {
        let n = GraphNode(id: UUID(), kind: .splatter, position: .zero, params: [:], exposed: [])
        XCTAssertEqual(n.value("layout"), .option("grid"))
        for p in n.spec.params where p.name.lowercased().contains("random") {
            XCTAssertEqual(n.value(p.name), .float(0), p.name)
        }
    }
}
