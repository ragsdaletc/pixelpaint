import SwiftUI
import XCTest
import simd
@testable import PixelPaint

final class Build113Tests: XCTestCase {
    // MARK: Match 3D size

    /// A square one meter wide and one two meters wide, each filling the texture.
    private func squares() -> UVChart {
        let doc = PaintDocument()
        doc.changeScene {
            $0.add(.plane, size: 1, segments: 1)
            $0.add(.plane, size: 2, segments: 1)
        }
        return UVChart(doc.mesh, material: Submesh.unassigned, topo: EditTopology(doc.mesh))
    }

    /// Size on the model and on the texture, smallest on the model first.
    private func sizes(_ chart: UVChart, _ values: [UVPoint]) -> [(island: Int, model: Float, texture: Float)] {
        chart.groups.map { key, corners in
            let area = corners.filter { $0 % 3 == 0 }.reduce(UVPoint.zero) { $0 + chart.areas($1 / 3, values) }
            return (key, area.x, area.y)
        }.sorted { $0.model < $1.model }
    }

    func testMatchingSizeKeepsTheTotalAndTheCenters() throws {
        let chart = squares()
        let before = sizes(chart, chart.coordinates)
        XCTAssertEqual(before.count, 2)
        let all = Set(before.map(\.island))
        let values = try XCTUnwrap(chart.matchingSize(chart.coordinates, islands: all, shown: all))
        let after = sizes(chart, values)
        XCTAssertEqual(after[1].texture / after[0].texture, after[1].model / after[0].model, accuracy: 0.001)
        XCTAssertEqual(after[0].texture + after[1].texture, before[0].texture + before[1].texture, accuracy: 0.001)
        for corners in chart.groups.values {
            func center(_ v: [UVPoint]) -> UVPoint {
                let p = corners.map { v[$0] }
                return (p.reduce(p[0], simd_min) + p.reduce(p[0], simd_max)) / 2
            }
            XCTAssertLessThan(simd_distance(center(chart.coordinates), center(values)), 1e-4)
        }
        let again = try XCTUnwrap(chart.matchingSize(values, islands: all, shown: all))
        for i in chart.corners { XCTAssertLessThan(simd_distance(again[i], values[i]), 1e-4) }
    }

    func testOneIslandMatchesTheRest() throws {
        let chart = squares()
        let before = sizes(chart, chart.coordinates)
        let all = Set(before.map(\.island))
        let values = try XCTUnwrap(chart.matchingSize(chart.coordinates, islands: [before[0].island], shown: all))
        let after = sizes(chart, values)
        XCTAssertEqual(after[1].texture, before[1].texture, accuracy: 1e-5, "The other island stays")
        XCTAssertEqual(after[0].texture, before[1].texture / 4, accuracy: 0.001)
        XCTAssertNil(chart.matchingSize(chart.coordinates, islands: [before[0].island], shown: [before[0].island]))
        XCTAssertNil(chart.matchingSize(chart.coordinates, islands: [], shown: all))
    }

    // MARK: Wheels and icons

    func testClearBecomesFit() {
        XCTAssertEqual(RingSet.island.decode("Clear,Pack,,,,,,"), [.fit, .pack, nil, nil, nil, nil, nil, nil])
        XCTAssertEqual(RingSet.island.decode("Clear,Fit,,,,,,"), [nil, .fit, nil, nil, nil, nil, nil, nil])
        XCTAssertTrue(RingSet.uv.allSatisfy { $0.choices.contains(.matchSize) })
    }

    func testEveryIconHasAPicture() {
        for page in RingSet.allCases { XCTAssertTrue(PixelIcon.has(page.icon), page.icon) }
        for tab in PropertyTab.allCases { XCTAssertTrue(PixelIcon.has(tab.icon), tab.icon) }
        for layout in ViewLayout.allCases { XCTAssertTrue(PixelIcon.has(layout.icon), layout.icon) }
        for slice in WheelSlice.allCases { XCTAssertTrue(PixelIcon.has(slice.icon), slice.icon) }
        for kind in NodeKind.allCases { XCTAssertTrue(PixelIcon.has(kind.icon), "\(kind) \(kind.icon)") }
        XCTAssertEqual(PixelIcon.image("cube")?.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(PixelIcon.image("cube", size: 16)?.size, CGSize(width: 16, height: 16))
        XCTAssertNil(PixelIcon.image("no such icon"))
    }

    func testNodeHeadingsKeepEveryNode() {
        for slice in WheelSlice.allCases {
            let items = NodeWheel.items(slice, hasOutput: false, blocked: [], custom: [], wire: nil)
            let sections = NodeWheel.sections(slice, items)
            let shown = sections.flatMap(\.items)
            XCTAssertEqual(shown.count, items.count, slice.title)
            XCTAssertTrue(items.allSatisfy(shown.contains), slice.title)
            XCTAssertTrue(sections.dropLast().allSatisfy { !$0.title.isEmpty }, slice.title)
        }
    }

    // MARK: Controls

    func testWholeNumberBarKeepsItsSteps() {
        var voxels = 24
        let bar = Bar("Voxels", Binding(get: { voxels }, set: { voxels = $0 }), 8...64, step: 4)
        bar.value.wrappedValue = 29.4
        XCTAssertEqual(voxels, 28)
        bar.value.wrappedValue = 500
        XCTAssertEqual(voxels, 64)
        var share = 0.5
        let percent = Bar(percent: "Opacity", Binding(get: { share }, set: { share = $0 }))
        XCTAssertEqual(percent.value.wrappedValue, 50)
        percent.value.wrappedValue = 25
        XCTAssertEqual(share, 0.25, accuracy: 1e-6)
    }

    func testSteppedCornersStayInsideTheirFrame() {
        let frame = CGRect(x: 10, y: 20, width: 80, height: 40)
        let path = Stepped(.large).path(in: frame)
        XCTAssertEqual(path.boundingRect, frame)
        XCTAssertFalse(path.contains(CGPoint(x: 11, y: 21)))
        XCTAssertTrue(path.contains(CGPoint(x: 50, y: 40)))
        XCTAssertTrue(Stepped().path(in: .zero).isEmpty)
        XCTAssertEqual(Stepped().inset(by: 2).path(in: frame).boundingRect, frame.insetBy(dx: 2, dy: 2))
    }

    func testTimingAddsUpWhatWasMeasured() {
        let was = Timing.on
        defer { Timing.on = was; _ = Timing.take() }
        Timing.on = true
        _ = Timing.take()
        Timing.add("test", 0.002)
        Timing.add("test", 0.004)
        let row = Timing.take().first { $0.name == "test" }
        XCTAssertEqual(row?.count, 2)
        XCTAssertEqual(row?.average ?? 0, 0.003, accuracy: 1e-6)
        XCTAssertEqual(row?.worst ?? 0, 0.004, accuracy: 1e-6)
        Timing.on = false
        Timing.add("test", 1)
        XCTAssertNil(Timing.take().first { $0.name == "test" })
    }

    // MARK: One undo for every workspace

    @MainActor func testUndoIsTheSameEverywhere() {
        let doc = PaintDocument()
        let edit = ModelEdit(doc)
        doc.currentEditor = edit
        let count = doc.mesh.objects.count
        doc.changeScene { $0.duplicate(0) }
        for workspace in [WorkspaceMode.model, .paint] {
            doc.history(redo: false, in: workspace)
            XCTAssertEqual(doc.mesh.objects.count, count, "\(workspace)")
            doc.history(redo: true, in: workspace)
            XCTAssertEqual(doc.mesh.objects.count, count + 1, "\(workspace)")
        }
        withExtendedLifetime(edit) {}
    }

    // MARK: Pictures

    @MainActor func testTEMPPictures() async throws {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 64, height: 64)
        doc.changeScene { $0.duplicate(0) }
        doc.applyPreset(BrushMaterial.builtIn[0])
        let edit = ModelEdit(doc)
        edit.select(0)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot<V: View>(_ name: String, _ size: CGSize, _ view: V) async throws {
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height)
                .background(Theme.canvas).tint(Theme.accent).preferredColorScheme(.dark)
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
        try await shot("bar", CGSize(width: 1376, height: 120), ToolbarView(doc: doc, importMode: .constant(nil), onSaveProject: { _ in }, modeling: .constant(.paint)))
        try await shot("paint", CGSize(width: 420, height: 980), PaintProperties(doc: doc) { _ in })
        try await shot("model", CGSize(width: 420, height: 980), ScenePanel(edit: edit, doc: doc))
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        let noise = g.add(.noise, at: SIMD2(40, 60))
        doc.setNodeGraph(g, layer: layer, changed: [noise], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        try await shot("graph", CGSize(width: 700, height: 500), GraphCanvas(model: model) { _ in })
        try await shot("nodecard", CGSize(width: 340, height: 700), NodeCard(model: model, nodeID: noise))
        try await shot("brush", CGSize(width: 600, height: 560), BrushPanel(doc: doc).background(Theme.panel))
        try await shot("export", CGSize(width: 560, height: 700), ExportSheet(doc: doc))
        try await shot("palette", CGSize(width: 360, height: 560), PalettePanel(doc: doc).background(Theme.panel))
        try await shot("color", CGSize(width: 360, height: 520), ColorPanel(doc: doc).background(Theme.panel))
        doc.radialAt = CGPoint(x: 200, y: 200)
        try await shot("wheel", CGSize(width: 400, height: 400), RadialMenuOverlay(doc: doc))
        try await shot("editwheel", CGSize(width: 400, height: 400), EditingRing(doc: doc, page: .face, change: { _ in }, enabled: { _ in true }, active: { $0 == .gizmo }, perform: { _ in }))
        doc.radialAt = nil
        withExtendedLifetime(edit) {}
    }
}
