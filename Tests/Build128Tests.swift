import SwiftUI
import XCTest
@testable import PixelPaint

final class Build128Tests: XCTestCase {
    @MainActor func testRetainedHierarchyRowsAfterDeletion() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.sceneChange { $0.duplicate(0) }
        let original = doc.mesh.objects
        var duplicated: [Int] = []
        let list = ObjectList(edit: edit, doc: doc, duplicate: { duplicated.append($0) },
                              delete: edit.deleteObject) { i in Text(doc.mesh.objects[i].name) }
        // Retain the same closures SwiftUI uses to redraw each open swipe row.
        let first = list.swipeRow(original[0])
        let last = list.swipeRow(original[1])
        edit.selection = [1]
        first.onDelete()
        XCTAssertNil(first.content())
        XCTAssertNotNil(last.content())
        first.onDuplicate()
        last.onDuplicate()
        XCTAssertEqual(duplicated, [0])
        XCTAssertEqual(doc.mesh.objects.map(\.id), [original[1].id])

        edit.selection = [0]
        last.onDelete()
        XCTAssertNil(last.content())
        last.onDelete()
        last.onDuplicate()
        XCTAssertEqual(duplicated, [0])
        XCTAssertTrue(doc.mesh.objects.isEmpty)
        XCTAssertNil(edit.propertyObject)
        edit.modelHistory(false)
        XCTAssertNotNil(last.content())
        XCTAssertNil(first.content())
        edit.modelHistory(true)
        XCTAssertNil(last.content())
    }
}
