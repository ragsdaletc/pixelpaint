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

    // MARK: - Graph edits (group, ungroup, duplicate, pins)

    /// Value V(0.3) -> Math M(add).A; Noise N.Value -> M.B; M.Value -> Ramp R.Value; R.Color -> Output.Color.
    private struct Chain {
        var graph: NodeGraph
        let v: UUID, n: UUID, m: UUID, r: UUID, out: UUID
    }

    private func chain() -> Chain {
        var g = NodeGraph.empty()
        let out = g.outputNode!.id
        let v = g.add(.value, at: SIMD2<Float>(0, 0))
        let n = g.add(.noise, at: SIMD2<Float>(0, 240))
        let m = g.add(.math, at: SIMD2<Float>(240, 40))
        let r = g.add(.colorRamp, at: SIMD2<Float>(480, 80))
        let vi = g.nodes.firstIndex { $0.id == v }!
        g.nodes[vi].params["value"] = .float(0.3)
        let mi = g.nodes.firstIndex { $0.id == m }!
        g.nodes[mi].params["op"] = .option("add")
        g.links = [NodeLink(from: v, fromSocket: "Value", to: m, toSocket: "A"),
                   NodeLink(from: n, fromSocket: "Value", to: m, toSocket: "B"),
                   NodeLink(from: m, fromSocket: "Value", to: r, toSocket: "Value"),
                   NodeLink(from: r, fromSocket: "Color", to: out, toSocket: "Color")]
        return Chain(graph: g, v: v, n: n, m: m, r: r, out: out)
    }

    func testGroupThenFlattenMatchesOriginal() throws {
        let c = chain()
        let before = c.graph.expandedForEvaluation().graph
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let after = grouped.graph.expandedForEvaluation().graph
        var back: [UUID: UUID] = [:]
        for id in [c.m, c.r] { back[UUID.flat(id, group: grouped.group)] = id }
        func orig(_ id: UUID) -> UUID { back[id] ?? id }
        XCTAssertEqual(after.nodes.count, before.nodes.count)
        XCTAssertEqual(Set(after.nodes.map { orig($0.id) }), Set(before.nodes.map(\.id)))
        for n in after.nodes {
            let b = try XCTUnwrap(before.node(orig(n.id)))
            XCTAssertEqual(n.kind, b.kind)
            XCTAssertEqual(n.params, b.params)
            XCTAssertEqual(n.inputValues, b.inputValues)
        }
        let mapped = Set(after.links.map {
            NodeLink(from: orig($0.from), fromSocket: $0.fromSocket, to: orig($0.to), toSocket: $0.toSocket)
        })
        XCTAssertEqual(mapped, Set(before.links))
        XCTAssertEqual(after.links.count, before.links.count)
    }

    func testGroupMakesPinsFromCrossingWires() throws {
        let c = chain()
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let g = try XCTUnwrap(grouped.graph.node(grouped.group))
        XCTAssertEqual(g.kind, .group)
        XCTAssertEqual(g.name, "Group")
        XCTAssertEqual(g.spec.inputs.map(\.name), ["A", "B"])
        XCTAssertEqual(g.spec.outputs.map(\.name), ["Color"])
        XCTAssertEqual(g.position, SIMD2<Float>(240, 40))
        let links = Set(grouped.graph.links)
        XCTAssertTrue(links.contains(NodeLink(from: c.v, fromSocket: "Value", to: g.id, toSocket: "A")))
        XCTAssertTrue(links.contains(NodeLink(from: c.n, fromSocket: "Value", to: g.id, toSocket: "B")))
        XCTAssertTrue(links.contains(NodeLink(from: g.id, fromSocket: "Color", to: c.out, toSocket: "Color")))
        XCTAssertNil(grouped.graph.node(c.m))
        let inner = try XCTUnwrap(g.subgraph)
        XCTAssertNotNil(inner.node(c.m))
        XCTAssertNotNil(inner.node(c.r))
        let gi = try XCTUnwrap(inner.nodes.first { $0.kind == .groupInputs })
        let go = try XCTUnwrap(inner.nodes.first { $0.kind == .groupOutputs })
        XCTAssertLessThan(gi.position.x, 240)
        XCTAssertGreaterThan(go.position.x, 480)
        XCTAssertTrue(inner.links.contains(NodeLink(from: gi.id, fromSocket: "A", to: c.m, toSocket: "A")))
        XCTAssertTrue(inner.links.contains(NodeLink(from: c.r, fromSocket: "Color", to: go.id, toSocket: "Color")))
        XCTAssertTrue(inner.links.contains(NodeLink(from: c.m, fromSocket: "Value", to: c.r, toSocket: "Value")))
    }

    func testOneSourceFeedingTwoInnerSocketsMakesOnePin() throws {
        var c = chain()
        let v = c.v
        c.graph.links.removeAll { $0.from == v }
        c.graph.links.append(NodeLink(from: c.n, fromSocket: "Value", to: c.m, toSocket: "A"))
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let g = try XCTUnwrap(grouped.graph.node(grouped.group))
        XCTAssertEqual(g.spec.inputs.map(\.name), ["A"])
        let inner = try XCTUnwrap(g.subgraph)
        let gi = try XCTUnwrap(inner.nodes.first { $0.kind == .groupInputs })
        XCTAssertTrue(inner.links.contains(NodeLink(from: gi.id, fromSocket: "A", to: c.m, toSocket: "A")))
        XCTAssertTrue(inner.links.contains(NodeLink(from: gi.id, fromSocket: "A", to: c.m, toSocket: "B")))
        XCTAssertEqual(grouped.graph.links.filter { $0.to == g.id }.count, 1)
    }

    func testGroupSkipsOutput() {
        let c = chain()
        XCTAssertNil(GraphEditing.group([c.out], in: c.graph))
        XCTAssertNil(GraphEditing.group([UUID()], in: c.graph))
    }

    func testUngroupRestoresGraph() throws {
        let c = chain()
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let back = GraphEditing.ungroup(grouped.group, in: grouped.graph)
        XCTAssertEqual(Set(back.nodes.map(\.id)), Set(c.graph.nodes.map(\.id)))
        XCTAssertEqual(Set(back.links), Set(c.graph.links))
        for n in c.graph.nodes {
            let p = try XCTUnwrap(back.node(n.id)).position
            XCTAssertLessThanOrEqual(abs(p.x - n.position.x), 1)
            XCTAssertLessThanOrEqual(abs(p.y - n.position.y), 1)
        }
        // A non-group id leaves the graph unchanged.
        XCTAssertEqual(GraphEditing.ungroup(c.m, in: c.graph), c.graph)
    }

    func testUngroupWritesTypedInValueIntoTargets() throws {
        let c = chain()
        var grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let gid = grouped.group
        grouped.graph.links.removeAll { $0.to == gid && $0.toSocket == "A" }
        let gi = grouped.graph.nodes.firstIndex { $0.id == gid }!
        grouped.graph.nodes[gi].inputValues["A"] = .float(0.7)
        let back = GraphEditing.ungroup(gid, in: grouped.graph)
        XCTAssertEqual(back.node(c.m)?.inputValues["A"], .float(0.7))
        XCTAssertNil(back.link(into: c.m, socket: "A"))
        XCTAssertNotNil(back.link(into: c.m, socket: "B"))
    }

    func testUngroupWithoutPinNodesKeepsInnerNodes() throws {
        let c = chain()
        var grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let gi = grouped.graph.nodes.firstIndex { $0.id == grouped.group }!
        var sub = try XCTUnwrap(grouped.graph.nodes[gi].subgraph)
        sub.nodes.removeAll { $0.kind == .groupInputs || $0.kind == .groupOutputs }
        let kept = sub
        sub.links.removeAll { kept.node($0.from) == nil || kept.node($0.to) == nil }
        grouped.graph.nodes[gi].subgraph = sub
        let back = GraphEditing.ungroup(grouped.group, in: grouped.graph)
        XCTAssertNotNil(back.node(c.m))
        XCTAssertNil(back.node(grouped.group))
        for l in back.links {
            XCTAssertNotNil(back.node(l.from))
            XCTAssertNotNil(back.node(l.to))
        }
    }

    func testDuplicateSelectionCopiesInnerWires() {
        let c = chain()
        let d = GraphEditing.duplicateSelection([c.m, c.r, c.out], in: c.graph)
        XCTAssertEqual(d.graph.nodes.count, c.graph.nodes.count + 2)
        XCTAssertEqual(d.ids.count, 2)
        let newLinks = d.graph.links.filter { d.ids.contains($0.from) || d.ids.contains($0.to) }
        XCTAssertEqual(newLinks.count, 1)
        XCTAssertTrue(newLinks.allSatisfy { d.ids.contains($0.from) && d.ids.contains($0.to) })
        XCTAssertFalse(d.graph.links.contains { ($0.from == c.v || $0.from == c.n) && d.ids.contains($0.to) })
        let m2 = d.graph.nodes.first { d.ids.contains($0.id) && $0.kind == .math }
        XCTAssertEqual(m2?.position, SIMD2<Float>(264, 64))
    }

    func testDuplicateSelectionGivesGroupFreshInnerIDs() throws {
        let c = chain()
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let d = GraphEditing.duplicateSelection([grouped.group], in: grouped.graph)
        let copy = try XCTUnwrap(d.graph.nodes.first { d.ids.contains($0.id) })
        let inner = try XCTUnwrap(copy.subgraph)
        XCTAssertNil(inner.node(c.m))
        XCTAssertEqual(inner.nodes.count, 4)
    }

    func testMoveNodesByDelta() {
        let c = chain()
        let g = GraphEditing.move(c.graph, nodes: [c.m, c.r], by: SIMD2<Float>(10, -5))
        XCTAssertEqual(g.node(c.m)?.position, SIMD2<Float>(250, 35))
        XCTAssertEqual(g.node(c.r)?.position, SIMD2<Float>(490, 75))
        XCTAssertEqual(g.node(c.v)?.position, c.graph.node(c.v)?.position)
    }

    func testRemoveGroupPinDropsBothSides() throws {
        let c = chain()
        var grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let gid = grouped.group
        let gIndex = grouped.graph.nodes.firstIndex { $0.id == gid }!
        grouped.graph.nodes[gIndex].inputValues["B"] = .float(0.2)
        let g = GraphEditing.removeGroupPin(at: [gid], isInput: true, name: "B", in: grouped.graph)
        XCTAssertFalse(g.links.contains { $0.to == gid && $0.toSocket == "B" })
        let inner = try XCTUnwrap(g.subgraph(at: [gid]))
        let gi = try XCTUnwrap(inner.nodes.first { $0.kind == .groupInputs })
        XCTAssertFalse(inner.links.contains { $0.from == gi.id && $0.fromSocket == "B" })
        XCTAssertEqual(g.node(gid)?.spec.inputs.map(\.name), ["A"])
        XCTAssertNil(g.node(gid)?.inputValues["B"])
        XCTAssertTrue(inner.links.contains { $0.from == gi.id && $0.fromSocket == "A" })
    }

    func testRenameGroupPinFollowsLinks() throws {
        let c = chain()
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let gid = grouped.group
        let g = GraphEditing.renameGroupPin(at: [gid], isInput: true, from: "A", to: "Base", in: grouped.graph)
        XCTAssertTrue(g.links.contains(NodeLink(from: c.v, fromSocket: "Value", to: gid, toSocket: "Base")))
        let inner = try XCTUnwrap(g.subgraph(at: [gid]))
        let gi = try XCTUnwrap(inner.nodes.first { $0.kind == .groupInputs })
        XCTAssertTrue(inner.links.contains(NodeLink(from: gi.id, fromSocket: "Base", to: c.m, toSocket: "A")))
        XCTAssertEqual(g.node(gid)?.spec.inputs.map(\.name), ["Base", "B"])
        let dup = GraphEditing.renameGroupPin(at: [gid], isInput: true, from: "A", to: "B", in: grouped.graph)
        XCTAssertEqual(dup.node(gid)?.spec.inputs.map(\.name), ["B 2", "B"])
        XCTAssertTrue(dup.links.contains(NodeLink(from: c.v, fromSocket: "Value", to: gid, toSocket: "B 2")))
    }

    func testAddGroupPinAndUniqueNames() throws {
        XCTAssertEqual(GraphEditing.uniquePinName("A", existing: ["B"]), "A")
        XCTAssertEqual(GraphEditing.uniquePinName("A", existing: ["A", "A 2"]), "A 3")
        let c = chain()
        let grouped = try XCTUnwrap(GraphEditing.group([c.m, c.r], in: c.graph))
        let g = GraphEditing.addGroupPin(at: [grouped.group], isInput: false, name: "Color", type: .color, in: grouped.graph)
        let outs = try XCTUnwrap(g.subgraph(at: [grouped.group])?.nodes.first { $0.kind == .groupOutputs }?.pins)
        XCTAssertEqual(outs.map(\.name), ["Color", "Color 2"])
        XCTAssertEqual(outs.last?.defaultValue, SIMD4<Float>(0, 0, 0, 1))
        XCTAssertEqual(outs.last?.editable, true)
    }

    func testFirstCompatibleInputPrefersSameType() {
        func node(_ k: NodeKind) -> GraphNode { GraphNode(id: UUID(), kind: k, position: .zero, params: [:], exposed: []) }
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node(.colorRamp), for: .value), "Value")
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node(.noise), for: .color), "Coords")
        XCTAssertEqual(GraphEditing.firstCompatibleInput(of: node(.blend), for: .color), "A")
        XCTAssertEqual(GraphEditing.firstCompatibleOutput(of: node(.image), for: .value), "Alpha")
        XCTAssertNil(GraphEditing.firstCompatibleOutput(of: node(.output), for: .value))
    }

    // MARK: - Preview any output pin

    func testResolveComponentOutput() throws {
        var g = NodeGraph.empty()
        let image = g.add(.image, at: .zero)
        g.splitPin(image, "Color", isInput: false)
        let r = try XCTUnwrap(g.expandedForEvaluation().resolve(OutputRef(node: image, socket: "Color.r")))
        XCTAssertEqual(r.node, UUID.derived(from: image, salt: "out:Color"))
        XCTAssertEqual(r.index, 0)
        let a = try XCTUnwrap(g.expandedForEvaluation().resolve(OutputRef(node: image, socket: "Color.a")))
        XCTAssertEqual(a.index, 3)
        // Not split: no component to preview.
        var plain = NodeGraph.empty()
        let other = plain.add(.image, at: .zero)
        XCTAssertNil(plain.expandedForEvaluation().resolve(OutputRef(node: other, socket: "Color.r")))
    }

    func testResolveSecondOutput() throws {
        var g = NodeGraph.empty()
        let bricks = g.add(.bricks, at: .zero)
        let r = try XCTUnwrap(g.expandedForEvaluation().resolve(OutputRef(node: bricks, socket: "Cell")))
        XCTAssertEqual(r.node, bricks)
        XCTAssertEqual(r.index, 1)
        XCTAssertNil(g.expandedForEvaluation().resolve(OutputRef(node: bricks, socket: "Nope")))
        XCTAssertNil(g.expandedForEvaluation().resolve(OutputRef(node: UUID(), socket: "Value")))
    }

    func testResolveGroupOutput() throws {
        let f = fixture()
        let r = try XCTUnwrap(f.graph.expandedForEvaluation().resolve(OutputRef(node: f.g, socket: "Color")))
        XCTAssertEqual(r.node, UUID.flat(f.r, group: f.g))
        XCTAssertEqual(r.index, 0)
    }

    func testResolveComponentOutputInsideGroups() throws {
        // A split Image inside G, and G inside H: the component resolves to the flattened hidden split.
        var image = GraphNode(id: UUID(), kind: .image, position: .zero, params: [:], exposed: [])
        image.split = ["out:Color"]
        let g = GraphNode.makeGroup(name: "Group", subgraph: NodeGraph(nodes: [image], links: [], images: [:]), at: .zero)
        var root = NodeGraph.empty()
        root.nodes.append(g)
        let e = root.expandedForEvaluation()
        let hidden = UUID.flat(UUID.derived(from: image.id, salt: "out:Color"), group: g.id)
        XCTAssertEqual(e.graph.node(hidden)?.kind, .splitColor)
        let r = try XCTUnwrap(e.resolve(OutputRef(node: NodeGraph.flatID(image.id, path: [g.id]), socket: "Color.g")))
        XCTAssertEqual(r.node, hidden)
        XCTAssertEqual(r.index, 1)

        let h = GraphNode.makeGroup(name: "Group", subgraph: NodeGraph(nodes: [g], links: [], images: [:]), at: .zero)
        var nested = NodeGraph.empty()
        nested.nodes.append(h)
        let ne = nested.expandedForEvaluation()
        let deep = try XCTUnwrap(ne.resolve(OutputRef(node: NodeGraph.flatID(image.id, path: [h.id, g.id]),
                                                     socket: "Color.r")))
        XCTAssertEqual(deep.node, NodeGraph.flatID(UUID.derived(from: image.id, salt: "out:Color"), path: [h.id, g.id]))
        XCTAssertEqual(ne.graph.node(deep.node)?.kind, .splitColor)
        XCTAssertEqual(deep.index, 0)
    }

    func testPreviewAllocatesUnreadSocket() {
        var g = NodeGraph.empty()
        let bricks = g.add(.bricks, at: .zero)
        let order = g.fullEvaluationOrder()
        let plain = NodeEvaluator.socketsToAllocate(graph: g, order: order, preview: nil)
        XCTAssertNotNil(plain[NodeEvaluator.SocketKey(node: bricks, socket: 0)])
        XCTAssertNil(plain[NodeEvaluator.SocketKey(node: bricks, socket: 1)])
        let previewed = NodeEvaluator.socketsToAllocate(graph: g, order: order, preview: (bricks, 1))
        XCTAssertNotNil(previewed[NodeEvaluator.SocketKey(node: bricks, socket: 1)])
    }

    /// A group whose input pin `P` is wired straight to its output pin `P`.
    private func passThroughGroup(_ type: SocketType) -> GraphNode {
        var gi = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        gi.pins = [GroupPin(name: "P", type: type, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: true)]
        var go = GraphNode(id: UUID(), kind: .groupOutputs, position: .zero, params: [:], exposed: [])
        go.pins = [GroupPin(name: "P", type: type, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: false)]
        let inner = NodeGraph(nodes: [gi, go],
                              links: [NodeLink(from: gi.id, fromSocket: "P", to: go.id, toSocket: "P")],
                              images: [:])
        return GraphNode.makeGroup(name: "Group", subgraph: inner, at: .zero)
    }

    func testInnerPassThroughAliasNamesOuterSource() {
        // Root: Noise N -> G.P -> Output.Roughness; inside G: Group inputs.P -> G2.P -> Group outputs.P,
        // and G2 passes P straight through.
        let g2 = passThroughGroup(.value)
        var gi = GraphNode(id: UUID(), kind: .groupInputs, position: .zero, params: [:], exposed: [])
        gi.pins = [GroupPin(name: "P", type: .value, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: true)]
        var go = GraphNode(id: UUID(), kind: .groupOutputs, position: .zero, params: [:], exposed: [])
        go.pins = [GroupPin(name: "P", type: .value, defaultValue: SIMD4<Float>(0, 0, 0, 1), editable: false)]
        let inner = NodeGraph(nodes: [gi, g2, go],
                              links: [NodeLink(from: gi.id, fromSocket: "P", to: g2.id, toSocket: "P"),
                                      NodeLink(from: g2.id, fromSocket: "P", to: go.id, toSocket: "P")],
                              images: [:])
        let grp = GraphNode.makeGroup(name: "Group", subgraph: inner, at: .zero)
        var root = NodeGraph.empty()
        let out = root.outputNode!.id
        let n = root.add(.noise, at: .zero)
        root.nodes.append(grp)
        root.links.append(NodeLink(from: n, fromSocket: "Value", to: grp.id, toSocket: "P"))
        root.links.append(NodeLink(from: grp.id, fromSocket: "P", to: out, toSocket: "Roughness"))
        let ex = root.expandedForEvaluation()
        let source = OutputRef(node: n, socket: "Value")
        XCTAssertEqual(ex.outputAlias[OutputRef(node: grp.id, socket: "P")], source)
        XCTAssertEqual(ex.outputAlias[OutputRef(node: UUID.flat(g2.id, group: grp.id), socket: "P")], source)
        XCTAssertTrue(ex.graph.links.contains(NodeLink(from: n, fromSocket: "Value", to: out, toSocket: "Roughness")))
        // Every alias names a node of the flattened graph.
        for v in ex.outputAlias.values { XCTAssertNotNil(ex.graph.node(v.node)) }
    }

    func testAliasToRemovedGroupIsDropped() {
        // Root: G2 (its output unfed inside) -> G1 (passes Color straight through). G1 comes first,
        // so its alias is made while G2 is still a node at this level.
        let g1 = passThroughGroup(.color)
        var f = fixture()
        let goID = f.go
        let gi = f.graph.nodes.firstIndex { $0.id == f.g }!
        f.graph.nodes[gi].subgraph?.links.removeAll { $0.to == goID }
        let g2 = f.graph.node(f.g)!
        var root = NodeGraph.empty()
        root.nodes.append(g1)
        root.nodes.append(g2)
        root.links.append(NodeLink(from: g2.id, fromSocket: "Color", to: g1.id, toSocket: "P"))
        let ex = root.expandedForEvaluation()
        XCTAssertNil(ex.outputAlias[OutputRef(node: g1.id, socket: "P")])
        for v in ex.outputAlias.values { XCTAssertNotNil(ex.graph.node(v.node)) }
    }
}
