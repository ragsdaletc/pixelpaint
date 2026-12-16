import Combine
import XCTest
import Foundation
import UIKit
@testable import PixelPaint

/// Node layer upkeep around strokes, undo, visibility and memory (M8 final fixes).
final class NodeLifecycleTests: XCTestCase {
    private func paint(_ name: String, width: Int = 4, height: Int = 4) -> LayerNode {
        LayerNode.paint(name: name, width: width, height: height)
    }

    private func reader(_ name: String, reading source: UUID, width: Int = 4, height: Int = 4) -> LayerNode {
        var g = NodeGraph.empty()
        let id = g.add(.layerInput, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == id }) {
            g.nodes[i].params["layer"] = .layer(source)
        }
        return LayerNode.nodeLayer(name: name, graph: g, width: width, height: height)
    }

    private func belowReader(_ name: String, width: Int = 4, height: Int = 4) -> LayerNode {
        var g = NodeGraph.empty()
        g.add(.everythingBelow, at: .zero)
        return LayerNode.nodeLayer(name: name, graph: g, width: width, height: height)
    }

    /// A fresh document whose active material holds the layers `make` builds at its size.
    private func doc(_ make: (Int, Int) -> [LayerNode]) -> PaintDocument {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        m.layers = make(m.width, m.height)
        m.baseSelected = false
        m.activeLayerID = m.layers.first?.id
        doc.undo.clear()
        doc.refreshUndoState()
        doc.nodes.reset()
        return doc
    }

    // MARK: Visibility (item 3)

    func testShowingOrHidingReRunsCompositeReadersOnly() {
        let p = paint("P")
        let e = belowReader("E")
        var s = NodeSchedule()
        XCTAssertEqual(s.visibilityChanged(material: 0, layers: [p.id], in: [e, p]), [e.id])
        XCTAssertEqual(s.dirty[0]?[e.id], NodeSchedule.Dirt(inputs: true))

        // A directly named layer: hiding it doesn't re-evaluate (spec).
        let r = reader("R", reading: p.id)
        var s2 = NodeSchedule()
        XCTAssertTrue(s2.visibilityChanged(material: 0, layers: [p.id], in: [r, p]).isEmpty)

        // A group input: its children count, the group itself doesn't.
        let q = paint("Q")
        let g = LayerNode.group(name: "G", children: [q])
        let gr = reader("GR", reading: g.id)
        var s3 = NodeSchedule()
        XCTAssertEqual(s3.visibilityChanged(material: 0, layers: [q.id], in: [gr, g]), [gr.id])
        var s4 = NodeSchedule()
        XCTAssertTrue(s4.visibilityChanged(material: 0, layers: [g.id], in: [gr, g]).isEmpty)
    }

    func testObserveNoticesVisibilityChangeBelowEverythingBelow() throws {
        var pid = UUID(), eid = UUID()
        let d = doc { w, h in
            let p = self.paint("P", width: w, height: h)
            let e = self.belowReader("E", width: w, height: h)
            pid = p.id
            eid = e.id
            return [e, p]
        }
        let mi = d.activeMaterial
        d.nodes.observe(d)
        XCTAssertTrue(d.nodes.pending(material: mi).isEmpty)
        d.activeMaterialObject.layers.update(pid) { $0.visible = false }
        d.nodes.observe(d)
        XCTAssertEqual(d.nodes.pending(material: mi), [eid])
    }

    // MARK: Open layer in a hidden group (item 7)

    func testOpenLayerInsideHiddenGroupIsNotHeldBack() {
        let n = LayerNode.nodeLayer(name: "N", graph: NodeGraph.empty(), width: 4, height: 4)
        var g = LayerNode.group(name: "G", children: [n])
        g.visible = false
        let tree = [g]
        var s = NodeSchedule()
        s.markAll(material: 0, in: tree)
        XCTAssertEqual(s.runnable(material: 0, in: tree), [])
        XCTAssertEqual(s.runnable(material: 0, in: tree, open: n.id), [n.id])
        XCTAssertTrue(s.take(material: 0, in: tree, now: 0, strokeInProgress: false).isEmpty)
        XCTAssertEqual(s.take(material: 0, in: tree, now: 1, strokeInProgress: false, open: n.id).map { $0.layer },
                       [n.id])
    }

    // MARK: Undo (item 10)

    func testUndoOfSourceEditReEvaluatesReadersThroughFrameComparison() throws {
        var pid = UUID(), nid = UUID()
        let d = doc { w, h in
            let p = self.paint("P", width: w, height: h)
            let n = self.reader("N", reading: p.id, width: w, height: h)
            pid = p.id
            nid = n.id
            return [n, p]
        }
        let mi = d.activeMaterial
        d.nodes.observe(d)
        let img = try XCTUnwrap(d.activeMaterialObject.layers.find(pid)?.images[.baseColor])
        d.undo.begin()
        d.undo.willModify(image: img, x: 0, y: 0)
        img.set(0, 0, SIMD4<UInt8>(255, 0, 0, 255))
        img.markDirty(0, 0)
        d.undo.end()
        d.refreshUndoState()
        d.nodes.observe(d)
        XCTAssertEqual(d.nodes.pending(material: mi), [nid])

        // Start clean, then undo.
        d.nodes.reset()
        d.nodes.observe(d)
        XCTAssertTrue(d.nodes.pending(material: mi).isEmpty)
        d.performUndo()
        XCTAssertEqual(img.get(0, 0), SIMD4<UInt8>(0, 0, 0, 0))
        // No blanket marking on undo: the next frame's comparison finds the change.
        XCTAssertTrue(d.nodes.pending(material: mi).isEmpty)
        d.nodes.observe(d)
        XCTAssertEqual(d.nodes.pending(material: mi), [nid])
    }

    // MARK: Memory (item 2)

    func testEvaluatorDropPolicy() {
        let a = UUID(), b = UUID()
        let delay = NodeLayerManager.idleDropDelay
        XCTAssertEqual(delay, 2, accuracy: 0.001)
        func drops(open: UUID? = nil, dragging: UUID? = nil, last: TimeInterval?, now: TimeInterval) -> Bool {
            NodeLayerManager.dropsIdleEvaluator(layer: a, open: open, dragging: dragging, lastUsed: last, now: now)
        }
        // Idle long enough: dropped. Used recently: kept.
        XCTAssertTrue(drops(last: 10, now: 10 + delay))
        XCTAssertFalse(drops(last: 10, now: 10 + delay - 0.5))
        XCTAssertTrue(drops(last: nil, now: 10))
        // The open layer and the layer whose exposed parameter is dragged are never dropped.
        XCTAssertFalse(drops(open: a, last: 0, now: 100))
        XCTAssertFalse(drops(dragging: a, last: 0, now: 100))
        XCTAssertTrue(drops(open: b, dragging: b, last: 0, now: 100))
        XCTAssertEqual(NodeLayerManager.straightCacheLimit, 16)
    }

    func testIdleEvaluatorsAreDropped() throws {
        var aid = UUID(), bid = UUID()
        let d = doc { w, h in
            let a = LayerNode.nodeLayer(name: "A", graph: NodeGraph.empty(), width: w, height: h)
            var g = NodeGraph.empty()
            let v = g.add(.value, at: .zero)
            g = GraphEditing.toggleExposed(g, node: v, param: "value")
            let b = LayerNode.nodeLayer(name: "B", graph: g, width: w, height: h)
            aid = a.id
            bid = b.id
            return [a, b]
        }
        let mi = d.activeMaterial
        let m = d.activeMaterialObject
        func make(_ id: UUID) { _ = d.nodes.evaluator(for: id, material: mi, width: m.width, height: m.height) }
        d.nodes.setOpenLayer(aid)
        make(aid)
        make(bid)

        // Idle check: kept while recent, dropped once idle; the open layer keeps its own.
        let t = ProcessInfo.processInfo.systemUptime
        d.nodes.dropIdleEvaluators(now: t + 0.5)
        XCTAssertTrue(d.nodes.hasEvaluator(for: bid))
        d.nodes.dropIdleEvaluators(now: t + 10)
        XCTAssertFalse(d.nodes.hasEvaluator(for: bid))
        XCTAssertTrue(d.nodes.hasEvaluator(for: aid))

        // An exposed-parameter drag on B keeps its evaluator however long it lasts.
        make(bid)
        let node = try XCTUnwrap(m.layers.find(bid)?.nodeGraph?.nodes.first { $0.kind == .value }?.id)
        d.setExposedParam(layer: bid, node: node, param: "value", .float(0.5), live: true)
        XCTAssertEqual(d.exposedDrag?.layer, bid)
        d.nodes.dropIdleEvaluators(now: t + 100)
        XCTAssertTrue(d.nodes.hasEvaluator(for: bid))
        d.endExposedParamDrag()
        d.nodes.dropIdleEvaluators(now: t + 100)
        XCTAssertFalse(d.nodes.hasEvaluator(for: bid))

        // Stroke end.
        make(bid)
        d.nodes.strokeEnded()
        XCTAssertTrue(d.nodes.hasEvaluator(for: aid))
        XCTAssertFalse(d.nodes.hasEvaluator(for: bid))

        // Memory warning.
        make(bid)
        d.nodes.releaseMemory()
        XCTAssertTrue(d.nodes.hasEvaluator(for: aid))
        XCTAssertFalse(d.nodes.hasEvaluator(for: bid))
    }

    // MARK: Stroke end (items 9 and 11)

    private final class RedrawSpy: UIView {
        var count = 0
        override func setNeedsDisplay() {
            count += 1
            super.setNeedsDisplay()
        }
    }

    func testStrokeEndRequestsRedrawWhenNodeWorkIsPending() {
        let d = PaintDocument()
        let spy = RedrawSpy()
        d.register(spy)
        d.addNodeLayer(from: nil)
        XCTAssertTrue(d.nodes.hasPendingWork)
        d.strokeBegan()
        spy.count = 0
        d.strokeEnded()
        XCTAssertGreaterThan(spy.count, 0)
    }

    func testReadbackDuringStrokeDefersDocumentChange() throws {
        let d = PaintDocument()
        d.addNodeLayer(from: nil)
        let m = d.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        var changes = 0
        let sub = d.objectWillChange.sink { _ in changes += 1 }
        defer { sub.cancel() }
        func bytes(_ v: UInt8) -> [Channel: [UInt8]] {
            [.roughness: [UInt8](repeating: v, count: m.width * m.height * 4)]
        }

        d.strokeBegan()
        changes = 0
        d.nodes.apply(bytes(200), layer: id, material: m, doc: d)
        XCTAssertEqual(m.layers.find(id)?.images[.roughness]?.pixels.first, 200)
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(d.nodes.strokeEnded())
        XCTAssertFalse(d.nodes.strokeEnded())

        // Outside a stroke SwiftUI hears about it at once.
        d.strokeEnded()
        changes = 0
        d.nodes.apply(bytes(100), layer: id, material: m, doc: d)
        XCTAssertGreaterThan(changes, 0)
        XCTAssertFalse(d.nodes.strokeEnded())
    }

    // MARK: Channel chips after load or duplicate (item 8)

    private func roughnessGraph() throws -> NodeGraph {
        var g = NodeGraph.empty()
        let v = g.add(.value, at: .zero)
        let out = try XCTUnwrap(g.outputNode?.id)
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: out, toSocket: "Roughness"))
        return g
    }

    func testConnectedChannelsAreSeededAfterLoadAndDuplicate() throws {
        let g = try roughnessGraph()
        var nid = UUID()
        let d = doc { w, h in
            let n = LayerNode.nodeLayer(name: "N", graph: g, width: w, height: h)
            nid = n.id
            return [n]
        }
        // doc() reset the manager, as loading a project does.
        XCTAssertEqual(d.nodes.connectedChannels(of: nid), [.roughness])

        d.duplicateActive()
        let copy = try XCTUnwrap(d.activeMaterialObject.activeLayerID)
        XCTAssertNotEqual(copy, nid)
        XCTAssertNil(d.nodes.connectedChannels(of: copy))
        d.nodes.observe(d)
        XCTAssertEqual(d.nodes.connectedChannels(of: copy), [.roughness])
    }
}
