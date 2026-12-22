import XCTest
@testable import PixelPaint

final class PaintGraphTests: XCTestCase {
    func testSingleSourceAndDirectStorage() throws {
        let doc = PaintDocument()
        doc.addLayer()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let original = try XCTUnwrap(m.activeLayer?.images[.baseColor])
        doc.openNodeWorkspace(id)
        var g = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let paint = try XCTUnwrap(g.paintID)
        XCTAssertEqual(g.add(.paint, at: .zero), paint)
        XCTAssertNil(GraphEditing.duplicate(paint, in: g))
        XCTAssertEqual(GraphEditing.delete([paint], in: g), g)
        XCTAssertNil(GraphEditing.group([paint], in: g))
        XCTAssertFalse(g.needsProcessing)
        XCTAssertEqual(LayerNode.wiredChannels(g), Set(Channel.allCases))
        XCTAssertTrue(m.activeLayer?.displayImages[.baseColor] === original)
        doc.closeNodeWorkspace()
        XCTAssertNil(doc.paintBlockReason())
        doc.addMask(white: false)
        XCTAssertNotNil(m.activeLayer?.nodeGraph?.maskID)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(0,0).x, 0)
        doc.removeMask()
        XCTAssertNil(m.activeLayer?.nodeGraph?.maskID)
    }

    func testProcessedChannelsKeepSourceThroughSave() throws {
        let doc = PaintDocument()
        doc.addLayer()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        doc.openNodeWorkspace(id)
        var graph = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let invert = graph.add(.invert, at: .zero)
        let paint = try XCTUnwrap(graph.paintID)
        let output = try XCTUnwrap(graph.outputNode?.id)
        try graph.connect(NodeLink(from: paint, fromSocket: "Color", to: invert, toSocket: "Color"))
        try graph.connect(NodeLink(from: invert, fromSocket: "Color", to: output, toSocket: "Color"))
        XCTAssertEqual(LayerNode.wiredChannels(graph.processingGraph), [.baseColor])
        doc.setNodeGraph(graph, layer: id, changed: [invert], undoable: false)
        doc.nodes.applyPaint([.baseColor: [UInt8](repeating: 123, count: m.width*m.height*4)],
                             coverage: [], layer: id, material: m, doc: doc)
        doc.closeNodeWorkspace()
        let restored = try ProjectFile.decode(doc.projectData()).materials[doc.activeMaterial]
        XCTAssertEqual(restored.activeLayer?.images[.baseColor]?.get(0,0).w, 0)
        XCTAssertEqual(restored.activeLayer?.displayImages[.baseColor]?.get(0,0).w, 123)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.displayImages[.baseColor]?.get(0,0).w, 0)
    }
}

extension PaintGraphTests {
    func testOpeningOldMaskKeepsPaintAndCorrections() throws {
        let doc = PaintDocument()
        doc.addLayer()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        let g = try XCTUnwrap(NodeStarters.all.first { $0.graph.hasMaskOutput }).maskGraph()
        doc.attachMaskGraph(g, to: id)
        doc.setMaskEverywhere(show: false)
        let prior = try XCTUnwrap(m.activeLayer?.procedural?.corrections)
        doc.openNodeWorkspace(id)
        let combined = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let mask = try XCTUnwrap(combined.maskID)
        XCTAssertNotNil(combined.link(into: mask, socket: "Base"))
        XCTAssertTrue(combined.processingGraph.hasMaskOutput)
        XCTAssertEqual(LayerNode.wiredChannels(combined), Set(Channel.allCases))
        XCTAssertTrue(m.activeLayer?.procedural?.corrections === prior)
        XCTAssertEqual(m.activeLayer?.resolvedMask?.get(0,0).x, 0)
        doc.closeNodeWorkspace()
        doc.removeMask()
        XCTAssertEqual(m.activeLayer?.nodeGraph?.paintID, combined.paintID)
        XCTAssertNil(m.activeLayer?.nodeGraph?.maskID)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.nodeGraph?.maskID, mask)
    }
}

extension PaintGraphTests {
    private func adjustmentGraph() throws -> LayerNode {
        var layer = LayerNode.paint(name: "Adjust", width: 1, height: 1)
        var g = NodeGraph.painting()
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.kind == .output })
        g.nodes[i].params["preserveAlpha"] = .bool(true)
        layer.nodeGraph = g
        layer.images[.baseColor]?.set(0, 0, SIMD4(255, 0, 0, 255))
        return layer
    }

    func testAdjustExistingPixelsRespectsCoverageAndOpacity() throws {
        var top = try adjustmentGraph()
        top.opacity = 0.5
        let bottom = LayerNode.paint(name: "Ink", width: 1, height: 1)
        XCTAssertEqual(Compositor.cpuSample([top, bottom], .baseColor, 0, 0), .zero)
        bottom.images[.baseColor]?.set(0, 0, SIMD4(0, 0, 255, 128))
        let result = Compositor.cpuSample([top, bottom], .baseColor, 0, 0)
        XCTAssertEqual(result.w, 128.0 / 255, accuracy: 0.001)
        XCTAssertEqual(result.x, result.z, accuracy: 0.001)
        XCTAssertEqual(result.x, result.w / 2, accuracy: 0.001)
    }

    func testOnlyProcessedAdjustmentReferencesDependOnBackdrop() throws {
        let top = try adjustmentGraph()
        let bottom = LayerNode.paint(name: "Ink", width: 1, height: 1)
        var reader = try adjustmentGraph()
        var g = NodeGraph.painting()
        let id = g.add(.layerInput, at: .zero)
        let i = try XCTUnwrap(g.nodes.firstIndex { $0.id == id })
        g.nodes[i].params["layer"] = .layer(top.id)
        reader.nodeGraph = g
        XCTAssertEqual(NodeDependencies.directReads(of: reader.id, in: [reader, top, bottom]), [top.id])
        g.nodes[i].params["source"] = .option("Processed")
        reader.nodeGraph = g
        XCTAssertEqual(NodeDependencies.directReads(of: reader.id, in: [reader, top, bottom]), [top.id, bottom.id])
        XCTAssertFalse(NodeDependencies.readable(for: bottom.id, in: [reader, top, bottom]).contains(top.id))
    }
}

extension PaintGraphTests {
    func testUpgradeKeepsGeneratorAndPaintIndependent() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let output = try XCTUnwrap(g.outputNode?.id)
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: output, toSocket: "Color"))
        var layer = LayerNode.nodeLayer(name: "Stone", graph: g, width: 2, height: 2)
        let original = try XCTUnwrap(layer.images[.baseColor])
        layer.upgradeGraphs(width: 2, height: 2, preserving: [layer.id])
        XCTAssertTrue(layer.isNodeLayer)
        layer.upgradeGraphs(width: 2, height: 2, preserving: [])
        XCTAssertTrue(layer.displayImages[.baseColor] === original)
        XCTAssertFalse(layer.images[.baseColor] === original)
        let upgraded = try XCTUnwrap(layer.nodeGraph)
        XCTAssertEqual(upgraded.link(into: output, socket: "Color")?.from, noise)
        XCTAssertEqual(upgraded.link(into: output, socket: "Height")?.from, upgraded.paintID)
        layer.upgradeGraphs(width: 2, height: 2, preserving: [])
        XCTAssertEqual(layer.nodeGraph, upgraded)
    }

    func testNewLayerHasGraphBeforeOpeningEditor() {
        let doc = PaintDocument()
        doc.addLayer()
        XCTAssertEqual(doc.activeMaterialObject.activeLayer?.nodeGraph?.nodes.filter { $0.kind == .paint }.count, 1)
    }
}

extension PaintGraphTests {
    func testChannelPropertiesRemainIndependentThroughToggleAndUndo() throws {
        let doc = PaintDocument()
        doc.addLayer()
        let m = doc.activeMaterialObject
        let blend = ChannelBlend(mode: .multiply, opacity: 0.35)
        doc.beginLayerPropertyEdit()
        doc.setChannelBlend(.roughness, blend)
        doc.setLayerChannel(.roughness, false)
        XCTAssertEqual(m.activeLayer?.enabledChannels.contains(.roughness), false)
        XCTAssertEqual(m.activeLayer?.blend(for: .roughness), blend)
        doc.setLayerChannel(.roughness, true)
        XCTAssertEqual(m.activeLayer?.blend(for: .roughness), blend)
        XCTAssertEqual(m.activeLayer?.blend(for: .baseColor), ChannelBlend.normal)
        XCTAssertEqual(m.activeLayer?.opacity, 1)
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.enabledChannels.contains(.roughness), false)
        XCTAssertEqual(m.activeLayer?.blend(for: .roughness), blend)
    }
}
