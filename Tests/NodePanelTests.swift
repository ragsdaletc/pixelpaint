import XCTest
import Foundation
import CoreGraphics
@testable import PixelPaint

final class NodePanelTests: XCTestCase {
    // MARK: - Exposed parameters

    /// A document with one node layer whose graph has a Value node with "value" exposed.
    private func docWithExposedValue() throws -> (PaintDocument, UUID, UUID) {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        let v = g.add(.value, at: .zero)
        g = GraphEditing.toggleExposed(g, node: v, param: "value")
        doc.setNodeGraph(g, layer: layer, changed: [v], undoable: false)
        doc.undo.clear()
        doc.refreshUndoState()
        return (doc, layer, v)
    }

    private func value(_ doc: PaintDocument, _ layer: UUID, _ node: UUID) -> NodeValue? {
        doc.activeMaterialObject.layers.find(layer)?.nodeGraph?.node(node)?.value("value")
    }

    func testExposedParamDragIsOneUndoStep() throws {
        let (doc, layer, v) = try docWithExposedValue()
        let original = value(doc, layer, v)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.1), live: true)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.2), live: true)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.3), live: true)
        doc.endExposedParamDrag()
        XCTAssertEqual(value(doc, layer, v), .float(0.3))
        XCTAssertTrue(doc.canUndo)
        doc.performUndo()
        XCTAssertEqual(value(doc, layer, v), original)
        XCTAssertFalse(doc.canUndo)
    }

    func testDiscreteExposedEditsAreOneStepEach() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.1), live: false)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.2), live: false)
        doc.performUndo()
        XCTAssertEqual(value(doc, layer, v), .float(0.1))
        XCTAssertTrue(doc.canUndo)
    }

    func testExposedEntriesFollowGraphOrderWithLabels() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let col = g.add(.color, at: .zero)
        g = GraphEditing.toggleExposed(g, node: col, param: "color")
        g = GraphEditing.toggleExposed(g, node: noise, param: "scale")
        let entries = ExposedParams.entries(g)
        XCTAssertEqual(entries.map { $0.key }, [GraphEditing.exposedKey(node: noise, param: "scale"),
                                                GraphEditing.exposedKey(node: col, param: "color")])
        let first = try XCTUnwrap(entries.first)
        XCTAssertEqual(first.node, noise)
        XCTAssertEqual(first.param, "scale")
        let scaleLabel = try XCTUnwrap(NodeKind.noise.spec.params.first { $0.name == "scale" }?.label)
        XCTAssertEqual(first.label, NodeKind.noise.spec.label + " \u{00B7} " + scaleLabel)
        XCTAssertEqual(first.value, g.node(noise)?.value("scale"))
    }

    func testExposedParamHiddenWhileTypeHidesIt() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == noise })
        g.nodes[i].params["type"] = .option("cells")
        g.nodes[i].params["jitter"] = .float(0.25)
        g = GraphEditing.toggleExposed(g, node: noise, param: "jitter")
        XCTAssertEqual(ExposedParams.entries(g).map { $0.param }, ["jitter"])
        g.nodes[i].params["type"] = .option("perlin")
        XCTAssertTrue(ExposedParams.entries(g).isEmpty)
        g.nodes[i].params["type"] = .option("cells")
        let back = try XCTUnwrap(ExposedParams.entries(g).first)
        XCTAssertEqual(back.param, "jitter")
        XCTAssertEqual(back.value, .float(0.25))
    }

    func testExposedEntriesSkipStaleKeys() {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let i = g.nodes.firstIndex { $0.id == noise }!
        g.nodes[i].exposed.insert(GraphEditing.exposedKey(node: noise, param: "noSuchParam"))
        g.nodes[i].exposed.insert(GraphEditing.exposedKey(node: UUID(), param: "scale"))
        g.nodes[i].exposed.insert("garbage")
        XCTAssertTrue(ExposedParams.entries(g).isEmpty)
        XCTAssertNil(ExposedParams.parseKey("garbage"))
        XCTAssertEqual(ExposedParams.parseKey(GraphEditing.exposedKey(node: noise, param: "scale"))?.param, "scale")
    }

    // MARK: - Exposed parameters through groups

    private func groupedNoise() throws -> (graph: NodeGraph, noise: UUID, group: UUID) {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        g = GraphEditing.toggleExposed(g, node: noise, param: "scale")
        g = GraphEditing.setParam(g, node: noise, param: "scale", .float(7))
        let r = try XCTUnwrap(GraphEditing.group([noise], in: g))
        return (r.graph, noise, r.group)
    }

    func testExposedParamSurvivesGrouping() throws {
        let (g, noise, group) = try groupedNoise()
        let entries = ExposedParams.entries(g)
        XCTAssertEqual(entries.count, 1)
        let e = try XCTUnwrap(entries.first)
        XCTAssertEqual(e.path, [group])
        XCTAssertEqual(e.node, noise)
        XCTAssertEqual(e.param, "scale")
        XCTAssertEqual(e.value, .float(7))
        XCTAssertTrue(e.label.hasPrefix("Group \u{203A} Noise"), e.label)
        XCTAssertNotNil(ExposedParams.spec(for: e, in: g))
    }

    func testExposedParamEditsInnerNode() throws {
        let (g, noise, group) = try groupedNoise()
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        doc.setNodeGraph(g, layer: layer, changed: [], undoable: false)
        doc.setExposedParam(layer: layer, path: [group], node: noise, param: "scale", .float(20), live: false)
        let stored = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        XCTAssertEqual(stored.subgraph(at: [group])?.node(noise)?.value("scale"), .float(20))
        XCTAssertEqual(ExposedParams.entries(stored).first?.value, .float(20))
    }

    func testExposedParamSurvivesUngroup() throws {
        let (g, noise, group) = try groupedNoise()
        let back = GraphEditing.ungroup(group, in: g)
        let e = try XCTUnwrap(ExposedParams.entries(back).first)
        XCTAssertEqual(e.path, [])
        XCTAssertEqual(e.node, noise)
        XCTAssertEqual(e.value, .float(7))
    }

    // MARK: - Inspect a step

    func testInspectToggles() {
        let layer = UUID(), a = UUID(), b = UUID()
        let first = NodeInspect.toggled(nil, layer: layer, node: a)
        XCTAssertEqual(first, NodeInspect(layer: layer, node: a))
        XCTAssertEqual(NodeInspect.toggled(first, layer: layer, node: b), NodeInspect(layer: layer, node: b))
        XCTAssertNil(NodeInspect.toggled(first, layer: layer, node: a))
    }

    func testClosingWorkspaceClearsInspect() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.openNodeWorkspace(layer)
        doc.toggleNodeInspect(layer: layer, node: v)
        XCTAssertEqual(doc.nodeInspect, NodeInspect(layer: layer, node: v))
        doc.closeNodeWorkspace()
        XCTAssertNil(doc.nodeInspect)
    }

    func testInspectToggleBySocket() {
        let layer = UUID(), n = UUID()
        let red = NodeInspect.toggled(nil, layer: layer, node: n, socket: "Color.r")
        XCTAssertEqual(red, NodeInspect(layer: layer, node: n, socket: "Color.r"))
        XCTAssertNil(NodeInspect.toggled(red, layer: layer, node: n, socket: "Color.r"))
        XCTAssertEqual(NodeInspect.toggled(red, layer: layer, node: n, socket: "Alpha"),
                       NodeInspect(layer: layer, node: n, socket: "Alpha"))
        // The whole node is a different target from one of its pins.
        XCTAssertEqual(NodeInspect.toggled(red, layer: layer, node: n, socket: nil),
                       NodeInspect(layer: layer, node: n, socket: nil))
    }

    func testPinInspectSetsLayerPreviewSocket() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.openNodeWorkspace(layer)
        doc.toggleNodeInspect(layer: layer, node: v, socket: "Value")
        XCTAssertEqual(doc.nodes.previewSocket(layer: layer), OutputRef(node: v, socket: "Value"))
        // Whole-node inspect reads socket 0, which is always kept.
        doc.toggleNodeInspect(layer: layer, node: v)
        XCTAssertNil(doc.nodes.previewSocket(layer: layer))
        doc.toggleNodeInspect(layer: layer, node: v, socket: "Value")
        doc.closeNodeWorkspace()
        XCTAssertNil(doc.nodes.previewSocket(layer: layer))
    }

    func testInspectTargetExists() {
        var g = NodeGraph.empty()
        let image = g.add(.image, at: .zero)
        let layer = UUID()
        let red = NodeInspect(layer: layer, node: image, socket: "Color.r")
        XCTAssertFalse(NodeWorkspaceModel.inspectTargetExists(red, in: g))
        g.splitPin(image, "Color", isInput: false)
        XCTAssertTrue(NodeWorkspaceModel.inspectTargetExists(red, in: g))
        XCTAssertTrue(NodeWorkspaceModel.inspectTargetExists(NodeInspect(layer: layer, node: image, socket: "Alpha"), in: g))
        XCTAssertTrue(NodeWorkspaceModel.inspectTargetExists(NodeInspect(layer: layer, node: image), in: g))
        XCTAssertFalse(NodeWorkspaceModel.inspectTargetExists(NodeInspect(layer: layer, node: UUID()), in: g))
    }

    // MARK: - Preview window placement

    func testPreviewDefaultsToBottomRightAt30Percent() {
        let container = CGSize(width: 1000, height: 700)
        let f = PreviewPlacement.frame(nil, in: container)
        XCTAssertEqual(f.width, 300, accuracy: 0.5)
        XCTAssertEqual(f.maxX, container.width - PreviewPlacement.margin, accuracy: 0.5)
        XCTAssertEqual(f.maxY, container.height - PreviewPlacement.margin, accuracy: 0.5)
    }

    func testPreviewMoveStaysInside() {
        let container = CGSize(width: 1000, height: 700)
        let f = PreviewPlacement.frame(nil, in: container)
        let far = PreviewPlacement.moved(f, by: CGSize(width: 5000, height: -5000), in: container)
        XCTAssertEqual(far.maxX, container.width - PreviewPlacement.margin, accuracy: 0.5)
        XCTAssertEqual(far.minY, PreviewPlacement.margin, accuracy: 0.5)
        XCTAssertEqual(far.size, f.size)
    }

    func testPreviewResizeKeepsBottomRightAndClamps() {
        let container = CGSize(width: 1000, height: 700)
        let f = PreviewPlacement.frame(nil, in: container)
        let small = PreviewPlacement.resized(f, by: CGSize(width: 5000, height: 5000), in: container)
        XCTAssertEqual(small.width, PreviewPlacement.minSize.width, accuracy: 0.5)
        XCTAssertEqual(small.height, PreviewPlacement.minSize.height, accuracy: 0.5)
        XCTAssertEqual(small.maxX, f.maxX, accuracy: 0.5)
        XCTAssertEqual(small.maxY, f.maxY, accuracy: 0.5)
        let big = PreviewPlacement.resized(f, by: CGSize(width: -5000, height: -5000), in: container)
        XCTAssertGreaterThanOrEqual(big.minX, PreviewPlacement.margin - 0.5)
        XCTAssertGreaterThanOrEqual(big.minY, PreviewPlacement.margin - 0.5)
    }

    func testPreviewMoveNeedsRealTravel() {
        // A tap with finger jitter must never start a window move.
        XCTAssertGreaterThanOrEqual(PreviewPlacement.moveThreshold, 8)
    }

    func testPreviewPlacementRoundTrips() throws {
        let container = CGSize(width: 1000, height: 700)
        let f = CGRect(x: 100, y: 80, width: 400, height: 300)
        let stored = PreviewPlacement.encode(f, in: container)
        let p = try XCTUnwrap(PreviewPlacement.decode(stored))
        let back = PreviewPlacement.frame(p, in: container)
        XCTAssertEqual(back.minX, 100, accuracy: 0.5)
        XCTAssertEqual(back.minY, 80, accuracy: 0.5)
        XCTAssertEqual(back.width, 400, accuracy: 0.5)
        XCTAssertEqual(back.height, 300, accuracy: 0.5)
        XCTAssertNil(PreviewPlacement.decode(""))
        XCTAssertNil(PreviewPlacement.decode("nonsense"))
        // A smaller screen (rotation) keeps it inside.
        let narrow = PreviewPlacement.frame(p, in: CGSize(width: 400, height: 700))
        XCTAssertLessThanOrEqual(narrow.maxX, 400 - PreviewPlacement.margin + 0.5)
    }

    // MARK: - Layers panel badge

    func testNodeBadge() throws {
        let paint = LayerNode.paint(name: "P", width: 4, height: 4)
        let plain = LayerNode.nodeLayer(name: "N", graph: NodeGraph.empty(), width: 4, height: 4)
        var g = NodeGraph.empty()
        _ = g.add(.layerInput, at: .zero)
        let missing = LayerNode.nodeLayer(name: "M", graph: g, width: 4, height: 4)
        let tree = [missing, plain, paint]
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: paint, in: tree), .hidden)
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: plain, in: tree), .node)
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: missing, in: tree), .warning)
    }

    // MARK: - Final fixes

    func testExposedDragOnAnotherParamIsItsOwnUndoStep() throws {
        let (doc, layer, v) = try docWithExposedValue()
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        let w = g.add(.value, at: .zero)
        g = GraphEditing.toggleExposed(g, node: w, param: "value")
        doc.setNodeGraph(g, layer: layer, changed: [w], undoable: false)
        let originalW = value(doc, layer, w)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.1), live: true)
        // A drag that never ended (no end event) must not take in a different parameter.
        doc.setExposedParam(layer: layer, node: w, param: "value", .float(0.7), live: true)
        doc.performUndo()
        XCTAssertEqual(value(doc, layer, w), originalW)
        XCTAssertEqual(value(doc, layer, v), .float(0.1))
        XCTAssertTrue(doc.canUndo)
    }

    func testUndoEndsExposedDrag() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.1), live: true)
        doc.performUndo()
        XCTAssertNil(doc.exposedDrag)
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.4), live: true)
        XCTAssertTrue(doc.canUndo)
        doc.performUndo()
        XCTAssertNotEqual(value(doc, layer, v), .float(0.4))
    }

    func testOpeningWorkspaceEndsExposedDrag() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.setExposedParam(layer: layer, node: v, param: "value", .float(0.1), live: true)
        XCTAssertNotNil(doc.exposedDrag)
        doc.openNodeWorkspace(layer)
        XCTAssertNil(doc.exposedDrag)
        doc.closeNodeWorkspace()
    }

    func testHidingPreviewClearsInspect() throws {
        let (doc, layer, v) = try docWithExposedValue()
        doc.openNodeWorkspace(layer)
        doc.toggleNodeInspect(layer: layer, node: v)
        XCTAssertNotNil(doc.nodeInspect)
        doc.clearNodeInspect()
        XCTAssertNil(doc.nodeInspect)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        model.syncInspect()
        XCTAssertNil(model.canvas.inspected)
        doc.closeNodeWorkspace()
    }

    // MARK: - Number fields and inputs section

    func testCommitClampsOnlyWhenClamped() {
        XCTAssertEqual(NumberField.commit("1000", range: 0...1, clamp: true, integer: false), 1)
        XCTAssertEqual(NumberField.commit("1000", range: 0...1, clamp: false, integer: false), 1000)
    }

    func testCommitRoundsInteger() {
        XCTAssertEqual(NumberField.commit("2.6", range: nil, clamp: false, integer: true), 3)
    }

    func testCommitRejectsGarbage() {
        XCTAssertNil(NumberField.commit("abc", range: nil, clamp: false, integer: false))
    }

    // MARK: - Keypad entry and drag step

    func testKeypadFirstDigitReplacesValue() {
        var e = KeypadEntry(value: 0.5, integer: false)
        XCTAssertEqual(e.text, "0.50")
        e.press(.digit(7))
        XCTAssertEqual(e.text, "7")
        e.press(.digit(2))
        XCTAssertEqual(e.text, "72")
        XCTAssertEqual(e.result(range: nil, clamp: false), 72)
    }

    func testKeypadDotOnceAndLeadingZero() {
        var e = KeypadEntry(value: 3, integer: false)
        e.press(.dot)
        e.press(.digit(5))
        e.press(.dot)
        e.press(.digit(1))
        XCTAssertEqual(e.text, "0.51")
    }

    func testKeypadIntegerIgnoresDotAndRounds() {
        var e = KeypadEntry(value: 4, integer: true)
        XCTAssertEqual(e.text, "4")
        e.press(.digit(1))
        e.press(.dot)
        e.press(.digit(2))
        XCTAssertEqual(e.text, "12")
        XCTAssertEqual(e.result(range: nil, clamp: false), 12)
    }

    func testKeypadSignBackspaceClear() {
        var e = KeypadEntry(value: 2.5, integer: false)
        e.press(.sign)
        XCTAssertEqual(e.text, "-2.50")
        XCTAssertEqual(e.result(range: nil, clamp: false), -2.5)
        e.press(.backspace)
        XCTAssertEqual(e.text, "-2.5")
        e.press(.clear)
        XCTAssertEqual(e.text, "")
        XCTAssertNil(e.result(range: nil, clamp: false), "empty entry changes nothing")
        e.press(.sign)
        XCTAssertNil(e.result(range: nil, clamp: false), "a lone minus changes nothing")
        e.press(.digit(3))
        XCTAssertEqual(e.result(range: nil, clamp: false), -3)
    }

    func testKeypadResultClampsOnlyWhenClamped() {
        var e = KeypadEntry(value: 0, integer: false)
        e.press(.digit(9))
        XCTAssertEqual(e.result(range: 0...1, clamp: true), 1)
        XCTAssertEqual(e.result(range: 0...1, clamp: false), 9)
    }

    func testFillFractionShowsPlaceInRange() {
        XCTAssertEqual(NumberField.fillFraction(45, range: 0...360) ?? -1, 0.125, accuracy: 1e-6)
        XCTAssertEqual(NumberField.fillFraction(-5, range: 0...1), 0, "below range shows empty")
        XCTAssertEqual(NumberField.fillFraction(600, range: 1...256), 1, "beyond range shows full")
        XCTAssertNil(NumberField.fillFraction(3, range: nil), "no range, no fill")
        XCTAssertNil(NumberField.fillFraction(3, range: 2...2), "empty range, no fill")
    }

    func testDragStepRangedAndUnbounded() {
        XCTAssertEqual(NumberField.scrubStep(range: 0...360, integer: false, start: 0), 0.5, accuracy: 1e-5)
        XCTAssertEqual(NumberField.scrubStep(range: nil, integer: false, start: 0), 0.01, accuracy: 1e-6)
        XCTAssertEqual(NumberField.scrubStep(range: nil, integer: false, start: 600), 3, accuracy: 1e-4,
                       "unbounded values move in proportion to their size")
        XCTAssertEqual(NumberField.scrubStep(range: nil, integer: false, start: -600), 3, accuracy: 1e-4)
        XCTAssertEqual(NumberField.scrubStep(range: 0...8, integer: true, start: 0), 0.1, accuracy: 1e-6)
    }

    func testInputsSectionListsUnconnected() throws {
        var g = NodeGraph.empty()
        let value = g.add(.value, at: .zero)
        let math = g.add(.math, at: SIMD2<Float>(200, 0))
        try g.connect(NodeLink(from: value, fromSocket: "Value", to: math, toSocket: "A"))
        var node = try XCTUnwrap(g.node(math))
        // Factor only shows for lerp; the default op (add) doesn't use it.
        XCTAssertEqual(NodeCard.editableInputs(node, graph: g).map { $0.name }, ["B"])
        node.set("op", .option("lerp"))
        XCTAssertEqual(NodeCard.editableInputs(node, graph: g).map { $0.name }, ["B", "Factor"])
    }

    func testTypedInVectorShowsZAxisParamsDoNot() throws {
        let typed = NodeCard.inputSpec(SocketSpec("B", .vector))
        XCTAssertEqual(VectorControl.axisLabels(for: typed), ["X", "Y", "Z"])
        let offset = NodeKind.noise.spec.params.first { $0.name == "offset" }
        XCTAssertEqual(VectorControl.axisLabels(for: try XCTUnwrap(offset)), ["X", "Y"])
    }

    // MARK: - Groups in the workspace

    /// A document with one node layer: Value -> Color ramp -> Output.Color, the ramp grouped
    /// into G (renamed `groupName`), and a workspace model on it.
    private func groupedRampWorkspace(groupName: String = "G") throws
        -> (doc: PaintDocument, model: NodeWorkspaceModel, layer: UUID, group: UUID, ramp: UUID) {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        let out = try XCTUnwrap(g.outputNode?.id)
        let v = g.add(.value, at: SIMD2<Float>(-600, 0))
        let ramp = g.add(.colorRamp, at: SIMD2<Float>(-300, 0))
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: ramp, toSocket: "Value"))
        try g.connect(NodeLink(from: ramp, fromSocket: "Color", to: out, toSocket: "Color"))
        let r = try XCTUnwrap(GraphEditing.group([ramp], in: g))
        g = r.graph
        let gi = try XCTUnwrap(g.nodes.firstIndex { $0.id == r.group })
        g.nodes[gi].name = groupName
        doc.setNodeGraph(g, layer: layer, changed: [], undoable: false)
        doc.openNodeWorkspace(layer)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        return (doc, model, layer, r.group, ramp)
    }

    private func storedGraph(_ doc: PaintDocument, _ layer: UUID) -> NodeGraph? {
        doc.activeMaterialObject.layers.find(layer)?.nodeGraph
    }

    func testOpenEditCloseWritesIntoRoot() throws {
        let (doc, model, layer, group, ramp) = try groupedRampWorkspace()
        let before = try XCTUnwrap(storedGraph(doc, layer))
        model.open(group)
        XCTAssertEqual(model.path, [group])
        XCTAssertNotNil(model.graph.node(ramp))
        let stops = [RampStop(position: 0, color: SIMD4<Float>(1, 0, 0, 1)),
                     RampStop(position: 1, color: SIMD4<Float>(0, 0, 1, 1))]
        model.setParam(ramp, "ramp", .ramp(stops), record: true)
        model.goUp(toDepth: 0)
        XCTAssertEqual(model.path, [])
        XCTAssertEqual(model.graph, model.root)
        let stored = try XCTUnwrap(storedGraph(doc, layer))
        XCTAssertEqual(stored.subgraph(at: [group])?.node(ramp)?.value("ramp"), .ramp(stops))
        XCTAssertEqual(model.root, stored)
        model.undo()
        XCTAssertEqual(storedGraph(doc, layer), before)
        doc.closeNodeWorkspace()
    }

    func testUndoPastGroupCreationPopsPath() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(storedGraph(doc, layer))
        let a = g.add(.value, at: SIMD2<Float>(-600, 0))
        let b = g.add(.colorRamp, at: SIMD2<Float>(-300, 0))
        try g.connect(NodeLink(from: a, fromSocket: "Value", to: b, toSocket: "Value"))
        doc.setNodeGraph(g, layer: layer, changed: [], undoable: false)
        doc.openNodeWorkspace(layer)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        let group = try XCTUnwrap(model.group([a, b]))
        XCTAssertEqual(model.graph.node(group)?.kind, .group)
        model.open(group)
        XCTAssertEqual(model.path, [group])
        model.undo()
        XCTAssertEqual(model.path, [])
        XCTAssertEqual(model.graph, model.root)
        XCTAssertNil(model.graph.node(group))
        XCTAssertNotNil(model.graph.node(a))
        doc.closeNodeWorkspace()
    }

    func testBreadcrumbNames() throws {
        let (doc, model, _, inner, _) = try groupedRampWorkspace()
        let outer = try XCTUnwrap(model.group([inner]))
        model.renameGroup(outer, "H")
        model.open(outer)
        model.open(inner)
        XCTAssertEqual(model.path, [outer, inner])
        XCTAssertEqual(model.breadcrumb.map { $0.title }, [model.layerName, "H", "G"])
        XCTAssertEqual(model.breadcrumb.map { $0.depth }, [0, 1, 2])
        model.goUp(toDepth: 1)
        XCTAssertEqual(model.path, [outer])
        XCTAssertEqual(model.breadcrumb.map { $0.title }, [model.layerName, "H"])
        doc.closeNodeWorkspace()
    }

    func testAddPinInsideGroupShowsOnGroupNode() throws {
        let (doc, model, layer, group, _) = try groupedRampWorkspace()
        model.open(group)
        model.addPin(isInput: true, name: "Tint", type: .color)
        let node = try XCTUnwrap(model.root.node(group))
        XCTAssertEqual(node.spec.inputs.first { $0.name == "Tint" }?.type, .color)
        XCTAssertEqual(storedGraph(doc, layer)?.node(group)?.spec.inputs.first { $0.name == "Tint" }?.type, .color)
        // The level shown is the group's inner graph, with the pin on Group inputs.
        XCTAssertTrue(model.graph.nodes.contains { $0.kind == .groupInputs && $0.pins.contains { $0.name == "Tint" } })
        doc.closeNodeWorkspace()
    }

    func testGroupThumbnailComesFromNodeFeedingFirstOutput() throws {
        let (doc, model, _, group, ramp) = try groupedRampWorkspace()
        let node = try XCTUnwrap(model.root.node(group))
        let source = NodeWorkspaceModel.groupSource(node, flat: group, in: model.root.expandedForEvaluation())
        XCTAssertEqual(source, UUID.flat(ramp, group: group))
        doc.closeNodeWorkspace()
    }

    // MARK: - Box selection

    /// A workspace on a node layer with two Value nodes (and Output), at scale 1, offset 0.
    private func twoNodeWorkspace() throws -> (PaintDocument, NodeWorkspaceModel, UUID, UUID, UUID) {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(storedGraph(doc, layer))
        let a = g.add(.value, at: SIMD2<Float>(-600, 0))
        let b = g.add(.value, at: SIMD2<Float>(-300, 0))
        doc.setNodeGraph(g, layer: layer, changed: [], undoable: false)
        doc.openNodeWorkspace(layer)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        model.transform = CanvasTransform()
        return (doc, model, layer, a, b)
    }

    func testMoveSelectionIsOneUndoStep() throws {
        let (doc, model, _, a, b) = try twoNodeWorkspace()
        let out = try XCTUnwrap(model.graph.outputNode)
        let before = model.root
        let pa = try XCTUnwrap(model.graph.node(a)).position
        let pb = try XCTUnwrap(model.graph.node(b)).position
        model.boxSelection = [a, b]
        let start = model.transform.toScreen(CGPoint(x: CGFloat(pa.x) + 20, y: CGFloat(pa.y) + 10))
        let end = CGPoint(x: start.x + 50, y: start.y + 30)
        model.dragBegan(at: start, isPencil: false)
        model.dragChanged(to: CGPoint(x: start.x + 20, y: start.y + 10), translation: CGSize(width: 20, height: 10))
        // Both move while dragging, before anything is applied.
        XCTAssertEqual(model.canvas.movingSelection?.ids, [a, b])
        model.dragChanged(to: end, translation: CGSize(width: 50, height: 30))
        model.dragEnded(at: end)
        XCTAssertNil(model.canvas.movingSelection)
        XCTAssertEqual(model.graph.node(a)?.position, pa + SIMD2<Float>(50, 30))
        XCTAssertEqual(model.graph.node(b)?.position, pb + SIMD2<Float>(50, 30))
        XCTAssertEqual(model.graph.node(out.id)?.position, out.position)
        XCTAssertEqual(model.boxSelection, [a, b])
        model.undo()
        XCTAssertEqual(model.root, before)
        XCTAssertEqual(model.graph.node(a)?.position, pa)
        XCTAssertEqual(model.graph.node(b)?.position, pb)
        doc.closeNodeWorkspace()
    }

    func testPencilDragOnEmptyCanvasBoxSelectsFingerPans() throws {
        let (doc, model, _, a, b) = try twoNodeWorkspace()
        let ra = try XCTUnwrap(model.graph.node(a)).position
        // From above-left of a to the middle of b: touches a and b, not Output.
        let start = model.transform.toScreen(CGPoint(x: CGFloat(ra.x) - 40, y: CGFloat(ra.y) - 40))
        let rb = try XCTUnwrap(model.graph.node(b)).position
        let end = model.transform.toScreen(CGPoint(x: CGFloat(rb.x) + 40, y: CGFloat(rb.y) + 40))
        model.dragBegan(at: start, isPencil: true)
        model.dragChanged(to: end, translation: CGSize(width: end.x - start.x, height: end.y - start.y))
        XCTAssertNotNil(model.canvas.box)
        model.dragEnded(at: end)
        XCTAssertNil(model.canvas.box)
        XCTAssertEqual(model.boxSelection, [a, b])
        // A finger drag on empty canvas pans and keeps the selection.
        let offset = model.transform.offset
        model.dragBegan(at: start, isPencil: false)
        model.dragChanged(to: CGPoint(x: start.x + 15, y: start.y), translation: CGSize(width: 15, height: 0))
        model.dragEnded(at: CGPoint(x: start.x + 15, y: start.y))
        XCTAssertEqual(model.transform.offset.x, offset.x + 15)
        XCTAssertEqual(model.boxSelection, [a, b])
        // Tapping empty canvas clears it.
        model.tap(at: start)
        XCTAssertTrue(model.boxSelection.isEmpty)
        doc.closeNodeWorkspace()
    }

    func testSelectionBarActions() throws {
        let (doc, model, _, a, b) = try twoNodeWorkspace()
        let count = model.graph.nodes.count
        model.boxSelection = [a, b]
        model.duplicateBoxSelection()
        XCTAssertEqual(model.graph.nodes.count, count + 2)
        XCTAssertEqual(model.boxSelection.count, 2)
        XCTAssertTrue(model.boxSelection.isDisjoint(with: [a, b]))
        model.deleteBoxSelection()
        XCTAssertEqual(model.graph.nodes.count, count)
        XCTAssertTrue(model.boxSelection.isEmpty)
        model.boxSelection = [a, b]
        model.groupBoxSelection()
        XCTAssertTrue(model.boxSelection.isEmpty)
        let group = try XCTUnwrap(model.selection)
        XCTAssertEqual(model.graph.node(group)?.kind, .group)
        doc.closeNodeWorkspace()
    }

    // MARK: - Add-node wheel

    private func wheelKinds(_ slice: WheelSlice, hasOutput: Bool = true, wire: WireDrop? = nil) -> [NodeKind] {
        NodeWheel.items(slice, hasOutput: hasOutput, blocked: [], custom: [], wire: wire).compactMap {
            if case .kind(let k) = $0 { return k }
            return nil
        }
    }

    func testWheelSlicesAndTitles() {
        XCTAssertEqual(WheelSlice.allCases.map(\.title), ["Inputs", "Generators", "Shader", "Math", "Adjust", "My nodes"])
        XCTAssertEqual(WheelSlice.slices(for: .layer).map(\.title), ["Inputs", "Generators", "Math", "Adjust", "My nodes"])
    }

    func testWheelItemsMatchCategories() {
        XCTAssertEqual(wheelKinds(.generators).count, 8)
        XCTAssertTrue(wheelKinds(.generators).contains(.hexTiles))
        XCTAssertEqual(wheelKinds(.math).count, 4)
        XCTAssertEqual(wheelKinds(.adjust).count, 18)
        XCTAssertTrue(wheelKinds(.adjust).contains(.growShrink))
        XCTAssertTrue(wheelKinds(.adjust).contains(.directionalBlur))
        let all = WheelSlice.allCases.flatMap { wheelKinds($0, hasOutput: false) }
        XCTAssertEqual(Set(all).subtracting(NodeKind.shaderKinds), Set(NodeKind.allCases.filter { $0.spec.listed }).subtracting(NodeKind.shaderKinds))
        for hidden in [NodeKind.colorLerp, .splitColor, .combineColor, .splitVector, .combineVector, .group, .groupInputs, .groupOutputs] {
            XCTAssertFalse(all.contains(hidden), "\(hidden)")
        }
    }

    func testWheelHidesOutputWhenPresent() {
        XCTAssertFalse(wheelKinds(.inputs, hasOutput: true).contains(.output))
        XCTAssertEqual(wheelKinds(.inputs, hasOutput: false).last, .output)
    }

    func testWheelMyNodesListsCustomNodesByName() {
        let node = NodeGraph.empty().nodes[0]
        let custom = ["b", "A"].map { CustomNode(id: UUID(), name: $0, node: node, images: [:]) }
        let items = NodeWheel.items(.myNodes, hasOutput: true, blocked: [], custom: custom, wire: nil)
        XCTAssertEqual(items.map(\.title), ["A", "b"])
    }

    func testWireDropFiltersToCompatible() {
        let wire = WireDrop(source: SocketRef(node: UUID(), socket: "Color", isInput: false), type: .color)
        let kinds = wheelKinds(.inputs, wire: wire)
        for k in [NodeKind.uv, .position, .value, .color] {
            XCTAssertFalse(kinds.contains(k), "\(k)")
        }
        XCTAssertTrue(wheelKinds(.adjust, wire: wire).contains(.colorRamp))
    }

    func testAddFromWireConnects() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        let noise = g.add(.noise, at: .zero)
        doc.setNodeGraph(g, layer: layer, changed: [noise], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        let source = SocketRef(node: noise, socket: "Value", isInput: false)
        let type = try XCTUnwrap(NodeGeometry.socketType(source, in: model.graph))
        model.add(.kind(.colorRamp), at: CGPoint(x: 300, y: 0), wire: WireDrop(source: source, type: type))
        let ramp = try XCTUnwrap(model.graph.nodes.first { $0.kind == .colorRamp })
        let l = try XCTUnwrap(model.graph.link(into: ramp.id, socket: "Value"))
        XCTAssertEqual(l.from, noise)
        XCTAssertEqual(l.fromSocket, "Value")
        model.undo()
        XCTAssertFalse(model.graph.nodes.contains { $0.kind == .colorRamp })
        XCTAssertTrue(model.graph.links.isEmpty || !model.graph.links.contains { $0.from == noise })
    }

    // MARK: - Final fixes

    func testCustomNodeFromWheelInsideGroupKeepsImagesInRoot() throws {
        let (doc, model, _, group, _) = try groupedRampWorkspace()
        model.open(group)
        let key = UUID()
        let inner = try XCTUnwrap(model.root.node(group))
        let c = CustomNode(id: UUID(), name: "Mine", node: inner, images: [key: Data([1, 2, 3])])
        let path = model.path
        let before = model.root
        model.add(.custom(c), at: .zero, wire: nil)
        XCTAssertNotNil(model.root.images[key])
        XCTAssertTrue(try XCTUnwrap(model.root.subgraph(at: path)).images.isEmpty)
        model.undo()
        XCTAssertNil(model.root.images[key])
        XCTAssertEqual(model.root, before)
        doc.closeNodeWorkspace()
    }

    func testWheelClosesWhenLevelChanges() throws {
        let (doc, model, _, group, _) = try groupedRampWorkspace()
        model.open(group)
        model.openWheel(screen: .zero, graph: .zero)
        XCTAssertNotNil(model.wheel)
        model.goUp(toDepth: 0)
        XCTAssertNil(model.wheel)
        doc.closeNodeWorkspace()
    }

    func testOpeningWheelClearsBoxSelection() throws {
        let (doc, model, _, _, ramp) = try groupedRampWorkspace()
        model.boxSelection = [ramp]
        model.openWheel(screen: .zero, graph: .zero)
        XCTAssertTrue(model.boxSelection.isEmpty)
        doc.closeNodeWorkspace()
    }
}

extension NodePanelTests {
    func testBrowserRevealsNestedNodeWithoutEditing() throws {
        let (doc, model, layer, group, ramp) = try groupedRampWorkspace(groupName: "Stone")
        let original = try XCTUnwrap(storedGraph(doc, layer))
        let entry = try XCTUnwrap(model.locations.first { $0.node == ramp })
        XCTAssertTrue(NodeLocation.matches("RAMP stone", in: entry.keywords))
        XCTAssertEqual(entry.path, [group])
        let size = CGSize(width: 1024, height: 768)
        model.reveal(entry, in: size)
        XCTAssertEqual(model.path, [group])
        XCTAssertEqual(model.selection, ramp)
        let rect = NodeGeometry.rect(try XCTUnwrap(model.graph.node(ramp)))
        let center = model.transform.toScreen(CGPoint(x: rect.midX, y: rect.midY))
        XCTAssertEqual(center.y, 384, accuracy: 0.01)
        XCTAssertLessThan(center.x, size.width - 344)
        let output = try XCTUnwrap(model.locations.first { $0.node == original.outputNode?.id })
        model.reveal(output, in: size)
        XCTAssertTrue(model.path.isEmpty)
        XCTAssertEqual(storedGraph(doc, layer), original)
    }

    func testBrowserFindsMissingInputInGroup() throws {
        let (doc, model, _, group, _) = try groupedRampWorkspace()
        model.open(group)
        model.add(.image, at: .zero)
        let image = try XCTUnwrap(model.selection)
        model.goUp(toDepth: 0)
        let issues = model.locations.filter { $0.missing }
        XCTAssertEqual(issues.map { $0.node }, [image])
        XCTAssertEqual(issues.first?.path, [group])
        XCTAssertEqual(doc.activeMaterialObject.activeLayerID, model.layerID)
    }

    func testBrowserFiltersWireAndBlockedKinds() {
        let wire = WireDrop(source: SocketRef(node: UUID(), socket: "Value", isInput: false), type: .value)
        let items = NodeLibrary.items(hasOutput: true, blocked: [], custom: [], wire: wire)
        XCTAssertTrue(items.contains(.kind(.colorRamp)))
        XCTAssertFalse(items.contains(.kind(.value)))
        let allowed = NodeLibrary.items(hasOutput: true, blocked: [.everythingBelow], custom: [], wire: nil)
        XCTAssertFalse(allowed.contains(.kind(.everythingBelow)))
        XCTAssertFalse(allowed.contains(.kind(.output)))
        XCTAssertTrue(NodeLocation.matches("blur angle", in: WheelItem.kind(.directionalBlur).searchTerms))
        XCTAssertEqual(Set(allowed.map { $0.browserKey }).count, allowed.count)
    }

    func testBrowserHistoryIsBoundedAndUnique() {
        let recent = (0..<10).reduce([String]()) { NodeLibrary.recording(String($1), in: $0) }
        XCTAssertEqual(NodeLibrary.recording("5", in: recent), ["5","9","8","7","6","4","3","2"])
    }
}
