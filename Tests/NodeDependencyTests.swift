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
                       "This is a node layer. Paint its mask, or open it to edit nodes.")
        m.editingMask = true
        XCTAssertNil(doc.paintBlockReason())
        m.layers[0].mask = nil
        XCTAssertEqual(doc.paintBlockReason(),
                       "Add a mask to this layer to paint where it applies.")
    }
}
