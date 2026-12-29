import SwiftUI
import XCTest
import simd
@testable import PixelPaint

/// Temporary. Runs last: it's slow enough for the document to autosave.
final class ZTempPictures: XCTestCase {
    @MainActor func testPictures() async throws {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 64, height: 64)
        doc.changeScene { $0.duplicate(0) }
        doc.applyPreset(BrushMaterial.builtIn[0])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot<V: View>(_ name: String, _ size: CGSize, _ view: V) async throws {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height)
                .background(Theme.canvas).foregroundStyle(Theme.ink, Theme.dim, Theme.dim).tint(Theme.accent).preferredColorScheme(.dark)
                .ignoresSafeArea())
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
        func bar(_ mode: WorkspaceMode) -> some View {
            ToolbarView(doc: doc, importMode: .constant(nil), onSaveProject: { _ in }, modeling: .constant(mode))
                .background(Theme.bar).frame(maxHeight: .infinity, alignment: .top)
        }
        try await shot("barwide", CGSize(width: 1376, height: 90), bar(.paint))
        try await shot("bartall", CGSize(width: 1032, height: 90), bar(.paint))
        let edit = ModelEdit(doc)
        edit.select(0)
        edit.changeModifiers(0) { $0.append(MeshModifier(kind: .bevel)) }
        try await shot("modifiers", CGSize(width: 360, height: 640), ModifierPanel(edit: edit, doc: doc, index: 0, subject: doc.mesh.objects[0]).background(Theme.panel))
        try await shot("mirror", CGSize(width: 360, height: 420), MirrorPanel(doc: doc).background(Theme.panel))
        try await shot("light", CGSize(width: 340, height: 760), LightingPage(doc: doc).padding().background(Theme.panel))
        try await shot("stencil", CGSize(width: 360, height: 480), StencilPanel(doc: doc))
        try await shot("setup", CGSize(width: 520, height: 700), TextureSetupSheet(doc: doc))
        try await shot("smart", CGSize(width: 560, height: 700), SmartMaterialLibrary(doc: doc))
        try await shot("customize", CGSize(width: 560, height: 800), RadialEditor(page: .face))
        try await shot("chips", CGSize(width: 700, height: 420), HStack {
            DisplayChip(doc: doc)
            OptionCard(title: "Pack", close: {}) {
                Bar("Margin", .constant(4), 0...128, unit: " px")
                Toggle("Same texel density", isOn: .constant(true))
                Button("Pack islands") {}.buttonStyle(.main)
            }
            ToolBadge(doc: doc, icon: "gizmo", title: "Move", detail: "2 faces")
        })
        doc.addNodeLayer(from: nil)
        let layer = try XCTUnwrap(doc.activeMaterialObject.activeLayerID)
        var g = try XCTUnwrap(doc.activeMaterialObject.layers.find(layer)?.nodeGraph)
        for (i, kind) in [NodeKind.noise, .math, .colorRamp, .position].enumerated() {
            _ = g.add(kind, at: SIMD2(220 + Float(i % 2) * 220, 20 + Float(i / 2) * 220))
        }
        doc.setNodeGraph(g, layer: layer, changed: [], undoable: false)
        let model = NodeWorkspaceModel(doc: doc, layerID: layer)
        try await shot("graph", CGSize(width: 700, height: 500), GraphCanvas(model: model) { _ in })
        try await shot("addnode", CGSize(width: 480, height: 760), NodeBrowser(mode: .add, model: model, custom: [], size: CGSize(width: 480, height: 760)))
        withExtendedLifetime(edit) {}
    }
}
