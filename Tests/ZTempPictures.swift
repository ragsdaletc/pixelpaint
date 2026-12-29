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
        doc.tool = .gradient
        try await shot("bargradient", CGSize(width: 1376, height: 90), bar(.paint))
        doc.tool = .select
        doc.selectMethod = .color
        doc.selectPixels(PixelArea.box(SIMD2(4, 4), SIMD2(30, 30), width: 64, height: 64), on: 0)
        try await shot("barselect", CGSize(width: 1376, height: 90), bar(.paint))
        try await shot("barselecttall", CGSize(width: 1032, height: 90), bar(.paint))
        try await shot("selectbar", CGSize(width: 640, height: 90), PixelSelectionBar(doc: doc))
        doc.tool = .brush
        try await shot("selectchip", CGSize(width: 640, height: 90), PixelSelectionBar(doc: doc))
        doc.openRadial(at: CGPoint(x: 200, y: 200))
        try await shot("wheel", CGSize(width: 400, height: 400), RadialMenuOverlay(doc: doc))
        try await shot("sidepanel", CGSize(width: 600, height: 300), HStack(spacing: 0) {
            Theme.canvas
            SidePanel(open: true) { Text("Panel").frame(width: 300, height: 300).background(Theme.panel) }
        })
    }
}
