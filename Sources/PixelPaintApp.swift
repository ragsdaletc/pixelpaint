import SwiftUI

@main
struct PixelPaintApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var status = "Draw on the grid with Apple Pencil"

    var body: some View {
        ZStack(alignment: .topLeading) {
            MetalCanvasView(status: $status)
                .ignoresSafeArea()
            Text(status)
                .font(.system(.body, design: .monospaced))
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding()
        }
    }
}

struct MetalCanvasView: UIViewRepresentable {
    @Binding var status: String

    func makeUIView(context: Context) -> CanvasMTKView {
        let view = CanvasMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        let binding = $status
        view.onStatus = { text in
            DispatchQueue.main.async { binding.wrappedValue = text }
        }
        return view
    }

    func updateUIView(_ uiView: CanvasMTKView, context: Context) {}
}
