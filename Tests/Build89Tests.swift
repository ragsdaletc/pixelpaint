import XCTest
@testable import PixelPaint

final class Build89Tests: XCTestCase {
    func testSelectionGestureAndClear() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .vertex
        edit.beginSelection()
        edit.selection = [2]
        edit.selection = [2, 1]
        edit.endSelection()
        edit.selectUsing(.none)
        doc.performUndo()
        XCTAssertEqual(edit.selectionOrder, [2, 1])
        doc.performUndo()
        XCTAssertTrue(edit.selection.isEmpty)
        edit.changingSelection { edit.selection = [] }
        doc.performRedo()
        XCTAssertEqual(edit.selection, [1, 2])
        doc.performRedo()
        XCTAssertTrue(edit.selection.isEmpty)
        edit.discardSelectionHistory()
        XCTAssertFalse(doc.canUndo)
    }

    func testCurveSelectionHistory() {
        let edit = ModelEdit(PaintDocument())
        edit.beginCurve(preset: .circle)
        edit.recordCurve()
        edit.control = 0
        edit.curveHistory(false)
        XCTAssertNil(edit.control)
        edit.curveHistory(true)
        XCTAssertEqual(edit.control, 0)
    }

    func testUVModeAndClear() throws {
        let doc = PaintDocument()
        let edit = UVEditor(doc)
        let corner = try XCTUnwrap(edit.chart.corners.first)
        let face = edit.key(corner)
        edit.choose([face])
        edit.choose([], mode: .vertex)
        edit.history(false)
        XCTAssertEqual(edit.mode, .face)
        XCTAssertEqual(edit.selected, [face])
        XCTAssertFalse(edit.affected.isEmpty)
        edit.history(true)
        XCTAssertEqual(edit.mode, .vertex)
        XCTAssertTrue(edit.selected.isEmpty)
    }

    func testPasteConnectedNodesAcrossLayersAndUndo() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let id = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var graph = NodeGraph.empty()
        let a = graph.add(.color, at: .zero)
        let b = graph.add(.colorLerp, at: [200,0])
        try graph.connect(NodeLink(from: a, fromSocket: "Color", to: b, toSocket: "A"))
        let output = try XCTUnwrap(graph.outputNode)
        try graph.connect(NodeLink(from: b, fromSocket: "Color", to: output.id, toSocket: "Color"))
        doc.setNodeGraph(graph, layer: id, changed: [a,b], undoable: false)
        let source = NodeWorkspaceModel(doc: doc, layerID: id)
        source.copyNodes([a,b,output.id])
        doc.addNodeLayer(from: nil)
        let target = NodeWorkspaceModel(doc: doc, layerID: try XCTUnwrap(doc.activeMaterialObject.activeLayerID))
        let original = target.root
        target.paste(at: .zero)
        let ids = target.boxSelection
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(ids.isDisjoint(with: [a,b]))
        XCTAssertEqual(target.root.links.count, original.links.count + 1)
        XCTAssertTrue(target.root.links.contains { ids.contains($0.from) && ids.contains($0.to) })
        target.pick { target.boxSelection = [] }
        target.undo()
        XCTAssertEqual(target.boxSelection, ids)
        target.undo()
        XCTAssertEqual(target.root, original)
        target.redo()
        XCTAssertEqual(target.boxSelection, ids)
    }

    func testMathListAndHelp() throws {
        XCTAssertTrue(NodeWheel.opensAsList(.math, count: 4))
        var graph = NodeGraph.empty()
        let id = graph.add(.math, at: .zero)
        var node = try XCTUnwrap(graph.node(id))
        node.set("op", .option("lerp"))
        XCTAssertTrue(node.helpText.contains("Color Lerp"))
        node.set("op", .option("sin"))
        XCTAssertTrue(node.helpText.contains("radians"))
    }
}
