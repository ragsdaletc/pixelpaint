import XCTest
@testable import PixelPaint

/// A material's shader as part of the document: undo, saving, the library and the node workspace.
extension ShaderTests {
    private var glow: ShaderGraph { ShaderGraph(graph: ShaderStarters.all[0].graph.withFreshIDs()) }

    func testShaderIsUndone() {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        XCTAssertNil(m.shader)
        let shader = glow
        doc.setShader(shader, for: m)
        XCTAssertEqual(m.shader, shader)
        doc.setShader(nil, for: m)
        XCTAssertNil(m.shader)
        doc.performUndo()
        XCTAssertEqual(m.shader, shader)
        doc.performUndo()
        XCTAssertNil(m.shader)
        doc.performRedo()
        XCTAssertEqual(m.shader, shader)
    }

    func testStarredValueIsOneUndoStep() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        doc.setShader(glow, for: m)
        let rim = try XCTUnwrap(m.shader?.graph.nodes.first { $0.kind == .fresnel }?.id)
        for x: Float in [0.2, 0.3, 0.4] { doc.setShaderValue(m, node: rim, param: "in:Width", .float(x), live: true) }
        doc.endExposedParamDrag()
        XCTAssertEqual(m.shader?.graph.node(rim)?.inputValues["Width"], .float(0.4))
        doc.performUndo()
        XCTAssertEqual(m.shader?.graph.node(rim)?.inputValues["Width"], .float(0.5))
        doc.performUndo()
        XCTAssertNil(m.shader)
    }

    func testShaderIsSavedWithTheProject() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        var shader = glow
        shader.on = false
        doc.setShader(shader, for: m)
        let back = try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(doc)))
        XCTAssertEqual(back.materials[doc.activeMaterial].shader, shader)
        let plain = PaintDocument()
        XCTAssertNil(try ProjectFile.decode(ProjectFile.encode(ProjectFile.snapshot(plain))).materials[0].shader)
        XCTAssertEqual(m.independentCopy("Copy").shader, shader)
    }

    func testWorkspaceKeepsAShaderOnlyWhenItChanged() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        doc.openShaderWorkspace(m)
        XCTAssertEqual(doc.editingShader, m.id)
        XCTAssertNil(doc.editingNodeLayer)
        XCTAssertEqual(m.shader?.isPlain, true)
        doc.closeNodeWorkspace()
        XCTAssertNil(m.shader)
        XCTAssertNil(doc.editingNodes)

        doc.openShaderWorkspace(m)
        let model = NodeWorkspaceModel(doc: doc, target: .shader(m.id))
        XCTAssertEqual(model.layerName, m.name + " \u{203A} Shader")
        model.add(.fresnel, at: .zero)
        let rim = try XCTUnwrap(model.selection), out = try XCTUnwrap(model.graph.outputNode?.id)
        var g = model.graph
        try g.connect(NodeLink(from: rim, fromSocket: "Value", to: out, toSocket: "Emissive"))
        model.apply(g, changed: [out])
        XCTAssertEqual(m.shader?.graph, model.graph)
        model.undo()
        XCTAssertNotNil(m.shader?.graph.link(into: out, socket: "Emissive"), "The layers are connected again")
        XCTAssertNotEqual(m.shader?.graph.link(into: out, socket: "Emissive")?.from, rim)
        model.redo()
        doc.closeNodeWorkspace()
        XCTAssertEqual(m.shader?.graph.link(into: out, socket: "Emissive")?.from, rim)
        doc.performUndo()
        XCTAssertNil(m.shader, "Everything done in the workspace is one step")
    }

    func testNodesThatNeedAPictureAreRefused() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        doc.openShaderWorkspace(m)
        let model = NodeWorkspaceModel(doc: doc, target: .shader(m.id))
        let count = model.graph.nodes.count
        model.add(.blur, at: .zero)
        XCTAssertEqual(model.graph.nodes.count, count)
        model.add(.noise, at: .zero)
        XCTAssertEqual(model.graph.nodes.count, count + 1)
        // The same for a group or a copy that holds one.
        var inner = NodeGraph(nodes: [], links: [], images: [:])
        inner.add(.blur, at: .zero)
        XCTAssertNotNil(inner.unusable(in: .material))
        doc.nodeClipboard = inner
        model.paste(at: .zero)
        XCTAssertEqual(model.graph.nodes.count, count + 1)
        doc.closeNodeWorkspace()

        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(m.activeLayerID)
        let layers = NodeWorkspaceModel(doc: doc, layerID: layer)
        let before = layers.graph.nodes.count
        layers.add(.fresnel, at: .zero)
        XCTAssertEqual(layers.graph.nodes.count, before)
    }

    func testWheelAndBrowserShowTheRightNodes() {
        func kinds(_ slice: WheelSlice, _ use: GraphUse) -> [NodeKind] {
            NodeWheel.items(slice, hasOutput: true, blocked: [], custom: [], wire: nil, use: use).compactMap {
                if case .kind(let k) = $0 { return k }
                return nil
            }
        }
        XCTAssertFalse(WheelSlice.slices(for: .layer).contains(.shader))
        XCTAssertTrue(kinds(.shader, .layer).isEmpty)
        XCTAssertTrue(kinds(.shader, .material).contains(.hlsl))
        XCTAssertTrue(kinds(.adjust, .material).contains(.blur), "Shown, but dimmed")
        XCTAssertNotNil(WheelItem.kind(.blur).unusable(in: .material))
        XCTAssertNil(WheelItem.kind(.blur).unusable(in: .layer))
        for slice in WheelSlice.slices(for: .material) where slice != .myNodes {
            let items = NodeWheel.items(slice, hasOutput: true, blocked: [], custom: [], wire: nil, use: .material)
            XCTAssertEqual(NodeWheel.sections(slice, items).flatMap(\.items).count, items.count)
        }
    }

    func testShadersInTheLibrary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shaders-" + UUID().uuidString)
        NodePresetStore.directoryOverride = folder
        LibraryFavorites.store = try XCTUnwrap(UserDefaults(suiteName: "library.test." + UUID().uuidString))
        defer {
            NodePresetStore.directoryOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let doc = PaintDocument(), m = doc.activeMaterialObject
        XCTAssertEqual(try doc.libraryItems(.shaders).map(\.name), ShaderStarters.all.map(\.name))
        doc.saveNodePreset(named: "Mine", graph: glow.graph, .shader)
        XCTAssertFalse(NodePresetStore.load().contains { $0.name == "Mine" }, "Layers don't list it")
        let mine = try XCTUnwrap(doc.libraryItems(.shaders).first)
        XCTAssertEqual(mine.name, "Mine")
        XCTAssertEqual(mine.tab, .shaders)
        try doc.rename(mine, to: "Rim")
        let renamed = try XCTUnwrap(doc.libraryItems(.shaders).first)
        XCTAssertEqual(renamed.name, "Rim")
        XCTAssertNil(doc.libraryBlock(renamed, placing: false))
        try doc.use(renamed)
        XCTAssertEqual(m.shader?.graph.nodes.count, glow.graph.nodes.count)
        doc.performUndo()
        XCTAssertNil(m.shader)
        doc.openShaderWorkspace(m)
        XCTAssertNotNil(doc.libraryBlock(renamed, placing: false))
        doc.closeNodeWorkspace()
        try doc.delete(renamed)
        XCTAssertFalse(try doc.libraryItems(.shaders).contains { $0.name == "Rim" })
    }

    func testSharedFiles() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        XCTAssertThrowsError(try doc.shaderFiles(m))
        doc.setShader(glow, for: m)
        let urls = try doc.shaderFiles(m)
        XCTAssertEqual(urls.map(\.pathExtension), ["hlsl"])
        let text = try String(contentsOf: urls[0], encoding: .utf8)
        XCTAssertTrue(text.contains("struct PixelPaint") || text.contains("return"), text)
        doc.setShader(ShaderGraph(graph: ShaderStarters.all[3].graph), for: m)
        XCTAssertEqual(try doc.shaderFiles(m).map(\.lastPathComponent).count, 1)
    }

    /// A test that waits can take long enough for an autosave, which every new document after it would open.
    private func stopAutosave(_ doc: PaintDocument) {
        doc.autosaveWork?.cancel()
        doc.autosaveWork = nil
    }

    /// From a graph to something that can be drawn with, the way the view asks for it.
    func testShaderCompilesInTheBackground() throws {
        try XCTSkipUnless(NodeGPU.isAvailable)
        let doc = PaintDocument(), m = doc.activeMaterialObject
        XCTAssertNil(doc.shaders.update(m, live: false))
        doc.setShader(.starter(), for: m)
        XCTAssertNil(doc.shaders.update(m, live: false), "Nothing to do for the layers alone")
        doc.setShader(glow, for: m)
        stopAutosave(doc)
        XCTAssertNil(doc.shaders.update(m, live: false), "Not compiled yet")
        let done = expectation(for: NSPredicate { _, _ in doc.shaders.ready(m) != nil }, evaluatedWith: nil)
        wait(for: [done], timeout: 60)
        let first = try XCTUnwrap(doc.shaders.update(m, live: false))

        // A mistake keeps the last one that worked.
        var broken = try XCTUnwrap(m.shader)
        let code = broken.graph.add(.hlsl, at: .zero), out = try XCTUnwrap(broken.graph.outputNode?.id)
        let i = try XCTUnwrap(broken.graph.nodes.firstIndex { $0.id == code })
        broken.graph.nodes[i].code = "return Nothing;"
        try broken.graph.connect(NodeLink(from: code, fromSocket: "Result", to: out, toSocket: "Roughness"))
        doc.setShader(broken, for: m)
        stopAutosave(doc)
        XCTAssertTrue(doc.shaders.update(m, live: false)?.build === first.build)
        let failed = expectation(for: NSPredicate { _, _ in doc.shaders.problems[m.id] != nil }, evaluatedWith: nil)
        wait(for: [failed], timeout: 60)
        XCTAssertEqual(doc.shaders.problems[m.id]?.first?.node, code)
        XCTAssertEqual(doc.shaders.problems[m.id]?.first?.line, 1)
        XCTAssertTrue(doc.shaders.ready(m)?.build === first.build)
        XCTAssertThrowsError(try doc.shaderFiles(m))

        // One that never ends is switched off, by name.
        doc.shaders.tookTooLong([m.id])
        XCTAssertNil(doc.shaders.ready(m))
        XCTAssertTrue(doc.shaders.problems[m.id]?.first?.message.contains(m.name) == true)
        XCTAssertNil(doc.autosaveWork, "Something else scheduled an autosave")
    }
}
