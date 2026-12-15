import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Settings that change how strokes behave: dither, mirror, fill, shapes, stencil, helpers.
struct ToolOptionsPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var photoItem: PhotosPickerItem?
    @State private var importingImage = false

    var body: some View {
        List {
            Section {
                Picker("Pattern", selection: $doc.dither) {
                    ForEach(DitherPattern.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Dither")
            } footer: {
                Text("Paints only the texels in the pattern, so shading stays crisp. "
                     + "\"Ordered (by pressure)\" fills more texels the harder you press.")
            }

            Section {
                HStack {
                    Toggle("X", isOn: $doc.mirrorX).toggleStyle(.button)
                    Toggle("Y", isOn: $doc.mirrorY).toggleStyle(.button)
                    Toggle("Z", isOn: $doc.mirrorZ).toggleStyle(.button)
                }
                .buttonStyle(.bordered)
            } header: {
                Text("Mirror")
            } footer: {
                Text("Strokes are repeated across the model's center. Works on the model and in the UV view.")
            }

            Section {
                Toggle("Only connected texels", isOn: $doc.fillContiguous)
                Picker("Match colors on", selection: $doc.fillAllLayers) {
                    Text("All layers").tag(true)
                    Text("Active layer").tag(false)
                }
                Stepper("Tolerance \(doc.fillTolerance)", value: $doc.fillTolerance, in: 0...128, step: 4)
            } header: {
                Text("Fill bucket")
            } footer: {
                Text("Matches the channel shown in the View menu. The island tool fills a whole UV island.")
            }

            Section("Line and rectangle (UV view)") {
                Toggle("Filled rectangles", isOn: $doc.shapeFilled)
            }

            stencilSection

            Section {
                Button("Outline the active layer", systemImage: "square.dashed") { doc.outlineActiveLayer() }
                Button("Bake quick AO layer", systemImage: "circle.lefthalf.filled") { doc.bakeQuickAO() }
                    .disabled(doc.isLoading)
            } header: {
                Text("Helpers")
            } footer: {
                Text("Outline uses the brush's channels and paints one texel around everything on the layer.")
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: photoItem) { _, item in
            guard let item = item else { return }
            item.loadTransferable(type: Data.self) { result in
                DispatchQueue.main.async {
                    if case .success(let data?) = result { setStencil(data) }
                    photoItem = nil
                }
            }
        }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { setStencil(data) }
        }
    }

    @ViewBuilder
    private var stencilSection: some View {
        Section {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Image from Photos", systemImage: "photo")
            }
            Button("Image from Files", systemImage: "folder") { importingImage = true }
            if doc.stencil != nil {
                Toggle("Show stencil", isOn: $doc.stencilVisible)
                Toggle("Move and resize with fingers", isOn: $doc.stencilEditing)
                Toggle("Paint the stencil's colors", isOn: $doc.stencilUseColor)
                VStack(alignment: .leading) {
                    Text("Overlay opacity")
                    Slider(value: $doc.stencilOverlayOpacity, in: 0.1...1)
                }
                Button("Project whole stencil now", systemImage: "square.and.arrow.down.on.square") {
                    doc.projectStencilAction?()
                }
                Button("Remove stencil", systemImage: "trash", role: .destructive) {
                    doc.stencil = nil
                    doc.stencilEditing = false
                }
            }
        } header: {
            Text("Stencil / decal")
        } footer: {
            Text("The brush paints the image wherever you stroke the model. With colors off, it masks the brush instead. "
                 + "While moving, one finger drags and a pinch resizes; turn it off to orbit again.")
        }
    }

    private func setStencil(_ data: Data) {
        guard let s = Stencil(data: data, viewSize: doc.viewportSize) else {
            doc.errorMessage = "That image couldn't be read."
            return
        }
        doc.stencil = s
        doc.stencilVisible = true
        doc.stencilEditing = true
        doc.tool = .brush
        if doc.layout == .uv { doc.layout = .split }
    }
}
