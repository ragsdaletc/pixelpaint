import XCTest
import Foundation
import Metal
@testable import PixelPaint

final class NodeSchedulingTests: XCTestCase {
    private func paint(_ name: String) -> LayerNode {
        LayerNode.paint(name: name, width: 4, height: 4)
    }

    /// A node layer whose graph has one Layer input reading `source`.
    private func reader(_ name: String, reading source: UUID) -> LayerNode {
        var g = NodeGraph.empty()
        let id = g.add(.layerInput, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == id }) {
            g.nodes[i].params["layer"] = .layer(source)
        }
        return LayerNode.nodeLayer(name: name, graph: g, width: 4, height: 4)
    }

    private func generator(_ name: String) -> LayerNode {
        LayerNode.nodeLayer(name: name, graph: NodeGraph.empty(), width: 4, height: 4)
    }

    // MARK: - Schedule

    func testEditingSourceMarksReaders() {
        let p = paint("P")
        let n = reader("N", reading: p.id)
        let other = generator("O")
        let tree = [n, other, p]
        var s = NodeSchedule()
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        XCTAssertEqual(s.pending(material: 0, in: tree), [n.id])
        XCTAssertEqual(s.pending(material: 1, in: tree), [])
    }

    func testChainedNodeLayersRunInOrder() {
        let p = paint("P")
        let n1 = reader("N1", reading: p.id)
        let n2 = reader("N2", reading: n1.id)
        // N2 sits below N1, so stack order alone would run it first.
        let tree = [n1, n2, p]
        var s = NodeSchedule()
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        XCTAssertEqual(s.pending(material: 0, in: tree), [n1.id, n2.id])

        // N2 waits until N1's result is back.
        XCTAssertEqual(s.take(material: 0, in: tree, now: 0, strokeInProgress: false).map { $0.layer }, [n1.id])
        XCTAssertTrue(s.take(material: 0, in: tree, now: 1, strokeInProgress: false, busy: [n1.id]).isEmpty)
        XCTAssertEqual(s.take(material: 0, in: tree, now: 2, strokeInProgress: false).map { $0.layer }, [n2.id])
        XCTAssertEqual(s.pending(material: 0, in: tree), [])
    }

    func testHidingSourceDoesNotMarkReaders() throws {
        let p = paint("P")
        let n = reader("N", reading: p.id)
        var tree = [n, p]
        let before = NodeSchedule.stamps(tree)
        tree.update(p.id) { $0.visible = false }
        let changed = NodeSchedule.changedLayers(from: before, to: NodeSchedule.stamps(tree))
        XCTAssertTrue(changed.isEmpty)
        var s = NodeSchedule()
        s.sourcesChanged(material: 0, layers: changed, in: tree)
        XCTAssertEqual(s.pending(material: 0, in: tree), [])

        // Painting on it does.
        let img = try XCTUnwrap(p.images[.baseColor])
        img.set(0, 0, SIMD4<UInt8>(255, 0, 0, 255))
        img.markDirty(0, 0)
        let painted = NodeSchedule.changedLayers(from: before, to: NodeSchedule.stamps(tree))
        XCTAssertEqual(painted, [p.id])
        s.sourcesChanged(material: 0, layers: painted, in: tree)
        XCTAssertEqual(s.pending(material: 0, in: tree), [n.id])
    }

    func testHiddenGroupLayerStaysPending() {
        let p = paint("P")
        let n = reader("N", reading: p.id)
        var g = LayerNode.group(name: "G", children: [n])
        g.visible = false
        var tree = [g, p]
        var s = NodeSchedule()
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        XCTAssertTrue(s.take(material: 0, in: tree, now: 0, strokeInProgress: false).isEmpty)
        XCTAssertEqual(s.pending(material: 0, in: tree), [n.id])
        // Not counted as pending work (no "export may be out of date" toast).
        XCTAssertEqual(s.runnable(material: 0, in: tree), [])

        tree.update(g.id) { $0.visible = true }
        XCTAssertEqual(s.runnable(material: 0, in: tree), [n.id])
        XCTAssertEqual(s.take(material: 0, in: tree, now: 1, strokeInProgress: false).map { $0.layer }, [n.id])
        XCTAssertEqual(s.pending(material: 0, in: tree), [])
    }

    func testResizeMarksNodeLayersDirty() throws {
        // Schedule: every node layer of the material, fully.
        let p = paint("P")
        let a = generator("A")
        let b = reader("B", reading: p.id)
        let tree = [a, LayerNode.group(name: "G", children: [b]), p]
        var s = NodeSchedule()
        s.markAll(material: 0, in: tree)
        XCTAssertEqual(Set(s.pending(material: 0, in: tree)), [a.id, b.id])
        XCTAssertEqual(s.dirty[0]?[a.id], NodeSchedule.Dirt(full: true))

        // Document: resizing drops the evaluators and queues the layer again.
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let mi = doc.activeMaterial
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        XCTAssertTrue(m.layers.find(id)?.isNodeLayer == true)
        XCTAssertTrue(doc.nodes.pending(material: mi).contains(id))
        doc.nodes.reset()
        XCTAssertFalse(doc.nodes.pending(material: mi).contains(id))
        _ = doc.nodes.evaluator(for: id, material: mi, width: m.width, height: m.height)
        XCTAssertTrue(doc.nodes.hasEvaluator(for: id))
        doc.resizeActive(width: m.width * 2, height: m.height * 2)
        XCTAssertFalse(doc.nodes.hasEvaluator(for: id))
        XCTAssertTrue(doc.nodes.pending(material: mi).contains(id))
    }

    func testResizeDuringEvaluationDoesNotStickBusy() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let mi = doc.activeMaterial
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let token = doc.nodes.beginEvaluation(id, material: mi)
        XCTAssertTrue(doc.nodes.busyLayers.contains(id))
        XCTAssertTrue(doc.nodes.hasPendingWork)

        doc.resizeActive(width: m.width * 2, height: m.height * 2)
        XCTAssertFalse(doc.nodes.busyLayers.contains(id))
        // The old readback arriving late is dropped.
        XCTAssertFalse(doc.nodes.finishEvaluation(id, token: token))
        var s = doc.nodes.schedule
        let taken = s.take(material: mi, in: m.layers, now: 1_000_000, strokeInProgress: false,
                           busy: doc.nodes.busyLayers)
        XCTAssertTrue(taken.contains { $0.layer == id })
    }

    func testPruneDropsDeletedLayerState() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let mi = doc.activeMaterial
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let ghost = UUID()
        _ = doc.nodes.evaluator(for: id, material: mi, width: m.width, height: m.height)
        _ = doc.nodes.evaluator(for: ghost, material: mi, width: m.width, height: m.height)
        _ = doc.nodes.beginEvaluation(ghost, material: mi)
        var ids = Set<UUID>()
        for mat in doc.materials { ids.formUnion(NodeLayerManager.allLayerIDs(mat.layers)) }
        doc.nodes.prune(keeping: ids)
        XCTAssertTrue(doc.nodes.hasEvaluator(for: id))
        XCTAssertFalse(doc.nodes.hasEvaluator(for: ghost))
        XCTAssertFalse(doc.nodes.busyLayers.contains(ghost))
    }

    func testStrokeCoalescesUntilGPUFinishes() {
        let p = paint("P")
        let n = reader("N", reading: p.id)
        let tree = [n, p]
        var s = NodeSchedule()
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        let first = s.take(material: 0, in: tree, now: 10, strokeInProgress: true)
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        let second = s.take(material: 0, in: tree, now: 10.003, strokeInProgress: true, busy: [n.id])
        XCTAssertEqual(first.count + second.count, 1)
        XCTAssertEqual(s.pending(material: 0, in: tree), [n.id])
        // Another dab joins the pending work and the next frame can consume both.
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        XCTAssertEqual(s.take(material: 0, in: tree, now: 10.008, strokeInProgress: true).count, 1)
        s.sourcesChanged(material: 0, layers: [p.id], in: tree)
        XCTAssertEqual(s.take(material: 0, in: tree, now: 10.31, strokeInProgress: false).count, 1)
    }

    func testSourceChangeReRunsOnlyInputNodes() {
        var g = NodeGraph.empty()
        let input = g.add(.layerInput, at: .zero)
        let value = g.add(.value, at: .zero)
        XCTAssertEqual(NodeSchedule.Dirt(inputs: true).dirtyNodes(in: g), [input])
        XCTAssertEqual(NodeSchedule.Dirt(full: true).dirtyNodes(in: g), Set(g.nodes.map { $0.id }))
        XCTAssertEqual(NodeSchedule.Dirt(nodes: [value]).dirtyNodes(in: g), [value])
    }

    func testActivePaletteNodesAreLiveOnly() {
        var g = NodeGraph.empty()
        let live = g.add(.snapToPalette, at: .zero)
        let fixed = g.add(.snapToPalette, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == fixed }) {
            g.nodes[i].params["palette"] = .palette(PaletteCopy(name: "P", colors: []))
        }
        XCTAssertEqual(NodeLayerManager.activePaletteNodes(g), [live])
    }

    // MARK: - Evaluator options (GPU)

    private func run(_ graph: NodeGraph, evaluator ev: NodeEvaluator) throws -> [Channel: [UInt8]] {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        XCTAssertTrue(ev.evaluate(graph: graph, inputs: NodeInputs(), dirty: [], commands: cb))
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        let done = expectation(description: "bytes")
        var result: [Channel: [UInt8]] = [:]
        ev.outputBytes { channels, _ in
            result = channels
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result
    }

    private func valueGraph() throws -> (NodeGraph, wired: UUID, loose: UUID) {
        var g = NodeGraph.empty()
        let v = g.add(.value, at: .zero)
        let loose = g.add(.value, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == v }) { g.nodes[i].params["value"] = .float(1) }
        let out = try XCTUnwrap(g.outputNode?.id)
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: out, toSocket: "Height"))
        return (g, v, loose)
    }

    func testBackgroundEvaluationSkipsThumbnails() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (g, v, _) = try valueGraph()
        let ev = NodeEvaluator(width: 4, height: 4)
        ev.wantsThumbnails = false
        let channels = try run(g, evaluator: ev)
        XCTAssertEqual(channels[.height]?[0], 255)
        XCTAssertNil(ev.thumbnail(for: v))
    }

    func testEvaluateAllNodesIncludesUnwiredNodes() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let (g, v, loose) = try valueGraph()
        let ev = NodeEvaluator(width: 4, height: 4)
        _ = try run(g, evaluator: ev)
        XCTAssertNotNil(ev.thumbnail(for: v))
        XCTAssertNil(ev.thumbnail(for: loose))

        ev.evaluatesAllNodes = true
        let channels = try run(g, evaluator: ev)
        XCTAssertNotNil(ev.thumbnail(for: loose))
        XCTAssertEqual(channels[.height]?[0], 255)
    }

    // MARK: - Workspace open state (Task 10)

    /// Opening or closing the workspace changes the evaluator's structure (all nodes,
    /// thumbnails), so it re-runs every node, Everything below included: its input must be
    /// rebuilt then, or it reads transparent.
    func testOpenToggleRebuildsEverythingBelow() {
        var g = NodeGraph.empty()
        g.add(.everythingBelow, at: .zero)
        let closed = NodeLayerManager.GraphShape(g, open: false)
        let open = NodeLayerManager.GraphShape(g, open: true)
        let none = NodeSchedule.Dirt()
        XCTAssertFalse(NodeLayerManager.needsBelow(newEvaluator: false, dirt: none, last: closed, now: closed))
        XCTAssertTrue(NodeLayerManager.needsBelow(newEvaluator: false, dirt: none, last: closed, now: open))
        XCTAssertTrue(NodeLayerManager.needsBelow(newEvaluator: false, dirt: none, last: open, now: closed))
        XCTAssertTrue(NodeLayerManager.needsBelow(newEvaluator: false, dirt: NodeSchedule.Dirt(inputs: true),
                                                  last: closed, now: closed))
        // A param-only edit keeps the shape.
        var edited = g
        edited.nodes[0].params["x"] = .float(1)
        XCTAssertEqual(NodeLayerManager.GraphShape(edited, open: false), closed)
    }

    /// Splitting an unwired pin changes the evaluator's expanded structure (it re-runs every
    /// node), so Everything below must be rebuilt too.
    func testSplittingUnwiredPinRebuildsEverythingBelow() {
        var g = NodeGraph.empty()
        g.add(.everythingBelow, at: .zero)
        let uv = g.add(.uv, at: .zero)
        let before = NodeLayerManager.GraphShape(g, open: false)
        g.splitPin(uv, "Vector", isInput: false)
        let after = NodeLayerManager.GraphShape(g, open: false)
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(NodeLayerManager.needsBelow(newEvaluator: false, dirt: NodeSchedule.Dirt(),
                                                  last: before, now: after))
        g.combinePin(uv, "Vector", isInput: false)
        XCTAssertEqual(NodeLayerManager.GraphShape(g, open: false), before)
    }
}
