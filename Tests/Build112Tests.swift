import SwiftUI
import XCTest
import simd
@testable import PixelPaint

final class Build112Tests: XCTestCase {
    // MARK: UV pixel snapping

    /// The sample cube with every face its own small island, on a 64 px texture.
    private func editor() -> UVEditor {
        let spots: [UVPoint] = [[0.05,0.1],[0.2,0.3],[0.7,0.15],[0.05,0.8],[0.3,0.8],[0.6,0.8]]
        var mesh = MeshData.sampleCube()
        for (face,start) in stride(from:0,to:36,by:6).enumerated() {
            let ids = Set(mesh.indices[start..<start+6].map(Int.init))
            let low = ids.reduce(UVPoint(repeating:.infinity)) { simd_min($0,mesh.vertices[$1].uv) }
            for i in ids { mesh.vertices[i].uv = spots[face]+(mesh.vertices[i].uv-low)*0.4 }
        }
        let doc = PaintDocument()
        doc.load(mesh:mesh,name:"Cube",width:64,height:64)
        return UVEditor(doc)
    }

    private func low(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:.infinity)) { simd_min($0,e.uv[$1]) }
    }
    private func high(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:-.infinity)) { simd_max($0,e.uv[$1]) }
    }
    private func onGrid(_ p: UVPoint, line: UInt = #line) {
        for axis in 0...1 { XCTAssertEqual(p[axis]*64,(p[axis]*64).rounded(),accuracy:1e-3,"\(p)",line:line) }
    }

    func testSnapToPixelsMovesPoints() {
        let e = editor()
        e.mode = .face
        e.choose([e.key(0)])
        let before = e.uv
        e.snapToPixels()
        for i in 0..<6 {
            onGrid(e.uv[i])
            XCTAssertLessThanOrEqual(abs(e.uv[i].x-before[i].x),0.5/64+1e-5,"The nearest one")
        }
        XCTAssertEqual(e.uv[6...],before[6...],"Not selected")
        e.history(false)
        XCTAssertEqual(e.uv,before)
    }

    func testSnapToPixelsKeepsAnIslandsShape() {
        let e = editor()
        e.mode = .island
        e.choose([e.key(0),e.key(6)])
        let sizes = [0,1].map { high(e,$0)-low(e,$0) }
        e.snapToPixels()
        for face in 0...1 {
            onGrid(low(e,face))
            XCTAssertLessThan(simd_length(high(e,face)-low(e,face)-sizes[face]),1e-5)
        }
    }

    func testSnapToPixelsLeavesPinnedIslands() {
        let e = editor()
        e.mode = .island
        e.choose([e.key(0)])
        e.commit(pins:e.affected)
        let before = e.uv
        e.snapToPixels()
        XCTAssertEqual(e.uv,before)
    }

    func testDraggingWithPixelSnap() {
        let e = editor()
        e.mode = .face
        e.choose([e.key(0)])
        e.transformTool = .move
        e.transform(by:[0.013,0.021],snapping:true)
        for i in 0..<6 { onGrid(e.uv[i]) }
        e.transform(by:[0.013,0.021])
        XCTAssertEqual(e.uv[0].x,e.chart.coordinates[0].x+0.013,accuracy:1e-6,"Off moves freely")
        e.cancelPreview()
    }

    func testScalingSnapsOnlyTheOuterEdges() {
        let e = editor()
        e.mode = .face
        e.choose([e.key(0),e.key(6),e.key(12)])
        func inside() -> UVPoint {
            let all = [0,1,2]
            let a = all.reduce(UVPoint(repeating:.infinity)) { simd_min($0,low(e,$1)) }
            let b = all.reduce(UVPoint(repeating:-.infinity)) { simd_max($0,high(e,$1)) }
            return (low(e,1)-a)/(b-a)
        }
        let before = inside()
        e.transformTool = .scale
        e.transform(by:[0.83,0.83],snapping:true)
        onGrid(low(e,0))
        onGrid([high(e,2).x,high(e,1).y])
        XCTAssertLessThan(simd_length(inside()-before),1e-4,"Points inside keep their proportions")
        e.transform(by:[0.0001,0.0001],snapping:true)
        XCTAssertEqual(high(e,2).x-low(e,0).x,1.0/64,accuracy:1e-5,"Never closes up")
        e.cancelPreview()
    }

    // MARK: Channels that are off

    func testTurningAChannelOffHidesItsPaintOutput() throws {
        let doc = PaintDocument()
        doc.addLayer()
        let m = doc.activeMaterialObject
        let id = try XCTUnwrap(m.activeLayerID)
        doc.openNodeWorkspace(id)
        var g = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let paint = try XCTUnwrap(g.paintID), output = try XCTUnwrap(g.outputNode?.id)
        let invert = g.add(.invert, at: .zero)
        try g.connect(NodeLink(from: paint, fromSocket: "Color", to: invert, toSocket: "Color"))
        try g.connect(NodeLink(from: invert, fromSocket: "Color", to: output, toSocket: "Roughness"))
        doc.setNodeGraph(g, layer: id, changed: [invert], undoable: false)
        doc.closeNodeWorkspace()

        doc.setLayerChannel(.baseColor, false)
        let off = try XCTUnwrap(m.activeLayer?.nodeGraph)
        let node = try XCTUnwrap(off.node(paint))
        XCTAssertEqual(NodeSockets.visibleOutputs(node).map(\.name), NodeSockets.visibleOutputs(try XCTUnwrap(g.node(paint))).map(\.name).filter { $0 != "Color" })
        XCTAssertNil(NodeGeometry.socketCenter(node, socket: "Color", isInput: false), "No dot, so no wire")
        XCTAssertNil(off.link(into: invert, socket: "Color"), "As if nothing is connected")
        XCTAssertFalse(off.processingGraph.links.contains { $0.to == invert })
        XCTAssertFalse(GraphEditing.connectedSockets(off).contains(SocketRef(node: invert, socket: "Color", isInput: true)))
        XCTAssertNotNil(off.link(into: output, socket: "Roughness"), "Other wires stay")
        XCTAssertNil(m.activeLayer?.displayImages[.baseColor])
        XCTAssertEqual(off.links, g.links, "The wires are only hidden")

        let saved = try ProjectFile.decode(doc.projectData()).materials[doc.activeMaterial]
        XCTAssertEqual(saved.activeLayer?.nodeGraph?.node(paint)?.hiddenOutputs, ["Color"], "Still hidden after opening the project")

        doc.setLayerChannel(.baseColor, true)
        XCTAssertEqual(m.activeLayer?.nodeGraph, g, "Both come back")
        doc.performUndo()
        XCTAssertEqual(m.activeLayer?.nodeGraph?.node(paint)?.hiddenOutputs, ["Color"])
    }

    // MARK: Wheel and top bar

    func testPaintWheelPlaces() {
        XCTAssertEqual(RadialAction.defaults, [.brush, .fillFamily, .shapeFamily, .palette, .eyedropper, .stencil, .shade, .eraser])
        XCTAssertEqual(RadialAction.decode("undo,fillFamily,,mirrorFamily,redo,panelFamily,shade,eraser"),
                       [.undo, .fillFamily, nil, .palette, .redo, .stencil, .shade, .eraser], "A changed wheel keeps the rest")
        XCTAssertEqual(RadialAction.decode("palette,brushPanel,lastColor,mirrorFamily,,,,"),
                       [.palette, nil, nil, nil, nil, nil, nil, nil], "Never on the wheel twice")
    }

    @MainActor func testLayoutSwitchShowsIcons() throws {
        for layout in ViewLayout.allCases { XCTAssertNotNil(UIImage(systemName: layout.icon)) }
        XCTAssertNotNil(UIImage(systemName: "squareshape.split.3x3"))
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 16, height: 16)
        let bar = ToolbarView(doc: doc, importMode: .constant(nil), onSaveProject: { _ in }, modeling: .constant(.paint))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1376, height: 200))
        window.rootViewController = UIHostingController(rootView: bar)
        window.isHidden = false
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        func find(_ v: UIView) -> UISegmentedControl? {
            (v as? UISegmentedControl) ?? v.subviews.lazy.compactMap(find).first
        }
        let control = try XCTUnwrap(find(window))
        XCTAssertEqual(control.numberOfSegments, 3)
        for i in 0..<3 { XCTAssertNotNil(control.imageForSegment(at: i)) }
        window.isHidden = true
    }

    // MARK: Brush menu

    @MainActor func testTEMPPictures() async throws {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 16, height: 16)
        doc.applyPreset(BrushMaterial.builtIn[0])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot<V: View>(_ name: String, _ size: CGSize, _ view: V) async throws {
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height)
                .background(Color(white: 0.12)).preferredColorScheme(.dark)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).ignoresSafeArea())
            window.rootViewController = host
            window.isHidden = false
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 800_000_000)
            let v = try XCTUnwrap(host.view)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let png = UIGraphicsImageRenderer(size: size, format: f).pngData { _ in v.drawHierarchy(in: v.bounds, afterScreenUpdates: true) }
            let text = Array(png.base64EncodedString())
            for i in stride(from: 0, to: text.count, by: 2000) { print("IMG \(name) " + String(text[i..<min(i + 2000, text.count)])) }
            window.isHidden = true
        }
        try await shot("wide", CGSize(width: 600, height: 560), BrushPanel(doc: doc))
        try await shot("side", CGSize(width: 280, height: 900), BrushPanel(doc: doc))
        try await shot("stroke", CGSize(width: 290, height: 620), BrushStrokeControls(doc: doc).padding().font(.subheadline))
        try await shot("presets", CGSize(width: 380, height: 600), BrushPresetList(doc: doc) {})
        try await shot("bar", CGSize(width: 1376, height: 60), ToolbarView(doc: doc, importMode: .constant(nil), onSaveProject: { _ in }, modeling: .constant(.paint)))
        doc.radialAt = CGPoint(x: 200, y: 200)
        try await shot("wheel", CGSize(width: 400, height: 400), RadialMenuOverlay(doc: doc))
    }

    func testPresetOrderAndMatch() throws {
        let doc = PaintDocument()
        doc.applyPreset(BrushMaterial.builtIn[0])
        XCTAssertEqual(doc.currentPreset?.name, BrushMaterial.builtIn[0].name)
        doc.brush.roughness = 0.123
        XCTAssertNil(doc.currentPreset, "Changed since")
        doc.savePreset(named: "Test plain")
        let plain = try XCTUnwrap(doc.savedPresets.last?.id)
        doc.brush.roughness = 0.321
        doc.savePreset(named: "Test star")
        let star = try XCTUnwrap(doc.savedPresets.last?.id)
        defer { doc.deletePreset(plain); doc.deletePreset(star) }
        doc.toggleBrushFavorite(star)
        let ids = doc.orderedPresets.map(\.id)
        let s = try XCTUnwrap(ids.firstIndex(of: star)), p = try XCTUnwrap(ids.firstIndex(of: plain))
        let b = try XCTUnwrap(ids.firstIndex(of: BrushMaterial.builtIn[0].id))
        XCTAssertLessThan(s, p)
        XCTAssertLessThan(p, b)
        XCTAssertEqual(doc.currentPreset?.name, "Test star")
        doc.brushSize = 37
        XCTAssertNil(doc.currentPreset, "Saved brushes include the size")
    }

    @MainActor func testBrushMenuFitsWithoutScrolling() {
        let doc = PaintDocument()
        let width = FloatingPanelOverlay.size(.brush).width
        XCTAssertGreaterThan(width, BrushMenu.wideWidth)
        let host = UIHostingController(rootView: BrushMenu(doc: doc, wide: true).frame(width: width))
        let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
        XCTAssertLessThan(size.height, 520, "A landscape iPad shows all of it")
        // The side panel's narrowest and widest Brush tabs.
        for (w, wide) in [(270, false), (430, true)] as [(CGFloat, Bool)] {
            let fitting = UIHostingController(rootView: BrushMenu(doc: doc, wide: wide).frame(maxWidth: .infinity))
            XCTAssertLessThanOrEqual(fitting.sizeThatFits(in: CGSize(width: w, height: 3000)).width, w + 0.5)
        }
    }
}
