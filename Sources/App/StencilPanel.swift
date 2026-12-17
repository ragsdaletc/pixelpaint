import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Stencil / decal: load an image and paint it onto the model.
struct StencilPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var photoItem: PhotosPickerItem?
    @State private var importingImage = false

    var body: some View {
        List {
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
                     + "While moving, one finger drags and a pinch resizes; turn it off to orbit again. "
                     + "With Roll on, rolling the Pencil while hovering rotates it.")
            }
        }
        .listStyle(.insetGrouped)
        .reportsPanelHeight()
        .scrollContentBackground(.hidden)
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
