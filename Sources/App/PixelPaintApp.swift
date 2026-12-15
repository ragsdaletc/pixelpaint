import SwiftUI
import UniformTypeIdentifiers

@main
struct PixelPaintApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var doc = PaintDocument()
    @State private var importing = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ToolbarView(doc: doc, importing: $importing)
                Divider()
                CanvasArea(doc: doc)
            }
            if doc.showLayers {
                Divider()
                LayersPanel(doc: doc)
                    .frame(width: 300)
            }
        }
        .background(KeyboardShortcuts(doc: doc))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                if !urls.isEmpty { doc.importFiles(urls) }
            case .failure(let error):
                doc.errorMessage = error.localizedDescription
            }
        }
        .alert("Import failed",
               isPresented: Binding(get: { doc.errorMessage != nil },
                                    set: { if !$0 { doc.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(doc.errorMessage ?? "")
        }
        .overlay {
            if doc.isLoading {
                ProgressView("Loading model...")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

/// Keeps both canvases alive (so camera and zoom survive layout changes) and
/// collapses the hidden one to zero width.
struct CanvasArea: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        HStack(spacing: 1) {
            ViewportRepresentable(doc: doc)
                .frame(maxWidth: doc.layout == .uv ? 0 : .infinity)
                .overlay(alignment: .bottomLeading) {
                    if !doc.mesh.hasUVs {
                        Text("This model has no UVs, so it can't be painted yet. Unwrap it in Blender first.")
                            .font(.callout)
                            .padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .padding()
                    }
                }
            UVPane(doc: doc)
        }
        .background(Color.black)
        .overlay(alignment: .top) {
            if let message = doc.toast {
                Text(message)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: doc.toast)
        .ignoresSafeArea(edges: .bottom)
    }
}

/// Hardware keyboard shortcuts (invisible buttons).
private struct KeyboardShortcuts: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        ZStack {
            Button("Brush") { doc.tool = .brush }.keyboardShortcut("b", modifiers: [])
            Button("Eraser") { doc.tool = .eraser }.keyboardShortcut("e", modifiers: [])
            Button("Eyedropper") { doc.tool = .eyedropper }.keyboardShortcut("i", modifiers: [])
            Button("Fill") { doc.tool = .fill }.keyboardShortcut("g", modifiers: [])
            Button("Island fill") { doc.tool = .islandFill }.keyboardShortcut("f", modifiers: [])
            Button("Line") { doc.tool = .line }.keyboardShortcut("l", modifiers: [])
            Button("Rectangle") { doc.tool = .rect }.keyboardShortcut("r", modifiers: [])
            Button("Cycle dither") {
                let all = DitherPattern.allCases
                doc.dither = all[(all.firstIndex(of: doc.dither)! + 1) % all.count]
            }.keyboardShortcut("d", modifiers: [])
            Button("Mirror X") { doc.mirrorX.toggle() }.keyboardShortcut("x", modifiers: [])
            Button("Wireframe") { doc.show3DWire.toggle() }.keyboardShortcut("w", modifiers: [])
            Button("Smaller brush") { doc.brushSize = max(1, doc.brushSize - 1) }.keyboardShortcut("[", modifiers: [])
            Button("Larger brush") { doc.brushSize = min(64, doc.brushSize + 1) }.keyboardShortcut("]", modifiers: [])
            Button("New layer") { doc.addLayer() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Toggle layers") { doc.showLayers.toggle() }.keyboardShortcut("l", modifiers: [.command])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The UV canvas, collapsed when the layout shows only the model.
private struct UVPane: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        UVRepresentable(doc: doc)
            .frame(maxWidth: doc.layout == .model ? 0 : .infinity)
    }
}

struct ViewportRepresentable: UIViewRepresentable {
    let doc: PaintDocument
    func makeUIView(context: Context) -> ViewportView { ViewportView(doc: doc) }
    func updateUIView(_ uiView: ViewportView, context: Context) { uiView.setNeedsDisplay() }
}

struct UVRepresentable: UIViewRepresentable {
    let doc: PaintDocument
    func makeUIView(context: Context) -> UVView { UVView(doc: doc) }
    func updateUIView(_ uiView: UVView, context: Context) { uiView.setNeedsDisplay() }
}
