import XCTest
@testable import PixelPaint

final class Build97Tests:XCTestCase {
    func testScopeRestrictsCommandsAndSurvivesHistory() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.switchEditing()
        XCTAssertEqual(e.mode,.object)
        e.addPrimitive(.cube,size:1,segments:12)
        e.switchEditing()
        XCTAssertEqual(e.mode,.vertex)
        XCTAssertFalse(e.canEdit(0))
        XCTAssertTrue(e.visible(0))
        e.selectHierarchyItem(0)
        e.changeComponents(.face)
        e.selectUsing(.all)
        let expected = Set(doc.mesh.objects[1].indices.map { e.topology.faceID[$0/3] })
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(e.selection,expected)
        e.switchEditing()
        XCTAssertEqual(e.selection,[1])
        e.modelHistory(false)
        XCTAssertEqual(e.selection,expected)
        XCTAssertFalse(e.canEdit(0))
        e.modelHistory(true)
        XCTAssertEqual(e.mode,.object)
        e.switchEditing()
        XCTAssertEqual(e.selection,expected)
    }

    func testMultipleObjectsAndIndependentSelections() {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addPrimitive(.cube,size:1,segments:12)
        e.selectionOp = .add
        e.selectHierarchyItem(0)
        e.switchEditing()
        let a = e.topology.points[0]
        let b = e.topology.points[doc.mesh.objects[1].indices.lowerBound]
        e.selection = [a,b]
        e.switchEditing()
        XCTAssertEqual(e.selectionOrder,[1,0])
        e.selectionOp = .replace
        e.selectHierarchyItem(0)
        e.switchEditing()
        XCTAssertEqual(e.selection,[a])
        e.selection = []
        e.switchEditing()
        e.selectHierarchyItem(1)
        e.switchEditing()
        XCTAssertEqual(e.selection,[b])
    }

    func testProjectAndUVRoundTrip() throws {
        let doc = PaintDocument()
        let e = ModelEdit(doc)
        e.addPrimitive(.cube,size:1,segments:12)
        e.switchEditing()
        e.changeComponents(.face)
        let first = doc.mesh.objects[1].indices.lowerBound/3
        e.selection = [e.topology.faceID[first]]
        e.saveWorkspace()
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.selected,e.selection)
        XCTAssertTrue(uv.visibleTriangles.allSatisfy { $0 >= first })
        uv.selectAllVisible()
        XCTAssertGreaterThan(uv.selected.count,1)
        doc.currentEditor = uv.model
        let file = try ProjectFile.decode(doc.projectData())
        let returned = ModelEdit(doc,restoring:true)
        XCTAssertEqual(returned.selection,uv.selected)
        doc.load(mesh:file.mesh,name:"Test",width:64,height:64,materials:file.materials)
        let loaded = ModelEdit(doc)
        loaded.selectHierarchyItem(1)
        loaded.switchEditing()
        XCTAssertEqual(loaded.mode,.face)
        XCTAssertEqual(loaded.selection,uv.selected)
    }

    func testConversionsRequireCompleteBoundary() {
        let e = ModelEdit(PaintDocument())
        e.selectHierarchyItem(0)
        e.switchEditing()
        e.changeComponents(.face)
        e.selection = [0]
        e.changeComponents(.edge)
        XCTAssertEqual(e.selection,Set(e.topology.boundary(0).map { e.topology.sides[$0] }))
        e.changeComponents(.vertex)
        e.changeComponents(.face)
        XCTAssertEqual(e.selection,[0])
        e.changeComponents(.edge)
        _ = e.selection.popFirst()
        e.changeComponents(.face)
        XCTAssertTrue(e.selection.isEmpty)
    }

    func testEmptyTapClearsWithoutChangingOperation() {
        let uv = UVEditor(PaintDocument())
        let e = ModelEdit(uv.doc)
        for operation in SelectionOp.allCases {
            e.selectionOp = operation
            uv.model.selectionOp = operation
            uv.select([uv.key(0)])
            e.selection = [0]
            uv.tap(nil)
            e.tapSelection(nil)
            XCTAssertTrue(uv.selected.isEmpty)
            XCTAssertTrue(e.selection.isEmpty)
            XCTAssertEqual(e.selectionOp,operation)
            XCTAssertEqual(uv.model.selectionOp,operation)
        }
    }

    func testSelectionSpokeAndComponentModes() {
        XCTAssertTrue(RingSet.object.modes.isEmpty)
        XCTAssertEqual(RingSet.face.modes,[.vertex,.edge,.face])
        for page in RingSet.allCases {
            XCTAssertTrue(page.defaults.contains(.selection))
            let tools = page.children(.selection)
            XCTAssertTrue(tools.contains(.brush) && tools.contains(.box) && tools.contains(.lasso))
        }
    }
}
