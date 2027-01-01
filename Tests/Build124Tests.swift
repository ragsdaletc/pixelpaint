import Metal
import simd
import XCTest
@testable import PixelPaint

/// The Normal channel, and baking from a dense model.
final class Build124Tests: XCTestCase {
    // MARK: Help

    /// A flat four-cornered part: bottom left, bottom right, top right, top left, as seen from its front.
    private struct Part {
        var name: String
        var material = 0
        var corners: [SIMD3<Float>]
        var low = SIMD2<Float>(0, 0)
        var high = SIMD2<Float>(1, 1)
        var parent: Int?
    }

    private func mesh(_ parts: [Part]) -> MeshData {
        var out = MeshData(), items: [SceneItem] = []
        for part in parts {
            let c = part.corners, n = simd_normalize(simd_cross(c[1] - c[0], c[2] - c[0]))
            let uvs = [SIMD2(part.low.x, part.high.y), part.high, SIMD2(part.high.x, part.low.y), part.low]
            let v = out.vertices.count, i = out.indices.count
            for k in 0..<4 { out.vertices.append(Vertex(position: c[k], normal: n, uv: uvs[k])) }
            out.indices += [0, 1, 2, 0, 2, 3].map { UInt32(v + $0) }
            out.submeshes.append(Submesh(indexStart: i, indexCount: 6, materialIndex: part.material))
            var item = SceneItem(name: part.name, vertices: v..<(v + 4), indices: i..<(i + 6))
            item.parent = part.parent.map { items[$0].id }
            items.append(item)
        }
        out.objects = items
        let count = (parts.map(\.material).max() ?? 0) + 1
        out.materialNames = (0..<count).map { "M\($0)" }
        out.computeTangents()
        return out
    }

    private var cube: MeshData {
        var out = MeshData.sampleCube()
        out.ensureScene("Cube")
        out.computeTangents()
        return out
    }

    /// Two by two, facing +Z. Right on the texture is +X, and down is -Y.
    private func plate(_ name: String, material: Int = 0, x: Float = 0, from left: Float = -1, to right: Float = 1,
                       _ height: (Float, Float) -> Float = { _, _ in 0 }) -> Part {
        let c = [(left, Float(-1)), (right, Float(-1)), (right, Float(1)), (left, Float(1))]
        return Part(name: name, material: material, corners: c.map { SIMD3($0.0 + x, $0.1, height($0.0, $0.1)) })
    }

    private func bake(_ low: MeshData, dense: MeshData? = nil, objects: Set<Int>? = nil, size: Int = 16, preview: Bool = false,
                      _ change: (inout BakeSettings) -> Void = { _ in }) throws -> MapBaker.Result {
        var s = BakeSettings()
        s.source = dense != nil ? .file("Dense") : objects != nil ? .object(UUID()) : .itself
        s.reach = 20
        s.rays = 32
        s.detail = 1
        change(&s)
        var job = MapBaker.Job(mesh: low, material: 0, width: size, height: size, settings: s)
        job.dense = dense
        job.denseObjects = objects ?? Set(dense?.objects.indices ?? 0..<0)
        job.preview = preview
        return try XCTUnwrap(MapBaker(job).run())
    }

    private func pixel(_ r: MapBaker.Result, _ map: BakedMap, _ x: Int, _ y: Int) -> [Int] {
        guard let bytes = r.maps[map] else { return [] }
        return (0..<4).map { Int(bytes[(y * r.width + x) * 4 + $0]) }
    }

    private func check(_ a: [Int], _ b: [Int], within: Int = 1, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, message, line: line)
        XCTAssertLessThanOrEqual(zip(a, b).map { abs($0 - $1) }.max() ?? 0, within, "\(a) \(b) \(message)", line: line)
    }

    // MARK: Finding triangles

    func testLinesHitTheSameTrianglesAsLookingAtAll() {
        var random = SystemRandomNumberGenerator()
        func point(_ size: Float) -> SIMD3<Float> {
            SIMD3(Float.random(in: -size...size, using: &random), Float.random(in: -size...size, using: &random),
                  Float.random(in: -size...size, using: &random))
        }
        var corners: [SIMD3<Float>] = []
        for _ in 0..<200 {
            let p = point(2)
            corners += [p, p + point(0.6), p + point(0.6)]
        }
        let scene = RayScene(corners)
        var found = 0
        for _ in 0..<200 {
            let from = point(3), way = simd_normalize(point(1) + SIMD3(0.001, 0, 0)), facing = Bool.random()
            var nearest: Float = 5
            for t in 0..<200 {
                let a = corners[t * 3], b = corners[t * 3 + 1] - a, c = corners[t * 3 + 2] - a
                let n = simd_cross(b, c), slope = simd_dot(n, way)
                if slope == 0 || (facing && slope > 0) { continue }
                let d = simd_dot(a - from, n) / slope, p = from + way * d - a
                let u = simd_dot(simd_cross(p, c), n) / simd_dot(n, n), v = simd_dot(simd_cross(b, p), n) / simd_dot(n, n)
                if d >= 0 && d < nearest && u >= 0 && v >= 0 && u + v <= 1 { nearest = d }
            }
            let hit = scene.hit(from: from, along: way, limit: 5, facing: facing)
            XCTAssertEqual(hit?.distance ?? 5, nearest, accuracy: 0.002)
            XCTAssertEqual(scene.hit(from: from, along: way, limit: 5, facing: facing, any: true) != nil, hit != nil)
            if hit != nil { found += 1 }
        }
        XCTAssertGreaterThan(found, 20)
        XCTAssertNil(RayScene([]).hit(from: .zero, along: SIMD3(0, 0, 1), limit: 1))
    }

    // MARK: From a dense model

    func testASlopeBecomesANormalAndAHeight() throws {
        let low = mesh([plate("Plate")]), dense = mesh([plate("Slope", material: 1) { x, y in 0.1 * x + 0.2 * y }])
        let r = try bake(low, dense: dense)
        XCTAssertEqual(r.missed, 0)
        XCTAssertEqual(r.covered, 256)
        XCTAssertEqual(Set(r.maps.keys), Set(BakedMap.allCases))
        // It rises to the right and up, so it leans left and down.
        let n = simd_normalize(SIMD3<Float>(-0.1, 0.2, 1)), expected = NormalMath.pixel(n)
        for (x, y) in [(0, 0), (8, 8), (15, 3)] {
            check(pixel(r, .normal, x, y), [Int(expected.x), Int(expected.y), Int(expected.z), 255])
            let px = (Float(x) + 0.5) / 8 - 1, py = 1 - (Float(y) + 0.5) / 8
            let v = Int(((0.5 + 0.5 * (0.1 * px + 0.2 * py) / 0.4) * 255).rounded())
            check(pixel(r, .height, x, y), [v, v, v, 255])
            check(pixel(r, .ao, x, y), [255, 255, 255, 255], "Nothing is in the way")
        }
        check(pixel(r, .curvature, 8, 8), [128, 128, 128, 255], within: 3)
        let c = MapBaker.color(1)
        check(pixel(r, .colors, 4, 4), [Int(c.x), Int(c.y), Int(c.z), 255], within: 0)
        XCTAssertEqual(Set((0..<12).map { MapBaker.color($0) }).count, 12)
    }

    func testTheTexturesDirectionsAreTheOnesInTheView() throws {
        // A cube turns the texture every way there is.
        let cube = self.cube
        let r = try bake(cube, dense: cube, size: 32) { $0.maps = [.normal] }
        let map = PositionMap(mesh: cube, materialIndex: 0, width: 32, height: 32)
        for i in 0..<1024 where map.drawn[i] {
            check(pixel(r, .normal, i % 32, i / 32), [128, 128, 255, 255], "The same model is flat")
            // Right, down and out are square to each other, and never mirrored on a cube.
            guard let frame = map.frame(i) else { continue }
            XCTAssertLessThan(simd_length(simd_cross(frame.down, frame.right) - frame.normal), 0.001)
        }
    }

    func testReachAndWhatIsMissing() throws {
        let low = mesh([plate("Plate")]), half = mesh([plate("Half", to: 0) { _, _ in 0.3 }])
        let r = try bake(low, dense: half)
        XCTAssertEqual(r.missed, 128)
        XCTAssertEqual(pixel(r, .normal, 2, 8)[3], 255)
        XCTAssertEqual(pixel(r, .normal, 13, 8), [0, 0, 0, 0], "Nothing there leaves it clear")
        XCTAssertEqual(try bake(low, dense: half) { $0.reach = 10 }.missed, 256, "Too far away")
        // One that faces the other way isn't the surface.
        let back = mesh([Part(name: "Back", corners: plate("").corners.reversed())])
        XCTAssertEqual(try bake(low, dense: back).missed, 256)
        let seen = try bake(low, dense: half, preview: true)
        XCTAssertTrue(seen.maps.isEmpty)
        let bytes = try XCTUnwrap(seen.preview)
        XCTAssertEqual(Array(bytes[(8 * 16 + 13) * 4..<(8 * 16 + 14) * 4]), [255, 32, 48, 255], "Red where there is nothing")
        XCTAssertEqual(bytes[(8 * 16 + 2) * 4], bytes[(8 * 16 + 2) * 4 + 1])
    }

    func testObjectsInTheSceneAndNames() throws {
        // Two plates, each with half the texture, and a dense one for each that also covers its neighbor.
        var a = plate("A_low"), b = plate("B_low", x: 2)
        a.high.x = 0.5
        b.low.x = 0.5
        let wide = { (name: String, z: Float) in
            Part(name: name, material: 1, corners: [SIMD3(-1, -1, z), SIMD3(3, -1, z), SIMD3(3, 1, z), SIMD3(-1, 1, z)])
        }
        let scene = mesh([a, b, wide("A_high", 0.1), wide("B_high.001", 0.2)])
        let apart = try bake(scene, objects: [2, 3]) { $0.maps = [.height] }
        XCTAssertEqual(apart.missed, 0)
        let reach: Float = 0.2 * 4
        func height(_ z: Float) -> Int { Int(((0.5 + 0.5 * z / reach) * 255).rounded()) }
        XCTAssertEqual(pixel(apart, .height, 3, 8)[0], height(0.1), accuracy: 1)
        XCTAssertEqual(pixel(apart, .height, 12, 8)[0], height(0.2), accuracy: 1)
        let together = try bake(scene, objects: [2, 3]) { $0.maps = [.height]; $0.byName = false }
        XCTAssertEqual(pixel(together, .height, 3, 8)[0], height(0.2), accuracy: 1, "The outermost one")

        XCTAssertEqual(["Door_low", "door-HP", "Door_high.001", "Door High Poly", "door"].map(BakeNames.base), ["door", "door", "door", "door high poly", "door"])
        XCTAssertEqual(BakeNames.base("slow"), "slow")
        XCTAssertEqual(BakeNames.base("low"), "low")
        XCTAssertEqual(BakeNames.partners(["Door_low", "Wall", "Roof"], [["Door_high"], ["Wall_bricks"], ["Bolt", "Door_high"], ["Extra"]]),
                       [[0, 2], [1], [3]])
        XCTAssertEqual(BakeNames.partners(["Cube"], [["Sphere"], ["Cone"]]), [[0, 1]], "No names match, so everything counts")
    }

    // MARK: From the model itself

    private var corner: MeshData {
        // A floor that faces +Z, with a wall on its right that has no room on the texture.
        let wall = Part(name: "Wall", material: 1, corners: [SIMD3(1, -1, 0), SIMD3(1, -1, 2), SIMD3(1, 1, 2), SIMD3(1, 1, 0)])
        return mesh([plate("Floor"), wall])
    }

    func testOcclusionIsSmoothAndHasADistance() throws {
        func row(_ change: (inout BakeSettings) -> Void) throws -> [Int] {
            let r = try bake(corner) { $0.maps = [.ao, .normal]; $0.byName = false; $0.rays = 256; change(&$0) }
            XCTAssertEqual(Set(r.maps.keys), [.ao], "A model has no normals of its own to bake")
            return (0..<16).map { pixel(r, .ao, $0, 8)[0] }
        }
        let far = try row { $0.distance = 100 }, near = try row { $0.distance = 20 }
        XCTAssertLessThan(far[15], 200)
        XCTAssertLessThan(far[15], far[11])
        XCTAssertLessThan(far[11], far[6])
        XCTAssertGreaterThan(Set(far).count, 6, "No steps: \(far)")
        XCTAssertEqual(near[6], 255, "Too far to darken")
        XCTAssertLessThan(near[15], 230)
        let steps = try row { $0.distance = 100; $0.steps = 5 }
        XCTAssertTrue(Set(steps).isSubset(of: [0, 63, 64, 127, 128, 191, 192, 255]), "\(steps)")
        let alone = try row { $0.byName = true }
        XCTAssertEqual(Set(alone), [255], "Each object on its own")
    }

    func testCurvatureHasAWidth() throws {
        func row(_ width: Float) throws -> [Int] {
            let r = try bake(cube, size: 64) { $0.maps = [.curvature]; $0.width = width; $0.rays = 64 }
            // Across the front, which is from 16 to 32.
            return (16..<32).map { pixel(r, .curvature, $0, 24)[0] }
        }
        let thin = try row(5), wide = try row(25)
        XCTAssertEqual(thin[8], 128, accuracy: 2)
        XCTAssertGreaterThan(thin[0], 140)
        XCTAssertGreaterThan(thin[15], 140)
        XCTAssertEqual(thin[3], 128, accuracy: 2)
        XCTAssertGreaterThan(wide[2], 140, "\(wide)")
        let groove = try bake(corner) { $0.maps = [.curvature]; $0.byName = false; $0.width = 10 }
        XCTAssertLessThan(pixel(groove, .curvature, 15, 8)[0], 110, "A groove is darker")
    }

    // MARK: The layer

    private func document(_ mesh: MeshData = .sampleCube(), size: Int = 32) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: mesh, name: "Model", width: size, height: size)
        doc.activeMaterialObject.smooth = true
        return doc
    }

    @MainActor func testBakingMakesLayersAndKeepsThem() async throws {
        let low = plate("Plate_low"), high = plate("Plate_high", material: 1) { x, _ in 0.1 * x }
        let doc = document(mesh([low, high]), size: 16), dense = doc.mesh.objects[1].id
        doc.addBakedMaps()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        XCTAssertEqual(m.layers.last?.id, id, "Below everything else")
        doc.selectLayer(m.layers[0].id)
        doc.addBakedMaps()
        XCTAssertEqual(m.activeLayerID, id, "There is only one")
        XCTAssertEqual(m.layers.firstBake?.bake?.settings.steps, 0)
        doc.setBake(id) { $0.source = .object(dense); $0.reach = 20; $0.rays = 32; $0.detail = 1 }

        func finish() async throws {
            for _ in 0..<300 where doc.baking != nil { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNil(doc.baking)
        }
        doc.startBake(id, preview: true)
        try await finish()
        XCTAssertEqual(doc.bakeView?.missed, 0)
        XCTAssertNotNil(doc.bakeViewTexture(material: 0))
        XCTAssertNil(doc.bakeViewTexture(material: 1))
        XCTAssertEqual(m.layers.find(id)?.children.count, 0, "A preview changes nothing")

        doc.startBake(id)
        try await finish()
        XCTAssertNil(doc.bakeView)
        let first = try XCTUnwrap(m.layers.find(id))
        XCTAssertEqual(first.children.map(\.bakedMap), BakedMap.allCases)
        XCTAssertEqual(first.children.map(\.visible), [true, true, false, false, false])
        XCTAssertEqual(first.children.map(\.enabledChannels), [[.normal], [.ao], [.height], [.baseColor], [.baseColor]])
        XCTAssertEqual(first.blend(for: .ao).mode, .multiply)
        XCTAssertNotNil(first.bake?.model)
        await doc.checkBakes(after: 0)
        XCTAssertTrue(doc.outdatedBakes.isEmpty)

        // Again, without one of them. What people changed on the layers stays.
        m.layers.update(first.children[1].id) { $0.opacity = 0.5 }
        doc.setBake(id) { $0.maps.remove(.colors) }
        doc.startBake(id)
        try await finish()
        let second = try XCTUnwrap(m.layers.find(id))
        XCTAssertEqual(second.children.map(\.id), first.children.dropLast().map(\.id))
        XCTAssertEqual(second.children[1].opacity, 0.5)

        // The dense object moves, then comes back.
        let was = doc.mesh
        doc.changeScene { scene in for v in scene.mesh.objects[1].vertices { scene.mesh.vertices[v].position.z += 0.05 } }
        await doc.checkBakes(after: 0)
        XCTAssertEqual(doc.outdatedBakes, [id])
        doc.changeScene { $0.mesh = was }
        await doc.checkBakes(after: 0)
        XCTAssertTrue(doc.outdatedBakes.isEmpty)
        // Then the UVs.
        doc.changeScene { scene in for v in scene.mesh.objects[0].vertices { scene.mesh.vertices[v].uv *= 0.9 } }
        await doc.checkBakes(after: 0)
        XCTAssertEqual(doc.outdatedBakes, [id])

        let saved = try ProjectFile.decode(doc.projectData()).materials[0].layers
        XCTAssertEqual(saved.firstBake?.bake, second.bake)
        XCTAssertEqual(saved.firstBake?.children.map(\.bakedMap), second.children.map(\.bakedMap))
        XCTAssertEqual(saved.firstBake?.children[0].images[.normal]?.pixels, second.children[0].images[.normal]?.pixels)
        doc.autosaveWork?.cancel()
    }

    func testBakingSaysWhatIsMissing() {
        let doc = document()
        doc.addBakedMaps()
        guard let id = doc.activeMaterialObject.activeLayerID else { return XCTFail("No layer") }
        doc.setBake(id) { $0.source = .file("Dense.obj") }
        XCTAssertThrowsError(try doc.bakeJob(id)) { XCTAssertTrue($0.localizedDescription.contains("Dense.obj")) }
        doc.bakeFile = BakeFile(name: "Dense.obj", mesh: .sampleCube())
        XCTAssertNoThrow(try doc.bakeJob(id))
        doc.setBake(id) { $0.source = .object(UUID()) }
        XCTAssertThrowsError(try doc.bakeJob(id))
        // The only object there is can't be baked onto itself.
        let only = doc.mesh.objects[0].id
        doc.setBake(id) { $0.source = .object(only) }
        XCTAssertThrowsError(try doc.bakeJob(id))
        doc.setBake(id) { $0.source = .itself }
        XCTAssertEqual(try doc.bakeJob(id).settings.made, [.ao, .curvature])
        doc.autosaveWork?.cancel()
    }

    // MARK: The Normal channel

    func testNormalsCombine() {
        let flat = NormalMath.vector(NormalMath.flat), tilted = simd_normalize(SIMD3<Float>(0.3, -0.2, 0.9))
        XCTAssertLessThan(simd_length(flat - SIMD3(0, 0, 1)), 0.0001)
        XCTAssertLessThan(simd_length(NormalMath.combine(flat, tilted) - tilted), 0.0001)
        XCTAssertLessThan(simd_length(NormalMath.combine(tilted, flat) - tilted), 0.0001)
        let half = simd_normalize(SIMD3<Float>(0.2, 0, 1))
        XCTAssertGreaterThan(NormalMath.combine(half, half).x, half.x * 1.8, "Two of them add up")
        XCTAssertLessThan(simd_length(NormalMath.vector(NormalMath.pixel(tilted)) - tilted), 0.01)
        for g in UInt8.min...UInt8.max where g > 0 { XCTAssertEqual(NormalMath.flippedGreen(NormalMath.flippedGreen(g)), g) }

        // Turned a quarter four times is where it was.
        var p = NormalMath.pixel(tilted)
        for _ in 0..<4 { p = PixelTurn.clockwise.normal(p) }
        XCTAssertEqual(p, NormalMath.pixel(tilted))

        func color(_ n: SIMD3<Float>) -> SIMD4<Float> { SIMD4(NormalMath.encode(n), 1) }
        func blend(_ below: SIMD4<Float>, _ above: SIMD4<Float>, _ k: Float) -> SIMD4<Float> {
            Compositor.blendPixel(dst: below, src: above, srcPremultiplied: false, opacity: k, mode: .normal, isColor: true, normals: true)
        }
        XCTAssertLessThan(simd_length(blend(.zero, color(tilted), 1) - color(tilted)), 0.001)
        XCTAssertLessThan(simd_length(blend(color(tilted), color(half), 0) - color(tilted)), 0.001)
        let both = blend(color(half), color(half), 1)
        XCTAssertGreaterThan(NormalMath.decode(SIMD3(both.x, both.y, both.z)).x, half.x * 1.8)
    }

    func testNormalMapsComeWithAModel() throws {
        func png(_ c: SIMD4<UInt8>) throws -> Data {
            let image = PixelImage(width: 4, height: 4)
            image.replacePixels((0..<16).flatMap { _ in [c.x, c.y, c.z, c.w] })
            return try XCTUnwrap(Exporter.png(Exporter.Image(name: "n", width: 4, height: 4, rgba: image.pixels, hasAlpha: false)))
        }
        var imported = ImportedMaterial()
        imported.textures[.normal] = try png(SIMD4(150, 180, 230, 255))
        let up = ImportedTextures.makeMaterial(name: "Up", imported: imported, defaultSize: (4, 4), greenUp: true)
        let down = ImportedTextures.makeMaterial(name: "Down", imported: imported, defaultSize: (4, 4), greenUp: false)
        XCTAssertEqual(up.layers.first?.images[.normal]?.get(1, 1), SIMD4(150, 76, 230, 255))
        XCTAssertEqual(down.layers.first?.images[.normal]?.get(1, 1), SIMD4(150, 180, 230, 255))
        imported.textures[.normal] = try png(SIMD4(90, 90, 90, 255))
        let bump = ImportedTextures.makeMaterial(name: "Bump", imported: imported, defaultSize: (4, 4))
        XCTAssertNil(bump.layers.first?.images[.normal])
        XCTAssertEqual(bump.layers.first?.images[.height]?.get(1, 1).x, 90)
    }

    func testImageNodesReadNormalMaps() throws {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        func read(_ option: String) throws -> [Int] {
            let bytes: [UInt8] = (0..<64).flatMap { _ -> [UInt8] in [150, 180, 230, 255] }
            let texture = try bytes.withUnsafeBytes { raw in
                try XCTUnwrap(gpu.makeTexture(width: 8, height: 8, format: .rgba8Unorm, bytes: raw, bytesPerRow: 32))
            }
            let key = UUID()
            var graph = NodeGraph.empty()
            let image = graph.add(.image, at: .zero)
            graph.nodes[graph.nodes.firstIndex { $0.id == image }!].params.merge(["image": .image(key), "normals": .option(option)]) { $1 }
            try graph.connect(NodeLink(from: image, fromSocket: "Color", to: XCTUnwrap(graph.outputNode?.id), toSocket: "Normal"))
            XCTAssertEqual(LayerNode.wiredChannels(graph), [.normal])
            var inputs = NodeInputs(images: [key: texture])
            inputs.smooth = true
            let evaluator = NodeEvaluator(width: 8, height: 8), commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: inputs, dirty: [], commands: commands))
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
            let done = expectation(description: "bytes")
            var out: [UInt8] = []
            evaluator.outputBytes { channels, _ in
                out = channels[.normal] ?? []
                done.fulfill()
            }
            wait(for: [done], timeout: 20)
            XCTAssertEqual(out.count, 256)
            return out.prefix(4).map { Int($0) }
        }
        let n = NormalMath.pixel(NormalMath.vector(SIMD4(150, 180, 230, 255)))
        check(try read("Green down"), [Int(n.x), Int(n.y), Int(n.z), 255], within: 2)
        check(try read("Green up"), [Int(n.x), 256 - Int(n.y), Int(n.z), 255], within: 2)
    }

    func testPaintedNormalsAreInTheFinishedMap() throws {
        let gpu = GPU.shared, size = 64, tilted = NormalMath.pixel(simd_normalize(SIMD3<Float>(0.3, -0.4, 0.85)))
        let bytes: [UInt8] = (0..<size * size).flatMap { _ -> [UInt8] in [tilted.x, tilted.y, tilted.z, 255] }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        let painted = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc)), commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let buffer = try XCTUnwrap(gpu.device.makeBuffer(bytes: bytes, length: bytes.count, options: .storageModeShared))
        let result = try XCTUnwrap(gpu.device.makeBuffer(length: 256 * size, options: .storageModeShared))
        let all = MTLSize(width: size, height: size, depth: 1), zero = MTLOrigin(x: 0, y: 0, z: 0)
        let up = try XCTUnwrap(commands.makeBlitCommandEncoder())
        up.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: size * 4, sourceBytesPerImage: bytes.count, sourceSize: all,
                to: painted, destinationSlice: 0, destinationLevel: 0, destinationOrigin: zero)
        up.endEncoding()
        let finished = FinishedMaps()
        finished.encode([.normal: painted], changed: [.normal], surface: nil, width: size, height: size, heightFill: 0.5, strength: 1, commands)
        let shown = try XCTUnwrap(finished.normal)
        XCTAssertNil(finished[.normal], "It only exists together with the height's")
        let down = try XCTUnwrap(commands.makeBlitCommandEncoder())
        down.copy(from: shown, sourceSlice: 0, sourceLevel: 0, sourceOrigin: zero, sourceSize: all,
                  to: result, destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256 * size)
        down.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let values = UnsafeBufferPointer(start: result.contents().assumingMemoryBound(to: UInt8.self), count: 256 * size)
        check((0..<4).map { Int(values[3 * 256 + 12 + $0]) }, [Int(tilted.x), Int(tilted.y), Int(tilted.z), 255], within: 2)
    }

    func testOlderLayersGetTheChannel() throws {
        var layer = LayerNode.paint(name: "Old", width: 4, height: 4)
        layer.enabledChannels = Set(Channel.allCases).subtracting([.normal])
        layer.addNormalChannel()
        XCTAssertTrue(layer.enabledChannels.contains(.normal))
        layer.enabledChannels = [.baseColor]
        layer.addNormalChannel()
        XCTAssertEqual(layer.enabledChannels, [.baseColor], "One that was set up for a channel stays that way")
        XCTAssertEqual(Channel.allCases.last, .normal)
        XCTAssertEqual(Array(NodeCatalog.outputChannels.suffix(2)), ["Normal", "Mask"])
    }
}
