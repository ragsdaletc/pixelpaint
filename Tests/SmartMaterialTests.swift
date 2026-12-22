import XCTest
@testable import PixelPaint

final class SmartMaterialTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func testIndependentGroupsAndReferences() throws {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        let paint = LayerNode.paint(name: "Paint", width: m.width, height: m.height)
        var graph = NodeGraph.empty()
        for id in [paint.id, UUID()] {
            let input = graph.add(.layerInput, at: .zero)
            let index = try XCTUnwrap(graph.nodes.firstIndex { $0.id == input })
            graph.nodes[index].params["layer"] = .layer(id)
        }
        let reader = LayerNode.nodeLayer(name: "Reader", graph: graph, width: m.width, height: m.height)
        let group = LayerNode.group(name: "Original", children: [reader, paint])
        try SmartMaterial.save(ProjectFile.snapshot(doc, preset: group), named: "Stone", in: folder)
        let preset = try XCTUnwrap(SmartMaterial.list(in: folder).first)
        XCTAssertEqual(preset.name, "Stone")
        let count = m.layers.count
        try doc.applySmartMaterial(preset)
        let first = try XCTUnwrap(m.activeLayer)
        let inputs = try XCTUnwrap(first.children[0].nodeGraph).nodes.filter { $0.kind == .layerInput }
        XCTAssertEqual(inputs[0].params["layer"], .layer(first.children[1].id))
        XCTAssertEqual(inputs[1].params["layer"], .layer(nil))
        XCTAssertNotEqual(first.children[1].id, paint.id)
        try doc.applySmartMaterial(preset)
        let second = try XCTUnwrap(m.activeLayer)
        XCTAssertNotEqual(first.children[1].id, second.children[1].id)
        XCTAssertFalse(first.children[1].images[.baseColor] === second.children[1].images[.baseColor])
        doc.performUndo()
        XCTAssertEqual(m.layers.count, count + 1)
        doc.performUndo()
        XCTAssertEqual(m.layers.count, count)
    }

    func testMaskedTextureAcrossSizes() throws {
        let doc = PaintDocument()
        doc.addTextureFill()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        doc.assignSource(PixelImage(width: 8, height: 4, fill: SIMD4(repeating: 255)), channel: .baseColor, layer: id)
        doc.attachMaskGraph(.empty(), to: id)
        doc.setMaskEverywhere(show: false)
        let layer = try XCTUnwrap(m.activeLayer)
        try SmartMaterial.save(ProjectFile.snapshot(doc, preset: layer), named: "Texture", in: folder)
        doc.resizeActive(width: 16, height: 16)
        let preset = try XCTUnwrap(SmartMaterial.list(in: folder).first)
        try doc.applySmartMaterial(preset)
        let child = try XCTUnwrap(m.activeLayer?.children.first)
        XCTAssertEqual(child.sources[.baseColor]?.width, 8)
        XCTAssertEqual(child.images[.baseColor]?.width, 16)
        XCTAssertEqual(child.procedural?.corrections.height, 16)
        XCTAssertEqual(child.resolvedMask?.get(0, 0).x, 0)
    }
}

extension SmartMaterialTests {
    func testStartersControlsAndExchange() throws {
        let doc = PaintDocument()
        let items = try SmartMaterial.starters(doc, in: folder)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(try SmartMaterial.starters(doc, in: folder).map(\.id), items.map(\.id))
        for item in items {
            XCTAssertTrue(item.builtIn)
            let root = try XCTUnwrap(item.read().layers.first)
            XCTAssertFalse(root.parameterLayers.isEmpty, item.name)
            XCTAssertNotNil(MaterialPreview.image(item))
        }
        let original = items[0]
        try SmartMaterial.importFile(original.id, in: folder)
        let copy = try XCTUnwrap(SmartMaterial.list(in: folder).first)
        XCTAssertFalse(copy.builtIn)
        XCTAssertEqual(copy.name, original.name)
        XCTAssertEqual(try Data(contentsOf: copy.id), try Data(contentsOf: original.id))
        copy.favorite = true
        copy.category = "Other"
        let reopened = try XCTUnwrap(SmartMaterial.list(in: folder).first)
        XCTAssertTrue(reopened.favorite)
        XCTAssertEqual(reopened.category, "Other")
        try doc.applySmartMaterial(copy)
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.parameterLayers.count, 1)
    }

    func testInvalidMaterialIsNotInstalled() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("broken.ppmat")
        try Data([1, 2, 3]).write(to: file)
        XCTAssertThrowsError(try SmartMaterial.importFile(file, in: folder))
        XCTAssertEqual(try SmartMaterial.list(in: folder).count, 1)
    }
}
