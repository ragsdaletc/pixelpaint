import XCTest
@testable import PixelPaint

final class NodePresetTests: XCTestCase {
    private var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("presets-" + UUID().uuidString)
        NodePresetStore.directoryOverride = tmp
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        NodePresetStore.directoryOverride = nil
        super.tearDown()
    }

    func testSaveLoadDelete() throws {
        let p = NodePreset(id: UUID(), name: "Mine", graph: NodeGraph.empty(), builtIn: false)
        try NodePresetStore.save(p)
        XCTAssertTrue(NodePresetStore.load().contains(p))
        NodePresetStore.delete(p.id)
        XCTAssertFalse(NodePresetStore.load().contains(where: { $0.id == p.id }))
    }

    func testBuiltInsCannotBeDeleted() throws {
        let starter = NodeStarters.all[0]
        try NodePresetStore.save(starter)
        NodePresetStore.delete(starter.id)
        XCTAssertTrue(NodeStarters.all.contains(where: { $0.id == starter.id }))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        XCTAssertTrue(files.isEmpty)
        XCTAssertTrue(NodePresetStore.load().contains(where: { $0.id == starter.id }))
    }

    func testGraphForNewLayerUnassignsLayers() {
        var g = NodeGraph.empty()
        let n = g.add(.layerInput, at: .zero)
        let target = UUID()
        if let i = g.nodes.firstIndex(where: { $0.id == n }) {
            g.nodes[i].params["layer"] = .layer(target)
        }
        let p = NodePreset(id: UUID(), name: "L", graph: g, builtIn: false)
        let out = p.graphForNewLayer()
        let ids = Set(g.nodes.map { $0.id })
        XCTAssertTrue(out.nodes.allSatisfy { !ids.contains($0.id) })
        let li = out.nodes.first { $0.kind == .layerInput }
        XCTAssertEqual(li?.params["layer"], .layer(nil))
    }

    func testStartersAreValidGraphs() {
        XCTAssertEqual(NodeStarters.all.count, 8)
        XCTAssertEqual(Set(NodeStarters.all.map { $0.id }).count, 8)
        for s in NodeStarters.all {
            XCTAssertTrue(s.builtIn)
            XCTAssertNotNil(s.graph.outputNode, s.name)
            XCTAssertFalse(s.graph.evaluationOrder().isEmpty, s.name)
            var exposedCount = 0
            for n in s.graph.nodes {
                for key in n.exposed {
                    exposedCount += 1
                    let parts = key.split(separator: "/").map(String.init)
                    XCTAssertEqual(parts.count, 2, key)
                    XCTAssertEqual(parts[0], n.id.uuidString, key)
                    XCTAssertTrue(n.kind.spec.params.contains(where: { $0.name == parts[1] }), key)
                }
            }
            XCTAssertGreaterThan(exposedCount, 0, s.name)
            for l in s.graph.links {
                var trial = s.graph
                trial.links.removeAll { $0 == l }
                XCTAssertNoThrow(try trial.connect(l), s.name)
            }
        }
    }

    // MARK: - Starter structure

    func testStartersUseOnlyListedOrInternalKinds() throws {
        for s in NodeStarters.all {
            let back = try JSONDecoder().decode(NodeGraph.self, from: JSONEncoder().encode(s.graph))
            XCTAssertEqual(back.nodes.count, s.graph.nodes.count, s.name)
            for n in s.graph.nodes {
                XCTAssertTrue(n.kind.spec.listed, "\(s.name): \(n.kind)")
            }
        }
    }

    func testStarterLinksAreValid() throws {
        for s in NodeStarters.all {
            var rebuilt = s.graph
            rebuilt.links = []
            for l in s.graph.links {
                do {
                    try rebuilt.connect(l)
                } catch {
                    XCTFail("\(s.name): \(l) failed with \(error)")
                }
            }
            XCTAssertEqual(rebuilt.links.count, s.graph.links.count, s.name)
            let expanded = s.graph.expandedForEvaluation().graph
            for l in expanded.links {
                XCTAssertNotNil(expanded.node(l.from), s.name)
                XCTAssertNotNil(expanded.node(l.to), s.name)
            }
            XCTAssertTrue(expanded.nodes.allSatisfy { $0.split.isEmpty }, s.name)
        }
    }

    func testStartersReachOutput() {
        for s in NodeStarters.all {
            let order = Set(s.graph.evaluationOrder())
            for n in s.graph.nodes {
                XCTAssertTrue(order.contains(n.id), "\(s.name): \(n.kind)")
            }
            let expanded = s.graph.expandedForEvaluation().graph
            XCTAssertEqual(Set(expanded.evaluationOrder()), Set(expanded.nodes.map { $0.id }), s.name)
        }
    }

    func testNewStartersPresent() {
        let names = NodeStarters.all.map { $0.name }
        for name in ["Wood grain", "Tile grid", "Radial ornament"] {
            XCTAssertTrue(names.contains(name), name)
        }
    }

    func testMossReadsSplitNormalComponent() throws {
        let moss = try XCTUnwrap(NodeStarters.all.first { $0.name == "Moss on top faces" })
        let normal = try XCTUnwrap(moss.graph.nodes.first { $0.kind == .normal })
        XCTAssertTrue(normal.split.contains("out:Vector"))
        XCTAssertTrue(moss.graph.links.contains { $0.from == normal.id && $0.fromSocket == "Vector.y" })
    }

    // MARK: - Save under an existing name

    private func mine() -> [NodePreset] {
        NodePresetStore.load().filter { !$0.builtIn }
    }

    func testSavingUnderYourPresetNameReplacesIt() throws {
        let doc = PaintDocument()
        var g = NodeGraph.empty()
        doc.saveNodePreset(named: "Rust", graph: g)
        let first = try XCTUnwrap(mine().first)
        g.add(.value, at: .zero)
        doc.saveNodePreset(named: "rust ", graph: g)
        let after = mine()
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.id, first.id)
        XCTAssertEqual(after.first?.graph, g)
    }

    func testSavingUnderAStarterNameAddsANumber() throws {
        let starter = try XCTUnwrap(NodeStarters.all.first)
        let p = NodePresetStore.preset(named: starter.name, graph: NodeGraph.empty(), existing: NodePresetStore.load())
        XCTAssertEqual(p.name, starter.name + " 2")
        XCTAssertFalse(p.builtIn)
        XCTAssertNotEqual(p.id, starter.id)

        let doc = PaintDocument()
        doc.saveNodePreset(named: starter.name, graph: NodeGraph.empty())
        XCTAssertEqual(mine().map { $0.name }, [starter.name + " 2"])
        XCTAssertTrue(NodePresetStore.load().contains { $0.id == starter.id && $0.name == starter.name })
    }

    func testOldPresetFileIsSkipped() throws {
        let old = NodePreset(id: UUID(), name: "Old", graph: NodeGraph.empty(), builtIn: false)
        let kept = NodePreset(id: UUID(), name: "New", graph: NodeGraph.empty(), builtIn: false)
        try NodePresetStore.save(old)
        try NodePresetStore.save(kept)
        let url = tmp.appendingPathComponent(old.id.uuidString + ".json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var graph = obj["graph"] as! [String: Any]
        graph.removeValue(forKey: "format")
        obj["graph"] = graph
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        let all = NodePresetStore.load()
        XCTAssertFalse(all.contains { $0.id == old.id })
        XCTAssertTrue(all.contains { $0.id == kept.id })
    }

    // MARK: Custom nodes

    private func withCustomDir(_ body: () throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("custom-" + UUID().uuidString)
        CustomNodeStore.directoryOverride = dir
        defer {
            try? FileManager.default.removeItem(at: dir)
            CustomNodeStore.directoryOverride = nil
        }
        try body()
    }

    /// A root graph holding a group with an Image node and a Layer input inside.
    private func groupFixture(image: UUID) -> (root: NodeGraph, group: GraphNode, imageNode: UUID, layerNode: UUID) {
        var sub = NodeGraph(nodes: [], links: [], images: [:])
        let img = sub.add(.image, at: .zero)
        let lay = sub.add(.layerInput, at: .zero)
        for i in sub.nodes.indices {
            if sub.nodes[i].id == img { sub.nodes[i].params["image"] = .image(image) }
            if sub.nodes[i].id == lay { sub.nodes[i].params["layer"] = .layer(UUID()) }
        }
        var root = NodeGraph.empty()
        let gid = root.add(.group, at: .zero)
        let gi = root.nodes.firstIndex { $0.id == gid }!
        root.nodes[gi].subgraph = sub
        root.images[image] = Data([1, 2, 3])
        return (root, root.nodes[gi], img, lay)
    }

    func testCustomNodeRoundTrip() throws {
        try withCustomDir {
            let f = groupFixture(image: UUID())
            let c = CustomNode.make(name: "Mine", group: f.group, from: f.root)
            XCTAssertEqual(c.node.name, "Mine")
            try CustomNodeStore.save(c)
            let loaded = CustomNodeStore.load()
            XCTAssertEqual(loaded, [c])
            XCTAssertEqual(loaded.first?.name, "Mine")
        }
    }

    func testCustomNodeCarriesImages() {
        let image = UUID()
        let f = groupFixture(image: image)
        let c = CustomNode.make(name: "Img", group: f.group, from: f.root)
        XCTAssertEqual(c.images[image], Data([1, 2, 3]))
        let out = NodeGraph.empty().inserting(c, at: .zero).graph
        XCTAssertEqual(out.images[image], Data([1, 2, 3]))
    }

    func testInsertsAreIndependentCopies() {
        let f = groupFixture(image: UUID())
        let c = CustomNode.make(name: "Copy", group: f.group, from: f.root)
        let first = NodeGraph.empty().inserting(c, at: .zero)
        let second = first.graph.inserting(c, at: SIMD2<Float>(5, 5))
        let a = second.graph.node(first.id)!
        let b = second.graph.node(second.id)!
        XCTAssertEqual(b.position, SIMD2<Float>(5, 5))
        let original = Set([c.node.id] + c.node.subgraph!.nodes.map { $0.id })
        let idsA = Set([a.id] + a.subgraph!.nodes.map { $0.id })
        let idsB = Set([b.id] + b.subgraph!.nodes.map { $0.id })
        XCTAssertTrue(idsA.isDisjoint(with: idsB))
        XCTAssertTrue(idsA.isDisjoint(with: original))
        XCTAssertTrue(idsB.isDisjoint(with: original))
        var g = second.graph
        let ai = g.nodes.firstIndex { $0.id == a.id }!
        let ii = g.nodes[ai].subgraph!.nodes.firstIndex { $0.kind == .image }!
        g.nodes[ai].subgraph!.nodes[ii].params["tile"] = .bool(false)
        let other = g.node(b.id)!.subgraph!.nodes.first { $0.kind == .image }!
        XCTAssertEqual(other.params["tile"], second.graph.node(b.id)!.subgraph!.nodes.first { $0.kind == .image }!.params["tile"])
        XCTAssertNotEqual(g.node(a.id)!.subgraph!.nodes[ii].params["tile"], other.params["tile"])
    }

    func testInsertResetsLayerInputs() {
        let f = groupFixture(image: UUID())
        let c = CustomNode.make(name: "L", group: f.group, from: f.root)
        let out = NodeGraph.empty().inserting(c, at: .zero)
        let li = out.graph.node(out.id)!.subgraph!.nodes.first { $0.kind == .layerInput }
        XCTAssertEqual(li?.params["layer"], .layer(nil))
    }

    func testRenameAndDelete() throws {
        try withCustomDir {
            let f = groupFixture(image: UUID())
            let c = CustomNode.make(name: "Old", group: f.group, from: f.root)
            try CustomNodeStore.save(c)
            try CustomNodeStore.rename(c.id, to: "New")
            XCTAssertEqual(CustomNodeStore.load().first?.name, "New")
            XCTAssertEqual(CustomNodeStore.load().first?.node.name, "New")
            CustomNodeStore.delete(c.id)
            XCTAssertTrue(CustomNodeStore.load().isEmpty)
        }
    }
}
