import XCTest
import Foundation
@testable import PixelPaint

final class NodeDependencyTests: XCTestCase {
    private func graph(reading layer: UUID?) -> NodeGraph {
        var g = NodeGraph.empty()
        let id = g.add(.layerInput, at: .zero)
        if let i = g.nodes.firstIndex(where: { $0.id == id }) {
            g.nodes[i].params["layer"] = .layer(layer)
        }
        return g
    }

    private func nodeLayer(_ name: String, _ g: NodeGraph = NodeGraph.empty()) -> LayerNode {
        LayerNode.nodeLayer(name: name, graph: g, width: 4, height: 4)
    }

    func testReadableExcludesSelfAndAncestors() {
        let n = nodeLayer("N")
        let p = LayerNode.paint(name: "P", width: 4, height: 4)
        let g = LayerNode.group(name: "G", children: [n, p])
        let readable = NodeDependencies.readable(for: n.id, in: [g])
        XCTAssertFalse(readable.contains(n.id))
        XCTAssertFalse(readable.contains(g.id))
        XCTAssertTrue(readable.contains(p.id))
    }

    func testReadableExcludesLayersThatReadUs() {
        let b = nodeLayer("B")
        let a = nodeLayer("A", graph(reading: b.id))
        let layers = [a, b]
        XCTAssertTrue(NodeDependencies.directReads(of: a.id, in: layers).contains(b.id))
        let readable = NodeDependencies.readable(for: b.id, in: layers)
        XCTAssertFalse(readable.contains(a.id))
    }

    func testEverythingBelowCountsAsDependency() {
        var g = NodeGraph.empty()
        g.add(.everythingBelow, at: .zero)
        let a = nodeLayer("A", g)
        let b = nodeLayer("B")
        let layers = [a, b]
        XCTAssertTrue(NodeDependencies.directReads(of: a.id, in: layers).contains(b.id))
        XCTAssertFalse(NodeDependencies.readable(for: b.id, in: layers).contains(a.id))
    }

    /// A root graph whose only Layer input sits inside a group.
    private func groupedGraph(reading layer: UUID?) -> (graph: NodeGraph, group: UUID) {
        var inner = NodeGraph(nodes: [], links: [], images: [:])
        inner.add(.layerInput, at: .zero)
        inner.nodes[0].params["layer"] = .layer(layer)
        var g = NodeGraph.empty()
        let grp = GraphNode.makeGroup(name: "Group", subgraph: inner, at: .zero)
        g.nodes.append(grp)
        return (g, grp.id)
    }

    func testLayerInputInsideGroupCountsForReadsAndLoops() {
        let b = nodeLayer("B")
        let a = nodeLayer("A", groupedGraph(reading: b.id).graph)
        XCTAssertTrue(NodeDependencies.directReads(of: a.id, in: [a, b]).contains(b.id))

        // Loop: A's grouped Layer input reads B, B reads A.
        var b2 = nodeLayer("B2")
        let a2 = nodeLayer("A2", groupedGraph(reading: b2.id).graph)
        b2.nodeGraph = graph(reading: a2.id)
        XCTAssertEqual(NodeDependencies.formsCycle([a2, b2]), [a2.id, b2.id])

        // Unassigned Layer input inside the group marks the group node.
        let (ug, gid) = groupedGraph(reading: nil)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(ug, in: []), [gid])
        XCTAssertTrue(NodeDependencies.unresolvedInputs(groupedGraph(reading: b.id).graph, in: [a, b]).isEmpty)
    }

    func testMissingLayerInputIsUnresolved() {
        let g = graph(reading: UUID())
        let layer = nodeLayer("A", g)
        let id = g.nodes.first { $0.kind == .layerInput }!.id
        XCTAssertTrue(NodeDependencies.unresolvedInputs(g, in: [layer]).contains(id))
    }

    func testUnassignedLayerInputIsUnresolved() {
        let g = graph(reading: nil)
        let id = g.nodes.first { $0.kind == .layerInput }!.id
        XCTAssertEqual(NodeDependencies.unresolvedInputs(g, in: []), [id])
    }

    func testImageNodeWithoutDataIsUnresolved() {
        var g = NodeGraph.empty()
        let id = g.add(.image, at: .zero)
        XCTAssertEqual(NodeDependencies.unresolvedInputs(g, in: []), [id])
        let imageID = UUID()
        g.images[imageID] = Data([1, 2, 3])
        let i = g.nodes.firstIndex { $0.id == id }!
        g.nodes[i].params["image"] = .image(imageID)
        XCTAssertTrue(NodeDependencies.unresolvedInputs(g, in: []).isEmpty)
    }

    func testDuplicateRemapsNodeIDs() throws {
        var g = NodeGraph.empty()
        let out = g.outputNode!.id
        let v = g.add(.value, at: .zero)
        try g.connect(NodeLink(from: v, fromSocket: "Value", to: out, toSocket: "Roughness"))
        let vi = g.nodes.firstIndex { $0.id == v }!
        g.nodes[vi].exposed = ["\(v.uuidString)/value"]
        let layer = nodeLayer("A", g)
        let copy = layer.duplicated()
        let cg = try XCTUnwrap(copy.nodeGraph)
        let oldIDs = Set(g.nodes.map(\.id))
        let newIDs = Set(cg.nodes.map(\.id))
        XCTAssertTrue(oldIDs.isDisjoint(with: newIDs))
        XCTAssertEqual(cg.links.count, g.links.count)
        for l in cg.links {
            XCTAssertTrue(newIDs.contains(l.from))
            XCTAssertTrue(newIDs.contains(l.to))
        }
        let nv = try XCTUnwrap(cg.nodes.first { $0.kind == .value })
        XCTAssertEqual(nv.exposed, ["\(nv.id.uuidString)/value"])
        XCTAssertEqual(copy.enabledChannels, [.roughness])
    }

    func testNodeLayerBlocksPaintingButNotMask() {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        var layer = nodeLayer("N")
        layer.mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(255, 255, 255, 255))
        m.layers = [layer]
        m.activeLayerID = layer.id
        m.editingMask = false
        XCTAssertEqual(doc.paintBlockReason(),
                       "This is a node layer. Tap its mask to paint it, or open it to edit nodes.")
        m.editingMask = true
        XCTAssertNil(doc.paintBlockReason())
        m.layers[0].mask = nil
        XCTAssertEqual(doc.paintBlockReason(),
                       "Add a white or black mask to this layer to paint where it applies.")
    }

    // MARK: - Final fixes

    func testFreshNodeLayerShowsNodeLayerToast() {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        let layer = nodeLayer("N")
        m.layers = [layer]
        m.activeLayerID = layer.id
        m.editingMask = false
        XCTAssertNil(layer.mask)
        XCTAssertEqual(doc.paintBlockReason(),
                       "This is a node layer. Tap its mask to paint it, or open it to edit nodes.")
    }

    func testReadableIncludesFillAndAdjustmentLayers() {
        let n = nodeLayer("N")
        let fill = LayerNode.fill(name: "F", material: BrushMaterial(name: "B"), width: 4, height: 4)
        let adj = LayerNode.adjustment(Adjustment(kind: .levels), name: "L", width: 4, height: 4)
        let p = LayerNode.paint(name: "P", width: 4, height: 4)
        let g = LayerNode.group(name: "G", children: [])
        let readable = NodeDependencies.readable(for: n.id, in: [n, fill, adj, p, g])
        XCTAssertEqual(readable, [p.id, g.id, fill.id, adj.id])
    }

    func testPaletteSwapLeavesNodeLayersAlone() throws {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        let node = LayerNode.nodeLayer(name: "N", graph: NodeGraph.empty(), width: m.width, height: m.height)
        let paint = LayerNode.paint(name: "P", width: m.width, height: m.height)
        let red = SIMD4<UInt8>(255, 0, 0, 255)
        let nodeImg = try XCTUnwrap(node.images[.baseColor])
        let paintImg = try XCTUnwrap(paint.images[.baseColor])
        nodeImg.set(0, 0, red)
        paintImg.set(0, 0, red)
        m.layers = [node, paint]
        m.activeLayerID = paint.id
        let green = Palette(name: "Green", colors: [RGB8(0, 255, 0)])

        doc.paletteSwap(from: nil, to: green, mode: .nearest, scope: .material)
        XCTAssertEqual(paintImg.get(0, 0), SIMD4<UInt8>(0, 255, 0, 255))
        XCTAssertEqual(nodeImg.get(0, 0), red)

        m.activeLayerID = node.id
        doc.paletteSwap(from: nil, to: green, mode: .nearest, scope: .layer)
        XCTAssertEqual(nodeImg.get(0, 0), red)
        XCTAssertEqual(doc.toast, PaintDocument.nodeLayerSwapMessage)
    }
}
