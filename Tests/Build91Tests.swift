import XCTest
@testable import PixelPaint

final class Build91Tests: XCTestCase {
    func testAxisSnapDoesNotChangeProjectionPreference() {
        var projection = AxisProjection()
        XCTAssertFalse(projection.usesParallelProjection(orthographic: false))
        projection.snap(orthographic: false)
        XCTAssertTrue(projection.usesParallelProjection(orthographic: false))
        projection.moved()
        XCTAssertFalse(projection.usesParallelProjection(orthographic: false))
        projection.snap(orthographic: true)
        XCTAssertFalse(projection.temporary)
        projection.moved()
        XCTAssertTrue(projection.usesParallelProjection(orthographic: true))
    }

    func testComponentEditingShowsResultAndPicksCage() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.changeModifiers(0) { $0.append(MeshModifier(kind: .subdivision)) }
        for mode in MeshMode.allCases {
            edit.mode = mode
            let result = try XCTUnwrap(edit.viewportResult(picking: false))
            XCTAssertEqual(result.mesh.quads.count, 24)
            XCTAssertEqual(doc.mesh.quads.count, 6)
            XCTAssertEqual(edit.viewportResult(picking: true) != nil, mode == .object)
        }
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.model.viewportResult(picking: false)?.mesh.quads.count, 24)
        uv.preview(uv.uv.map { $0 * 0.5 })
        XCTAssertNotNil(uv.modifierPreview)
        XCTAssertTrue(uv.model.viewportResult(picking: false) === uv.modifierPreview)
        XCTAssertNil(uv.model.viewportResult(picking: true))
        uv.cancelPreview()
        XCTAssertTrue(uv.model.viewportResult(picking: false) === doc.generated)
    }

    func testLiveModifierDraftKeepsDocumentAndHistoryIntact() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        var array = MeshModifier(kind: .array)
        edit.changeModifiers(0) { $0.append(array) }
        doc.undo.clear()
        doc.refreshUndoState()
        let original = try XCTUnwrap(doc.generated).mesh.bounds().max.x
        array.distance += 2
        edit.previewModifier(0, array)
        edit.renderModifierDraft()
        let draft = try XCTUnwrap(edit.viewportResult(picking: false))
        XCTAssertEqual(draft.mesh.bounds().max.x, original + 2, accuracy: 0.001)
        XCTAssertEqual(doc.paintMesh.bounds().max.x, original)
        XCTAssertFalse(doc.canUndo)
        edit.changeModifiers(0) { $0[0] = array }
        XCTAssertNil(edit.modifierDraft)
        XCTAssertTrue(doc.canUndo)
        doc.performUndo()
        XCTAssertEqual(doc.paintMesh.bounds().max.x, original)
        XCTAssertFalse(doc.canUndo)
    }

    func testUVOverlayFiltersFacesButKeepsPickingAvailable() throws {
        let uv = UVEditor(PaintDocument())
        XCTAssertTrue(uv.overlayTriangles.isEmpty)
        let face = uv.key(0)
        uv.choose([face])
        XCTAssertEqual(uv.overlayTriangles.count, 2)
        XCTAssertTrue(uv.overlayTriangles.allSatisfy { uv.key($0*3) == face })
        XCTAssertEqual(uv.overlayVertices.count, 4)
        XCTAssertEqual(uv.visibleTriangles.count, 12)
        uv.choose([])
        XCTAssertTrue(uv.overlayVertices.isEmpty)
        uv.history(false)
        XCTAssertEqual(uv.overlayTriangles.count, 2)
        uv.choose([uv.chart.vertex[0]], mode: .vertex)
        XCTAssertTrue(uv.overlayTriangles.contains(0))
        XCTAssertLessThan(uv.overlayTriangles.count, uv.visibleTriangles.count)
        uv.choose([uv.chart.island[0]], mode: .island)
        XCTAssertEqual(uv.overlayTriangles, uv.visibleTriangles.filter { uv.chart.island[$0] == uv.chart.island[0] })
    }
}
