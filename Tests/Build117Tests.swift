import SwiftUI
import XCTest
import simd
@testable import PixelPaint

final class Build117Tests: XCTestCase {
    // MARK: Hierarchy

    @MainActor func testARowSaysWhyItCantBeMoved() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .object
        var item = doc.mesh.objects[0]
        XCTAssertNil(ObjectList<EmptyView>.refusal(edit, item))
        item.selectionLocked = true
        XCTAssertNotNil(ObjectList<EmptyView>.refusal(edit, item))
        item.selectionLocked = nil
        edit.mode = .face
        XCTAssertEqual(ObjectList<EmptyView>.refusal(edit, item), "Switch to Object mode to move objects in the list.")
        edit.selection = [0]
        edit.beginSurface(.inset)
        XCTAssertTrue(edit.busy)
        XCTAssertEqual(ObjectList<EmptyView>.refusal(edit, item), "Finish or cancel the current change before moving objects in the list.")
    }

    func testObjectsAreEasierToDropInsideThanLayers() {
        let rows = (0..<3).map { LayerDropRow(id: UUID(), isGroup: true, minY: CGFloat($0) * 46, height: 46, depth: 0) }
        let y: CGFloat = 46 + 12
        XCTAssertNil(LayerDrop.hoveredGroup(rows: rows, y: y, dragged: rows[0].id))
        XCTAssertEqual(LayerDrop.hoveredGroup(rows: rows, y: y, dragged: rows[0].id, into: .objects), rows[1].id)
        XCTAssertEqual(LayerDrop.resolve(rows: rows, y: y, dragged: rows[0].id, hoverOnGroup: 0.25)?.pos, .above)
        let inside = LayerDrop.resolve(rows: rows, y: y, dragged: rows[0].id, hoverOnGroup: 0.25, into: .objects)
        XCTAssertEqual(inside?.target, rows[1].id)
        XCTAssertEqual(inside?.pos, .inside)
        // Between two rows there's still room to drop beside them.
        XCTAssertEqual(LayerDrop.resolve(rows: rows, y: 46 + 5, dragged: rows[2].id, hoverOnGroup: 5, into: .objects)?.pos, .above)
    }

    func testUnitAndCollapsedFoldersAreSavedWithTheProject() throws {
        let doc = PaintDocument()
        let id = doc.mesh.objects[0].id
        doc.chooseUnit(.inches)
        doc.toggleCollapsed(id)
        doc.toggleCollapsed(UUID())
        let snap = ProjectFile.snapshot(doc)
        XCTAssertEqual(snap.manifest.collapsed, [id], "Only objects that exist")
        let back = try ProjectFile.decode(ProjectFile.encode(snap))
        XCTAssertEqual(back.settings.unit, "in")
        XCTAssertEqual(back.collapsed, [id])
        doc.toggleCollapsed(id)
        XCTAssertFalse(doc.collapsedObjects.contains(id))
        // Another model starts over, and a project from before opens in meters.
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        XCTAssertEqual(doc.unit, .m)
        XCTAssertTrue(doc.collapsedObjects.isEmpty)
        var old = snap
        old.manifest.settings.unit = nil
        old.manifest.collapsed = nil
        let before = try ProjectFile.decode(ProjectFile.encode(old))
        XCTAssertNil(before.settings.unit)
        XCTAssertTrue(before.collapsed.isEmpty)
    }

    // MARK: Units

    func testUnitsConvertBothWays() {
        XCTAssertEqual(SceneUnit.cm.shown(1.5), 150)
        XCTAssertEqual(SceneUnit.mm.shown(0.25), 250)
        XCTAssertEqual(SceneUnit.inches.shown(0.0254), 1, accuracy: 1e-5)
        XCTAssertEqual(SceneUnit.ft.shown(3.048), 10, accuracy: 1e-4)
        XCTAssertEqual(SceneUnit.inches.shown(SceneUnit.inches.meters(10)), 10, "Typed numbers come back as typed")
        for unit in SceneUnit.allCases {
            XCTAssertEqual(unit.meters(unit.shown(12.34)), 12.34, accuracy: 1e-3)
            XCTAssertEqual(unit.steps.count, 4)
        }
        var meters: Float = 2
        let binding = Binding(get: { meters }, set: { meters = $0 }).shown(in: .cm)
        XCTAssertEqual(binding.wrappedValue, 200)
        binding.wrappedValue = 50
        XCTAssertEqual(meters, 0.5, accuracy: 1e-6)
    }

    /// A drag changes the size by the same amount, whatever it's shown in.
    func testDragsAreEquallyFastInEveryUnit() {
        let ranges: [ClosedRange<Float>?] = [nil, -1000...1000, 0...1, 0.001...10000]
        for range in ranges {
            let meters = NumberField.scrubbed(2, travel: 10, range: range, integer: false)
            for unit in SceneUnit.allCases {
                let shown = NumberField.scrubbed(unit.shown(2), travel: 10, range: range.map(unit.range), integer: false,
                                                 least: 0.01 * unit.perMeter)
                XCTAssertEqual(unit.meters(shown), meters, accuracy: 1e-3, "\(unit) \(String(describing: range))")
            }
        }
    }

    @MainActor func testTheMovePanelFollowsTheSceneUnit() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.selection = [0]
        edit.beginSurface(.extrude)
        edit.update(0.5)
        XCTAssertEqual(edit.shownValue, 0.5, accuracy: 1e-6)
        doc.unit = .cm
        XCTAssertEqual(edit.shownValue, 50, accuracy: 1e-4)
        XCTAssertEqual(edit.factor, 100)
        XCTAssertEqual(edit.value, 0.5, accuracy: 1e-6)
    }

    // MARK: Reference picture

    private func picture() throws -> Data {
        try XCTUnwrap(ProjectPicture.image([255, 0, 0, 255, 0, 0, 255, 255], width: 2, height: 1)?.pngData())
    }

    func testReferencePicturePansAndZoomsInItsWindow() {
        typealias Look = ReferencePicture.Look
        let window = CGSize(width: 300, height: 200)
        XCTAssertEqual(Look().rect(in: window), CGRect(x: 0, y: 0, width: 300, height: 200))
        // The point between the fingers stays under them.
        let p = CGPoint(x: 60, y: 50)
        let near = Look().moved(by: .zero, scale: 2, around: p, in: window)
        XCTAssertEqual(near.zoom, 2)
        let rect = near.rect(in: window)
        XCTAssertEqual((p.x - rect.minX) / rect.width, 0.2, accuracy: 1e-6)
        XCTAssertEqual((p.y - rect.minY) / rect.height, 0.25, accuracy: 1e-6)
        let moved = near.moved(by: CGSize(width: 30, height: -10), scale: 1, around: p, in: window)
        XCTAssertEqual(moved.rect(in: window).minX, rect.minX + 30, accuracy: 1e-6)
        XCTAssertEqual(moved.rect(in: window).minY, rect.minY - 10, accuracy: 1e-6)
        // A corner can be in the middle, but the picture never leaves the window.
        let corner = Look().moved(by: CGSize(width: 9000, height: 9000), scale: 1, around: p, in: window)
        XCTAssertEqual(corner.rect(in: window).origin, CGPoint(x: 150, y: 100))
        let far = Look().moved(by: .zero, scale: 0.01, around: p, in: window)
        XCTAssertEqual(far.zoom, 0.6)
        XCTAssertEqual(Look(zoom: .nan, x: 7, y: -1).kept, Look(zoom: 1, x: 1, y: 0))
    }

    func testReferencePictureIsNotStretchedBehindTheModel() {
        let view = CGSize(width: 1000, height: 600)
        let whole = ReferencePicture.Look().backdrop(in: view, ratio: 1)
        XCTAssertEqual(whole, CGRect(x: 200, y: 0, width: 600, height: 600))
        let wide = ReferencePicture.Look().backdrop(in: view, ratio: 0.5)
        XCTAssertEqual(wide, CGRect(x: 0, y: 50, width: 1000, height: 500))
        let look = ReferencePicture.Look(zoom: 2, x: 0.25, y: 0.75)
        let part = look.backdrop(in: view, ratio: 0.5)
        XCTAssertEqual(part.height / part.width, 0.5, accuracy: 1e-6)
        XCTAssertEqual(part.minX + 0.25 * part.width, 500, accuracy: 1e-6)
        XCTAssertEqual(part.minY + 0.75 * part.height, 300, accuracy: 1e-6)
    }

    func testReferenceBehindTheModelIsSaved() throws {
        let doc = PaintDocument()
        doc.setReference(try picture())
        XCTAssertFalse(doc.referenceBehind)
        let window = ReferencePicture.Place(x: 0.3, y: 0.4, width: 250, opacity: 0.4)
        doc.reference?.place = window
        doc.reference?.place.look = ReferencePicture.Look(zoom: 3, x: 0.1, y: 0.9)
        let place = doc.reference?.place
        doc.putReferenceBehind(true)
        XCTAssertTrue(doc.referenceBehind)
        let back = try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(doc)))
        XCTAssertEqual(back.reference?.place, doc.reference?.place)
        XCTAssertEqual(back.reference?.place.behind, true)
        doc.putReferenceBehind(false)
        XCTAssertEqual(doc.reference?.place, place, "The window comes back as it was")
        // Projects from before have neither.
        let old = Data(#"{"x":0.5,"y":0.5,"width":300,"opacity":1,"pinned":false}"#.utf8)
        let opened = try JSONDecoder().decode(ReferencePicture.Place.self, from: old)
        XCTAssertNil(opened.look)
        XCTAssertNil(opened.behind)
        // Another picture starts out whole.
        doc.setReference(try picture())
        XCTAssertNil(doc.reference?.place.look)
        XCTAssertEqual(doc.reference?.place.width, 250)
    }

    // MARK: Transform handles

    private let size = SIMD2<Float>(64, 32)

    private func close(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ accuracy: Float = 1e-3, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, line: line)
    }

    func testTransformHandlesMoveTurnAndScale() {
        let id = UUID()
        let plain = TransformFrame(node: id, size: size)
        close(plain.corners[0], SIMD2(0, 0))
        close(plain.corners[2], SIMD2(1, 1))
        // By whole pixels.
        let moved = plain.dragged(.move, from: SIMD2(0.5, 0.5), to: SIMD2(0.5 + 10.3 / 64, 0.5 - 4.4 / 32))
        XCTAssertEqual(moved.offset, SIMD2(10, -4))
        XCTAssertEqual(moved.rotation, 0)

        let start = TransformFrame(node: id, size: size, offset: SIMD2(8, 2), rotation: 30, scale: SIMD2(0.5, 2))
        let along = start.dragged(.move, from: start.center, to: start.center + SIMD2(4, 6) / size)
        close((along.center - start.center) * size, SIMD2(4, 6), 0.01)
        XCTAssertEqual(along.rotation, 30)
        // A quarter turn clockwise, around the picture's own middle.
        let c = start.center
        let turned = start.dragged(.rotate, from: c + SIMD2(0, -10) / size, to: c + SIMD2(10, 0) / size)
        XCTAssertEqual(turned.rotation, 120, accuracy: 0.11)
        close(turned.center, c)
        let back = start.dragged(.rotate, from: c + SIMD2(10, 0) / size, to: c + SIMD2(0, -10) / size)
        XCTAssertEqual(back.rotation, 300, accuracy: 0.11, "Never below 0")
        // The corner follows the Pencil, the middle stays.
        let to = start.point(SIMD2(1, 0.75))
        let scaled = start.dragged(.corner(2), from: start.corners[2], to: to)
        close(scaled.scale, SIMD2(1, 3), 0.01)
        close(scaled.center, c)
        close(scaled.corners[2], to, 0.01)
        let tiny = start.dragged(.corner(2), from: start.corners[2], to: c)
        XCTAssertEqual(tiny.scale, SIMD2(0.01, 0.01))
    }

    func testTransformHandlesChangeTheNodeInOneStep() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var graph = NodeGraph.empty()
        let id = graph.add(.transform, at: .zero), color = graph.add(.color, at: .zero)
        doc.setNodeGraph(graph, layer: layer, changed: [id], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        XCTAssertNil(model.transformFrame)
        model.selection = color
        XCTAssertNil(model.transformFrame)
        model.selection = id
        let frame = try XCTUnwrap(model.transformFrame)
        let m = doc.activeMaterialObject
        XCTAssertEqual(frame.size, SIMD2(Float(m.width), Float(m.height)))
        for step in 1...5 {
            let to = SIMD2<Float>(0.5, 0.5) + SIMD2(Float(step), 0) / frame.size
            model.moveTransform(to: frame.dragged(.move, from: SIMD2(0.5, 0.5), to: to))
        }
        XCTAssertEqual(model.transformFrame?.offset, SIMD2(5, 0))
        XCTAssertFalse(model.history.canUndo)
        model.endTransform()
        XCTAssertTrue(model.history.canUndo)
        model.undo()
        XCTAssertEqual(model.graph.node(id)?.value("offset"), .vector(.zero))
        XCTAssertFalse(model.history.canUndo)
        model.redo()
        XCTAssertEqual(model.graph.node(id)?.value("offset"), .vector(SIMD3(5, 0, 0)))
    }

    // MARK: Transform on the graphics chip

    private func run(_ graph: NodeGraph, images: [UUID: MTLTexture] = [:], width: Int, height: Int) throws -> [UInt8] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let evaluator = NodeEvaluator(width: width, height: height)
        let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(evaluator.evaluate(graph: graph, inputs: NodeInputs(images: images), dirty: [], commands: commands))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)
        let done = expectation(description: "bytes")
        var result: [Channel: [UInt8]] = [:]
        evaluator.outputBytes { channels, _ in
            result = channels
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return try XCTUnwrap(result[.baseColor])
    }

    private func give(_ graph: inout NodeGraph, _ id: UUID, _ params: [String: NodeValue]) {
        guard let i = graph.nodes.firstIndex(where: { $0.id == id }) else { return }
        for (name, value) in params { graph.nodes[i].params[name] = value }
    }

    /// The outline sits where the node puts the picture.
    func testTransformFrameSitsOnThePicture() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let frame = TransformFrame(node: UUID(), size: SIMD2(64, 64), offset: SIMD2(6, -4), rotation: 30, scale: SIMD2(0.5, 0.4))
        var g = NodeGraph.empty()
        let color = g.add(.color, at: .zero), t = g.add(.transform, at: .zero)
        give(&g, color, ["color": .color(SIMD4(1, 1, 1, 1))])
        // Not tiled, the edge pixels would go on forever. Cropping them leaves only the picture.
        give(&g, t, ["offset": .vector(SIMD3(6, -4, 0)), "rotation": .float(30), "scaleX": .float(0.5), "scaleY": .float(0.4),
                    "tile": .bool(false), "cropLeft": .float(0.01), "cropRight": .float(0.01), "cropTop": .float(0.01), "cropBottom": .float(0.01)])
        let output = try XCTUnwrap(g.outputNode?.id)
        try g.connect(NodeLink(from: color, fromSocket: "Color", to: t, toSocket: "Color"))
        try g.connect(NodeLink(from: t, fromSocket: "Color", to: output, toSocket: "Color"))
        let bytes = try run(g, width: 64, height: 64)
        func red(_ p: SIMD2<Float>) -> UInt8 { bytes[(Int(p.y * 64) * 64 + Int(p.x * 64)) * 4] }
        XCTAssertEqual(red(frame.center), 255)
        for corner in [SIMD2<Float>(-0.5, -0.5), SIMD2(0.5, -0.5), SIMD2(0.5, 0.5), SIMD2(-0.5, 0.5)] {
            XCTAssertEqual(red(frame.point(corner * 0.8)), 255)
            XCTAssertEqual(red(frame.point(corner * 1.2)), 0)
        }
    }

    func testTransformReadsCoords() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let gpu = try XCTUnwrap(NodeGPU.shared)
        var pixels = [UInt8]()
        for y in 0..<4 { for x in 0..<4 { pixels += [UInt8(x * 60), UInt8(y * 60), 0, 255] } }
        let texture = try pixels.withUnsafeBytes { raw in
            try XCTUnwrap(gpu.makeTexture(width: 4, height: 4, format: .rgba8Unorm, bytes: raw, bytesPerRow: 16))
        }
        let picture = UUID()
        /// The picture through a Transform one pixel to the right, with `source` as its Coords.
        func moved(_ source: NodeKind?, swapped: Bool = false) throws -> [UInt8] {
            var g = NodeGraph.empty()
            let image = g.add(.image, at: .zero), t = g.add(.transform, at: .zero)
            give(&g, image, ["image": .image(picture)])
            give(&g, t, ["offset": .vector(SIMD3(1, 0, 0))])
            let output = try XCTUnwrap(g.outputNode?.id)
            try g.connect(NodeLink(from: image, fromSocket: "Color", to: t, toSocket: "Color"))
            try g.connect(NodeLink(from: t, fromSocket: "Color", to: output, toSocket: "Color"))
            if let source {
                let from = g.add(source, at: .zero)
                if swapped {
                    g.splitPin(from, "Vector", isInput: false)
                    g.splitPin(t, "Coords", isInput: true)
                    try g.connect(NodeLink(from: from, fromSocket: "Vector.x", to: t, toSocket: "Coords.y"))
                    try g.connect(NodeLink(from: from, fromSocket: "Vector.y", to: t, toSocket: "Coords.x"))
                } else {
                    try g.connect(NodeLink(from: from, fromSocket: "Vector", to: t, toSocket: "Coords"))
                }
            }
            return try run(g, images: [picture: texture], width: 4, height: 4)
        }
        let plain = try moved(nil)
        XCTAssertEqual(Array(plain[0..<8]), [180, 0, 0, 255, 0, 0, 0, 255])
        XCTAssertEqual(try moved(.uv), plain, "The model's own UVs change nothing")
        XCTAssertEqual(try moved(.texel), plain)
        let turned = try moved(.uv, swapped: true)
        for y in 0..<4 {
            for x in 0..<4 {
                let a = (y * 4 + x) * 4, b = (x * 4 + y) * 4
                XCTAssertEqual(Array(turned[a..<a + 4]), Array(plain[b..<b + 4]))
            }
        }
    }

    func testAWireLandsOnTheRightTransformInput() throws {
        var g = NodeGraph.empty()
        let id = g.add(.transform, at: .zero)
        let node = try XCTUnwrap(g.node(id))
        XCTAssertEqual(node.spec.inputs.map(\.name), ["Color", "Coords"], "Color stays first, so older graphs keep their wires")
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node, for: .color), "Color")
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node, for: .value), "Color")
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node, for: .vector), "Coords")
    }
}
