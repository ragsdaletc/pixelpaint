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

    func testFamilyMemoryAndDirectActions() {
        let doc = PaintDocument()
        RadialAction.triangleFill.perform(doc)
        RadialAction.ellipse.perform(doc)
        RadialAction.fillFamily.perform(doc)
        XCTAssertEqual(doc.tool, .triangleFill)
        RadialAction.shapeFamily.perform(doc)
        XCTAssertEqual(doc.tool, .ellipse)
        RadialAction.fill.perform(doc)
        XCTAssertEqual(doc.tool, .fill)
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
