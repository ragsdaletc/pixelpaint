import SwiftUI
import XCTest
import simd
@testable import PixelPaint

/// Temporary. Runs last: it's slow enough for the document to autosave.
final class ZTempPictures: XCTestCase {
    @MainActor func testPictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RecentProjects.directoryOverride = folder.appendingPathComponent("Recent")
        defer { RecentProjects.directoryOverride = nil }
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 64, height: 64)
        doc.applyPreset(BrushMaterial.builtIn[0])
        for name in ["Shield", "Crate with a long name that goes on", "Column"] {
            let url = folder.appendingPathComponent(name + ".pxpaint")
            try Data([1]).write(to: url)
            if let id = RecentProjects.note(url), name != "Column" {
                let bytes = ProjectPicture.bytes(ProjectPicture.trace(doc.paintMesh), materials: doc.materials)
                try ProjectPicture.image(bytes)?.pngData()?.write(to: RecentProjects.picture(id))
            }
        }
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
            try await Task.sleep(nanoseconds: 900_000_000)
            let v = try XCTUnwrap(host.view)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            let png = UIGraphicsImageRenderer(size: size, format: f).pngData { _ in v.drawHierarchy(in: v.bounds, afterScreenUpdates: true) }
            let text = Array(png.base64EncodedString())
            for i in stride(from: 0, to: text.count, by: 2000) { print("IMG \(name) " + String(text[i..<min(i + 2000, text.count)])) }
            window.isHidden = true
        }
        func bar() -> some View {
            ToolbarView(doc: doc, importMode: .constant(nil), onSaveProject: { _ in }, modeling: .constant(.paint))
                .background(Theme.bar).frame(maxHeight: .infinity, alignment: .top)
        }
        try await shot("start", CGSize(width: 1376, height: 900), StartView(doc: doc, pick: { _ in }, open: { _ in }, new: {}, close: {}))
        for tab in LibraryTab.allCases {
            try await shot("library" + tab.rawValue, CGSize(width: 760, height: 620), LibraryView(doc: doc, request: LibraryRequest(tab: tab)))
        }
        for (name, tool) in [("brush", Tool.brush), ("clone", .clone), ("smudge", .smudge)] {
            doc.tool = tool
            try await shot("barwide" + name, CGSize(width: 1376, height: 70), bar())
            try await shot("bartall" + name, CGSize(width: 1032, height: 70), bar())
        }
        doc.radialAxis = 2
        try await shot("mirror", CGSize(width: 320, height: 520), MirrorPanel(doc: doc))
        let edit = ModelEdit(doc)
        edit.mode = .vertex
        edit.select(0)
        edit.start(.move)
        edit.softSelection.on = true
        try await shot("move", CGSize(width: 266, height: 260), VStack(spacing: 12) { MoveOptions(edit: edit, op: .move) }.padding(12).background(Theme.panel))
        edit.finish(false)
        doc.setReference(try XCTUnwrap(ProjectPicture.image(ProjectPicture.bytes(ProjectPicture.trace(doc.paintMesh), materials: doc.materials))?.pngData()))
        try await shot("reference", CGSize(width: 700, height: 500), ReferenceOverlay(doc: doc))
    }
}
