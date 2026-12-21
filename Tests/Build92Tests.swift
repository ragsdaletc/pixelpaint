import XCTest
import SwiftUI
@testable import PixelPaint

final class Build92Tests: XCTestCase {
    func testFaceHistoryRestoresSelectionAndSurvivesWorkspaceChange() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        edit.mode = .face
        edit.selection = [0]
        edit.hideSelectedFaces()
        XCTAssertTrue(edit.selection.isEmpty)
        doc.performUndo()
        XCTAssertTrue(doc.faceVisibility.isEmpty)
        XCTAssertEqual(edit.selection, [0])
        doc.performRedo()
        XCTAssertFalse(doc.faceVisibility.isEmpty)
        XCTAssertTrue(edit.selection.isEmpty)
        edit.unhideAllFaces()
        XCTAssertTrue(doc.faceVisibility.isEmpty)
        edit.discardSelectionHistory()
        let uv = UVEditor(doc)
        uv.history(false)
        XCTAssertEqual(uv.visibleTriangles.count, 10)
        uv.history(true)
        XCTAssertEqual(uv.visibleTriangles.count, 12)
    }

    func testInsertBranchRenameReferenceAndRoundTrip() throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var graph = NodeGraph.empty()
        let color = graph.add(.color, at: [-700,0])
        let output = try XCTUnwrap(graph.outputNode)
        let original = NodeLink(from: color, fromSocket: "Color", to: output.id, toSocket: "Color")
        try graph.connect(original)
        doc.setNodeGraph(graph, layer: layer, changed: [color], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        let a = try XCTUnwrap(NodeGeometry.socketCenter(try XCTUnwrap(graph.node(color)), socket: "Color", isInput: false))
        let b = try XCTUnwrap(NodeGeometry.socketCenter(output, socket: "Color", isInput: true))
        let p = CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
        model.doubleTap(at: model.transform.toScreen(p), size: CGSize(width: 800,height: 600))
        let route = try XCTUnwrap(model.selection)
        XCTAssertEqual(model.graph.node(route)?.routeRole, .junction)
        XCTAssertEqual(model.graph.expandedForEvaluation().graph.links, [original])
        model.undo()
        XCTAssertEqual(model.graph, graph)
        model.redo()
        model.nameRoute(route, "Tint")
        let source = SocketRef(node: route, socket: "Out", isInput: false)
        model.addRoute(.reference, at: CGPoint(x: -200,y: 300), source: source)
        let ref = try XCTUnwrap(model.selection)
        model.nameRoute(route, "Moss")
        XCTAssertEqual(model.graph.node(ref)?.name, "Moss")
        XCTAssertNil(NodeGeometry.socketCenter(try XCTUnwrap(model.graph.node(ref)), socket: "In", isInput: true))
        var branched = model.graph
        try branched.connect(NodeLink(from: ref, fromSocket: "Out", to: output.id, toSocket: "Emissive"))
        try branched.connect(NodeLink(from: route, fromSocket: "Out", to: output.id, toSocket: "Height"))
        XCTAssertThrowsError(try branched.connect(NodeLink(from: ref, fromSocket: "Out", to: route, toSocket: "In")))
        let saved = try JSONDecoder().decode(NodeGraph.self, from: JSONEncoder().encode(branched))
        XCTAssertEqual(saved, branched)
        for g in [saved, saved.withFreshIDs()] {
            let result = g.expandedForEvaluation().graph
            XCTAssertEqual(result.nodes.count, 2)
            XCTAssertEqual(result.links.count, 3)
            XCTAssertTrue(result.links.allSatisfy { result.node($0.from)?.kind == .color && $0.fromSocket == "Color" })
        }
    }

    @MainActor
    func testRenderedColorLerpPanel() async throws {
        let doc = PaintDocument()
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        model.add(.colorLerp, at: .zero)
        let id = try XCTUnwrap(model.selection)
        let card = NodeCard(model: model, nodeID: id)
            .frame(width: 320, height: 900).preferredColorScheme(.dark)
        let host = UIHostingController(rootView: card)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let view = try XCTUnwrap(host.view)
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        try png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("PixelPaint-ColorLerp.png"))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.lifetime = .keepAlways
        add(attachment)
        // Sample the middle of the panel, well below the three input controls.
        let cg = try XCTUnwrap(image.cgImage)
        let w = cg.width, h = cg.height
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bright = 0
        for y in (h/2-85)..<(h/2+85) {
            for x in (w/2-130)..<(w/2+130) where pixels[y*w+x] > 145 { bright += 1 }
        }
        XCTAssertGreaterThan(bright, 150)
    }
}
