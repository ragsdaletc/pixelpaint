import XCTest
import simd
@testable import PixelPaint

final class Build116Tests: XCTestCase {
    /// Three cubes, the second inside the first, with an editor the document knows about.
    @MainActor private func family() -> (PaintDocument, ModelEdit) {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        doc.changeScene { $0.duplicate(0) }
        doc.changeScene { $0.duplicate(0) }
        doc.changeScene { $0.mesh.objects[1].parent = $0.mesh.objects[0].id }
        let edit = ModelEdit(doc)
        doc.currentEditor = edit
        return (doc, edit)
    }

    // MARK: Undo and the selection

    @MainActor func testUndoingAFaceToolSelectsItsFacesAgain() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        doc.currentEditor = edit
        edit.mode = .face
        edit.selection = [0]
        edit.beginSurface(.inset)
        edit.update(0.1)
        edit.endAdjustment()
        edit.update(0.2)
        edit.finish(true)
        XCTAssertEqual(doc.mesh.quads.count, 10)
        let after = edit.selection
        XCTAssertFalse(after.isEmpty)
        // The first adjustment has the new faces, so its own selection comes back, not the old one.
        edit.history(redo: false)
        XCTAssertEqual(doc.mesh.quads.count, 10)
        XCTAssertEqual(edit.selection, after)
        edit.history(redo: false)
        XCTAssertEqual(doc.mesh.quads.count, 6)
        XCTAssertEqual(edit.mode, .face)
        XCTAssertEqual(edit.selection, [0])
        edit.history(redo: true)
        edit.history(redo: true)
        XCTAssertEqual(edit.selection, after)
        XCTAssertTrue(after.allSatisfy { $0 < edit.topology.faceID.count })
    }

    @MainActor func testUndoingADeleteSelectsWhatWasDeleted() {
        let (doc, edit) = family()
        edit.selection = [0, 2]
        edit.deleteObjects([0, 2])
        XCTAssertEqual(doc.mesh.objects.count, 1)
        XCTAssertTrue(edit.selection.isEmpty)
        edit.history(redo: false)
        XCTAssertEqual(edit.selection, [0, 2])
        edit.history(redo: true)
        XCTAssertTrue(edit.selection.isEmpty)
    }

    @MainActor func testUndoingAMeshEditGoesBackToTheOldFaces() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        doc.currentEditor = edit
        edit.mode = .face
        edit.selection = [0, 2]
        edit.performMesh { try edit.deleteComponents() }
        XCTAssertEqual(doc.mesh.quads.count, 4)
        edit.history(redo: false)
        XCTAssertEqual(edit.mode, .face)
        XCTAssertEqual(edit.selection, [0, 2])
    }

    @MainActor func testASelectionIsBroughtBackInANewEditor() {
        let (doc, first) = family()
        first.selection = [2]
        first.sceneChange { $0.duplicate(2) }
        // Leaving the Model view and coming back makes another editor.
        let second = ModelEdit(doc)
        doc.currentEditor = second
        second.selection = [3]
        second.history(redo: false)
        XCTAssertEqual(second.selection, [2])
        second.history(redo: true)
        XCTAssertEqual(second.selection, [3])
        withExtendedLifetime(first) {}
    }

    @MainActor func testUndoInTheUVViewKeepsTheSelection() {
        let doc = PaintDocument()
        let uv = UVEditor(doc)
        doc.currentEditor = uv.model
        uv.choose([uv.key(0)])
        let picked = uv.selected
        XCTAssertFalse(picked.isEmpty)
        uv.transformTool = .move
        uv.transform(by: UVPoint(0.1, 0))
        uv.commit(uv.uv)
        uv.choose([uv.chart.vertex[6]], mode: .vertex)
        uv.history(false)
        XCTAssertEqual(uv.mode, .face)
        XCTAssertEqual(uv.selected, picked)
        uv.history(false)
        XCTAssertEqual(uv.selected, picked)
        uv.history(true)
        XCTAssertEqual(uv.selected, picked)
    }

    @MainActor func testUndoOfAnotherViewsChangeLeavesTheUVSelection() {
        let doc = PaintDocument()
        doc.changeScene { $0.mesh.objects[0].name = "Renamed" }
        let uv = UVEditor(doc)
        doc.currentEditor = uv.model
        uv.choose([uv.key(0)])
        let picked = uv.selected
        doc.undo.discardSelections(for: uv.model)
        uv.history(false)
        XCTAssertNotEqual(doc.mesh.objects[0].name, "Renamed")
        XCTAssertEqual(uv.selected, picked)
    }

    // MARK: Packing

    private func editor() -> UVEditor {
        let e = UVEditor(PaintDocument())
        e.commit(seams: Set(e.chart.topo.edges.indices))
        return e
    }

    private func sizes(_ e: UVEditor, _ values: [UVPoint]) -> [UVPoint] {
        e.chart.groups.sorted { $0.key < $1.key }.map { _, ids in
            let p = ids.map { values[$0] }
            let low = p.reduce(p[0]) { simd_min($0, $1) }, high = p.reduce(p[0]) { simd_max($0, $1) }
            return high - low
        }
    }

    /// Six faces as tall strips: standing up they're cramped, lying down they stack.
    private func strips(_ e: UVEditor, height: Float = 0.5) -> [UVPoint] {
        var values = e.uv
        for (_, ids) in e.chart.groups {
            let p = ids.map { values[$0] }
            let low = p.reduce(p[0]) { simd_min($0, $1) }, high = p.reduce(p[0]) { simd_max($0, $1) }
            for i in ids { values[i] = (values[i] - low) / (high - low) * UVPoint(0.05, height) }
        }
        return values
    }

    func testPackingWithoutScalingKeepsEverySize() throws {
        let e = editor(), margin = UVPoint(repeating: 0.01)
        let values = strips(e)
        let out = try e.chart.packed(values, margin: margin, normalize: true, scale: false, fixed: [])
        for (a, b) in zip(sizes(e, values), sizes(e, out)) {
            XCTAssertEqual(a.x, b.x, accuracy: 1e-5)
            XCTAssertEqual(a.y, b.y, accuracy: 1e-5)
        }
        XCTAssertNotEqual(out, values)
        XCTAssertTrue(e.chart.overlaps(out).isEmpty)
        XCTAssertTrue(e.chart.corners.allSatisfy { out[$0].min() >= 0 && out[$0].max() <= 1 })
        // Packing what's already packed still fits.
        XCTAssertNoThrow(try e.chart.packed(out, margin: margin, normalize: true, scale: false, fixed: []))
    }

    func testPackingWithoutScalingSaysWhenItDoesNotFit() {
        let e = editor()
        let big = strips(e, height: 1.2)
        XCTAssertThrowsError(try e.chart.packed(big, margin: .zero, normalize: false, scale: false, fixed: []))
        XCTAssertNoThrow(try e.chart.packed(big, margin: .zero, normalize: false, fixed: []))
    }

    func testPackingOnlyTurnsIslandsWhenAllowed() throws {
        let e = editor(), margin = UVPoint(repeating: 0.005)
        let first = try XCTUnwrap(e.chart.groups.keys.min())
        // Five tall strips and one wide one, which only fit when they all lie the same way.
        var values = strips(e, height: 0.9)
        for (key, ids) in e.chart.groups {
            for i in ids {
                values[i].x *= 3
                if key == first { values[i] = UVPoint(values[i].x * 6, values[i].y / 4.5) }
            }
        }
        XCTAssertThrowsError(try e.chart.packed(values, margin: margin, normalize: false, scale: false, fixed: []))
        let flat = try e.chart.packed(values, margin: margin, normalize: false, rotate: true, scale: false, fixed: [])
        for size in sizes(e, flat) { XCTAssertEqual(size.x, 0.9, accuracy: 1e-4) }
        XCTAssertTrue(e.chart.overlaps(flat).isEmpty)
        // A quarter turn never mirrors an island.
        for t in e.chart.triangles {
            XCTAssertGreaterThan(winding(t, values) * winding(t, flat), 0)
        }
        // Scaling without turning keeps every island's proportions, and turning leaves more room.
        let still = try e.chart.packed(values, margin: margin, normalize: false, fixed: [])
        let a = sizes(e, values)[1], b = sizes(e, still)[1]
        XCTAssertEqual(a.y / a.x, b.y / b.x, accuracy: 0.01)
        let turned = try e.chart.packed(values, margin: margin, normalize: false, rotate: true, fixed: [])
        XCTAssertGreaterThan(sizes(e, turned)[1].max(), b.max())
    }

    private func winding(_ t: Int, _ v: [UVPoint]) -> Float {
        let i = t * 3
        return uvCross(v[i + 1] - v[i], v[i + 2] - v[i])
    }

    // MARK: Hierarchy

    @MainActor func testSelectingAnObjectLeavesItsChildrenAlone() {
        let (doc, edit) = family()
        edit.selectHierarchyItem(0)
        XCTAssertEqual(edit.selection, [0])
        XCTAssertEqual(edit.pickedObjects, [0])
        // Its children still follow it.
        XCTAssertEqual(edit.selectedObjects, [0, 1])
        let child = doc.mesh.vertices[doc.mesh.objects[1].vertices.lowerBound].position
        let other = doc.mesh.vertices[doc.mesh.objects[2].vertices.lowerBound].position
        edit.setDetail(doc.mesh.objects[0].id, .move, axis: 0, value: 3)
        XCTAssertNotEqual(doc.mesh.vertices[doc.mesh.objects[1].vertices.lowerBound].position, child)
        XCTAssertEqual(doc.mesh.vertices[doc.mesh.objects[2].vertices.lowerBound].position, other)
        // And hiding it hides them.
        edit.toggleVisibility(0)
        XCTAssertEqual((0..<3).map(doc.objectVisible), [false, false, true])
    }

    @MainActor func testTheUVViewLaysOutOnlyTheObjectTapped() {
        let (doc, edit) = family()
        edit.selection = [0]
        edit.saveWorkspace()
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.shownObjects, [0])
        uv.tapObject(2)
        XCTAssertEqual(uv.shownObjects, [2])
        uv.tapObject(0)
        XCTAssertEqual(uv.shownObjects, [0])
        // A folder still stands for what's in it.
        doc.changeScene { $0.group([0, 2]) }
        let folder = doc.mesh.objects.firstIndex { $0.group }!
        XCTAssertEqual(doc.mesh.picked([folder]), [0, 1, 2, folder])
    }

    @MainActor func testIsolateShowsEverySelectedObject() {
        let (doc, edit) = family()
        edit.selection = [0, 2]
        edit.isolate(edit.selection)
        XCTAssertEqual((0..<3).map(doc.objectVisible), [true, false, true])
        XCTAssertEqual(edit.selection, [0, 2])
        edit.deleteObjects([2])
        XCTAssertTrue(doc.objectVisible(0))
        edit.endIsolation()
        XCTAssertNil(doc.isolated)
        XCTAssertTrue((0..<2).allSatisfy(doc.objectVisible))
    }

    // MARK: Brush sizes

    func testBrushAndEraserKeepTheirOwnSizes() {
        let doc = PaintDocument()
        doc.tool = .brush
        doc.brushSize = 1
        doc.tool = .eraser
        doc.brushSize = 10
        doc.tool = .brush
        XCTAssertEqual(doc.brushSize, 1)
        doc.tool = .line
        XCTAssertEqual(doc.brushSize, 1)
        doc.tool = .eraser
        XCTAssertEqual(doc.brushSize, 10)
        XCTAssertEqual(doc.paintSize, 1)
        XCTAssertEqual(doc.eraserSize, 10)
    }

    func testBothSizesAreSavedWithTheProject() throws {
        let doc = PaintDocument()
        doc.tool = .brush
        doc.brushSize = 3
        doc.tool = .eraser
        doc.brushSize = 12
        let file = try ProjectFile.decode(doc.projectData())
        XCTAssertEqual(file.settings.brushSize, 3)
        XCTAssertEqual(file.settings.eraserSize, 12)
        let other = PaintDocument()
        other.tool = .brush
        other.apply(file)
        XCTAssertEqual(other.brushSize, 3)
        XCTAssertEqual(other.eraserSize, 12)
    }
}
