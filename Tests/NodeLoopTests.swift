import XCTest
import Foundation
@testable import PixelPaint

/// Cross-layer loops: found, refused where they'd be made, and harmless if one exists.
final class NodeLoopTests: XCTestCase {
    private func paint(_ name: String) -> LayerNode {
        LayerNode.paint(name: name, width: 4, height: 4)
    }

    private func reader(_ name: String, reading source: UUID) -> LayerNode {
        var g = NodeGraph.empty()
        let id = g.add(.layerInput, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == id }) {
            g.nodes[i].params["layer"] = .layer(source)
        }
        return LayerNode.nodeLayer(name: name, graph: g, width: 4, height: 4)
    }

    private func belowReader(_ name: String) -> LayerNode {
        var g = NodeGraph.empty()
        g.add(.everythingBelow, at: .zero)
        return LayerNode.nodeLayer(name: name, graph: g, width: 4, height: 4)
    }

    private func generator(_ name: String) -> LayerNode {
        LayerNode.nodeLayer(name: name, graph: NodeGraph.empty(), width: 4, height: 4)
    }

    /// A fresh document whose active material holds `layers`, with no undo steps.
    private func doc(_ layers: [LayerNode], active: UUID?) -> PaintDocument {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        m.layers = layers
        m.baseSelected = false
        m.activeLayerID = active
        doc.undo.clear()
        doc.refreshUndoState()
        doc.toast = nil
        return doc
    }

    private func ids(_ tree: [LayerNode]) -> [UUID] {
        tree.map { $0.id }
    }

    // MARK: (a) formsCycle

    func testFormsCycleFindsMutualAndGroupSelfReads() {
        // A's Everything below reads B; B's Layer input reads A.
        let a = belowReader("A")
        let b = reader("B", reading: a.id)
        XCTAssertEqual(NodeDependencies.formsCycle([a, b]), [a.id, b.id])

        // N reads the group it sits in.
        let groupID = UUID()
        let n = reader("N", reading: groupID)
        let g = LayerNode(id: groupID, name: "G", isGroup: true, children: [n, paint("P")])
        XCTAssertEqual(NodeDependencies.formsCycle([g]), [n.id])

        XCTAssertTrue(NodeDependencies.formsCycle([belowReader("E"), paint("P")]).isEmpty)
        let p = paint("P")
        XCTAssertTrue(NodeDependencies.formsCycle([reader("R", reading: p.id), p]).isEmpty)
    }

    // MARK: (b) layer edits refuse loops

    func testMoveRefusedWhenNodeLayerWouldReadItself() {
        let n = belowReader("N")
        let x = reader("X", reading: n.id)
        let p = paint("P")
        let d = doc([x, n, p], active: x.id)
        // Below N, X is part of what N's Everything below reads, and X reads N.
        d.moveLayer(x.id, to: n.id, .below)
        let m = d.activeMaterialObject
        XCTAssertEqual(ids(m.layers), [x.id, n.id, p.id])
        XCTAssertEqual(d.toast, NodeDependencies.selfReadMessage)
        XCTAssertFalse(d.canUndo)

        // A harmless move still happens.
        d.moveLayer(p.id, to: x.id, .above)
        XCTAssertEqual(ids(m.layers), [p.id, x.id, n.id])
        XCTAssertTrue(d.canUndo)
    }

    func testMoveIntoTheGroupALayerReadsIsRefused() {
        let p = paint("P")
        let g = LayerNode.group(name: "G", children: [p])
        let y = reader("Y", reading: g.id)
        let d = doc([y, g], active: y.id)
        d.moveLayer(y.id, to: g.id, .inside)
        let m = d.activeMaterialObject
        XCTAssertEqual(ids(m.layers), [y.id, g.id])
        XCTAssertEqual(m.layers.find(g.id)?.children.map { $0.id }, [p.id])
        XCTAssertEqual(d.toast, NodeDependencies.selfReadMessage)
    }

    func testUngroupRefusedWhenItWouldMakeALoop() {
        let n = belowReader("N")
        let g = LayerNode.group(name: "G", children: [n])
        let x = reader("X", reading: n.id)
        let d = doc([g, x], active: g.id)
        // Out of the group, N's Everything below would read X, which reads N.
        d.ungroup(g.id)
        let m = d.activeMaterialObject
        XCTAssertEqual(ids(m.layers), [g.id, x.id])
        XCTAssertEqual(m.activeLayerID, g.id)
        XCTAssertEqual(d.toast, NodeDependencies.selfReadMessage)
        XCTAssertFalse(d.canUndo)
    }

    func testGroupingWithoutLoopStillWorks() {
        let n = belowReader("N")
        let p = paint("P")
        let d = doc([n, p], active: p.id)
        d.groupLayer(p.id)
        let m = d.activeMaterialObject
        XCTAssertEqual(m.layers.count, 2)
        XCTAssertTrue(m.layers[1].isGroup)
        XCTAssertNil(d.toast)
        XCTAssertTrue(d.canUndo)
    }

    // MARK: (c) Everything below in the workspace

    func testEverythingBelowRefusedWhenALayerBelowReadsThisOne() throws {
        let n = generator("N")
        let x = reader("X", reading: n.id)
        let d = doc([n, x], active: n.id)
        XCTAssertTrue(NodeDependencies.everythingBelowMakesLoop(for: n.id, in: [n, x]))
        let model = NodeWorkspaceModel(doc: d, layerID: n.id)
        XCTAssertEqual(model.blockedKinds, [.everythingBelow])
        let before = model.graph
        model.add(.everythingBelow, at: .zero)
        XCTAssertEqual(model.graph, before)
        XCTAssertFalse(try XCTUnwrap(d.activeMaterialObject.layers.find(n.id)?.nodeGraph)
            .nodes.contains { $0.kind == .everythingBelow })
        XCTAssertEqual(d.toast, GraphEditing.loopMessage)
        // Other nodes are still allowed.
        model.add(.value, at: .zero)
        XCTAssertTrue(model.graph.nodes.contains { $0.kind == .value })

        // Nothing below reads it: allowed.
        let free = generator("F")
        let p = paint("P")
        XCTAssertFalse(NodeDependencies.everythingBelowMakesLoop(for: free.id, in: [free, p]))
    }

    // MARK: (d) safety net

    func testLoopedLayersDoNotWaitForEachOther() {
        let a = belowReader("A")
        let b = reader("B", reading: a.id)
        let tree = [a, b]
        var s = NodeSchedule()
        s.markAll(material: 0, in: tree)
        let taken = s.take(material: 0, in: tree, now: 0, strokeInProgress: false).map { $0.layer }
        XCTAssertEqual(Set(taken), [a.id, b.id])
        XCTAssertEqual(s.pending(material: 0, in: tree), [])
    }

    func testLoopedLayersIgnoreTheirOwnResults() {
        let a = belowReader("A")
        let b = reader("B", reading: a.id)
        XCTAssertTrue(NodeSchedule.readers(of: [a.id], in: [a, b]).isEmpty)
        XCTAssertTrue(NodeSchedule.readers(of: [b.id], in: [a, b]).isEmpty)

        // Group self-read: its own result doesn't re-run it, a painted sibling does.
        let groupID = UUID()
        let n = reader("N", reading: groupID)
        let p = paint("P")
        let g = LayerNode(id: groupID, name: "G", isGroup: true, children: [n, p])
        XCTAssertTrue(NodeSchedule.readers(of: [n.id], in: [g]).isEmpty)
        XCTAssertEqual(NodeSchedule.readers(of: [p.id], in: [g]), [n.id])
    }

    func testLoopedInputsAreUnresolvedAndBadged() throws {
        let a = belowReader("A")
        let b = reader("B", reading: a.id)
        let tree = [a, b]
        let ga = try XCTUnwrap(a.nodeGraph)
        let gb = try XCTUnwrap(b.nodeGraph)
        let below = try XCTUnwrap(ga.nodes.first { $0.kind == .everythingBelow }?.id)
        let input = try XCTUnwrap(gb.nodes.first { $0.kind == .layerInput }?.id)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(ga, in: tree, layer: a.id), [below])
        XCTAssertEqual(NodeDependencies.unresolvedInputs(gb, in: tree, layer: b.id), [input])
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: a, in: tree), .warning)
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: b, in: tree), .warning)

        // No loop: resolved.
        let p = paint("P")
        let r = reader("R", reading: p.id)
        let gr = try XCTUnwrap(r.nodeGraph)
        XCTAssertTrue(NodeDependencies.unresolvedInputs(gr, in: [r, p], layer: r.id).isEmpty)
        XCTAssertEqual(LayerThumbnail.nodeBadge(for: r, in: [r, p]), .node)
    }
}
