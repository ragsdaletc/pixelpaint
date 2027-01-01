import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Stencil / decal: load an image and paint it onto the model.
struct StencilPanel: View {
    @Bindable var doc: PaintDocument
    @State private var photoItem: PhotosPickerItem?
    @State private var importingImage = false

    var body: some View {
        let _ = doc.changes
        List {
            Section {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("Image from Photos", icon: "photo")
                }
                Button("Image from Files", icon: "folder") { importingImage = true }
                if doc.stencil != nil {
                    Toggle("Show stencil", isOn: $doc.stencilVisible)
                    Toggle("Move and resize with fingers", isOn: $doc.stencilEditing)
                    Segments("What the stencil paints", selection: use,
                             [(StencilUse.colors, "Colors"), (.normals, "Normals"), (.mask, "Mask")])
                    if doc.stencilUse == .normals {
                        Segments("Which way its green points", selection: $doc.normalsGreenUp, [(true, "Green up"), (false, "Green down")])
                    }
                    Bar(percent: "Overlay opacity", $doc.stencilOverlayOpacity, from: 0.1)
                    Button("Project whole stencil now", icon: "import") {
                        doc.projectStencilAction?()
                    }
                    Button("Remove stencil", icon: "trash", role: .destructive) {
                        doc.stencil = nil
                        doc.stencilEditing = false
                    }
                }
            } header: {
                Text("Stencil / decal")
            } footer: {
                Text("The brush paints the image wherever you stroke the model. As Normals, a normal map goes on the Normal channel. "
                     + "As a Mask, it only decides where the brush paints. "
                     + "While moving, one finger drags and a pinch resizes; turn it off to orbit again. "
                     + "With Roll on, rolling the Pencil while hovering rotates it.")
            }
            .listRowBackground(Theme.well)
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

    /// Normals need the brush to paint that channel, and usually nothing else.
    private var use: Binding<StencilUse> {
        Binding(get: { doc.stencilUse }, set: { now in
            if now == .normals { doc.brush.channels.insert(.normal) }
            doc.stencilUse = now
        })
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
