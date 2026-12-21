import XCTest
import simd
@testable import PixelPaint

final class ObjectDetailsTests: XCTestCase {
    func testHierarchyReplacesSelectionAndDoesNotToggle() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.cube, size: 1, segments: 12)
        edit.select(0)
        XCTAssertEqual(edit.selection, [0,1])
        edit.selectHierarchyItem(0)
        edit.selectHierarchyItem(0)
        XCTAssertEqual(edit.selection, [0])
        edit.mode = .edge
        edit.selection = [3,4]
        edit.selectHierarchyItem(1)
        XCTAssertEqual(edit.mode, .object)
        XCTAssertEqual(edit.selection, [1])
        edit.select(0)
        XCTAssertEqual(edit.selection, [0,1])
    }

    func testNewPrimitiveAndAdjustmentsStayAtWorldOrigin() throws {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.cube, size: 1, segments: 12)
        let item = try XCTUnwrap(doc.mesh.objects.last)
        XCTAssertEqual(item.origin, .zero)
        edit.adjustPrimitive(id: item.id, size: 4, segments: 12, options: ShapeOptions())
        let adjusted = try XCTUnwrap(doc.mesh.objects.last)
        XCTAssertEqual(adjusted.origin, .zero)
        let vertices = doc.mesh.vertices[adjusted.vertices]
        XCTAssertEqual(vertices.map { $0.position.x }.max(), 2)
        XCTAssertEqual(vertices.map { $0.position.x }.min(), -2)
    }

    func testBakedPositionsMatchGizmoWithoutExplicitOrigin() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.sceneChange { state in
            for i in state.mesh.vertices.indices {
                state.mesh.vertices[i].position += SIMD3(2,3,-4)
            }
            state.mesh.objects[0].origin = nil
        }
        edit.selectHierarchyItem(0)
        let details = edit.objectDetails(0)
        edit.start(.move)
        XCTAssertEqual(details.position, [2,4,3])
        XCTAssertEqual(edit.gizmoCenter, [2,3,-4])
    }

    func testTransformDisplayUsesZUpAndCustomOrigin() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.addPrimitive(.cube, size: 1, segments: 12)
        for (action,axis,value) in [(MeshAction.move,1,Float(3)),(.scale,2,2),(.rotate,2,45)] {
            edit.start(action)
            edit.constrainToHandle(axis)
            edit.update(value)
            edit.finish(true)
        }
        let details = ObjectDetails(doc.mesh.objects[1])
        XCTAssertEqual(details.position, [0,3,0])
        XCTAssertEqual(details.scale.x, 1, accuracy: 0.0001)
        XCTAssertEqual(details.scale.z, 2, accuracy: 0.0001)
        XCTAssertEqual(details.degrees.z, 45, accuracy: 0.0001)
        edit.setOrigin([1,2,3])
        XCTAssertEqual(ObjectDetails(doc.mesh.objects[1]).position, [1,-3,2])
    }

    func testPresetsCreateEditableCurvesAndUndoAsOneStep() throws {
        for preset in CurvePreset.allCases {
            let doc = PaintDocument()
            let edit = ModelEdit(doc)
            let count = doc.mesh.objects.count
            edit.beginCurve(preset: preset)
            XCTAssertNotNil(edit.curvePreview)
            edit.endCurve(save: true)
            let item = try XCTUnwrap(doc.mesh.objects.last)
            XCTAssertEqual(item.origin, .zero)
            XCTAssertEqual(item.name, preset.rawValue)
            XCTAssertEqual(item.liveCurve, true)
            XCTAssertEqual(item.curveRecipe?.path.closed, preset == .rectangle || preset == .circle)
            edit.beginCurve(index: count)
            XCTAssertEqual(edit.drawing?.recipe, item.curveRecipe)
            edit.endCurve(save: false)
            doc.performUndo()
            XCTAssertEqual(doc.mesh.objects.count, count)
        }
    }

    func testCurveDefaultsArePersistentAndIndependentOfSavedRecipes() throws {
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let prefs = CurveDefaults(size: 4, plane: 1, radius: 0.2, sides: 12, steps: 4, caps: false)
        prefs.save(to: store)
        XCTAssertEqual(CurveDefaults.load(from: store), prefs)
        let line = CurveDefaults.load(from: store).recipe(.line)
        CurveDefaults().save(to: store)
        XCTAssertEqual(line.spatial, [[-2,0,0],[2,0,0]])
        XCTAssertEqual(line.radius, 0.2)
        XCTAssertEqual(line.sides, 12)
        XCTAssertFalse(line.caps)
        for shape in CurvePreset.allCases {
            let recipe = prefs.recipe(shape)
            XCTAssertTrue(try recipe.mesh().validScene())
            XCTAssertTrue(recipe.spatial?.allSatisfy { $0.y == 0 } == true)
        }
    }
}
