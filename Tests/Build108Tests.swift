import UIKit
import XCTest
import simd
@testable import PixelPaint

final class Build108Tests: XCTestCase {
    private func view(_ doc: PaintDocument, _ edit: ModelEdit? = nil, preview: Bool = false) -> ViewportView {
        let view = ViewportView(doc: doc, preview: preview || edit != nil)
        if let edit { view.configureEditor(edit) }
        view.updateCamera()
        return view
    }

    private func cube() -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        return doc
    }

    // MARK: Camera

    func testEveryViewSharesOneCamera() {
        let doc = cube()
        let uvEditor = UVEditor(doc)
        let paint = view(doc), node = view(doc, preview: true)
        let model = view(doc, ModelEdit(doc)), uv = view(doc, uvEditor.model)
        for (i, moved) in [paint, node, model, uv].enumerated() {
            moved.camera.yaw = Float(i)+1
            moved.camera.distance = Float(i)+5
            for other in [paint, node, model, uv] {
                other.updateCamera()
                XCTAssertEqual(other.camera, moved.camera)
            }
            XCTAssertEqual(view(doc).camera, moved.camera, "A rebuilt view picks up where the others are")
        }
        withExtendedLifetime(uvEditor) {}
    }

    func testFramingStillWorksAndANewModelStartsFresh() {
        let doc = cube()
        let paint = view(doc)
        let framed = paint.camera.distance
        paint.camera.distance = framed*5
        doc.requestFrame()
        XCTAssertEqual(view(doc).camera.distance, framed*5, accuracy: 0.0001, "Building a view doesn't frame")
        paint.updateCamera()
        XCTAssertEqual(paint.camera.distance, framed, accuracy: 0.0001)
        paint.camera.distance = framed*5
        doc.load(mesh: .sampleCube(), name: "Next", width: 32, height: 32)
        XCTAssertNil(doc.camera)
        paint.updateCamera()
        XCTAssertEqual(paint.camera.distance, framed, accuracy: 0.0001)
    }

    func testOnlyFingersDoubleTapInThe3DView() {
        let doc = cube()
        for v in [view(doc), view(doc, preview: true), view(doc, ModelEdit(doc))] {
            let doubles = (v.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }.filter { $0.numberOfTapsRequired == 2 }
            XCTAssertEqual(doubles.count, 1)
            XCTAssertEqual(doubles.first?.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        }
    }

    // MARK: Selection

    func testSelectingReplacesByDefaultInBothViews() {
        let doc = cube()
        doc.changeScene { $0.duplicate(0) }
        let model = ModelEdit(doc)
        XCTAssertEqual(model.selectionOp, .replace)
        model.selectHierarchyItem(0)
        model.selectHierarchyItem(1)
        XCTAssertEqual(model.selection, [1])
        model.selectHierarchyItem(1)
        XCTAssertEqual(model.selection, [1], "Tapping it again keeps it")
        model.selectionOp = .add
        model.selectHierarchyItem(0)
        XCTAssertEqual(model.selection, [0,1])
        model.selectionOp = .replace
        model.saveWorkspace()
        let uv = UVEditor(doc)
        XCTAssertEqual(uv.model.selectionOp, .replace)
        uv.tapObject(0)
        XCTAssertEqual(uv.shownObjects, [0])
        uv.tapObject(1)
        XCTAssertEqual(uv.shownObjects, [1])
        let first = doc.mesh.objects[1].indices.lowerBound
        uv.tap(first)
        uv.tap(first+6)
        XCTAssertEqual(uv.selected, [uv.key(first+6)])
        uv.model.selectionOp = .add
        uv.tap(first)
        XCTAssertEqual(uv.selected, [uv.key(first), uv.key(first+6)])
    }

    // MARK: Curve modifiers

    private func curve(_ points: [SIMD2<Float>], bevel: Bool) -> (PaintDocument, ModelEdit) {
        let doc = PaintDocument()
        doc.newModelProject()
        let e = ModelEdit(doc)
        e.beginCurve()
        e.drawing?.recipe = CurveSurface(path: CurvePath(points: points), bevel: bevel)
        e.endCurve(save: true)
        return (doc, e)
    }

    private func modifier(_ kind: MeshModifier.Kind, _ change: (inout MeshModifier) -> Void = { _ in }) -> MeshModifier {
        var m = MeshModifier(kind: kind)
        m.clip = false
        change(&m)
        return m
    }

    func testMirrorCopiesAPlainCurveAndFollowsItsPoints() throws {
        let (doc, e) = curve([[0.5,0],[1,1]], bevel: false)
        let count = doc.mesh.vertices.count
        e.changeModifiers(0) { $0.append(modifier(.mirror)) }
        XCTAssertNil(doc.errorMessage)
        var mesh = try XCTUnwrap(doc.generated?.mesh)
        XCTAssertTrue(mesh.objects[0].isPath)
        XCTAssertEqual(mesh.objects[0].pathStrips.map(\.count), [count,count])
        XCTAssertEqual(mesh.bounds().min.x, -1, accuracy: 0.001)
        XCTAssertEqual(doc.mesh.vertices.count, count, "The curve itself is unchanged")
        e.beginCurve(index: 0)
        e.drawing?.recipe.path.points[1] = [3,1]
        e.endCurve(save: true)
        mesh = try XCTUnwrap(doc.generated?.mesh)
        XCTAssertEqual(mesh.bounds().min.x, -3, accuracy: 0.001)
        XCTAssertEqual(doc.mesh.objects[0].modifiers?.count, 1)
    }

    func testClippedMirrorMeetsAtThePlane() throws {
        let (doc, e) = curve([[-1,0],[1,1]], bevel: false)
        e.changeModifiers(0) { $0.append(modifier(.mirror) { $0.clip = true }) }
        let mesh = try XCTUnwrap(doc.generated?.mesh)
        let strips = mesh.objects[0].pathStrips
        XCTAssertEqual(strips.count, 2)
        XCTAssertTrue(mesh.vertices[strips[0]].allSatisfy { $0.position.x >= -0.001 })
        XCTAssertTrue(mesh.vertices[strips[1]].allSatisfy { $0.position.x <= 0.001 })
        XCTAssertEqual(mesh.vertices[strips[0].lowerBound].position.x, 0, accuracy: 0.001)
        XCTAssertEqual(mesh.vertices[strips[0].lowerBound].position, mesh.vertices[strips[1].lowerBound].position)
    }

    func testArrayAndBendWorkOnPlainCurves() throws {
        let (doc, e) = curve([[0,0],[2,0]], bevel: false)
        e.changeModifiers(0) { $0.append(modifier(.simple) { $0.angle = 90 }) }
        let bent = try XCTUnwrap(doc.generated?.mesh)
        XCTAssertGreaterThan(bent.vertices.count, 32)
        let size = bent.bounds().max-bent.bounds().min
        XCTAssertGreaterThan(simd_reduce_max(SIMD3(0,size.y,size.z)), 0.1)
        e.changeModifiers(0) { $0 = [modifier(.array) { $0.count = 3 }] }
        XCTAssertEqual(doc.generated?.mesh.objects[0].pathStrips.count, 3)
        e.changeModifiers(0) { $0.append(modifier(.mirror) { $0.axis = 2; $0.distance = 1 }) }
        XCTAssertEqual(doc.generated?.mesh.objects[0].pathStrips.count, 6)
        // One that needs a surface waits for a bevel.
        e.changeModifiers(0) { $0 = [modifier(.solidify)] }
        XCTAssertNil(doc.errorMessage)
        XCTAssertEqual(doc.generated?.mesh.vertices.count, doc.mesh.vertices.count)
    }

    func testBeveledCurvesMirrorAndApplyToAMesh() throws {
        let (doc, e) = curve([[0.5,0],[1,1]], bevel: true)
        let count = doc.mesh.indices.count
        e.changeModifiers(0) { $0.append(modifier(.mirror)) }
        XCTAssertEqual(doc.paintMesh.indices.count, count*2)
        XCTAssertEqual(doc.mesh.objects[0].liveCurve, true)
        e.changeModifiers(0, apply: 0) { _ in }
        XCTAssertNil(doc.errorMessage)
        XCTAssertEqual(doc.mesh.indices.count, count*2)
        XCTAssertNil(doc.mesh.objects[0].liveCurve)
        XCTAssertNil(doc.mesh.objects[0].curveRecipe)
        XCTAssertTrue(doc.mesh.validScene())
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects[0].liveCurve, true)
        XCTAssertEqual(doc.mesh.indices.count, count)
    }
}
