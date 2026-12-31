import Metal
import simd
import XCTest
@testable import PixelPaint

/// Color wired into Image, channels that are off on Output, typed names, wires from inputs, and anchors.
final class Build121Tests: XCTestCase {
    // MARK: Help

    /// A document whose material has these layers.
    private func document(_ make: (Int, Int) -> [LayerNode]) -> PaintDocument {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        m.layers = make(m.width, m.height)
        m.baseSelected = false
        m.activeLayerID = m.layers.first?.id
        doc.undo.clear()
        doc.refreshUndoState()
        doc.nodes.reset()
        addTeardownBlock { doc.autosaveWork?.cancel() }
        return doc
    }

    private func layer(_ name: String, _ graph: NodeGraph, _ width: Int = 4, _ height: Int = 4) -> LayerNode {
        LayerNode.nodeLayer(name: name, graph: graph, width: width, height: height)
    }

    /// A Color node that leads into an anchor, and nowhere else.
    private func anchored(_ color: SIMD4<Float> = [1, 0, 0, 1], name: String = "Glow") throws -> (graph: NodeGraph, color: UUID, anchor: GraphNode) {
        var g = NodeGraph.empty()
        let c = g.add(.color, at: .zero)
        g = GraphEditing.setParam(g, node: c, param: "color", .color(color))
        let anchor = GraphNode.route(.anchor, type: .color, name: name, position: [200, 0])
        g.nodes.append(anchor)
        try g.connect(NodeLink(from: c, fromSocket: "Color", to: anchor.id, toSocket: "In"))
        return (g, c, anchor)
    }

    /// A graph that shows an anchor of another layer.
    private func reading(_ anchor: GraphNode, of layer: UUID) throws -> (graph: NodeGraph, node: UUID) {
        var g = NodeGraph.empty()
        var node = GraphNode(id: UUID(), kind: .anchorInput, position: .zero, params: [:], exposed: [])
        node.read(AnchorRef(layer: layer, anchor: try XCTUnwrap(anchor.anchorID)), name: anchor.name ?? "", type: .color)
        g.nodes.append(node)
        try g.connect(NodeLink(from: node.id, fromSocket: "Out", to: try XCTUnwrap(g.outputNode?.id), toSocket: "Color"))
        return (g, node.id)
    }

    /// Runs the layers' nodes until nothing is waiting.
    private func settle(_ doc: PaintDocument) throws {
        let gpu = try XCTUnwrap(NodeGPU.shared), end = Date().addingTimeInterval(60)
        doc.nodes.observe(doc)
        while doc.nodes.hasPendingWork {
            guard Date() < end else { return XCTFail("Still waiting") }
            let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            doc.nodes.tick(doc, commands: commands)
            commands.commit()
            commands.waitUntilCompleted()
            doc.autosaveWork?.cancel()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            doc.nodes.observe(doc)
        }
    }

    private func pixel(_ doc: PaintDocument, _ layer: UUID, _ at: (x: Int, y: Int)) -> SIMD4<UInt8>? {
        doc.activeMaterialObject.layers.find(layer)?.images[.baseColor]?.get(at.x, at.y)
    }

    /// A pixel that's on the model. A layer's nodes leave the others see-through.
    private func covered(_ doc: PaintDocument, _ layer: UUID) throws -> (x: Int, y: Int) {
        let image = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.images[.baseColor])
        let i = try XCTUnwrap((0..<image.width * image.height).first { image.get($0 % image.width, $0 / image.width).w > 0 }, "Nothing is covered")
        return (i % image.width, i / image.width)
    }

    // MARK: Color wired into Image

    func testImageProjectsWhatIsWiredIn() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var g = NodeGraph.empty()
        let color = g.add(.color, at: .zero), image = g.add(.image, at: .zero), clipped = g.add(.image, at: .zero)
        g = GraphEditing.setParam(g, node: color, param: "color", .color(SIMD4(0.25, 0.5, 0.75, 1)))
        g = GraphEditing.setParam(g, node: clipped, param: "wrap", .option("Clip"))
        g = GraphEditing.setParam(g, node: clipped, param: "offsetU", .float(0.5))
        for node in [image, clipped] { try g.connect(NodeLink(from: color, fromSocket: "Color", to: node, toSocket: "Color")) }
        let shown = try ShaderTests().evaluate(g, [image, clipped], inputs: NodeInputs(), size: 8)
        for p in try XCTUnwrap(shown[image]) { XCTAssertLessThan(simd_distance(p, SIMD4(0.25, 0.5, 0.75, 1)), 0.01) }
        let half = try XCTUnwrap(shown[clipped])
        XCTAssertEqual(half[0], .zero, "Outside the picture")
        XCTAssertLessThan(simd_distance(half[7], SIMD4(0.25, 0.5, 0.75, 1)), 0.01)
    }

    func testAWireComesBeforeThePicture() throws {
        var g = NodeGraph.empty()
        let color = g.add(.color, at: .zero), image = g.add(.image, at: .zero)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(g, in: []), [image], "It has no picture")
        let link = NodeLink(from: color, fromSocket: "Color", to: image, toSocket: "Color")
        try g.connect(link)
        XCTAssertTrue(g.projectsWire(try XCTUnwrap(g.node(image))))
        XCTAssertEqual(NodeDependencies.unresolvedInputs(g, in: []), [])
        // Split without a wire, it's still the picture.
        g.disconnect(to: image, socket: "Color")
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == image })
        g.nodes[i].split.insert("in:Color")
        XCTAssertFalse(g.projectsWire(g.nodes[i]))
        XCTAssertFalse(g.expandedForEvaluation().graph.links.contains { $0.to == image })
        XCTAssertEqual(NodeCard.editableInputs(g.nodes[i], graph: g).map(\.name), [])
        let value = g.add(.value, at: .zero)
        try g.connect(NodeLink(from: value, fromSocket: "Value", to: image, toSocket: "Color.r"))
        XCTAssertTrue(g.projectsWire(g.nodes[i]))
        XCTAssertTrue(g.expandedForEvaluation().graph.links.contains { $0.to == image && $0.toSocket == "Color" })
    }

    // MARK: Channels that are off

    func testOutputHidesChannelsThatAreOff() throws {
        let doc = document { w, h in [LayerNode.paint(name: "Paint", width: w, height: h)] }
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        m.layers.update(id) { $0.materializePaintGraph() }
        var g = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let output = try XCTUnwrap(g.outputNode?.id), noise = g.add(.noise, at: .zero)
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: output, toSocket: "Roughness"))
        doc.setNodeGraph(g, layer: id, changed: [noise], undoable: false)
        g = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let before = NodeSockets.visibleInputs(try XCTUnwrap(g.outputNode)).map(\.name)
        XCTAssertTrue(before.contains("Roughness"))

        doc.setLayerChannel(.roughness, false)
        let off = try XCTUnwrap(m.activeLayer?.nodeGraph), node = try XCTUnwrap(off.outputNode)
        XCTAssertEqual(NodeSockets.visibleInputs(node).map(\.name), before.filter { $0 != "Roughness" })
        XCTAssertNil(NodeGeometry.socketCenter(node, socket: "Roughness", isInput: true), "No dot, so no wire")
        XCTAssertNil(off.link(into: output, socket: "Roughness"))
        XCTAssertFalse(off.processingGraph.evaluationOrder().contains(noise), "Only that input used it")
        XCTAssertNotNil(off.node(noise))
        XCTAssertEqual(off.links, g.links, "The wires are only hidden")

        for channel in Channel.allCases { doc.setLayerChannel(channel, false) }
        XCTAssertEqual(NodeSockets.visibleInputs(try XCTUnwrap(m.activeLayer?.nodeGraph?.outputNode)).map(\.name), ["Mask"])
        for channel in Channel.allCases { doc.setLayerChannel(channel, true) }
        XCTAssertEqual(m.activeLayer?.nodeGraph, g, "Everything comes back")
    }

    // MARK: Names

    func testNamingTwiceIsOneStep() throws {
        let made = try anchored()
        let doc = document { w, h in [self.layer("Moss", made.graph, w, h)] }
        let model = NodeWorkspaceModel(doc: doc, layerID: try XCTUnwrap(doc.activeMaterialObject.activeLayerID))
        model.nameRoute(made.anchor.id, " Rim ")
        XCTAssertEqual(model.graph.node(made.anchor.id)?.name, "Rim")
        // Return, then the field closes.
        model.nameRoute(made.anchor.id, "Rim")
        model.nameRoute(made.anchor.id, "  ")
        XCTAssertEqual(model.graph.node(made.anchor.id)?.name, "Rim")
        XCTAssertEqual(model.graph.node(made.anchor.id)?.routeRole, .anchor)
        model.undo()
        XCTAssertEqual(model.graph.node(made.anchor.id)?.name, "Glow")
    }

    // MARK: Wires from inputs

    func testWireFromAnInput() throws {
        let doc = document { w, h in [self.layer("A", NodeGraph.empty(), w, h)] }
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: SIMD2(-600, 0)), output = try XCTUnwrap(g.outputNode?.id)
        doc.setNodeGraph(g, layer: id, changed: [noise], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: id)
        func screen(_ node: UUID, _ socket: String, _ isInput: Bool) throws -> CGPoint {
            let n = try XCTUnwrap(model.graph.node(node))
            return model.transform.toScreen(try XCTUnwrap(NodeGeometry.socketCenter(n, socket: socket, isInput: isInput)))
        }
        let input = SocketRef(node: output, socket: "Height", isInput: true)
        model.dragBegan(at: try screen(output, "Height", true))
        model.dragEnded(at: try screen(noise, "Value", false))
        XCTAssertEqual(model.graph.link(into: output, socket: "Height")?.from, noise)
        model.undo()
        XCTAssertNil(model.graph.link(into: output, socket: "Height"))

        // Let go on empty space.
        let far = CGPoint(x: 5000, y: 5000)
        model.dragBegan(at: try screen(output, "Height", true))
        model.dragEnded(at: far)
        let wire = try XCTUnwrap(model.wheel?.wire)
        XCTAssertEqual(wire.source, input)
        let kinds = NodeWheel.items(.inputs, hasOutput: true, blocked: [], custom: [], wire: wire)
        XCTAssertTrue(kinds.contains(.kind(.value)))
        XCTAssertFalse(NodeWheel.items(.inputs, hasOutput: false, blocked: [], custom: [], wire: wire).contains(.kind(.output)), "It has no output")
        model.add(.kind(.value), at: .zero, wire: wire)
        let value = try XCTUnwrap(model.graph.nodes.first { $0.kind == .value }?.id)
        XCTAssertEqual(model.graph.link(into: output, socket: "Height")?.from, value)
        model.undo()

        // Reroutes lead into it.
        model.addRoute(.declaration, at: .zero, into: input)
        let named = try XCTUnwrap(model.selection)
        XCTAssertEqual(model.graph.link(into: output, socket: "Height")?.from, named)
        model.addRoute(.reference, at: .zero, source: SocketRef(node: named, socket: "Out", isInput: false),
                       into: SocketRef(node: output, socket: "AO", isInput: true))
        let reference = try XCTUnwrap(model.selection)
        XCTAssertEqual(model.graph.link(into: output, socket: "AO")?.from, reference)
        XCTAssertEqual(model.graph.link(into: reference, socket: "In")?.from, named)
    }

    func testALoopFromAnInputIsRefused() throws {
        var g = NodeGraph.empty()
        let a = g.add(.math, at: .zero), b = g.add(.math, at: .zero)
        try g.connect(NodeLink(from: a, fromSocket: "Value", to: b, toSocket: "A"))
        let result = GraphEditing.connect(from: SocketRef(node: a, socket: "A", isInput: true), to: SocketRef(node: b, socket: "Value", isInput: false), in: g)
        XCTAssertEqual(result, .rejected(GraphEditing.loopMessage))
        XCTAssertEqual(GraphEditing.connect(from: SocketRef(node: a, socket: "A", isInput: true), to: SocketRef(node: b, socket: "B", isInput: true), in: g),
                       .rejected(nil), "Two inputs")
    }

    // MARK: Anchors: the graph

    func testAddingAndUsingAnAnchor() throws {
        var g = NodeGraph.empty()
        let image = g.add(.image, at: SIMD2(-600, 0))
        let doc = document { w, h in [self.layer("Moss", g, w, h), self.layer("Stone", NodeGraph.empty(), w, h)] }
        let layers = doc.activeMaterialObject.layers
        let source = NodeWorkspaceModel(doc: doc, layerID: layers[0].id)
        let pin = PinMenu(node: image, pin: "Alpha", socket: "Alpha", isInput: false, showsSplit: false, canSplit: true, canPreview: true, point: .zero)
        source.addAnchor(pin)
        let id = try XCTUnwrap(source.selection), anchor = try XCTUnwrap(source.graph.node(id))
        XCTAssertEqual(anchor.routeRole, .anchor)
        XCTAssertEqual(anchor.name, "Image Alpha")
        XCTAssertEqual(source.graph.link(into: id, socket: "In")?.from, image)
        XCTAssertEqual(source.graph.declarations.map(\.id), [id], "Its own graph can use it like a named reroute")
        XCTAssertTrue(source.anchorChoices.isEmpty, "It isn't another layer's")

        let target = NodeWorkspaceModel(doc: doc, layerID: layers[1].id)
        let choice = try XCTUnwrap(target.anchorChoices.first)
        XCTAssertEqual(choice, AnchorChoice(ref: AnchorRef(layer: layers[0].id, anchor: try XCTUnwrap(anchor.anchorID)), name: "Image Alpha",
                                            type: .value, layerName: "Moss", loops: false))
        let output = try XCTUnwrap(target.graph.outputNode?.id)
        target.add(.anchor(choice), at: .zero, wire: WireDrop(source: SocketRef(node: output, socket: "Height", isInput: true), type: .value))
        let node = try XCTUnwrap(target.graph.nodes.first { $0.kind == .anchorInput })
        XCTAssertEqual(target.graph.link(into: output, socket: "Height")?.from, node.id)
        XCTAssertEqual(node.spec.label, "Image Alpha")
        XCTAssertEqual(node.spec.outputs.map(\.type), [.value])

        // The other way round would be a loop.
        let back = NodeWorkspaceModel(doc: doc, layerID: layers[1].id)
        back.addAnchor(PinMenu(node: node.id, pin: "Out", socket: "Out", isInput: false, showsSplit: false, canSplit: true, canPreview: true, point: .zero))
        let looping = try XCTUnwrap(source.anchorChoices.first)
        XCTAssertTrue(looping.loops)
        let count = source.graph.nodes.count
        source.add(.anchor(looping), at: .zero, wire: nil)
        XCTAssertEqual(source.graph.nodes.count, count)
    }

    func testAnchorsOnTheWheel() throws {
        let ref = { AnchorRef(layer: $0, anchor: UUID().uuidString) }
        let moss = UUID(), stone = UUID()
        let choices = [AnchorChoice(ref: ref(moss), name: "Clumps", type: .value, layerName: "Moss", loops: false),
                       AnchorChoice(ref: ref(stone), name: "Cracks", type: .color, layerName: "Stone", loops: true),
                       AnchorChoice(ref: ref(moss), name: "Edges", type: .value, layerName: "Moss", loops: false)]
        let items = NodeWheel.items(.inputs, hasOutput: true, blocked: [], custom: [], wire: nil, anchors: choices)
        let sections = NodeWheel.sections(.inputs, items)
        let at = try XCTUnwrap(sections.firstIndex { $0.title == "From layers" })
        XCTAssertEqual(sections[(at + 1)...(at + 2)].map(\.title), ["Anchors in Moss", "Anchors in Stone"])
        XCTAssertEqual(sections[at + 1].items.map(\.title), ["Clumps", "Edges"])
        XCTAssertEqual(sections.flatMap(\.items).count, items.count)
        XCTAssertFalse(NodeWheel.items(.math, hasOutput: true, blocked: [], custom: [], wire: nil, anchors: choices).contains(.anchor(choices[0])))

        let node = UUID()
        let from = WireDrop(source: SocketRef(node: node, socket: "Value", isInput: false), type: .value)
        let into = WireDrop(source: SocketRef(node: node, socket: "A", isInput: true), type: .value)
        XCTAssertFalse(NodeWheel.items(.inputs, hasOutput: true, blocked: [], custom: [], wire: from, anchors: choices).contains(.anchor(choices[0])))
        XCTAssertTrue(NodeWheel.items(.inputs, hasOutput: true, blocked: [], custom: [], wire: into, anchors: choices).contains(.anchor(choices[0])))

        let listed = NodeLibrary.items(hasOutput: true, blocked: [], custom: [], wire: nil, anchors: choices)
        XCTAssertTrue(listed.contains(.anchor(choices[0])))
        XCTAssertFalse(listed.contains(.anchor(choices[1])), "It would make a loop")
        XCTAssertEqual(Set(listed.map(\.browserKey)).count, listed.count)
        XCTAssertTrue(NodeLocation.matches("anchor moss", in: WheelItem.anchor(choices[0]).searchTerms))
        XCTAssertNil(WheelItem.anchor(choices[0]).unusable(in: .layer))
        XCTAssertNotNil(WheelItem.anchor(choices[0]).unusable(in: .material))
    }

    func testRenamingAndRewiringFollow() throws {
        let made = try anchored()
        let source = layer("Moss", made.graph)
        let reader = try reading(made.anchor, of: source.id)
        let grouped = try XCTUnwrap(GraphEditing.group([reader.node], in: reader.graph))
        let doc = document { _, _ in [self.layer("Stone", grouped.graph), source] }
        func node() -> GraphNode? {
            doc.activeMaterialObject.layers[0].nodeGraph?.flattenedNodes().first { $0.kind == .anchorInput }
        }
        XCTAssertEqual(node()?.name, "Glow")
        let model = NodeWorkspaceModel(doc: doc, layerID: source.id)
        model.nameRoute(made.anchor.id, "Rim")
        XCTAssertEqual(node()?.name, "Rim", "Inside a group too")
        var g = model.graph
        let noise = g.add(.noise, at: .zero)
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: made.anchor.id, toSocket: "In"))
        g.syncRoutes()
        doc.setNodeGraph(g, layer: source.id, changed: [noise], undoable: false)
        XCTAssertEqual(node()?.anchorType, .value)
        XCTAssertEqual(node()?.spec.outputs.first?.type, .value)
    }

    func testCopiesOfAnchors() throws {
        let made = try anchored()
        let id = try XCTUnwrap(made.anchor.anchorID)
        let copy = layer("Moss", made.graph).duplicated()
        XCTAssertEqual(copy.nodeGraph?.anchors.map(\.id), [id], "A copied layer has the same anchors")
        XCTAssertNotEqual(copy.nodeGraph?.anchors.first?.node.id, made.anchor.id)

        let again = try XCTUnwrap(GraphEditing.duplicate(made.anchor.id, in: made.graph))
        XCTAssertEqual(Set(again.graph.anchors.map(\.id)).count, 2, "In the same graph they're two")

        let group = try XCTUnwrap(GraphEditing.group([made.color, made.anchor.id], in: made.graph))
        XCTAssertEqual(group.graph.anchors.map(\.id), [id], "Grouping keeps it")
        XCTAssertEqual(group.graph.anchors.map(\.path), [[group.group]])
        let twice = try XCTUnwrap(GraphEditing.duplicate(group.group, in: group.graph))
        XCTAssertEqual(Set(twice.graph.anchors.map(\.id)).count, 2)
        let custom = CustomNode.make(name: "Mine", group: try XCTUnwrap(group.graph.node(group.group)), from: group.graph)
        XCTAssertEqual(Set(group.graph.inserting(custom, at: .zero).graph.anchors.map(\.id)).count, 2)
    }

    func testMissingAndLoopingAnchorsAreMarked() throws {
        let made = try anchored()
        var source = layer("Moss", made.graph)
        let reader = try reading(made.anchor, of: source.id)
        let into = layer("Stone", reader.graph)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(reader.graph, in: [into, source], layer: into.id), [])
        XCTAssertEqual(NodeDependencies.directReads(of: into.id, in: [into, source]), [source.id])
        XCTAssertEqual(NodeDependencies.anchorReads(in: [into, source]).mapValues(\.count), [into.id: 1])

        source.nodeGraph = GraphEditing.delete([made.anchor.id], in: made.graph)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(reader.graph, in: [into, source], layer: into.id), [reader.node])
        XCTAssertEqual(NodeDependencies.unresolvedInputs(reader.graph, in: [into], layer: into.id), [reader.node])
        XCTAssertTrue(NodeDependencies.anchorReads(in: [into, source]).isEmpty)

        var looped = made.graph
        let back = looped.add(.layerInput, at: .zero)
        looped = GraphEditing.setParam(looped, node: back, param: "layer", .layer(into.id))
        source.nodeGraph = looped
        XCTAssertEqual(NodeDependencies.unresolvedInputs(reader.graph, in: [into, source], layer: into.id), [reader.node])
        XCTAssertTrue(NodeDependencies.anchorReads(in: [into, source]).isEmpty, "Loops read as empty")
        XCTAssertEqual(AnchorChoice.all(for: into.id, in: [into, source]).map(\.loops), [true])
    }

    func testAnchorsAreSaved() throws {
        let made = try anchored()
        let doc = document { w, h in
            let source = self.layer("Moss", made.graph, w, h)
            let reader = try? self.reading(made.anchor, of: source.id)
            return [self.layer("Stone", reader?.graph ?? NodeGraph.empty(), w, h), source]
        }
        let saved = try ProjectFile.decode(doc.projectData()).materials[doc.activeMaterial]
        XCTAssertEqual(saved.layers.map(\.nodeGraph), doc.activeMaterialObject.layers.map(\.nodeGraph))
        XCTAssertEqual(NodeDependencies.anchorReads(in: saved.layers).count, 1)
    }

    func testAShaderHasNamedReroutesInstead() throws {
        let made = try anchored()
        for use in [GraphUse.material, .post] {
            let g = made.graph.adapted(to: use)
            XCTAssertEqual(g.node(made.anchor.id)?.routeRole, .declaration)
            XCTAssertTrue(g.anchors.isEmpty)
        }
        XCTAssertEqual(made.graph.adapted(to: .layer).anchors.count, 1)
    }

    // MARK: Anchors: working them out

    func testALayerInAHiddenGroupRunsForItsAnchors() throws {
        let made = try anchored()
        let source = layer("Moss", made.graph)
        var group = LayerNode.group(name: "Off", children: [source, layer("Other", NodeGraph.empty())])
        group.visible = false
        let into = layer("Stone", try reading(made.anchor, of: source.id).graph)
        var s = NodeSchedule()
        s.markAll(material: 0, in: [into, group])
        XCTAssertEqual(s.runnable(material: 0, in: [into, group]), [source.id, into.id])
        XCTAssertEqual(s.take(material: 0, in: [into, group], now: 0, strokeInProgress: false).map(\.layer), [source.id], "The reader waits for it")
        var alone = NodeSchedule()
        alone.markAll(material: 0, in: [group])
        XCTAssertEqual(alone.runnable(material: 0, in: [group]), [])
    }

    func testAnEvaluatorKeepsItsAnchors() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let made = try anchored()
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let ev = NodeEvaluator(width: 4, height: 4)
        func run(_ g: NodeGraph, _ dirty: Set<UUID> = []) throws {
            let commands = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            _ = ev.evaluate(graph: g, inputs: NodeInputs(), dirty: dirty, commands: commands)
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
        }
        let output = try XCTUnwrap(made.graph.anchors.first).output
        try run(made.graph)
        XCTAssertNil(ev.resultTexture(for: output), "Nothing uses it")
        ev.anchors = [output]
        try run(made.graph)
        XCTAssertEqual(ev.resultTexture(for: output)?.type, .color)
        XCTAssertTrue(ev.didRun(output))
        try run(made.graph)
        XCTAssertFalse(ev.didRun(output), "Nothing changed")
        try run(GraphEditing.setParam(made.graph, node: made.color, param: "color", .color([0, 1, 0, 1])), [made.color])
        XCTAssertTrue(ev.didRun(output))
    }

    func testALayerShowsAnotherLayersAnchor() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let made = try anchored()
        var source = UUID(), into = UUID(), group = UUID(), node = UUID()
        let doc = document { w, h in
            let from = self.layer("Moss", made.graph, w, h)
            let holder = LayerNode.group(name: "Group", children: [from])
            guard let reader = try? self.reading(made.anchor, of: from.id) else { return [] }
            let to = self.layer("Stone", reader.graph, w, h)
            (source, into, group, node) = (from.id, to.id, holder.id, reader.node)
            return [holder, to]
        }
        let m = doc.activeMaterialObject
        doc.nodes.markGraphChanged(layer: into, nodes: [node])
        try settle(doc)
        let at = try covered(doc, into)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(255, 0, 0, 255), "The layer below uses it")
        XCTAssertEqual(m.layers.find(source)?.images[.baseColor]?.pixels.contains { $0 != 0 }, false, "The source shows nothing itself")

        // The source changes while it's hidden, and then in a hidden group.
        m.layers.update(source) { $0.visible = false }
        var g = GraphEditing.setParam(made.graph, node: made.color, param: "color", .color([0, 1, 0, 1]))
        doc.setNodeGraph(g, layer: source, changed: [made.color], undoable: false)
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(0, 255, 0, 255))
        m.layers.update(group) { $0.visible = false }
        g = GraphEditing.setParam(g, node: made.color, param: "color", .color([0, 0, 1, 1]))
        doc.setNodeGraph(g, layer: source, changed: [made.color], undoable: false)
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(0, 0, 255, 255))

        // Without the anchor, and with it again.
        doc.setNodeGraph(GraphEditing.delete([made.anchor.id], in: g), layer: source, changed: [], undoable: false)
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at)?.w, 0)
        doc.setNodeGraph(g, layer: source, changed: [], undoable: false)
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(0, 0, 255, 255))
        doc.nodes.releaseMemory()
        doc.nodes.markGraphChanged(layer: into, nodes: [node])
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(0, 0, 255, 255), "What isn't kept is worked out again")
    }

    func testPaintThatGoesStraightToOutputCanHaveAnAnchor() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        var into = UUID(), node = UUID()
        let doc = document { w, h in
            var painted = LayerNode.paint(name: "Paint", width: w, height: h)
            painted.materializePaintGraph()
            painted.images[.baseColor] = PixelImage(width: w, height: h, fill: SIMD4(255, 0, 0, 255))
            guard var g = painted.nodeGraph, let paint = g.paintID else { return [] }
            let anchor = GraphNode.route(.anchor, type: .color, name: "Strokes", position: .zero)
            g.nodes.append(anchor)
            try? g.connect(NodeLink(from: paint, fromSocket: "Color", to: anchor.id, toSocket: "In"))
            painted.nodeGraph = g
            XCTAssertFalse(g.needsProcessing)
            guard let reader = try? self.reading(anchor, of: painted.id) else { return [] }
            let to = self.layer("Stone", reader.graph, w, h)
            (into, node) = (to.id, reader.node)
            return [to, painted]
        }
        let painted = try XCTUnwrap(doc.activeMaterialObject.layers.last)
        doc.nodes.markGraphChanged(layer: into, nodes: [node])
        try settle(doc)
        let at = try covered(doc, into)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(255, 0, 0, 255))
        let image = try XCTUnwrap(painted.images[.baseColor])
        image.set(at.x, at.y, SIMD4(0, 255, 0, 255))
        image.markDirty(at.x, at.y)
        try settle(doc)
        XCTAssertEqual(pixel(doc, into, at), SIMD4(0, 255, 0, 255), "It follows the brush")
        XCTAssertTrue(doc.activeMaterialObject.layers.find(painted.id)?.displayImage(.baseColor) === image, "The layer itself still shows its paint")
    }
}
