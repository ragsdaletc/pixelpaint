import XCTest
@testable import PixelPaint

final class Build90Tests: XCTestCase {
    func testStretchFitsOneAxisAndUndoesInOneStep() throws {
        let editor = UVEditor(PaintDocument())
        let original = editor.uv.map { $0 * 0.5 + UVPoint(repeating: 0.25) }
        editor.commit(original)
        for axis in 0...1 {
            editor.choose(Set(editor.visibleCorners.map(editor.key)))
            let selected = editor.affected
            editor.stretchToFit(axis)
            XCTAssertEqual(selected.map { editor.uv[$0][axis] }.min(), 0)
            XCTAssertEqual(selected.map { editor.uv[$0][axis] }.max(), 1)
            for i in selected { XCTAssertEqual(editor.uv[i][1-axis], original[i][1-axis]) }
            editor.history(false)
            XCTAssertEqual(editor.uv, original)
        }
    }

    func testHiddenFacesFollowWorkspaceAndOverrideIsTemporary() throws {
        let doc = PaintDocument()
        let model = ModelEdit(doc)
        model.mode = .face
        model.selection = [0]
        model.hideSelectedFaces()
        let uv = UVEditor(doc)
        let count = uv.chart.triangles.count
        XCTAssertEqual(uv.visibleTriangles.count, count - 2)
        let reopened = ModelEdit(doc)
        reopened.mode = .face
        reopened.selectUsing(.all)
        XCTAssertFalse(reopened.selection.contains(0))
        doc.faceVisibility.showHidden = true
        XCTAssertEqual(uv.visibleTriangles.count, count)
        let selection = reopened.selection
        reopened.hideSelectedFaces()
        XCTAssertEqual(reopened.selection, selection)
        XCTAssertNotNil(doc.errorMessage)
        reopened.selectUsing(.all)
        doc.faceVisibility.showHidden = false
        reopened.retainVisibleSelection()
        XCTAssertEqual(reopened.selection, selection)
        XCTAssertEqual(uv.visibleTriangles.count, count - 2)
        reopened.faceVisibility.reveal()
        XCTAssertEqual(uv.visibleTriangles.count, count)
        doc.newModelProject()
        XCTAssertTrue(doc.faceVisibility.isEmpty)
    }

    @MainActor
    func testNavigationDialClearsHierarchyPanel() async {
        let width: CGFloat = 1024
        let normal = NavigationDial.placement(width: width, trailingInset: 0)
        let panel = ScenePanel.panelWidth + 10
        let open = NavigationDial.placement(width: width, trailingInset: panel)
        XCTAssertEqual(open.maxX, width - panel - 10)
        XCTAssertEqual(open.size, normal.size)
        XCTAssertEqual(normal.maxX, width - 10)
    }

    func testHelpFollowsActiveInputsAndSettings() throws {
        var graph = NodeGraph.empty()
        let math = graph.add(.math, at: .zero)
        var node = try XCTUnwrap(graph.node(math))
        node.set("op", .option("sin"))
        XCTAssertEqual(node.helpEntries.map { $0.label }, ["A"])
        node.set("op", .option("lerp"))
        XCTAssertEqual(node.helpEntries.map { $0.label }, ["A", "B", "Factor"])
        let noise = graph.add(.noise, at: .zero)
        var pattern = try XCTUnwrap(graph.node(noise))
        XCTAssertTrue(pattern.helpEntries.contains { $0.label == "Octaves" })
        pattern.set("type", .option("white"))
        XCTAssertFalse(pattern.helpEntries.contains { $0.label == "Octaves" })
    }
}
