import Metal
import simd
import XCTest
@testable import PixelPaint

/// 16 bits for Height and Normal.
final class Build126Tests: XCTestCase {
    private typealias Deep = SIMD4<UInt16>

    private func noise(_ x: Int, _ y: Int) -> Deep {
        let v = (x &* 73_856_093) ^ (y &* 19_349_663)
        return Deep(UInt16(v >> 1 & 65535), UInt16(v >> 4 & 65535), UInt16(v >> 7 & 65535), UInt16(v >> 10 & 65535))
    }

    private func picture(_ width: Int, _ height: Int, gray: Bool = false, deep: Bool = true) -> PixelImage {
        let image = PixelImage(width: width, height: height, gray: gray, deep: deep)
        for y in 0..<min(20, height) { for x in 0..<min(70, width) { image.setDeep(x, y, noise(x, y)) } }
        image.markDirtyRect(0, 0, width - 1, height - 1)
        return image
    }

    private func same(_ a: PixelImage, _ b: PixelImage, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual([a.width, a.height], [b.width, b.height], message, line: line)
        XCTAssertEqual(a.store.kind, b.store.kind, message, line: line)
        var different = 0
        for y in 0..<a.height { for x in 0..<a.width where a.getDeep(x, y) != b.getDeep(x, y) { different += 1 } }
        XCTAssertEqual(different, 0, message, line: line)
    }

    private func document(size: Int = 64, deep: Bool = true) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: size, height: size)
        doc.autosaveWork?.cancel()
        doc.activeMaterialObject.deep = deep
        doc.activeMaterialObject.fitBits()
        doc.pressureMode = .off
        doc.brush.channels = [.height]
        return doc
    }

    private func layerImage(_ doc: PaintDocument, _ channel: Channel = .height) throws -> PixelImage {
        let m = doc.activeMaterialObject
        return try XCTUnwrap(m.ensureImage(layerID: XCTUnwrap(m.activeLayerID), channel: channel))
    }

    private func stroke(_ doc: PaintDocument, _ texels: [SIMD2<Int>]) {
        doc.painter.beginStroke()
        for t in texels { doc.painter.stampUV(material: 0, at: SIMD2(Float(t.x) + 0.5, Float(t.y) + 0.5), pressure: 1) }
        doc.painter.endStroke()
    }

    // MARK: Numbers

    func testGoingBetween8And16Bits() {
        for b in UInt8.min...UInt8.max {
            let c = SIMD4<UInt8>(b, 255 - b, 0, 255), wide = deepened(c)
            XCTAssertEqual(wide.x, UInt16(b) * 257)
            XCTAssertEqual(flattened(wide), c)
        }
        for v in stride(from: 0, through: 65535, by: 7) {
            let exact = UInt8((Double(v) * 255 / 65535).rounded())
            XCTAssertEqual(flattened(Deep(repeating: UInt16(v))).x, exact, "\(v)")
        }
    }

    func testTheSameMathForBoth() {
        let way = PaintWay(isMask: false, lockAlpha: false, correction: false, inverted: false, channel: .height)
        let locked = PaintWay(isMask: false, lockAlpha: true, correction: false, inverted: false, channel: .height)
        let base = SIMD4<UInt8>(40, 90, 200, 128), src = SIMD4<UInt8>(250, 10, 60, 255)
        func check(_ way: PaintWay, _ amount: Float, _ erasing: Bool) {
            let small = PixelMath.painted(way, base: base, src: src, amount: amount, erasing: erasing)
            let wide = flattened(PixelMath.painted(way, base: deepened(base), src: deepened(src), amount: amount, erasing: erasing))
            for i in 0..<4 { XCTAssertLessThanOrEqual(abs(Int(small[i]) - Int(wide[i])), 1, "\(amount) \(erasing)") }
        }
        for amount in [Float(0), 0.1, 0.5, 0.93, 1] {
            check(way, amount, false)
            check(way, amount, true)
            check(locked, amount, false)
        }
        XCTAssertEqual(NormalMath.flippedGreen(UInt16(32896)), 32896, "Flat stays flat")
        for g in [UInt16(257), 1000, 40000, 65535] { XCTAssertEqual(NormalMath.flippedGreen(NormalMath.flippedGreen(g)), g) }
        let n = simd_normalize(SIMD3<Float>(0.301, -0.2, 0.9))
        XCTAssertLessThan(simd_length(UInt16.vector(UInt16.normal(n, alpha: 65535)) - n), 0.0001)
        let wide = flattened(UInt16.normal(n, alpha: 65535)), small = NormalMath.pixel(n)
        for i in 0..<4 { XCTAssertLessThanOrEqual(abs(Int(wide[i]) - Int(small[i])), 1) }
    }

    // MARK: Storage

    func testEveryKindOfImageKeepsItsPixels() {
        for gray in [false, true] {
            for deep in [false, true] {
                let image = picture(100, 70, gray: gray, deep: deep), what = "gray \(gray), deep \(deep)"
                XCTAssertEqual(image.deep, deep)
                XCTAssertEqual(image.store.blockBytes, 4096 * (gray ? 2 : 4) * (deep ? 2 : 1), what)
                XCTAssertEqual(image.store.filled, 2, what)
                for (x, y) in [(0, 0), (63, 19), (64, 0), (69, 12)] {
                    var c = noise(x, y)
                    if gray { c = Deep(c.x, c.x, c.x, c.w) }
                    XCTAssertEqual(image.getDeep(x, y), deep ? c : deepened(flattened(c)), what)
                    XCTAssertEqual(image.get(x, y), flattened(c), what)
                }
                XCTAssertEqual(image.getDeep(80, 50), .zero)
                let small = image.pixels
                XCTAssertEqual(Array(small[(3 * 400 + 20)..<(3 * 400 + 24)]), (0..<4).map { image.get(5, 3)[$0] }, what)
                let copy = image.copy()
                copy.setDeep(1, 1, .zero)
                XCTAssertNotEqual(image.getDeep(1, 1), .zero)
            }
        }
    }

    func testAnImageChangesItsBits() {
        for gray in [false, true] {
            let image = picture(100, 70, gray: gray), small = image.with(deep: false), back = small.with(deep: true)
            XCTAssertTrue(image.with(deep: true) === image)
            XCTAssertFalse(small.deep)
            XCTAssertEqual(small.gray, gray)
            XCTAssertEqual(small.pixels, image.pixels)
            XCTAssertEqual(back.pixels, image.pixels)
            XCTAssertEqual(back.getDeep(3, 3), deepened(image.get(3, 3)))
        }
        let plain = PixelImage(width: 64, height: 64, deepFill: Deep(300, 300, 300, 65535), gray: true, deep: true)
        XCTAssertEqual(plain.with(deep: false).get(9, 9), SIMD4(1, 1, 1, 255))
        XCTAssertEqual(plain.with(deep: false).store.filled, 0)
    }

    func testWholePicturesComeInWithBothSizes() {
        let image = picture(100, 70), into = PixelImage(width: 100, height: 70, deep: true)
        var bytes = [UInt8](repeating: 0, count: 100 * 70 * 8)
        bytes.withUnsafeMutableBytes { raw in
            for y in 0..<70 { for x in 0..<100 { raw.storeBytes(of: image.getDeep(x, y), toByteOffset: (y * 100 + x) * 8, as: Deep.self) } }
        }
        into.replacePixels(bytes)
        same(into, image)
        XCTAssertNil(into.update(rows: bytes), "Nothing is different")
        bytes[(68 * 100 + 90) * 8] = 1
        XCTAssertEqual(into.update(rows: bytes).map { [$0.x0, $0.y0, $0.x1, $0.y1] }, [64, 64, 99, 69])
        XCTAssertEqual(into.getDeep(90, 68), Deep(1, 0, 0, 0), "One step of 65,535")
        XCTAssertNotNil(into.update(rows: image.pixels))
        XCTAssertEqual(into.getDeep(4, 4), deepened(image.get(4, 4)))
    }

    func testFilesKeepEveryKind() throws {
        for gray in [false, true] {
            for deep in [false, true] {
                let image = PixelImage(width: 130, height: 70, deepFill: Deep(700, 700, 700, 65000), gray: gray, deep: deep)
                for x in 0..<130 { image.setDeep(x, 66, noise(x, 2)) }
                let data = BlockCoding.encode(width: 130, height: 70, image.store)
                let back = try BlockCoding.decode(data, width: 130, height: 70)
                same(back, image, "gray \(gray), deep \(deep)")
                XCTAssertEqual(back.gray, gray)
                XCTAssertEqual(back.store.filled, 3)
                XCTAssertThrowsError(try BlockCoding.decode(data.prefix(14), width: 130, height: 70))
            }
        }
    }

    func testATileGoesBackToHowItWas() {
        for gray in [false, true] {
            let image = picture(128, 128, gray: gray), before = image.copy()
            let tile = TileBytes(image.store, 1, 0), empty = TileBytes(image.store, 3, 3)
            for k in 0..<30 { image.setDeep(33 + k, k, Deep(1, 1, 1, 1)); image.setDeep(97 + k, 97, Deep(2, 2, 2, 2)) }
            tile.paste(into: image.store, 1, 0)
            empty.paste(into: image.store, 3, 3)
            same(image, before)
            let small = PixelImage(width: 128, height: 128, gray: gray)
            tile.paste(into: small.store, 1, 0)
            XCTAssertEqual(small.get(40, 5), before.get(40, 5), "Into an image with other bits")
        }
    }

    func testAShaderReadsTheSamePixels() throws {
        let gpu = GPU.shared
        let stage = try gpu.device.makeComputePipelineState(function: XCTUnwrap(gpu.library.makeFunction(name: "block_image")))
        for gray in [false, true] {
            let image = PixelImage(width: 128, height: 70, deepFill: Deep(300, 300, 300, 40000), gray: gray, deep: true)
            for x in 0..<50 { image.setDeep(x, 3, noise(x, 3)) }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: 128, height: 70, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            let out = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
            let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer()), enc = try XCTUnwrap(commands.makeComputeCommandEncoder())
            var layout = image.layout
            enc.setComputePipelineState(stage)
            enc.setTexture(out, index: 0)
            enc.setBytes(&layout, length: MemoryLayout<BlockStore.Layout>.stride, index: 0)
            enc.setBuffer(image.store.buffer, offset: 0, index: 1)
            enc.setBuffer(image.store.buffer, offset: image.store.tableBytes, index: 2)
            enc.dispatchThreadgroups(MTLSize(width: 16, height: 9, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
            let fromBlocks = try read(out, commands), plain = try read(image.gpuTexture(), XCTUnwrap(gpu.queue.makeCommandBuffer()))
            for (x, y) in [(0, 3), (49, 3), (50, 3), (100, 69)] {
                let want = image.getDeep(x, y)
                for (got, what) in [(fromBlocks, "blocks"), (plain, "texture")] {
                    let c = got[y * 128 + x]
                    for i in 0..<4 { XCTAssertLessThanOrEqual(abs(Int(c[i]) - Int(want[i])), 1, "\(what) gray \(gray) \(x) \(y)") }
                }
            }
        }
    }

    /// A texture's 16-bit pixels. Runs the commands.
    private func read(_ texture: MTLTexture, _ commands: MTLCommandBuffer) throws -> [SIMD4<UInt16>] {
        let w = texture.width, h = texture.height
        XCTAssertEqual(texture.pixelFormat, .rgba16Unorm)
        let buffer = try XCTUnwrap(GPU.shared.device.makeBuffer(length: w * h * 8, options: .storageModeShared))
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: SIMD4<UInt16>.self, capacity: w * h), count: w * h))
    }

    // MARK: Projects

    func testProjectsKeepTheBits() throws {
        func version(_ data: Data) -> Int { (0..<4).reduce(0) { $0 | Int(data[4 + $1]) << ($1 * 8) } }
        let doc = document(), image = try layerImage(doc), colors = try layerImage(doc, .baseColor)
        for k in 0..<64 { image.setDeep(k, 9, noise(k, 9)); colors.setDeep(k, 9, noise(k, 9)) }
        XCTAssertFalse(colors.deep, "Only Height and Normal have 16 bits")
        let data = try doc.projectData(), back = try XCTUnwrap(ProjectFile.decode(data).materials.first)
        XCTAssertEqual(version(data), 10)
        XCTAssertTrue(back.deep)
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID), layer = try XCTUnwrap(back.layers.find(id))
        same(try XCTUnwrap(layer.images[.height]), image)
        same(try XCTUnwrap(layer.images[.baseColor]), colors)

        doc.setDeep(false)
        let small = try doc.projectData()
        XCTAssertEqual(version(small), 9, "Apps from before still open it")
        XCTAssertFalse(try XCTUnwrap(ProjectFile.decode(small).materials.first).deep)
    }

    func testTheAutosaveKeepsThem() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("deep-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: place) }
        let store = AutosaveStore(folder: place), doc = document(), image = try layerImage(doc)
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        for k in 0..<3 {
            image.setDeep(k * 20, 30, Deep(repeating: UInt16(1001 + k)))
            image.markDirty(k * 20, 30)
            store.save(ProjectFile.snapshot(doc))
        }
        store.finish()
        let back = try XCTUnwrap(AutosaveStore(folder: place).load()?.materials.first)
        XCTAssertTrue(back.deep)
        same(try XCTUnwrap(back.layers.find(id)?.images[.height]), image)
    }

    // MARK: Switching

    func testSwitchingAndUndo() throws {
        let doc = document(deep: false), m = doc.activeMaterialObject, id = try XCTUnwrap(m.activeLayerID)
        let image = try layerImage(doc), colors = try layerImage(doc, .baseColor)
        image.set(4, 4, SIMD4(77, 77, 77, 255))
        colors.set(4, 4, SIMD4(1, 2, 3, 255))
        doc.setDeep(true)
        XCTAssertTrue(m.deep)
        let wide = try XCTUnwrap(m.layers.find(id)?.images[.height])
        XCTAssertTrue(wide.deep)
        XCTAssertEqual(wide.get(4, 4), SIMD4(77, 77, 77, 255))
        XCTAssertTrue(m.layers.find(id)?.images[.baseColor] === colors)
        wide.setDeep(5, 5, Deep(12345, 12345, 12345, 65535))
        doc.setDeep(false)
        XCTAssertEqual(m.layers.find(id)?.images[.height]?.get(5, 5), SIMD4(48, 48, 48, 255))
        doc.performUndo()
        XCTAssertTrue(m.deep)
        XCTAssertEqual(m.layers.find(id)?.images[.height]?.getDeep(5, 5).x, 12345, "Nothing was lost")
        doc.performUndo()
        XCTAssertFalse(m.deep)
        XCTAssertTrue(m.layers.find(id)?.images[.height] === image)
        doc.performRedo()
        XCTAssertTrue(m.deep)
        XCTAssertTrue(m.layers.allPaintLayers.allSatisfy { $0.fits(deep: true) })
        doc.setDeep(true)
        doc.performUndo()
        XCTAssertFalse(m.deep, "Choosing what it is already isn't a step")
    }

    func testFillsAndNewLayersFollow() throws {
        let doc = document(), m = doc.activeMaterialObject
        var material = BrushMaterial(name: "Low")
        material.channels = [.baseColor, .height, .normal]
        material.height = 0.3
        let fill = LayerNode.fill(name: "Fill", material: material, width: m.width, height: m.height)
        XCTAssertFalse(try XCTUnwrap(fill.images[.height]).deep)
        doc.editLayers { $0.layers.append(fill) }
        let added = try XCTUnwrap(m.layers.find(fill.id))
        XCTAssertEqual(added.images[.height]?.getDeep(0, 0), Deep(19661, 19661, 19661, 65535), "Exactly 0.3, and not the closest of 256")
        XCTAssertEqual(added.images[.normal]?.deep, true)
        XCTAssertEqual(added.images[.baseColor]?.deep, false)
    }

    // MARK: Painting

    func testABrushPaintsAnExactHeight() throws {
        let doc = document(), image = try layerImage(doc)
        doc.tool = .brush
        doc.brushSize = 3
        doc.brush.height = 0.3
        stroke(doc, [SIMD2(10, 10)])
        XCTAssertEqual(image.getDeep(10, 10), Deep(19661, 19661, 19661, 65535))
        XCTAssertEqual(image.getDeep(20, 10), .zero)
        doc.performUndo()
        XCTAssertEqual(image.getDeep(10, 10), .zero)
        doc.performRedo()
        XCTAssertEqual(image.getDeep(10, 10).x, 19661)
    }

    func testAGentleGradientHasEveryStep() throws {
        func steps(_ deep: Bool) throws -> [UInt16] {
            let doc = document(deep: deep), image = try layerImage(doc)
            doc.gradient = GradientOptions(steps: 0)
            doc.tool = .gradient
            doc.brush.height = 0.5
            doc.gradientEnd.height = 0.51
            XCTAssertTrue(doc.painter.beginGradient(material: 0, at: SIMD2(0, 0)))
            doc.painter.updateGradient(from: SIMD2(0.5, 0), to: SIMD2(63.5, 0))
            doc.painter.endGradient(keep: true)
            let row = (0..<64).map { image.getDeep($0, 8).x }
            doc.performUndo()
            XCTAssertEqual(image.getDeep(30, 8), .zero)
            return row
        }
        let wide = try steps(true), small = try steps(false)
        XCTAssertEqual(Set(wide).count, 64, "Each pixel has its own height")
        XCTAssertEqual(wide, wide.sorted())
        XCTAssertLessThanOrEqual(Set(small).count, 4, "Bands")
        XCTAssertEqual(wide.first, 32768)
        XCTAssertEqual(wide.last, 33423)
    }

    func testRetouchingKeepsTheBits() throws {
        let doc = document(), image = try layerImage(doc), dot = Deep(12345, 12345, 12345, 65535)
        doc.brushSize = 1
        doc.brushShape = .square
        doc.retouchStrength = 1
        image.setDeep(18, 18, dot)
        doc.tool = .clone
        doc.setCloneSource(material: 0, texel: SIMD2(18, 18))
        stroke(doc, [SIMD2(24, 24)])
        XCTAssertEqual(image.getDeep(24, 24), dot)
        doc.tool = .smudge
        stroke(doc, [SIMD2(24, 24), SIMD2(25, 24), SIMD2(26, 24)])
        XCTAssertEqual(image.getDeep(26, 24), dot)
        doc.tool = .blur
        stroke(doc, [SIMD2(18, 18)])
        XCTAssertEqual(image.getDeep(18, 18).x, 12345)
        XCTAssertEqual(image.getDeep(18, 18).w, 7282, "A ninth of it")
        doc.performUndo()
        XCTAssertEqual(image.getDeep(18, 18), dot)
    }

    func testMovedPixelsKeepTheBits() throws {
        let doc = document(), image = try layerImage(doc), dot = Deep(12345, 12345, 12345, 65535)
        image.setDeep(0, 0, dot)
        doc.tool = .select
        doc.selectPixels(PixelArea.box(SIMD2(0, 0), SIMD2(1, 1), width: 64, height: 64), on: 0)
        let now = try XCTUnwrap(doc.selectedPixels)
        doc.beginPixelMove()
        doc.movePixels(to: now.moved(SIMD2(7, 0)))
        doc.endPixelMove()
        XCTAssertEqual(image.getDeep(7, 0), dot)
        XCTAssertEqual(image.getDeep(0, 0).w, 0)
        doc.copyPixels()
        doc.deletePixels()
        XCTAssertEqual(image.getDeep(7, 0).w, 0)
        doc.pastePixels()
        XCTAssertEqual(image.getDeep(7, 0), dot)
    }

    // MARK: Pictures

    func testMappingAndResizing() throws {
        let ramp = PixelImage.make(width: 16, height: 16, gray: true, deep: true, blank: Deep.zero) { x, _ -> Deep in
            let v = UInt16(30000 + x * 10)
            return Deep(v, v, v, 65535)
        }
        let same = TextureMapping().render([.height: ramp], width: 16, height: 16, map: nil, center: .zero, extent: 1, deep: true)
        XCTAssertEqual(same[.height]?.getDeep(7, 3).x, 30070)
        let small = TextureMapping().render([.height: ramp], width: 16, height: 16, map: nil, center: .zero, extent: 1)
        XCTAssertEqual(small[.height]?.deep, false)
        XCTAssertEqual(small[.height]?.get(7, 3), ramp.get(7, 3))
        let big = ramp.resizedSmooth(width: 64, height: 64)
        XCTAssertTrue(big.deep && big.gray)
        let row = (4..<60).map { big.getDeep($0, 30).x }
        XCTAssertEqual(row, row.sorted())
        XCTAssertGreaterThan(Set(row).count, 50)
        XCTAssertEqual(ramp.resizedNearest(width: 32, height: 32).getDeep(15, 3).x, 30070)
    }

    func test16BitPicturesGoOutAndComeIn() throws {
        let w = 40, h = 30
        let gray = (0..<w * h).map { UInt16(truncatingIfNeeded: $0 &* 977) }
        let colors = (0..<w * h * 3).map { UInt16(truncatingIfNeeded: $0 &* 1313) }
        for values in [gray, colors] {
            let each = values.count / (w * h)
            let image = Exporter.Image(name: "A.png", width: w, height: h, rgba: [UInt8](repeating: 255, count: w * h * 4), hasAlpha: false, deep: values)
            let png = try XCTUnwrap(Exporter.png(image)), back = try XCTUnwrap(PixelImage.decode(png, for: .height))
            XCTAssertEqual([back.width, back.height, back.bytes.count], [w, h, w * h * 8])
            let pixels = back.bytes.withUnsafeBytes { Array($0.bindMemory(to: SIMD4<UInt16>.self)) }
            for i in [0, 1, 39, 40, 777, 1199] {
                let c = pixels[i]
                XCTAssertEqual(c.x, values[i * each])
                XCTAssertEqual(c.z, values[i * each + each - 1])
                XCTAssertEqual(c.w, 65535)
            }
            XCTAssertEqual(try XCTUnwrap(PixelImage.decode(png, for: .baseColor)).bytes.count, w * h * 4, "Colors have 8 bits")
            let twice = try XCTUnwrap(Exporter.upscale(image, 2).deep)
            XCTAssertEqual(twice.count, values.count * 4)
            XCTAssertEqual(twice[(3 * 80 + 5) * each], values[(40 + 2) * each])
        }
        let small = Exporter.Image(name: "B.png", width: 2, height: 1, rgba: [1, 2, 3, 255, 4, 5, 6, 255], hasAlpha: false)
        let png = try XCTUnwrap(Exporter.png(small))
        XCTAssertNil(PixelImage.decodeDeep(png))
        XCTAssertEqual(try XCTUnwrap(PixelImage.decode(png, for: .height)).bytes, small.rgba)
    }

    func testExportedMaps() throws {
        var channels: [Channel: [UInt8]] = [:]
        for channel in Channel.allCases { channels[channel] = [9, 9, 9, 255, 9, 9, 9, 255] }
        let maps = MaterialMaps(width: 2, height: 1, channels: channels, normal: [128, 100, 255, 255, 128, 128, 255, 255],
                                deepHeight: [2313, 2400], deepNormal: [32768, 25700, 65000, 32768, 32768, 65535])
        func deep(_ preset: ExportPreset, _ name: String) -> [UInt16]? {
            Exporter.pack(maps, preset: preset, prefix: "M").first { $0.name.contains(name) }?.deep
        }
        XCTAssertEqual(deep(.separate, "Height"), [2313, 2400])
        XCTAssertEqual(deep(.separate, "Normal"), [32768, 39835, 65000, 32768, 32767, 65535])
        XCTAssertEqual(deep(.unreal, "Normal"), maps.deepNormal, "Green points down there")
        XCTAssertNil(deep(.separate, "Roughness"))
    }

    func testImportedNormalMaps() {
        let c = Deep(32768, 20000, 60000, 65535)
        let bytes = withUnsafeBytes(of: c) { Array($0) }
        let down = PaintDocument.sourceImage((1, 1, bytes), channel: .normal), up = PaintDocument.sourceImage((1, 1, bytes), channel: .normal, greenUp: true)
        XCTAssertEqual(down.getDeep(0, 0), Deep(32896, 20128, 60000, 65535))
        XCTAssertEqual(up.getDeep(0, 0), Deep(32896, 45664, 60000, 65535))
        XCTAssertEqual(PaintDocument.sourceImage((1, 1, bytes), channel: .height).getDeep(0, 0).x,
                       UInt16.near(0.2126 * 32768 + 0.7152 * 20000 + 0.0722 * 60000))
    }

    // MARK: Nodes, baking and finished maps

    func testNodesGiveHeightIn16Bits() throws {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var graph = NodeGraph.empty()
        let id = graph.add(.gradient, at: .zero), output = try XCTUnwrap(graph.outputNode?.id)
        for socket in ["Height", "Roughness"] {
            try graph.connect(NodeLink(from: id, fromSocket: "Value", to: output, toSocket: socket))
        }
        let size = 512, evaluator = NodeEvaluator(width: size, height: 8, deep: true)
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: NodeInputs(), dirty: [], commands: commands))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let done = expectation(description: "bytes")
        var out: [Channel: [UInt8]] = [:]
        evaluator.outputBytes { channels, _ in
            out = channels
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(out[.roughness]?.count, size * 8 * 4)
        let height = try XCTUnwrap(out[.height])
        XCTAssertEqual(height.count, size * 8 * 8)
        let image = PixelImage(width: size, height: 8, gray: true, deep: true)
        image.replacePixels(height)
        XCTAssertGreaterThan(Set((0..<size).map { image.getDeep($0, 2).x }).count, 400, "More than 256 steps")
        XCTAssertEqual(image.getDeep(2, 2).w, 65535)
    }

    func testNodeLayersTakeWhatTheyAreGiven() throws {
        let doc = document(), m = doc.activeMaterialObject
        let made = LayerNode.nodeLayer(name: "Nodes", graph: NodeGraph.empty(), width: 64, height: 64), id = made.id
        m.layers.append(made)
        var bytes = [UInt8](repeating: 255, count: 64 * 64 * 8)
        bytes[0] = 7
        doc.nodes.apply([.height: bytes, .roughness: [UInt8](repeating: 50, count: 64 * 64 * 4)], layer: id, material: m, doc: doc)
        let layer = try XCTUnwrap(m.layers.find(id))
        XCTAssertEqual(layer.images[.height]?.getDeep(0, 0).x, 65287)
        XCTAssertEqual(layer.images[.roughness]?.deep, false)
    }

    func testBakedMapsHave16Bits() throws {
        var low = MeshData.sampleCube()
        low.ensureScene("Cube")
        low.computeTangents()
        // A dense model that leans a little, so its height is another one at each pixel. Its normals lean too.
        var dense = low
        for i in dense.vertices.indices {
            dense.vertices[i].position.z += 0.05 * dense.vertices[i].position.x
            dense.vertices[i].normal = simd_normalize(dense.vertices[i].normal + SIMD3<Float>(0.0613, 0.0371, 0.0227))
        }
        var settings = BakeSettings()
        settings.source = .file("Dense")
        settings.reach = 20
        settings.maps = [.normal, .height, .ao]
        settings.rays = 4
        settings.detail = 1
        var job = MapBaker.Job(mesh: low, material: 0, width: 32, height: 32, settings: settings)
        job.dense = dense
        job.denseObjects = Set(dense.objects.indices)
        let small = try XCTUnwrap(MapBaker(job).run())
        job.deep = true
        let wide = try XCTUnwrap(MapBaker(job).run())
        XCTAssertEqual(wide.covered, small.covered)
        XCTAssertEqual(wide.maps[.ao]?.count, 32 * 32 * 4)
        for map in [BakedMap.normal, .height] {
            let a = try XCTUnwrap(small.maps[map]), b = try XCTUnwrap(wide.maps[map])
            XCTAssertEqual(a.count, 32 * 32 * 4)
            XCTAssertEqual(b.count, 32 * 32 * 8)
            let first = PixelImage(width: 32, height: 32), second = PixelImage(width: 32, height: 32, deep: true)
            first.replacePixels(a)
            second.replacePixels(b)
            var off = 0, finer = 0
            for y in 0..<32 {
                for x in 0..<32 {
                    let p = first.get(x, y), q = second.get(x, y)
                    for i in 0..<4 { off = max(off, abs(Int(p[i]) - Int(q[i]))) }
                    if second.getDeep(x, y) != deepened(q) { finer += 1 }
                }
            }
            XCTAssertLessThanOrEqual(off, 1, "\(map)")
            XCTAssertGreaterThan(finer, 20, "\(map) has steps between those of 8 bits")
        }
    }

    func testFinishedMapsHave16Bits() throws {
        let gpu = GPU.shared, size = 64
        // Six pixels for one step of 8 bits, so those would show a stair.
        let slope = PixelImage.make(width: size, height: size, gray: true, deep: true, blank: Deep.zero) { x, _ -> Deep in
            let v = UInt16(20000 + x * 40)
            return Deep(v, v, v, 65535)
        }
        let finished = FinishedMaps(), commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        finished.encode([.height: slope.gpuTexture()], changed: [.height], surface: nil, width: size, height: size,
                        heightFill: 0.5, strength: 10, deep: true, commands)
        XCTAssertEqual(finished[.height]?.pixelFormat, .rg16Unorm)
        let shown = try read(XCTUnwrap(finished.normal), commands)
        // Eight neighbors: twice the rise, at the strength of 10.
        let n = simd_normalize(SIMD3<Float>(-Float(40 * 2) / 65535 * 10, 0, 1))
        let want = (n * 0.5 + 0.5) * 65535, got = shown[20 * size + 20]
        XCTAssertEqual(Float(got.x), want.x, accuracy: 12)
        XCTAssertEqual(Float(got.y), want.y, accuracy: 12)
        XCTAssertLessThan(got.x, 32600, "8 bits would call it almost flat")
        let again = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let other = FinishedMaps()
        other.encode([.height: slope.gpuTexture()], changed: [.height], surface: nil, width: size, height: size, heightFill: 0.5, strength: 10, again)
        again.commit()
        XCTAssertEqual(other.normal?.pixelFormat, .rgba8Unorm)
        XCTAssertEqual(other[.height]?.pixelFormat, .rg16Float)
    }
}
