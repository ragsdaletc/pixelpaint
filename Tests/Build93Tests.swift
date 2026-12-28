import XCTest
@testable import PixelPaint

final class Build93Tests: XCTestCase {
    func testAlignmentSteps() {
        let editor = UVEditor(PaintDocument())
        editor.mode = .island
        editor.tap(0)
        let before = editor.uv
        editor.arrange(.flip(0))
        let flipped = editor.uv
        editor.arrange(.quarterTurn(1))
        let turned = editor.uv
        XCTAssertNotEqual(turned, flipped)
        XCTAssertNotEqual(before, flipped)
        editor.history(false)
        XCTAssertEqual(editor.uv, flipped)
        editor.history(false)
        XCTAssertEqual(editor.uv, before)
        editor.history(true)
        XCTAssertEqual(editor.uv, flipped)
        editor.history(true)
        XCTAssertEqual(editor.uv, turned)
    }

    func testDirectActionsLightTheirSubmenu() {
        let doc = PaintDocument()
        RadialAction.triangleFill.perform(doc)
        XCTAssertEqual(doc.tool, .triangleFill)
        XCTAssertTrue(RadialAction.fillFamily.isOn(doc))
        RadialAction.ellipse.perform(doc)
        XCTAssertEqual(doc.tool, .ellipse)
        XCTAssertTrue(RadialAction.shapeFamily.isOn(doc))
        XCTAssertFalse(RadialAction.fillFamily.isOn(doc))
    }

    func testMixTypes() throws {
        var graph = NodeGraph.empty()
        let id = graph.add(.colorLerp,at:.zero)
        let index = try XCTUnwrap(graph.nodes.firstIndex { $0.id == id })
        for type in [SocketType.value,.vector,.color] {
            graph.nodes[index].params["mixType"] = .option(type.rawValue)
            let copy = try JSONDecoder().decode(NodeGraph.self,from:JSONEncoder().encode(graph))
            let node = try XCTUnwrap(copy.node(id))
            XCTAssertEqual(node.spec.inputs.map(\.type),[type,type,.value])
            XCTAssertEqual(node.spec.outputs.first?.type,type)
            XCTAssertEqual(NodeParams.pack(node).i[0].x,1)
        }
    }
}

extension Build93Tests {
    func testPinnedSelectionAndRadialChoices() {
        let editor = UVEditor(PaintDocument())
        editor.mode = .island
        editor.tap(0)
        editor.commit(pins:[0])
        let point = editor.uv[0]
        editor.arrange(.flip(0))
        XCTAssertEqual(editor.uv[0],point)
        XCTAssertTrue(RingSet.uvFace.choices.contains(.follow))
        XCTAssertFalse(RingSet.uvVertex.choices.contains(.follow))
        XCTAssertTrue(RingSet.edge.choices.contains(.sharpEdges))
    }

    func testShapeOutlines() {
        for kind in [ShapeKind.ellipse,.triangle,.polygon,.rect] {
            let outline = Painter.outline(kind, [20,30], [0,0], sides:7, corner:5)
            XCTAssertTrue(outline.allSatisfy { (0...20).contains($0.x) && (0...30).contains($0.y) })
            XCTAssertGreaterThanOrEqual(outline.count,3)
            if kind == .polygon { XCTAssertEqual(outline.count,7) }
        }
    }
}
