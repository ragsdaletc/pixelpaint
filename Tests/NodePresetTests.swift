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
        XCTAssertEqual(NodeStarters.all.count, 5)
        XCTAssertEqual(Set(NodeStarters.all.map { $0.id }).count, 5)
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
}
