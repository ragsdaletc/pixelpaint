import Metal
import simd
import XCTest
@testable import PixelPaint

/// Textures in blocks, saving and mixing only what changed, and node graphs that do less.
final class Build125Tests: XCTestCase {
    // MARK: Blocks

    private func noise(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let v = (x &* 73_856_093) ^ (y &* 19_349_663)
        return SIMD4(UInt8(v >> 3 & 255), UInt8(v >> 7 & 255), UInt8(v >> 11 & 255), UInt8(v >> 13 & 255))
    }

    private func picture(_ width: Int, _ height: Int, gray: Bool = false) -> PixelImage {
        let image = PixelImage(width: width, height: height, gray: gray)
        for y in 0..<min(20, height) { for x in 0..<min(70, width) { image.set(x, y, noise(x, y)) } }
        image.markDirtyRect(0, 0, width - 1, height - 1)
        return image
    }

    func testOnlyBlocksWithSomethingTakeMemory() {
        let image = PixelImage(width: 200, height: 130)
        XCTAssertEqual([image.store.across, image.store.down, image.store.filled], [4, 3, 0])
        image.set(199, 129, .zero)
        XCTAssertEqual(image.store.filled, 0, "Painting nothing on nothing")
        image.set(199, 129, SIMD4(1, 2, 3, 4))
        image.set(0, 0, SIMD4(5, 6, 7, 8))
        XCTAssertEqual(image.store.filled, 2)
        XCTAssertEqual(image.get(199, 129), SIMD4(1, 2, 3, 4))
        XCTAssertEqual(image.get(198, 129), .zero)
        let all = image.pixels
        XCTAssertEqual(all.count, 200 * 130 * 4)
        XCTAssertEqual(Array(all[0..<4]), [5, 6, 7, 8])
        XCTAssertEqual(Array(all[(all.count - 4)...]), [1, 2, 3, 4])
        XCTAssertEqual(all.reduce(0) { $0 + Int($1) }, 36)
        image.set(0, 0, .zero)
        image.dropBlank([0, 1, 11])
        XCTAssertEqual(image.store.filled, 1)
        XCTAssertEqual(image.get(199, 129), SIMD4(1, 2, 3, 4))
    }

    func testACopySharesItsBlocksUntilOneChanges() {
        let image = picture(128, 64), copy = image.copy()
        XCTAssertTrue(copy.store === image.store)
        XCTAssertNotEqual(copy.id, image.id)
        let before = image.pixels
        copy.set(3, 3, SIMD4(9, 9, 9, 9))
        XCTAssertFalse(copy.store === image.store)
        XCTAssertEqual(image.pixels, before)
        XCTAssertEqual(copy.get(3, 3), SIMD4(9, 9, 9, 9))
        XCTAssertEqual(copy.get(4, 3), image.get(4, 3))
    }

    func testAGrayImageKeepsOneValue() {
        let image = PixelImage(width: 64, height: 64, gray: true)
        image.set(2, 5, SIMD4(40, 41, 42, 200))
        XCTAssertEqual(image.get(2, 5), SIMD4(40, 40, 40, 200))
        XCTAssertEqual(image.store.blockBytes, 8192)
        XCTAssertEqual(PixelImage(width: 64, height: 64).store.blockBytes, 16384)
    }

    func testWholePicturesGoInAndOut() {
        for gray in [false, true] {
            let image = PixelImage(width: 100, height: 70, gray: gray)
            var bytes: [UInt8] = []
            for y in 0..<70 {
                for x in 0..<100 {
                    let c = x < 64 && y < 64 ? SIMD4<UInt8>(7, 7, 7, 255) : noise(x, y)
                    bytes += gray ? [c.x, c.x, c.x, c.w] : [c.x, c.y, c.z, c.w]
                }
            }
            image.replacePixels(bytes)
            XCTAssertEqual(image.pixels, bytes)
            XCTAssertEqual(image.store.filled, 3, "The block with one color is the blank one")
        }
    }

    func testAnUpdateSaysWhatWasDifferent() throws {
        let image = picture(200, 130), revision = image.revision
        XCTAssertNil(image.update { image.get($0, $1) })
        XCTAssertEqual(image.revision, revision)
        let old = image.copy()
        let box = try XCTUnwrap(image.update { x, y in x == 130 && y == 70 ? SIMD4(1, 1, 1, 1) : old.get(x, y) })
        XCTAssertEqual([box.x0, box.y0, box.x1, box.y1], [128, 64, 191, 127])
        XCTAssertEqual(image.get(130, 70), SIMD4(1, 1, 1, 1))
        XCTAssertEqual(image.get(10, 10), old.get(10, 10))
    }

    func testAShaderReadsTheSamePixels() throws {
        let gpu = GPU.shared
        let stage = try gpu.device.makeComputePipelineState(function: XCTUnwrap(gpu.library.makeFunction(name: "block_image")))
        for gray in [false, true] {
            let image = picture(128, 70, gray: gray)
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 128, height: 70, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            let out = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
            let read = try XCTUnwrap(gpu.device.makeBuffer(length: 128 * 70 * 4, options: .storageModeShared))
            let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer()), enc = try XCTUnwrap(commands.makeComputeCommandEncoder())
            var layout = image.layout
            enc.setComputePipelineState(stage)
            enc.setTexture(out, index: 0)
            enc.setBytes(&layout, length: MemoryLayout<BlockStore.Layout>.stride, index: 0)
            enc.setBuffer(image.store.buffer, offset: 0, index: 1)
            enc.setBuffer(image.store.buffer, offset: image.store.tableBytes, index: 2)
            enc.dispatchThreadgroups(MTLSize(width: 16, height: 9, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
            let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
            blit.copy(from: out, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(0, 0, 0), sourceSize: MTLSizeMake(128, 70, 1),
                      to: read, destinationOffset: 0, destinationBytesPerRow: 512, destinationBytesPerImage: 512 * 70)
            blit.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
            let got = Array(UnsafeBufferPointer(start: read.contents().assumingMemoryBound(to: UInt8.self), count: 128 * 70 * 4))
            XCTAssertEqual(got, image.pixels)
        }
    }

    // MARK: Files

    func testBlocksComeBackFromAFile() throws {
        for gray in [false, true] {
            let image = picture(130, 90, gray: gray)
            let data = BlockCoding.encode(width: 130, height: 90, image.store)
            let back = try BlockCoding.decode(data, width: 130, height: 90)
            XCTAssertEqual(back.pixels, image.pixels)
            XCTAssertEqual(back.gray, gray)
            XCTAssertEqual(back.store.filled, 2)
            XCTAssertThrowsError(try BlockCoding.decode(data, width: 130, height: 91))
            XCTAssertThrowsError(try BlockCoding.decode(data.prefix(data.count - 9), width: 130, height: 90))
            XCTAssertThrowsError(try BlockCoding.decode(data.prefix(20), width: 130, height: 90))
        }
        // A mask that's all white takes next to nothing.
        let white = PixelImage(width: 4096, height: 4096, fill: SIMD4(repeating: 255), gray: true)
        XCTAssertEqual(BlockCoding.encode(width: 4096, height: 4096, white.store).count, 16 + 4096 * 4)
    }

    private func document(size: Int = 64, mesh: MeshData = .sampleCube()) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: mesh, name: "Cube", width: size, height: size)
        doc.autosaveWork?.cancel()
        return doc
    }

    /// Projects from before blocks have each picture as one piece, with four bytes for every pixel.
    func testAProjectFromBeforeBlocksOpens() throws {
        let doc = document(), m = doc.activeMaterialObject, id = try XCTUnwrap(m.activeLayerID)
        for channel in [Channel.baseColor, .roughness] {
            let image = try XCTUnwrap(m.ensureImage(layerID: id, channel: channel))
            for k in 0..<64 { image.set(k, k / 2, noise(k, 3)) }
            image.markDirtyRect(0, 0, 63, 63)
        }
        let data = try doc.projectData()
        func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[at + $1]) << ($1 * 8) } }
        let start = 12 + number(8)
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data.subdata(in: 12..<start)) as? [String: Any])
        var body = Data(), blobs: [[String: Int]] = [], pictures = 0
        for blob in try XCTUnwrap(manifest["blobs"] as? [[String: Int]]) {
            let offset = try XCTUnwrap(blob["offset"]), length = try XCTUnwrap(blob["length"])
            var kind = try XCTUnwrap(blob["rawLength"])
            var bytes = data.subdata(in: (start + offset)..<(start + offset + length))
            if kind == ProjectFile.BlobInfo.blocks {
                let raw = Data(try BlockCoding.decode(bytes, width: 64, height: 64).pixels)
                bytes = try (raw as NSData).compressed(using: .zlib) as Data
                kind = raw.count
                pictures += 1
            }
            blobs.append(["offset": body.count, "length": bytes.count, "rawLength": kind])
            body.append(bytes)
        }
        XCTAssertGreaterThanOrEqual(pictures, 2)
        manifest["blobs"] = blobs
        let json = try JSONSerialization.data(withJSONObject: manifest)
        var old = Data(ProjectFile.magic)
        BlockCoding.append(&old, 8)
        BlockCoding.append(&old, UInt32(json.count))
        old.append(json)
        old.append(body)
        let layer = try XCTUnwrap(ProjectFile.decode(old).materials.first?.layers.find(id))
        for channel in [Channel.baseColor, .roughness] {
            let image = try XCTUnwrap(layer.images[channel])
            XCTAssertEqual(image.pixels, m.layers.find(id)?.images[channel]?.pixels)
            XCTAssertEqual(image.gray, channel == .roughness)
        }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blocks-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTheAutosaveWritesOnlyWhatChanged() throws {
        let place = try folder(), log = BlockLog(folder: place)
        let image = PixelImage(width: 256, height: 256)
        for y in 0..<256 { for x in 0..<256 { image.set(x, y, noise(x, y)) } }
        image.markDirtyRect(0, 0, 255, 255)
        func size() throws -> Int {
            try Data(contentsOf: place.appendingPathComponent(log.name)).count
        }
        let first = try log.write([ProjectFile.Picture(image)]), whole = try size()
        XCTAssertGreaterThan(whole, 15 * 12000)
        let again = try log.write([ProjectFile.Picture(image)])
        XCTAssertEqual(try size(), whole, "Nothing changed")
        XCTAssertEqual(again[0].map(\.offset), first[0].map(\.offset))
        image.set(70, 70, SIMD4(1, 2, 3, 4))
        image.markDirty(70, 70)
        let third = try log.write([ProjectFile.Picture(image)])
        XCTAssertLessThanOrEqual(try size(), whole + 16384)
        XCTAssertEqual((0..<16).filter { third[0][$0].offset != first[0][$0].offset }, [5])
        // With too much of no use in it, what's used moves to a new file.
        log.least = 0
        let name = log.name
        for k in 0..<20 {
            for b in 0..<16 { image.set(b % 4 * 64 + k, b / 4 * 64, SIMD4(UInt8(k), 2, 3, 4)) }
            image.markDirtyRect(0, 0, 255, 255)
            _ = try log.write([ProjectFile.Picture(image)])
            XCTAssertLessThan(try size(), whole * 3 + 16)
        }
        XCTAssertNotEqual(log.name, name)
        log.settled()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path), [log.name])
    }

    func testTheAutosaveComesBack() throws {
        let place = try folder(), store = AutosaveStore(folder: place)
        let doc = document(size: 128), m = doc.activeMaterialObject, id = try XCTUnwrap(m.activeLayerID)
        let image = try XCTUnwrap(m.ensureImage(layerID: id, channel: .height))
        for k in 0..<5 {
            image.set(k * 20, 90, SIMD4(200, 200, 200, 255))
            image.markDirty(k * 20, 90)
            store.save(ProjectFile.snapshot(doc))
            // Painted on while it's being written.
            image.set(k * 20, 91, SIMD4(100, 100, 100, 255))
            image.markDirty(k * 20, 91)
        }
        store.finish()
        store.save(ProjectFile.snapshot(doc))
        store.finish()
        let back = try XCTUnwrap(AutosaveStore(folder: place).load()?.materials.first?.layers.find(id)?.images[.height])
        XCTAssertEqual(back.pixels, image.pixels)
        XCTAssertTrue(back.gray)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path).count, 2)
        for file in try FileManager.default.contentsOfDirectory(atPath: place.path) where file.hasPrefix("blocks-") {
            try FileManager.default.removeItem(at: place.appendingPathComponent(file))
        }
        XCTAssertNil(AutosaveStore(folder: place).load(), "Not half of it")
    }

    // MARK: Undo

    func testATileGoesBackToHowItWas() {
        let image = picture(128, 128), before = image.pixels
        let filled = image.store.filled
        let tile = TileBytes(image.store, 1, 0), empty = TileBytes(image.store, 3, 3)
        XCTAssertNil(empty.bytes)
        for y in 0..<128 { for x in 0..<128 where (x / 32, y / 32) == (1, 0) || (x / 32, y / 32) == (3, 3) { image.set(x, y, SIMD4(1, 1, 1, 1)) } }
        XCTAssertGreaterThan(image.store.filled, filled)
        tile.paste(into: image.store, 1, 0)
        empty.paste(into: image.store, 3, 3)
        XCTAssertEqual(image.pixels, before)
        XCTAssertEqual(image.store.filled, filled, "An empty block gives its memory back")
    }

    // MARK: Strokes

    func testTheFootprintRowByRow() {
        for size in Array(1...24) + [65] {
            for round in [false, true] {
                for turn in [Float(0), 0.3, 0.785, 1.5707964, -2] {
                    let (top, rows) = Footprint.rows(size: size, rotation: turn, round: round)
                    var got = Set<SIMD2<Int>>()
                    for (k, row) in rows.enumerated() { for x in row { got.insert(SIMD2(x, top + k)) } }
                    XCTAssertEqual(got, Set(Footprint.square(size: size, rotation: turn, round: round)), "\(size), \(round), \(turn)")
                }
            }
        }
    }

    func testRowsOfTexelsGoToTheirBlocks() {
        var rows = TexelRows(lines: 10..<140, columns: 0..<200)
        rows.add(9, 0..<5)
        rows.add(10, -4..<5)
        rows.add(10, 3..<9)
        rows.add(130, 190..<300)
        XCTAssertEqual(rows[10], [0..<9])
        XCTAssertEqual(rows[9], [])
        XCTAssertEqual(rows.count, 19)
        XCTAssertTrue(rows.contains(199, 130))
        XCTAssertFalse(rows.contains(200, 130))
        XCTAssertEqual(rows.blocks(across: 4), [0, 10, 11])
    }

    /// The same stroke inside one block, and where four of them meet.
    func testStrokesDontMindTheEdgesOfBlocks() throws {
        // Without a layout, or its edges would be at other places in the larger texture.
        var mesh = MeshData.sampleCube()
        for i in mesh.vertices.indices { mesh.vertices[i].uv = .zero }
        func stroke(_ size: Int, _ shift: Int, smooth: Bool, _ change: (PaintDocument) -> Void) throws -> [SIMD4<UInt8>] {
            let doc = document(size: size, mesh: mesh), m = doc.activeMaterialObject, id = try XCTUnwrap(m.activeLayerID)
            m.smooth = smooth
            doc.brush = BrushMaterial(name: "Test")
            doc.brush.color = SIMD4(200, 90, 20, 255)
            doc.brush.channels = [.baseColor]
            doc.pressureMode = .off
            doc.tool = .brush
            doc.brushShape = .round
            doc.brushSize = 11
            doc.dither = .off
            doc.dynamics = BrushDynamics()
            doc.restrictToPalette = false
            let image = try XCTUnwrap(m.ensureImage(layerID: id, channel: .baseColor))
            for y in 0..<64 { for x in 0..<64 where (x / 5 + y / 7) % 3 != 0 { image.set(x + shift, y + shift, noise(x, y)) } }
            image.markDirtyRect(0, 0, size - 1, size - 1)
            change(doc)
            let painter = doc.painter
            painter.beginStroke()
            for k in 0..<20 {
                let p = SIMD2<Float>(20.3 + Float(k), 30.6 + Float(k % 7)) + Float(shift)
                if painter.spaced(SIMD3(p.x, p.y, 0), pressure: 0.7, unit: 1) { painter.stampUV(material: 0, at: p, pressure: 0.7) }
            }
            painter.endStroke()
            return (0..<4096).map { image.get($0 % 64 + shift, $0 / 64 + shift) }
        }
        for smooth in [false, true] {
            let changes: [(String, (PaintDocument) -> Void)] = [
                ("brush", { $0.pressureMode = .opacity }), ("flow", { $0.dynamics.rate = 30 }), ("eraser", { $0.tool = .eraser }),
                ("smudge", { $0.tool = .smudge }), ("blur", { $0.tool = .blur }),
                ("turned", {
                    $0.brushShape = .square
                    $0.painter.brushRotation = 0.5
                }),
            ]
            for (name, change) in changes {
                let inside = try stroke(64, 0, smooth: smooth, change), across = try stroke(128, 32, smooth: smooth, change)
                let wrong = inside.indices.filter { inside[$0] != across[$0] }
                XCTAssertEqual(wrong.count, 0, "\(name), \(smooth): first at \(wrong.first ?? -1)")
            }
        }
    }

    func testASquareBrushHasAllItsCornersFromEveryAngle() throws {
        let p = SIMD3<Float>(0.05, 0.1, 0.5)
        for eye in [SIMD3<Float>(0, 0, 4), SIMD3(2, 1.5, 2.5), SIMD3(-1, 2.5, 2), SIMD3(2.5, -0.5, 1.5)] {
            for turn in [Float(0), 0.5] {
                let doc = document(), m = doc.activeMaterialObject, id = try XCTUnwrap(m.activeLayerID)
                let image = try XCTUnwrap(m.ensureImage(layerID: id, channel: .baseColor))
                doc.brush = BrushMaterial(name: "Test")
                doc.brush.channels = [.baseColor]
                doc.pressureMode = .off
                doc.tool = .brush
                doc.brushShape = .square
                doc.brushSize = 9
                doc.dynamics = BrushDynamics()
                let forward = -simd_normalize(eye), side = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
                let camera = CameraBasis(eye: eye, right: side, up: simd_cross(side, forward), forward: forward)
                let painter = doc.painter, map = doc.positionMap(for: 0)
                painter.beginStroke()
                painter.brushRotation = turn
                let uv = SIMD2((p.x + 0.5) / 4 + 0.25, (0.5 - p.y) / 4 + 0.25)
                painter.stampWorld(hit: PickHit(objectIndex: 0, material: 0, uv: uv, position: p), pressure: 1, camera: camera)
                painter.endStroke()
                // Well inside of the square, so it doesn't matter exactly where the edge is.
                let half = 4.5 * map.texelWorldSize * 0.9, c = cos(turn), s = sin(turn)
                let right = camera.right * c + camera.up * s, up = camera.up * c - camera.right * s
                var inside = 0, missing = 0
                for i in 0..<4096 {
                    guard let spot = map.spot(i), simd_dot(spot.normal, eye - spot.position) > 0 else { continue }
                    let d = spot.position - p
                    if max(abs(simd_dot(d, right)), abs(simd_dot(d, up)), abs(simd_dot(d, forward))) > half { continue }
                    inside += 1
                    if image.get(i % 64, i / 64).w == 0 { missing += 1 }
                }
                XCTAssertGreaterThan(inside, 20)
                XCTAssertEqual(missing, 0, "\(eye), \(turn)")
            }
        }
    }

    // MARK: Nodes

    /// Paint, one node, Output.
    private func graph(_ kinds: [NodeKind], _ change: (inout GraphNode) -> Void = { _ in }) throws -> NodeGraph {
        var g = NodeGraph.painting()
        var from = try XCTUnwrap(g.paintID), socket = "Color"
        let output = try XCTUnwrap(g.outputNode?.id)
        for kind in kinds {
            let id = g.add(kind, at: .zero)
            let node = try XCTUnwrap(g.node(id))
            try g.connect(NodeLink(from: from, fromSocket: socket, to: id, toSocket: XCTUnwrap(node.spec.inputs.first?.name)))
            if let i = g.nodes.firstIndex(where: { $0.id == id }) { change(&g.nodes[i]) }
            from = id
            socket = try XCTUnwrap(node.spec.outputs.first?.name)
        }
        try g.connect(NodeLink(from: from, fromSocket: socket, to: output, toSocket: "Color"))
        return g.processingGraph
    }

    private func bytes(_ texture: MTLTexture, _ commands: MTLCommandBuffer) throws -> MTLBuffer {
        let w = texture.width, h = texture.height
        let out = try XCTUnwrap(NodeGPU.shared?.device.makeBuffer(length: w * h * 4, options: .storageModeShared))
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(0, 0, 0), sourceSize: MTLSizeMake(w, h, 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        return out
    }

    private func array(_ buffer: MTLBuffer) -> [UInt8] {
        Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: buffer.length))
    }

    func testFiltersRedoOnlyWhatAStrokeReaches() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared), size = 256
        for kind in [NodeKind.blur, .edgeDetect, .growShrink] {
            let g = try graph([.invert, kind]) {
                if $0.kind == .growShrink || $0.kind == .blur { $0.set("radius", $0.kind == .blur ? .float(5) : .int(5)) }
                $0.set("tile", .bool(false))
            }
            let paint = try XCTUnwrap(g.paintID)
            let image = PixelImage(width: size, height: size)
            for y in 0..<size { for x in 0..<size { image.set(x, y, SIMD4(UInt8((x / 9 * 40 + y / 7 * 30) & 255), 90, UInt8(x), 255)) } }
            image.markDirtyRect(0, 0, size - 1, size - 1)
            let live = NodeEvaluator(width: size, height: size), fresh = NodeEvaluator(width: size, height: size)
            func run(_ ev: NodeEvaluator, _ box: PixelBox?) throws -> ([UInt8], PixelBox?) {
                var inputs = NodeInputs()
                inputs.paint[.baseColor] = image.gpuTexture()
                let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
                XCTAssertTrue(ev.evaluate(graph: g, inputs: inputs, dirty: [paint], commands: commands, live: true, bounds: box))
                let out = try bytes(XCTUnwrap(ev.preview?.channels[.baseColor]), commands)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
                return (array(out), ev.preview?.area)
            }
            let first = try run(live, nil)
            XCTAssertNil(first.1)
            let box = PixelBox(x0: 120, y0: 100, x1: 131, y1: 104)
            for y in box.y0...box.y1 { for x in box.x0...box.x1 { image.set(x, y, SIMD4(255, 0, 200, 255)) } }
            image.markDirtyRect(box.x0, box.y0, box.x1, box.y1)
            let part = try run(live, box), whole = try run(fresh, nil)
            let reach = kind == .edgeDetect ? try XCTUnwrap(NodeEvaluator.reach(XCTUnwrap(g.nodes.first { $0.kind == kind }))).texels : 5
            XCTAssertEqual(part.1, box.grown(reach, size, size), "\(kind)")
            XCTAssertNotEqual(part.0, first.0)
            let wrong = part.0.indices.filter { abs(Int(part.0[$0]) - Int(whole.0[$0])) > 0 }
            XCTAssertEqual(wrong.count, 0, "\(kind): first at \((wrong.first ?? 0) / 4 % size), \((wrong.first ?? 0) / 4 / size)")
        }
    }

    func testWhereAGraphChanges() throws {
        let box = PixelBox(x0: 300, y0: 300, x1: 310, y1: 320)
        func area(_ g: NodeGraph, _ box: PixelBox, size: Int = 1024) throws -> PixelBox? {
            let output = try XCTUnwrap(g.outputNode?.id)
            return NodeEvaluator.areas(g.evaluationOrder(), in: g, painted: box, width: size, height: size)?[output]
        }
        XCTAssertEqual(try area(graph([.invert]), box), box)
        let blurs = try graph([.blur, .invert, .blur]) { if $0.kind == .blur { $0.set("radius", .float(10)) } }
        XCTAssertEqual(try area(blurs, box), box.grown(20, 1024, 1024))
        XCTAssertNil(try area(graph([.warp]), box), "It can look anywhere")
        let tiled = try graph([.blur]) { $0.set("tile", .bool(true)) }
        XCTAssertNotNil(try area(tiled, box))
        XCTAssertNil(try area(tiled, PixelBox(x0: 0, y0: 300, x1: 4, y1: 310)), "It shows on the other side")
    }

    func testAGraphNobodyLooksIntoMakesDoWithFewTextures() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let g = try graph([.invert, .levels, .blur, .invert, .growShrink, .invert, .posterize])
        let image = picture(64, 64)
        func run(_ sharing: Bool) throws -> ([UInt8], Int) {
            let ev = NodeEvaluator(width: 64, height: 64)
            var results: [[UInt8]] = []
            for _ in 0..<2 {
                var inputs = NodeInputs()
                inputs.paint[.baseColor] = image.gpuTexture()
                let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
                XCTAssertTrue(ev.evaluate(graph: g, inputs: inputs, dirty: Set(g.nodes.map(\.id)), commands: commands, sharing: sharing))
                commands.commit()
                commands.waitUntilCompleted()
                let done = expectation(description: "Result")
                ev.outputBytes { channels, _ in
                    results.append(channels[.baseColor] ?? [])
                    done.fulfill()
                }
                wait(for: [done], timeout: 5)
            }
            XCTAssertEqual(results[0], results[1])
            return (results[0], ev.texturesMade / 2)
        }
        let plain = try run(false), shared = try run(true)
        XCTAssertEqual(shared.0, plain.0)
        XCTAssertEqual(shared.0.count, 64 * 64 * 4)
        XCTAssertGreaterThan(shared.1, 0)
        XCTAssertLessThanOrEqual(shared.1, 4, "For seven nodes")
    }

    func testAHiddenLayerWaitsUnlessSomethingReadsIt() throws {
        var hidden = LayerNode.nodeLayer(name: "Hidden", graph: NodeGraph.empty(), width: 4, height: 4)
        hidden.visible = false
        var schedule = NodeSchedule()
        schedule.markAll(material: 0, in: [hidden])
        XCTAssertEqual(schedule.runnable(material: 0, in: [hidden]), [])
        XCTAssertEqual(schedule.pending(material: 0, in: [hidden]), [hidden.id])
        XCTAssertEqual(schedule.runnable(material: 0, in: [hidden], open: hidden.id), [hidden.id])
        var g = NodeGraph.empty()
        let input = g.add(.layerInput, at: .zero)
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == input })
        g.nodes[i].params["layer"] = .layer(hidden.id)
        let reader = LayerNode.nodeLayer(name: "Reader", graph: g, width: 4, height: 4)
        var both = NodeSchedule()
        both.markAll(material: 0, in: [reader, hidden])
        XCTAssertEqual(both.runnable(material: 0, in: [reader, hidden]), [hidden.id, reader.id])
        hidden.visible = true
        XCTAssertEqual(schedule.runnable(material: 0, in: [hidden]), [hidden.id])
    }

    // MARK: Sizes

    func testLargerTexturesAndBrushes() {
        XCTAssertEqual(ToolbarView.textureSizes.last, 4096)
        XCTAssertEqual(PaintDocument.largestBrush, 1024)
        let image = PixelImage(width: 4096, height: 4096)
        XCTAssertLessThan(image.store.bytes, 20_000, "An empty layer")
        image.set(4095, 4095, SIMD4(repeating: 255))
        XCTAssertLessThan(image.store.bytes, 100_000)
    }
}
