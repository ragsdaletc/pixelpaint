import XCTest
import Foundation
import simd
@testable import PixelPaint

final class NodeGroupTests: XCTestCase {
    /// Root: Noise N -> [group G: Ramp R (Value -> Color)] -> Output.Color.
    private struct Fixture {
        var graph: NodeGraph
        let n: UUID, g: UUID, r: UUID, gi: UUID, go: UUID, out: UUID
    }

    private func fixture() -> Fixture {
        var gi = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        gi.pins = [GroupPin(name: "Value", type: .value, defaultValue: SIMD4<Float>(0.5, 0.5, 0.5, 1), editable: true)]
        var go = GraphNode(id: UUID(), kind: .groupOutputs, position: .zero, params: [:], exposed: [])
        go.pins = [GroupPin(name: "Color", type: .color, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: false)]
        var r = GraphNode(id: UUID(), kind: .colorRamp, position: .zero, params: [:], exposed: [])
        r.params["ramp"] = .ramp([RampStop(position: 0, color: SIMD4<Float>(1, 0, 0, 1)),
                                  RampStop(position: 1, color: SIMD4<Float>(0, 0, 1, 1))])
        let inner = NodeGraph(nodes: [gi, r, go],
                              links: [NodeLink(from: gi.id, fromSocket: "Value", to: r.id, toSocket: "Value"),
                                      NodeLink(from: r.id, fromSocket: "Color", to: go.id, toSocket: "Color")],
                              images: [:])
        var root = NodeGraph.empty()
        let out = root.outputNode!.id
        let n = root.add(.noise, at: .zero)
        let grp = GraphNode.makeGroup(name: "Group", subgraph: inner, at: .zero)
        root.nodes.append(grp)
        root.links.append(NodeLink(from: n, fromSocket: "Value", to: grp.id, toSocket: "Value"))
        root.links.append(NodeLink(from: grp.id, fromSocket: "Color", to: out, toSocket: "Color"))
        return Fixture(graph: root, n: n, g: grp.id, r: r.id, gi: gi.id, go: go.id, out: out)
    }

    private func isGroupKind(_ k: NodeKind) -> Bool { k == .group || k == .groupInputs || k == .groupOutputs }

    func testFlatIDNesting() {
        let x = UUID(), a = UUID(), b = UUID()
        XCTAssertEqual(NodeGraph.flatID(x, path: [a, b]), UUID.flat(UUID.flat(x, group: b), group: a))
        XCTAssertEqual(NodeGraph.flatID(x, path: []), x)
        XCTAssertEqual(UUID.flat(x, group: a), UUID.derived(from: x, salt: "group:" + a.uuidString))
    }

    func testGroupFlattensToDirectWiring() {
        let f = fixture()
        let e = f.graph.expandedForEvaluation().graph
        XCTAssertFalse(e.nodes.contains { isGroupKind($0.kind) })
        let fr = UUID.flat(f.r, group: f.g)
        let ramp = e.node(fr)
        XCTAssertEqual(ramp?.kind, .colorRamp)
        XCTAssertEqual(ramp?.params, f.graph.node(f.g)?.subgraph?.node(f.r)?.params)
        XCTAssertTrue(e.links.contains(NodeLink(from: f.n, fromSocket: "Value", to: fr, toSocket: "Value")))
        XCTAssertTrue(e.links.contains(NodeLink(from: fr, fromSocket: "Color", to: f.out, toSocket: "Color")))
        XCTAssertEqual(e.evaluationOrder(), [f.n, fr, f.out])
        // Visible inner nodes get thumbnails (not hidden).
        XCTAssertNil(f.graph.expandedForEvaluation().owner[fr])
    }

    func testUnwiredGroupInputWithValueBecomesConstant() {
        var f = fixture()
        let nid = f.n
        f.graph.links.removeAll { $0.from == nid }
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        f.graph.nodes[gi].inputValues["Value"] = .float(0.25)
        let ex = f.graph.expandedForEvaluation()
        let e = ex.graph
        let cid = UUID.derived(from: f.g, salt: "gin:Value")
        let c = e.node(cid)
        XCTAssertEqual(c?.kind, .value)
        XCTAssertEqual(c?.params["value"], .float(0.25))
        XCTAssertEqual(ex.owner[cid], f.g)
        let fr = UUID.flat(f.r, group: f.g)
        XCTAssertTrue(e.links.contains(NodeLink(from: cid, fromSocket: "Value", to: fr, toSocket: "Value")))
    }

    func testUnwiredGroupInputWithoutValueDropsInnerLinks() {
        var f = fixture()
        let nid = f.n
        f.graph.links.removeAll { $0.from == nid }
        let e = f.graph.expandedForEvaluation().graph
        let fr = UUID.flat(f.r, group: f.g)
        XCTAssertFalse(e.links.contains { $0.to == fr && $0.toSocket == "Value" })
        XCTAssertNotNil(e.node(fr))
    }

    func testUnfedGroupOutputDropsOuterLink() {
        var f = fixture()
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        let goID = f.go
        f.graph.nodes[gi].subgraph?.links.removeAll { $0.to == goID }
        let e = f.graph.expandedForEvaluation().graph
        XCTAssertFalse(e.links.contains { $0.to == f.out && $0.toSocket == "Color" })
    }

    func testNestedGroupsFlatten() {
        let f = fixture()
        // Wrap G in H: H's inner graph holds N, G and pins exposing G's output.
        let gNode = f.graph.node(f.g)!
        var hi = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        hi.pins = [GroupPin(name: "Value", type: .value, defaultValue: SIMD4<Float>(0.5, 0.5, 0.5, 1), editable: true)]
        var ho = GraphNode(id: UUID(), kind: .groupOutputs, position: .zero, params: [:], exposed: [])
        ho.pins = [GroupPin(name: "Color", type: .color, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: false)]
        let inner = NodeGraph(nodes: [hi, gNode, ho],
                              links: [NodeLink(from: hi.id, fromSocket: "Value", to: f.g, toSocket: "Value"),
                                      NodeLink(from: f.g, fromSocket: "Color", to: ho.id, toSocket: "Color")],
                              images: [:])
        let h = GraphNode.makeGroup(name: "Group", subgraph: inner, at: .zero)
        var root = f.graph
        root.nodes.removeAll { $0.id == f.g }
        root.links.removeAll { $0.from == f.g || $0.to == f.g }
        root.nodes.append(h)
        root.links.append(NodeLink(from: f.n, fromSocket: "Value", to: h.id, toSocket: "Value"))
        root.links.append(NodeLink(from: h.id, fromSocket: "Color", to: f.out, toSocket: "Color"))
        let e = root.expandedForEvaluation().graph
        XCTAssertFalse(e.nodes.contains { isGroupKind($0.kind) })
        let fr = NodeGraph.flatID(f.r, path: [h.id, f.g])
        XCTAssertEqual(e.node(fr)?.kind, .colorRamp)
        XCTAssertTrue(e.links.contains(NodeLink(from: f.n, fromSocket: "Value", to: fr, toSocket: "Value")))
        XCTAssertTrue(e.links.contains(NodeLink(from: fr, fromSocket: "Color", to: f.out, toSocket: "Color")))
        XCTAssertEqual(Set(root.flattenedNodes().map(\.id)), Set([root.outputNode!.id, f.n, fr]))
    }

    func testSplitPinOnGroupOutput() throws {
        var f = fixture()
        let gid = f.g
        f.graph.links.removeAll { $0.from == gid }
        f.graph.splitPin(f.g, "Color", isInput: false)
        try f.graph.connect(NodeLink(from: f.g, fromSocket: "Color.r", to: f.out, toSocket: "Roughness"))
        let e = f.graph.expandedForEvaluation().graph
        let fr = UUID.flat(f.r, group: f.g)
        let split = try XCTUnwrap(e.nodes.first { $0.kind == .splitColor })
        XCTAssertTrue(e.links.contains(NodeLink(from: fr, fromSocket: "Color", to: split.id, toSocket: "Color")))
        XCTAssertTrue(e.links.contains(NodeLink(from: split.id, fromSocket: "R", to: f.out, toSocket: "Roughness")))
    }

    func testOutputAliasResolvesThroughGroup() {
        let f = fixture()
        let ex = f.graph.expandedForEvaluation()
        XCTAssertEqual(ex.outputAlias[OutputRef(node: f.g, socket: "Color")],
                       OutputRef(node: UUID.flat(f.r, group: f.g), socket: "Color"))
    }

    func testSubgraphUpdateAtPath() {
        let f = fixture()
        let updated = f.graph.updatingSubgraph(at: [f.g]) { sub in
            if let i = sub.nodes.firstIndex(where: { $0.id == f.r }) {
                sub.nodes[i].params["ramp"] = .ramp([])
            }
        }
        XCTAssertEqual(updated.subgraph(at: [f.g])?.node(f.r)?.params["ramp"], .ramp([]))
        XCTAssertEqual(f.graph.subgraph(at: []), f.graph)
        XCTAssertNil(f.graph.subgraph(at: [f.n]))
        XCTAssertEqual(f.graph.updatingSubgraph(at: [UUID()]) { $0.nodes = [] }, f.graph)
    }

    func testFreshIDsRecurseIntoGroups() throws {
        var f = fixture()
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        let key = f.r.uuidString + "/ramp"
        f.graph.nodes[gi].subgraph?.nodes[1].exposed = [key]
        let oldInner = Set(f.graph.node(f.g)!.subgraph!.nodes.map(\.id))
        let fresh = f.graph.withFreshIDs()
        let g = try XCTUnwrap(fresh.nodes.first { $0.kind == .group })
        let inner = try XCTUnwrap(g.subgraph)
        XCTAssertTrue(Set(inner.nodes.map(\.id)).isDisjoint(with: oldInner))
        let ramp = try XCTUnwrap(inner.nodes.first { $0.kind == .colorRamp })
        XCTAssertEqual(ramp.exposed, [ramp.id.uuidString + "/ramp"])
        for l in inner.links {
            XCTAssertNotNil(inner.node(l.from))
            XCTAssertNotNil(inner.node(l.to))
        }
        // Still flattens with the same wiring.
        let e = fresh.expandedForEvaluation().graph
        XCTAssertEqual(e.evaluationOrder().count, 3)
    }

    func testPruneImagesCountsInnerReferences() {
        var f = fixture()
        let img = UUID()
        f.graph.images[img] = Data([1, 2, 3])
        f.graph.images[UUID()] = Data([4])
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        var image = GraphNode(id: UUID(), kind: .image, position: .zero, params: [:], exposed: [])
        image.params["image"] = .image(img)
        f.graph.nodes[gi].subgraph?.nodes.append(image)
        XCTAssertEqual(Set(GraphEditing.pruneImages(f.graph).images.keys), [img])
        XCTAssertTrue(NodeDependencies.unresolvedInputs(f.graph, in: []).isEmpty)
    }

    func testGraphForNewLayerResetsInnerLayerParams() {
        var f = fixture()
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        var li = GraphNode(id: UUID(), kind: .layerInput, position: .zero, params: [:], exposed: [])
        li.params["layer"] = .layer(UUID())
        f.graph.nodes[gi].subgraph?.nodes.append(li)
        let p = NodePreset(id: UUID(), name: "P", graph: f.graph, builtIn: false)
        let g = p.graphForNewLayer()
        let inner = g.nodes.first { $0.kind == .group }?.subgraph
        XCTAssertEqual(inner?.nodes.first { $0.kind == .layerInput }?.params["layer"], .layer(nil))
    }
}
