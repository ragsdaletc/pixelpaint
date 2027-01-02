import simd
import XCTest
@testable import PixelPaint

/// Strokes have to come out to the last bit as they did in build 124, before the painting code was made faster.
/// A line without a recorded value only prints what it got.
final class StrokeRecordTests: XCTestCase {
    private static let recorded: [String: String] = [:]

    private let front = CameraBasis(eye: [0, 0, 4], right: [1, 0, 0], up: [0, 1, 0], forward: [0, 0, -1])
    /// Looks at the cube's corner, so three faces show.
    private var slanted: CameraBasis {
        let eye = SIMD3<Float>(2, 1.5, 2.5), forward = -simd_normalize(eye)
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
        return CameraBasis(eye: eye, right: right, up: simd_cross(right, forward), forward: forward)
    }

    private func document(smooth: Bool, mesh: MeshData = .sampleCube(), size: Int = 64) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: mesh, name: "Cube", width: size, height: size)
        doc.autosaveWork?.cancel()
        let m = doc.activeMaterialObject
        m.smooth = smooth
        doc.brush = BrushMaterial(name: "Record")
        doc.brush.color = SIMD4(200, 90, 20, 255)
        doc.brush.roughness = 0.3
        doc.brush.height = 0.8
        doc.brush.channels = [.baseColor, .roughness, .height]
        doc.pressureMode = .off
        doc.tool = .brush
        doc.brushShape = .round
        doc.brushSize = 9
        doc.dither = .off
        doc.dynamics = BrushDynamics()
        doc.mirrorX = false
        doc.mirrorY = false
        doc.mirrorZ = false
        doc.radialAxis = nil
        doc.restrictToPalette = false
        doc.stencilUse = .colors
        // Something to paint over, with holes and half covered places.
        guard let id = m.activeLayerID else { return doc }
        for ch in [Channel.baseColor, .roughness, .height] {
            guard let image = m.ensureImage(layerID: id, channel: ch) else { continue }
            for y in 0..<size {
                for x in 0..<size where (x / 5 + y / 7) % 3 != 0 {
                    let v = UInt8((x * 3 + y * 2) % 256), a = UInt8((x + y) % 2 == 0 ? 255 : 120)
                    image.set(x, y, ch == .baseColor ? SIMD4(v, 255 - v, UInt8(y), a) : SIMD4(v, v, v, a))
                }
            }
            image.markDirtyRect(0, 0, size - 1, size - 1)
        }
        return doc
    }

    private var stacked: MeshData {
        var mesh = MeshData.sampleCube()
        for k in 4..<8 { mesh.vertices[k].uv = mesh.vertices[k - 4].uv }
        return mesh
    }

    private func hash(_ bytes: [UInt8], _ seed: UInt64 = 0xcbf29ce484222325) -> UInt64 {
        bytes.withUnsafeBufferPointer { b in
            var h = seed
            for v in b { h = (h ^ UInt64(v)) &* 0x100000001b3 }
            return h
        }
    }

    private func hash(_ doc: PaintDocument) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for m in doc.materials {
            for layer in m.layers {
                for ch in Channel.allCases { if let image = layer.images[ch] { h = hash(image.pixels, h) } }
                if let mask = layer.mask { h = hash(mask.pixels, h) }
                if let drawn = layer.procedural?.corrections { h = hash(drawn.pixels, h) }
            }
        }
        return String(h, radix: 16)
    }

    private func hash(_ numbers: [Float]) -> String {
        let h: UInt64 = numbers.withUnsafeBytes { hash(Array($0)) }
        return String(h, radix: 16)
    }

    private func check(_ name: String, _ value: String) {
        print("RECORD \"\(name)\": \"\(value)\",")
        if let known = Self.recorded[name] { XCTAssertEqual(value, known, name) }
    }

    /// Makes a stroke, notes the result, and checks that undo and redo go there and back.
    private func record(_ name: String, _ doc: PaintDocument, _ stroke: (PaintDocument) -> Void) {
        let before = hash(doc)
        stroke(doc)
        let after = hash(doc)
        check(name, after)
        XCTAssertNotEqual(before, after, "\(name) painted nothing")
        doc.performUndo()
        XCTAssertEqual(hash(doc), before, "\(name): undo")
        doc.performRedo()
        XCTAssertEqual(hash(doc), after, "\(name): redo")
    }

    /// Moves across the texture the way the texture view does.
    private func line(_ doc: PaintDocument, _ path: [SIMD2<Float>] = [[14.3, 20.6], [40.2, 30.1], [33.7, 44.4], [20.5, 25.5]],
                      pressures: [Float] = [0.3, 0.9, 0.5, 1]) {
        let painter = doc.painter
        painter.beginStroke()
        for k in 1..<path.count {
            let steps = 40
            for s in 0...steps {
                let f = Float(s) / Float(steps)
                let p = path[k - 1] + (path[k] - path[k - 1]) * f
                let pressure = pressures[k - 1] + (pressures[k] - pressures[k - 1]) * f
                if painter.spaced(SIMD3(p.x, p.y, 0), pressure: pressure, unit: 1) {
                    painter.stampUV(material: 0, at: p, pressure: pressure)
                } else { painter.passOver(p) }
            }
        }
        if painter.takeOwedStamp() { painter.stampUV(material: 0, at: path[path.count - 1], pressure: 1) }
        painter.endStroke()
    }

    /// Moves across the front of the model.
    private func drag(_ doc: PaintDocument, camera: CameraBasis, step: Float = 0.06, pressure: Float = 1) {
        let painter = doc.painter
        painter.beginStroke()
        var x: Float = -0.3
        while x <= 0.45 {
            let p = SIMD3<Float>(x, 0.1 + x * 0.3, 0.5)
            let uv = SIMD2((p.x + 0.5) / 4 + 0.25, (0.5 - p.y) / 4 + 0.25)
            painter.stampWorld(hit: PickHit(objectIndex: 0, material: 0, uv: uv, position: p), pressure: pressure, camera: camera)
            x += step
        }
        painter.endStroke()
    }

    private var tip: BrushTip {
        var rgba = [UInt8]()
        for y in 0..<32 { for x in 0..<32 { rgba += [0, 0, 0, UInt8(min(255, x * 4 + y * 4))] } }
        return BrushTip(rgba: rgba, width: 32, height: 32)
    }

    private var ramp: [SIMD4<UInt8>] {
        var out: [SIMD4<UInt8>] = []
        for k in 0..<8 {
            let v = UInt8(k * 10)
            out.append(SIMD4<UInt8>(v * 3, v * 2, v, 255))
        }
        return out
    }

    private func choose(_ colors: [SIMD4<UInt8>], in doc: PaintDocument) {
        let palette = Palette(name: "Test", colors: colors.map { RGB8($0) })
        doc.userPalettes = [palette]
        doc.activePaletteID = palette.id
    }

    private var corner: PixelArea? {
        var on = [Bool](repeating: false, count: 64 * 64)
        for y in 19..<64 { for x in 0..<30 { on[y * 64 + x] = true } }
        return PixelArea(width: 64, height: 64, on)
    }

    func testStrokesOnTheTexture() {
        for smooth in [false, true] {
            let style = smooth ? "smooth" : "pixel"
            func run(_ name: String, size: Int = 64, _ change: (PaintDocument) -> Void) {
                let doc = document(smooth: smooth, size: size)
                change(doc)
                record("\(style), \(name)", doc) { line($0) }
            }
            run("round") { _ in }
            run("size from pressure") { $0.pressureMode = .size }
            run("one texel") { $0.brushSize = 1 }
            run("opacity from pressure") { $0.pressureMode = .opacity }
            run("flow") { $0.dynamics.rate = 30 }
            run("square") { $0.brushShape = .square }
            run("turned square") {
                $0.brushShape = .square
                $0.painter.brushRotation = 0.5
            }
            run("tip") { $0.dynamics.tip = self.tip }
            run("soft edge") { $0.dynamics.edge = 20 }
            run("spacing") { $0.dynamics.spacing = 150 }
            run("dither") { $0.dither = .quarter }
            run("dither by pressure") {
                $0.pressureMode = .opacity
                $0.dither = .pressure
            }
            run("erase") { $0.tool = .eraser }
            run("erase lightly") {
                $0.tool = .eraser
                $0.pressureMode = .opacity
            }
            run("locked transparency") {
                $0.activeMaterialObject.layers[0].lockAlpha = true
                $0.pressureMode = .opacity
            }
            run("palette") {
                self.choose([SIMD4(255, 0, 0, 255), SIMD4(20, 40, 200, 255)], in: $0)
                $0.restrictToPalette = true
                $0.pressureMode = .opacity
            }
            run("shade") {
                self.choose(self.ramp, in: $0)
                $0.tool = .shade
            }
            run("smudge") { $0.tool = .smudge }
            run("blur") { $0.tool = .blur }
            run("clone") {
                $0.tool = .clone
                $0.cloneSource = CloneSource(material: 0, texel: SIMD2(40, 12))
            }
            run("mirrored") { $0.mirrorX = true }
            run("mirrored lightly") {
                $0.mirrorX = true
                $0.mirrorY = true
                $0.pressureMode = .opacity
            }
            run("mirrored tip") {
                $0.mirrorX = true
                $0.dynamics.tip = self.tip
            }
            run("selection") {
                $0.selectionSoftness = smooth ? 4 : 0
                if let area = self.corner { $0.selectPixels(area, on: 0) }
            }
            run("larger than the texture") { $0.brushSize = 200 }
            run("mask") {
                let m = $0.activeMaterialObject
                m.layers[0].mask = PixelImage(width: 64, height: 64, fill: SIMD4(0, 0, 0, 255))
                m.editingMask = true
                $0.pressureMode = .opacity
            }
            run("erase a mask") {
                let m = $0.activeMaterialObject
                m.layers[0].mask = PixelImage(width: 64, height: 64, fill: SIMD4(0, 0, 0, 255))
                m.editingMask = true
                $0.tool = .eraser
            }
        }
    }

    func testStrokesOnTheModel() {
        for smooth in [false, true] {
            let style = smooth ? "smooth" : "pixel"
            func run(_ name: String, mesh: MeshData = .sampleCube(), camera: CameraBasis? = nil, pressure: Float = 1,
                     _ change: (PaintDocument) -> Void) {
                let doc = document(smooth: smooth, mesh: mesh)
                change(doc)
                record("\(style) model, \(name)", doc) { drag($0, camera: camera ?? front, pressure: pressure) }
            }
            run("round") { _ in }
            run("round, slanted", camera: slanted) { $0.brushSize = 14 }
            run("square, slanted", camera: slanted) {
                $0.brushSize = 12
                $0.brushShape = .square
            }
            run("one texel") { $0.brushSize = 1 }
            run("opacity", pressure: 0.5) { $0.pressureMode = .opacity }
            run("tip", camera: slanted) { $0.dynamics.tip = self.tip }
            run("stacked faces", mesh: stacked, camera: slanted) {
                $0.brushSize = 14
                $0.pressureMode = .opacity
            }
            run("mirrored", camera: slanted) {
                $0.mirrorX = true
                $0.mirrorZ = true
            }
            run("smudge") { $0.tool = .smudge }
            run("blur") { $0.tool = .blur }
            run("erase", pressure: 0.6) {
                $0.tool = .eraser
                $0.pressureMode = .opacity
            }
            run("sphere", mesh: PrimitiveShape.sphere.mesh(size: 1, segments: 16)) { $0.brushSize = 12 }
            run("clone") {
                $0.tool = .clone
                let p = SIMD3<Float>(0.1, -0.2, 0.5)
                $0.cloneSource = CloneSource(material: 0, texel: SIMD2(25, 27), position: p)
            }
            for use in StencilUse.allCases {
                let doc = document(smooth: smooth)
                doc.stencilUse = use
                if use == .normals { doc.brush.channels.insert(.normal) }
                record("\(style) model, stencil \(use)", doc) { doc in
                    let painter = doc.painter
                    painter.beginStroke()
                    painter.stencilProject = { p, _ in
                        p.x > 0.3 ? nil : SIMD4(UInt8(min(255, max(0, (p.x + 0.5) * 255))), 90, 200, p.y > 0 ? 255 : 130)
                    }
                    if use == .normals { painter.stencilWays = (SIMD3(1, 0, 0), SIMD3(0, -1, 0)) }
                    for x in [Float(-0.2), 0, 0.2] {
                        let uv = SIMD2((x + 0.5) / 4 + 0.25, Float(0.375))
                        painter.stampWorld(hit: PickHit(objectIndex: 0, material: 0, uv: uv, position: SIMD3(x, 0, 0.5)),
                                           pressure: 1, camera: front)
                    }
                    painter.endStroke()
                }
            }
        }
    }

    func testShapesAndFills() {
        for smooth in [false, true] {
            let style = smooth ? "smooth" : "pixel"
            for kind in [ShapeKind.line, .rect, .ellipse, .triangle] {
                for filled in [false, true] {
                    let doc = document(smooth: smooth)
                    doc.brushSize = 4
                    record("\(style), \(kind.rawValue)\(filled ? " filled" : "")", doc) { doc in
                        doc.painter.beginShape()
                        doc.painter.updateShape(material: 0, kind: kind, from: SIMD2(10, 12), to: SIMD2(50, 20), filled: filled)
                        doc.painter.updateShape(material: 0, kind: kind, from: SIMD2(10, 12), to: SIMD2(37, 49), filled: filled)
                        doc.painter.endStroke()
                    }
                }
            }
            let doc = document(smooth: smooth)
            doc.fillTolerance = 30
            doc.fillSoftness = smooth ? 2 : 0
            record("\(style), fill", doc) { doc in
                doc.painter.beginStroke()
                _ = doc.painter.fill(material: 0, x: 20, y: 20)
                doc.painter.endStroke()
            }
            record("\(style), fill an island", doc) { doc in
                doc.painter.beginStroke()
                _ = doc.painter.fillIsland(material: 0, x: 20, y: 20)
                doc.painter.endStroke()
            }
            record("\(style), gradient", doc) { doc in
                _ = doc.painter.beginGradient(material: 0, at: SIMD2(20, 20))
                doc.painter.updateGradient(from: SIMD2(3, 5), to: SIMD2(60, 40))
                doc.painter.updateGradient(from: SIMD2(3, 5), to: SIMD2(50, 50))
                doc.painter.endGradient(keep: true)
            }
            doc.brushSize = 3
            record("\(style), outline", doc) { doc in
                doc.painter.beginStroke()
                _ = doc.painter.outlineActiveLayer(material: 0)
                doc.painter.endStroke()
            }
        }
    }

    /// Where every texel is, and what's baked from that.
    func testPixelMaps() {
        let meshes = [("cube", MeshData.sampleCube()), ("stacked", stacked), ("sphere", PrimitiveShape.sphere.mesh(size: 1, segments: 12))]
        for (name, mesh) in meshes {
            let doc = document(smooth: false, mesh: mesh, size: 32)
            let map = doc.positionMap(for: 0)
            var numbers: [Float] = [map.texelWorldSize]
            for i in 0..<32 * 32 {
                let on = map.covered[i]
                numbers += [on ? 1 : 0, map.drawn[i] ? 1 : 0, Float(map.islands[i]), Float(map.owners[i])]
                if on {
                    let p = map.positions[i], n = map.normals[i]
                    numbers += [p.x, p.y, p.z, n.x, n.y, n.z]
                }
            }
            for s in map.shared { numbers += [s.position.x, s.position.y, s.position.z, Float(s.texel), Float(s.owner)] }
            check("map, \(name)", hash(numbers))
            let data = ModelMapData.build(mesh: doc.paintMesh, positionMap: map)
            var baked: [Float] = data.curvature
            baked += data.ao
            baked += data.island
            check("bakes, \(name)", hash(baked.map { ($0 * 10000).rounded() / 10000 }))
        }
    }
}
