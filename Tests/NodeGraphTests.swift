import XCTest
import UIKit
import simd
@testable import PixelPaint

final class NodeGraphTests: XCTestCase {
    private func link(_ a: UUID, _ s: String, _ b: UUID, _ t: String) -> NodeLink {
        NodeLink(from: a, fromSocket: s, to: b, toSocket: t)
    }

    func testEmptyGraphHasOneOutput() {
        XCTAssertEqual(NodeGraph.empty().nodes.map(\.kind), [.output])
    }

    func testConnectReplacesExistingInput() throws {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let a = g.add(.value, at: .zero), b = g.add(.value, at: .zero)
        try g.connect(link(a, "Value", out, "Roughness"))
        try g.connect(link(b, "Value", out, "Roughness"))
        XCTAssertEqual(g.links.count, 1)
        XCTAssertEqual(g.links[0].from, b)
    }

    func testConnectRejectsCycle() throws {
        var g = NodeGraph.empty()
        let m1 = g.add(.math, at: .zero), m2 = g.add(.math, at: .zero)
        try g.connect(link(m1, "Value", m2, "A"))
        XCTAssertThrowsError(try g.connect(link(m2, "Value", m1, "A")))
        XCTAssertThrowsError(try g.connect(link(m1, "Value", m1, "B")))
        XCTAssertEqual(g.links.count, 1)
    }

    func testUnknownSocketRejected() {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let a = g.add(.value, at: .zero)
        XCTAssertThrowsError(try g.connect(link(a, "Value", out, "Nope"))) { err in
            XCTAssertEqual(err as? NodeGraphError, .unknownSocket)
        }
        XCTAssertThrowsError(try g.connect(link(a, "Nope", out, "Color")))
    }

    private func noiseRampGraph() throws -> (NodeGraph, UUID, UUID, UUID, UUID) {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let noise = g.add(.noise, at: .zero), ramp = g.add(.colorRamp, at: .zero)
        let stray = g.add(.value, at: .zero)
        try g.connect(link(noise, "Value", ramp, "Value"))
        try g.connect(link(ramp, "Color", out, "Color"))
        return (g, noise, ramp, out, stray)
    }

    func testEvaluationOrderDependenciesFirstAndOnlyReachable() throws {
        let (g, noise, ramp, out, _) = try noiseRampGraph()
        XCTAssertEqual(g.evaluationOrder(), [noise, ramp, out])
    }

    func testRemoveNodeRemovesLinks() throws {
        var (g, _, ramp, out, _) = try noiseRampGraph()
        g.remove(ramp)
        XCTAssertTrue(g.links.allSatisfy { $0.from != ramp && $0.to != ramp })
        XCTAssertEqual(g.evaluationOrder(), [out])
    }

    func testGraphWithoutOutputEvaluatesEmpty() throws {
        var (g, _, _, out, _) = try noiseRampGraph()
        g.remove(out)
        XCTAssertTrue(g.evaluationOrder().isEmpty)
    }

    func testSecondOutputReturnsExisting() {
        var g = NodeGraph.empty()
        let existing = g.outputNode!.id
        XCTAssertEqual(g.add(.output, at: SIMD2<Float>(5, 5)), existing)
        XCTAssertEqual(g.nodes.count, 1)
    }

    func testConversions() {
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(0.5, 0, 0, 0), from: .value, to: .color),
                       SIMD4<Float>(0.5, 0.5, 0.5, 1))
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(1, 1, 1, 1), from: .color, to: .value).x, 1, accuracy: 1e-4)
        XCTAssertEqual(SocketConvert.convert(SIMD4<Float>(0.3, 0.6, 0.9, 0), from: .vector, to: .value).x,
                       0.6, accuracy: 1e-4)
    }

    func testEveryKindHasSpecAndStableRawValue() {
        for k in NodeKind.allCases {
            XCTAssertEqual(k.spec.kind, k)
            XCTAssertEqual(NodeKind(rawValue: k.rawValue), k)
        }
        XCTAssertEqual(NodeKind.output.spec.inputs.map(\.name),
                       ["Color", "Roughness", "Metal", "Opacity", "Height", "Emissive", "AO", "Normal", "Mask"])
        XCTAssertEqual(NodeKind.allCases.count, 72)
    }

    func testOptionParamDefaultsAreListed() {
        for k in NodeKind.allCases {
            for p in k.spec.params where !p.options.isEmpty {
                guard case .option(let name) = p.defaultValue else { return XCTFail("\(k) \(p.name)") }
                XCTAssertTrue(p.options.contains(name), "\(k) \(p.name)")
            }
        }
        XCTAssertEqual(NodeKind.math.spec.params[0].options.count, 19)
    }

    func testGraphCodableRoundTrip() throws {
        var (g, noise, ramp, _, _) = try noiseRampGraph()
        g.nodes[g.nodes.firstIndex { $0.id == noise }!].params["scale"] = .float(16)
        g.nodes[g.nodes.firstIndex { $0.id == noise }!].exposed = ["scale"]
        g.nodes[g.nodes.firstIndex { $0.id == ramp }!].params["ramp"] =
            .ramp([RampStop(position: 0.25, color: SIMD4<Float>(1, 0, 0, 1))])
        let pal = g.add(.snapToPalette, at: .zero)
        g.nodes[g.nodes.firstIndex { $0.id == pal }!].params["palette"] =
            .palette(PaletteCopy(name: "P", colors: [SIMD4<Float>(0, 1, 0, 1)]))
        g.images[UUID()] = Data([1, 2, 3])
        let data = try JSONEncoder().encode(g)
        let back = try JSONDecoder().decode(NodeGraph.self, from: data)
        XCTAssertEqual(back, g)
    }

    func testDownstream() throws {
        let (g, noise, ramp, out, stray) = try noiseRampGraph()
        XCTAssertEqual(g.downstream(of: noise), [noise, ramp, out])
        XCTAssertEqual(g.downstream(of: stray), [stray])
    }

    // MARK: - Workspace (Task 10)

    /// Distinct graphs: graph k has k extra Value nodes.
    private func graphs(_ count: Int) -> [NodeGraph] {
        var out: [NodeGraph] = []
        var g = NodeGraph.empty()
        for k in 0..<count {
            out.append(g)
            g.add(.value, at: SIMD2<Float>(Float(k), 0))
        }
        return out
    }

    func testGraphHistoryUndoRedo() {
        let gs = graphs(3)
        var h = GraphHistory()
        for g in gs { h.record(g) }
        XCTAssertEqual(h.undo(), gs[1])
        XCTAssertEqual(h.undo(), gs[0])
        XCTAssertFalse(h.canUndo)
        XCTAssertNil(h.undo())
        XCTAssertEqual(h.redo(), gs[1])
        XCTAssertTrue(h.canRedo)
        // A new edit drops the redo branch.
        h.record(gs[2].withFreshIDs())
        XCTAssertFalse(h.canRedo)
    }

    func testGraphHistoryCap() {
        var h = GraphHistory()
        for g in graphs(150) { h.record(g) }
        var undone = 0
        while h.undo() != nil { undone += 1 }
        XCTAssertEqual(undone, 100)
    }

    func testGraphHistoryIgnoresRepeatedGraph() {
        let gs = graphs(2)
        var h = GraphHistory()
        h.record(gs[0])
        h.record(gs[1])
        h.record(gs[1])
        XCTAssertEqual(h.undo(), gs[0])
        XCTAssertFalse(h.canUndo)
    }

    private func docWithNodeLayer() throws -> (PaintDocument, UUID) {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        doc.undo.clear()
        doc.refreshUndoState()
        return (doc, id)
    }

    func testCloseWithoutChangesAddsNoUndoStep() throws {
        let (doc, id) = try docWithNodeLayer()
        doc.openNodeWorkspace(id)
        XCTAssertEqual(doc.editingNodeLayer, id)
        XCTAssertEqual(doc.nodes.openLayer, id)
        doc.closeNodeWorkspace()
        XCTAssertNil(doc.editingNodeLayer)
        XCTAssertNil(doc.nodes.openLayer)
        XCTAssertFalse(doc.canUndo)
    }

    func testCloseWithChangesAddsOneUndoStep() throws {
        let (doc, id) = try docWithNodeLayer()
        let original = try XCTUnwrap(doc.activeMaterialObject.layers.find(id)?.nodeGraph)
        doc.openNodeWorkspace(id)
        var g = original
        let v = g.add(.value, at: .zero)
        doc.setNodeGraph(g, layer: id, changed: [v], undoable: false)
        let out = try XCTUnwrap(g.outputNode?.id)
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: out, toSocket: "Height"))
        doc.setNodeGraph(g, layer: id, changed: [out], undoable: false)
        // Painter undo is held off while the workspace is open.
        doc.performUndo()
        XCTAssertEqual(doc.activeMaterialObject.layers.find(id)?.nodeGraph, g)
        doc.closeNodeWorkspace()
        XCTAssertTrue(doc.canUndo)
        XCTAssertEqual(doc.activeMaterialObject.activeLayerID, id)
        doc.performUndo()
        XCTAssertEqual(doc.activeMaterialObject.layers.find(id)?.nodeGraph, original)
        XCTAssertFalse(doc.canUndo)
    }

    func testOpeningWorkspaceQueuesFullEvaluation() throws {
        let (doc, id) = try docWithNodeLayer()
        doc.nodes.reset()
        XCTAssertFalse(doc.nodes.pending(material: doc.activeMaterial).contains(id))
        doc.openNodeWorkspace(id)
        XCTAssertTrue(doc.nodes.pending(material: doc.activeMaterial).contains(id))
        XCTAssertEqual(doc.nodes.schedule.dirty[doc.activeMaterial]?[id]?.full, true)
        doc.closeNodeWorkspace()
    }

    func testSocketGeometryAndHitTest() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: SIMD2<Float>(300, 50))
        let n = try XCTUnwrap(g.node(noise))
        let outC = try XCTUnwrap(NodeGeometry.socketCenter(n, socket: "Value", isInput: false))
        let inC = try XCTUnwrap(NodeGeometry.socketCenter(n, socket: "Coords", isInput: true))
        XCTAssertEqual(outC.x, 300 + NodeGeometry.width)
        XCTAssertEqual(inC.x, 300)
        XCTAssertEqual(inC.y, outC.y)
        let near = CGPoint(x: outC.x + 10, y: outC.y - 10)
        XCTAssertEqual(NodeGeometry.socket(at: near, in: g, scale: 1),
                       SocketRef(node: noise, socket: "Value", isInput: false))
        XCTAssertNil(NodeGeometry.socket(at: CGPoint(x: outC.x + 40, y: outC.y), in: g, scale: 1))
        XCTAssertEqual(NodeGeometry.node(at: CGPoint(x: 350, y: 60), in: g), noise)
        XCTAssertNil(NodeGeometry.node(at: CGPoint(x: 290, y: 60), in: g))
        // Output has no thumbnail; its eight sockets are one row apart.
        let o = try XCTUnwrap(g.outputNode)
        let c0 = try XCTUnwrap(NodeGeometry.socketCenter(o, socket: "Color", isInput: true))
        let c1 = try XCTUnwrap(NodeGeometry.socketCenter(o, socket: "Roughness", isInput: true))
        XCTAssertEqual(c1.y - c0.y, NodeGeometry.row)
        XCTAssertGreaterThanOrEqual(NodeGeometry.socketHitRadius * 2, 44)
    }

    func testCanvasFitAndZoom() {
        let size = CGSize(width: 1000, height: 800)
        let t = CanvasTransform.fit(CGRect(x: 0, y: 0, width: 440, height: 340), in: size, margin: 60)
        XCTAssertEqual(t.scale, 2, accuracy: 1e-6)
        let center = t.toScreen(CGPoint(x: 220, y: 170))
        XCTAssertEqual(center.x, 500, accuracy: 1e-6)
        XCTAssertEqual(center.y, 400, accuracy: 1e-6)
        let huge = CanvasTransform.fit(CGRect(x: 0, y: 0, width: 100_000, height: 10), in: size)
        XCTAssertEqual(huge.scale, 0.25)
        let anchor = CGPoint(x: 300, y: 200)
        let before = t.toGraph(anchor)
        let z = t.zoomed(by: 10, around: anchor)
        XCTAssertEqual(z.scale, 3)
        XCTAssertEqual(z.toGraph(anchor).x, before.x, accuracy: 1e-6)
        XCTAssertEqual(z.toGraph(anchor).y, before.y, accuracy: 1e-6)
    }

    func testWireDragConnectDetachAndLoop() throws {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let m1 = g.add(.math, at: .zero), m2 = g.add(.math, at: .zero)
        let from1 = SocketRef(node: m1, socket: "Value", isInput: false)
        let intoA2 = SocketRef(node: m2, socket: "A", isInput: true)
        // Output to input; a color output into a value input converts, so it connects.
        guard case .connected(let g1) = GraphEditing.connect(from: from1, to: intoA2, in: g) else {
            return XCTFail("should connect")
        }
        g = g1
        let col = g.add(.color, at: .zero)
        let colOut = SocketRef(node: col, socket: "Color", isInput: false)
        guard case .connected = GraphEditing.connect(from: colOut, to: SocketRef(node: out, socket: "Height", isInput: true), in: g) else {
            return XCTFail("types convert")
        }
        // Loops and self-wires are refused with the toast.
        let from2 = SocketRef(node: m2, socket: "Value", isInput: false)
        XCTAssertEqual(GraphEditing.connect(from: from2, to: SocketRef(node: m1, socket: "A", isInput: true), in: g),
                       .rejected(GraphEditing.loopMessage))
        XCTAssertEqual(GraphEditing.connect(from: from1, to: SocketRef(node: m1, socket: "B", isInput: true), in: g),
                       .rejected(GraphEditing.loopMessage))
        // Output to output, or dropped on nothing: no change, no message.
        XCTAssertEqual(GraphEditing.connect(from: from1, to: from2, in: g), .rejected(nil))
        XCTAssertEqual(GraphEditing.connect(from: from1, to: nil, in: g), .rejected(nil))
        // Dragging from a connected input carries its wire, detached.
        let drag = GraphEditing.beginWire(at: intoA2, in: g)
        XCTAssertEqual(drag.source, from1)
        XCTAssertNil(drag.graph.link(into: m2, socket: "A"))
        // An unconnected input and an output start a new wire.
        let empty = SocketRef(node: m2, socket: "B", isInput: true)
        for socket in [empty, from2] {
            let new = GraphEditing.beginWire(at: socket, in: g)
            XCTAssertEqual(new.source, socket)
            XCTAssertEqual(new.graph, g)
        }
    }

    func testDuplicateDeleteAndExpose() throws {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let noise = g.add(.noise, at: SIMD2<Float>(10, 10))
        try g.connect(link(noise, "Value", out, "Height"))
        g = GraphEditing.toggleExposed(g, node: noise, param: "scale")
        XCTAssertTrue(GraphEditing.isExposed(g, node: noise, param: "scale"))
        XCTAssertEqual(g.node(noise)?.exposed, [noise.uuidString + "/scale"])
        let img = g.add(.image, at: .zero)
        let imgID = UUID()
        g.images[imgID] = Data([1, 2, 3])
        g = GraphEditing.setParam(g, node: img, param: "image", .image(imgID))

        let dup = try XCTUnwrap(GraphEditing.duplicate(noise, in: g))
        let copy = try XCTUnwrap(dup.graph.node(dup.id))
        XCTAssertEqual(copy.position, SIMD2<Float>(34, 34))
        XCTAssertTrue(copy.exposed.isEmpty)
        XCTAssertEqual(dup.graph.links.count, 1)
        XCTAssertNil(GraphEditing.duplicate(out, in: g))

        let deleted = GraphEditing.delete([noise, img, out], in: g)
        XCTAssertNotNil(deleted.outputNode)
        XCTAssertNil(deleted.node(noise))
        XCTAssertTrue(deleted.links.isEmpty)
        XCTAssertTrue(deleted.images.isEmpty)
        g = GraphEditing.toggleExposed(g, node: noise, param: "scale")
        XCTAssertFalse(GraphEditing.isExposed(g, node: noise, param: "scale"))
    }

    func testRampEditing() throws {
        let stops = [RampStop(position: 0, color: SIMD4<Float>(0, 0, 0, 1)),
                     RampStop(position: 1, color: SIMD4<Float>(1, 1, 1, 1))]
        XCTAssertEqual(RampEditing.color(at: 0.25, in: stops).x, 0.25, accuracy: 1e-6)
        let ins = try XCTUnwrap(RampEditing.insert(at: 0.5, into: stops))
        XCTAssertEqual(ins.stops.count, 3)
        XCTAssertEqual(ins.stops[ins.index].color.x, 0.5, accuracy: 1e-6)
        let moved = RampEditing.move(ins.index, to: 2, in: ins.stops)
        XCTAssertEqual(moved[ins.index].position, 1)
        XCTAssertEqual(RampEditing.remove(0, from: [stops[0]]).count, 1)
        XCTAssertEqual(RampEditing.remove(0, from: stops).count, 1)
        var full = stops
        while full.count < NodeParams.maxRampStops { full.append(stops[0]) }
        XCTAssertNil(RampEditing.insert(at: 0.5, into: full))
    }


    // MARK: - Workspace fix round 1

    func testLowZoomNodeMiddleHitsNodeNotSocket() throws {
        var g = NodeGraph.empty()
        let math = g.add(.math, at: SIMD2<Float>(400, 0))
        let n = try XCTUnwrap(g.node(math))
        let a = try XCTUnwrap(NodeGeometry.socketCenter(n, socket: "A", isInput: true))
        let middle = CGPoint(x: 400 + NodeGeometry.width / 2, y: a.y)
        XCTAssertNil(NodeGeometry.socket(at: middle, in: g, scale: 0.25))
        XCTAssertEqual(NodeGeometry.node(at: middle, in: g), math)
        // Near the edge still hits the socket.
        XCTAssertEqual(NodeGeometry.socket(at: CGPoint(x: a.x + 20, y: a.y), in: g, scale: 0.25),
                       SocketRef(node: math, socket: "A", isInput: true))
        // At scale 1 the target is 44 pt across.
        XCTAssertEqual(NodeGeometry.socketReach(scale: 1).across * 2, 44)
    }

    func testConnectedSockets() throws {
        var g = NodeGraph.empty(); let out = g.outputNode!.id
        let v = g.add(.value, at: .zero)
        try g.connect(link(v, "Value", out, "Height"))
        XCTAssertEqual(GraphEditing.connectedSockets(g), [SocketRef(node: v, socket: "Value", isInput: false),
                                                          SocketRef(node: out, socket: "Height", isInput: true)])
    }

    /// A workspace on a node layer whose graph is Value -> Output.Height; canvas at scale 1, no offset.
    private func workspace() throws -> (PaintDocument, NodeWorkspaceModel, UUID, UUID) {
        let (doc, id) = try docWithNodeLayer()
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(id)?.nodeGraph)
        let out = try XCTUnwrap(g.outputNode?.id)
        let v = g.add(.value, at: SIMD2<Float>(-400, 0))
        try g.connect(link(v, "Value", out, "Height"))
        doc.setNodeGraph(g, layer: id, changed: [v], undoable: false)
        doc.openNodeWorkspace(id)
        let model = NodeWorkspaceModel(doc: doc, layerID: id)
        model.transform = CanvasTransform(scale: 1, offset: .zero)
        return (doc, model, id, v)
    }

    func testDetachedWireDroppedOnNothingIsOneUndoStep() throws {
        let (doc, model, id, _) = try workspace()
        let out = try XCTUnwrap(model.graph.outputNode)
        let height = try XCTUnwrap(NodeGeometry.socketCenter(out, socket: "Height", isInput: true))
        model.dragBegan(at: height)
        model.dragChanged(to: CGPoint(x: -1000, y: -1000), translation: CGSize(width: -1000, height: -1000))
        XCTAssertNotNil(model.canvas.liveWire)
        model.dragEnded(at: CGPoint(x: -1000, y: -1000))
        XCTAssertNil(model.canvas.liveWire)
        XCTAssertNil(model.wheel)
        XCTAssertNil(model.graph.link(into: out.id, socket: "Height"))
        XCTAssertNil(doc.activeMaterialObject.layers.find(id)?.nodeGraph?.link(into: out.id, socket: "Height"))
        model.undo()
        XCTAssertNotNil(model.graph.link(into: out.id, socket: "Height"))
        XCTAssertFalse(model.history.canUndo)
        doc.closeNodeWorkspace()
    }

    func testNodeDragIsOneUndoStep() throws {
        let (doc, model, id, v) = try workspace()
        let start = try XCTUnwrap(model.graph.node(v)).position
        let grab = CGPoint(x: CGFloat(start.x) + NodeGeometry.width / 2, y: CGFloat(start.y) + 10)
        model.dragBegan(at: grab)
        for k in 1...5 {
            let d = CGFloat(k * 10)
            model.dragChanged(to: CGPoint(x: grab.x + d, y: grab.y + d), translation: CGSize(width: d, height: d))
        }
        // While dragging, only the canvas moves the node.
        XCTAssertEqual(model.graph.node(v)?.position, start)
        XCTAssertEqual(model.canvas.movingNode?.position, start + SIMD2<Float>(50, 50))
        model.dragEnded(at: CGPoint(x: grab.x + 50, y: grab.y + 50))
        XCTAssertNil(model.canvas.movingNode)
        XCTAssertEqual(model.graph.node(v)?.position, start + SIMD2<Float>(50, 50))
        XCTAssertEqual(doc.activeMaterialObject.layers.find(id)?.nodeGraph?.node(v)?.position,
                       start + SIMD2<Float>(50, 50))
        model.undo()
        XCTAssertEqual(model.graph.node(v)?.position, start)
        XCTAssertFalse(model.history.canUndo)
        doc.closeNodeWorkspace()
    }

    func testPendingColorChangeIsKeptBeforeUndo() throws {
        let (doc, model, _, v) = try workspace()
        model.setParam(v, "value", .float(0.9), record: false)
        model.commitSoon()
        model.undo()
        // The pending change became its own step, which was undone; the earlier graph remains.
        XCTAssertEqual(model.graph.node(v)?.value("value"), .float(0.5))
        model.redo()
        XCTAssertEqual(model.graph.node(v)?.value("value"), .float(0.9))
        doc.closeNodeWorkspace()
    }

    func testOpeningAnotherLayerClosesTheFirstSession() throws {
        let (doc, a) = try docWithNodeLayer()
        doc.addNodeLayer(from: nil)
        let b = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        doc.openNodeWorkspace(a)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(a)?.nodeGraph)
        g.add(.value, at: .zero)
        doc.setNodeGraph(g, layer: a, changed: [], undoable: false)
        doc.undo.clear()
        doc.refreshUndoState()
        doc.openNodeWorkspace(b)
        XCTAssertEqual(doc.editingNodeLayer, b)
        XCTAssertEqual(doc.nodes.openLayer, b)
        XCTAssertTrue(doc.canUndo)
        doc.closeNodeWorkspace()
    }

    func testImageImportDownscalesNearest() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50),
                                               format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        let src = renderer.pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
        }
        let png = try XCTUnwrap(NodeImageImport.png(from: src, maxSide: 20))
        let img = try XCTUnwrap(UIImage(data: png))
        XCTAssertEqual(img.size.width * img.scale, 20)
        XCTAssertEqual(img.size.height * img.scale, 10)
        XCTAssertNil(NodeImageImport.png(from: Data([1, 2, 3]), maxSide: 20))
    }

    // MARK: - Build 10 data model

    private func emptyNode(_ kind: NodeKind) -> GraphNode {
        GraphNode(id: UUID(), kind: kind, position: .zero, params: [:], exposed: [])
    }

    func testInputValueRoutesThroughValueAndSet() {
        var n = emptyNode(.math)
        n.set("in:B", .float(1000))
        XCTAssertEqual(n.value("in:B"), .float(1000))
        XCTAssertNil(n.params["in:B"])
        n.set("op", .option("max"))
        XCTAssertEqual(n.params["op"], .option("max"))
    }

    func testInputDefaultsByType() {
        let math = emptyNode(.math)
        let b = NodeKind.math.spec.inputs.first { $0.name == "B" }!
        XCTAssertEqual(math.inputDefault("B"), b.defaultValue)
        XCTAssertEqual(math.value("in:B"), .float(b.defaultValue.x))
        let comp = emptyNode(.output)
        XCTAssertEqual(comp.inputDefault("Color.a").x, 1)
        XCTAssertEqual(comp.inputDefault("Color.r").x, 0)
        XCTAssertEqual(comp.inputDefault("Color"), SIMD4<Float>(0, 0, 0, 1))
        XCTAssertFalse(NodeKind.noise.spec.inputs[0].editable)
    }

    func testVisibleWhenMatchesOptionAndBool() {
        let p = ParamSpec(name: "angle", label: "Angle", defaultValue: .float(0), range: nil, options: [],
                          visibleWhen: VisibleWhen(param: "type", values: ["linear"]))
        var n = emptyNode(.noise)
        n.params["type"] = .option("linear")
        XCTAssertTrue(p.isVisible(in: n))
        n.params["type"] = .option("radial")
        XCTAssertFalse(p.isVisible(in: n))
        let q = ParamSpec(name: "x", label: "X", defaultValue: .float(0), range: nil, options: [],
                          visibleWhen: VisibleWhen(param: "flag", values: ["true"]))
        n.params["flag"] = .bool(true)
        XCTAssertTrue(q.isVisible(in: n))
        n.params["flag"] = .bool(false)
        XCTAssertFalse(q.isVisible(in: n))
    }

    func testOldFormatGraphDecodesEmpty() throws {
        let src = NodeGraph.empty()
        var g = src
        g.add(.noise, at: .zero)
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(g)) as! [String: Any]
        obj.removeValue(forKey: "format")
        let back = try JSONDecoder().decode(NodeGraph.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(back.nodes.map(\.kind), [.output])
        XCTAssertTrue(back.links.isEmpty)
    }

    func testFormatRoundTrip() throws {
        var g = NodeGraph.empty()
        let m = g.add(.math, at: SIMD2<Float>(3, 4))
        let i = g.nodes.firstIndex { $0.id == m }!
        g.nodes[i].inputValues["B"] = .float(2.5)
        g.nodes[i].inputValues["A.x"] = .float(1)
        g.nodes[i].split = ["in:A", "out:Value"]
        let data = try JSONEncoder().encode(g)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(obj["format"] as? Int, NodeGraph.formatVersion)
        let back = try JSONDecoder().decode(NodeGraph.self, from: data)
        XCTAssertEqual(back, g)
        XCTAssertEqual(back.node(m)?.inputValues["B"], .float(2.5))
        XCTAssertEqual(back.node(m)?.split, ["in:A", "out:Value"])
    }

    func testStarterRoundTripKeepsGraph() throws {
        for s in NodeStarters.all {
            let back = try JSONDecoder().decode(NodeGraph.self, from: JSONEncoder().encode(s.graph))
            XCTAssertEqual(back, s.graph, s.name)
        }
    }

    func testEvaluationOrderFollowsAnySocketLink() throws {
        var g = NodeGraph.empty()
        let out = g.outputNode!.id
        let v = g.add(.value, at: .zero)
        // "Color.r" is not a spec input; connect() would refuse it, so link directly.
        g.links.append(link(v, "Value", out, "Color.r"))
        XCTAssertEqual(g.evaluationOrder(), [v, out])
        XCTAssertEqual(g.fullEvaluationOrder(), [v, out])
    }

    // MARK: - Groups

    private func woodGroup() -> GraphNode {
        var inner = NodeGraph(nodes: [], links: [], images: [:])
        var gi = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        gi.pins = [GroupPin(name: "Coords", type: .vector, defaultValue: .zero, editable: false),
                   GroupPin(name: "Scale", type: .value, defaultValue: SIMD4<Float>(4, 4, 4, 1), editable: true)]
        var go = GraphNode(id: UUID(), kind: .groupOutputs, position: .zero, params: [:], exposed: [])
        go.pins = [GroupPin(name: "Color", type: .color, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: false)]
        inner.nodes = [gi, go]
        return GraphNode.makeGroup(name: "Wood", subgraph: inner, at: .zero)
    }

    func testGroupSpecComesFromInnerPins() {
        let g = woodGroup()
        XCTAssertEqual(g.spec.label, "Wood")
        XCTAssertEqual(g.spec.inputs.map(\.name), ["Coords", "Scale"])
        XCTAssertEqual(g.spec.outputs.map(\.name), ["Color"])
        XCTAssertFalse(NodeGeometry.hasThumbnail(.groupInputs))
        XCTAssertFalse(NodeGeometry.hasThumbnail(.groupOutputs))
    }

    func testGroupTypedInValueUsesPinDefault() {
        var g = woodGroup()
        XCTAssertEqual(g.inputDefault("Scale"), SIMD4<Float>(4, 4, 4, 1))
        g.set("in:Scale", .float(9))
        XCTAssertEqual(g.value("in:Scale"), .float(9))
    }

    func testGroupRoundTripsThroughJSON() throws {
        var outer = woodGroup()
        var inner = outer.subgraph!
        inner.nodes.append(GraphNode.makeGroup(name: "Deep", subgraph: NodeGraph.empty(), at: .zero))
        outer.subgraph = inner
        let graph = NodeGraph(nodes: [outer], links: [], images: [:])
        let data = try JSONEncoder().encode(graph)
        let back = try JSONDecoder().decode(NodeGraph.self, from: data)
        XCTAssertEqual(back, graph)
        XCTAssertEqual(back.nodes[0].name, "Wood")
        XCTAssertEqual(back.nodes[0].subgraph?.nodes[0].pins.map(\.name), ["Coords", "Scale"])
    }

    func testOldNodeJSONWithoutGroupFieldsDecodes() throws {
        let n = GraphNode(id: UUID(), kind: .noise, position: .zero, params: [:], exposed: [])
        let data = try JSONEncoder().encode(n)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertNil(obj["name"]); XCTAssertNil(obj["pins"]); XCTAssertNil(obj["subgraph"])
        let back = try JSONDecoder().decode(GraphNode.self, from: data)
        XCTAssertNil(back.name)
        XCTAssertTrue(back.pins.isEmpty)
        XCTAssertNil(back.subgraph)
    }

    func testConnectToGroupPin() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let grp = woodGroup()
        g.nodes.append(grp)
        try g.connect(link(noise, "Value", grp.id, "Scale"))
        XCTAssertThrowsError(try g.connect(link(noise, "Value", grp.id, "Nope"))) {
            XCTAssertEqual($0 as? NodeGraphError, .unknownSocket)
        }
    }
}

extension NodeGraphTests {
    func testArrangePreservesConnectionsAndDisconnectedNodes() throws {
        let (g, noise, ramp, _, _) = try noiseRampGraph()
        let arranged = GraphEditing.arranged(g)
        XCTAssertEqual(arranged.links, g.links)
        XCTAssertEqual(arranged.nodes.map { $0.id }, g.nodes.map { $0.id })
        XCTAssertEqual(GraphEditing.arranged(arranged), arranged)
        for edge in g.links {
            let a = try XCTUnwrap(arranged.node(edge.from))
            let b = try XCTUnwrap(arranged.node(edge.to))
            XCTAssertLessThan(NodeGeometry.rect(a).maxX, NodeGeometry.rect(b).minX)
        }
        for a in arranged.nodes {
            for b in arranged.nodes where a.id != b.id {
                XCTAssertFalse(NodeGeometry.rect(a).intersects(NodeGeometry.rect(b)))
            }
        }
        XCTAssertEqual(g.affectedNodes([noise, ramp, UUID()]), g.downstream(of: noise).union(g.downstream(of: ramp)))
    }
}

extension NodeGraphTests {
    func testMoveExistingWireAndStartFreshWire() throws {
        let (doc, model, _, source) = try workspace()
        defer { doc.closeNodeWorkspace() }
        let out = try XCTUnwrap(model.graph.outputNode)
        let height = try XCTUnwrap(NodeGeometry.socketCenter(out, socket: "Height", isInput: true))
        let roughness = try XCTUnwrap(NodeGeometry.socketCenter(out, socket: "Roughness", isInput: true))
        model.dragBegan(at: height)
        model.dragEnded(at: roughness)
        XCTAssertNil(model.wheel)
        XCTAssertNil(model.graph.link(into: out.id, socket: "Height"))
        XCTAssertEqual(model.graph.link(into: out.id, socket: "Roughness")?.from, source)
        let value = try XCTUnwrap(model.graph.node(source))
        model.dragBegan(at: try XCTUnwrap(NodeGeometry.socketCenter(value, socket: "Value", isInput: false)))
        model.dragEnded(at: CGPoint(x: -1000, y: -1000))
        XCTAssertNotNil(model.wheel)
    }
}
