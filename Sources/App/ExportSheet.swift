import SwiftUI

/// Picks an engine preset and options, builds the files, then asks where to save the folder.
struct ExportSheet: View {
    @Bindable var doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @AppStorage("export.preset") private var presetRaw = ExportPreset.gltf.rawValue
    @AppStorage("export.scale") private var scale = 1
    @AppStorage("export.glb") private var includeGLB = true
    @AppStorage("export.parts") private var preserveParts = true
    @AppStorage("export.shaders") private var formRaw = ShaderForm.hlsl.rawValue
    /// Every shader that changes something, and the ones that are switched off.
    @State private var shaders: [ExportedShader] = []
    @State private var skipped: Set<String> = []
    @State private var failure: String?
    @State private var working = false
    @State private var folder: FolderDocument?
    @State private var saving = false

    private var preset: ExportPreset { ExportPreset(rawValue: presetRaw) ?? .gltf }
    private var form: ShaderForm { ShaderForm(rawValue: formRaw) ?? .hlsl }

    var body: some View {
        let _ = doc.changes
        NavigationStack {
            Form {
                Group {
                Section {
                    Picker("Preset", selection: $presetRaw) {
                        ForEach(ExportPreset.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Maps")
                } footer: {
                    Text(presetHelp + (doc.materials.contains { $0.deep } ? " Height and Normal are 16-bit for the materials set to that." : ""))
                }

                if preset == .unreal, !shaders.isEmpty { shaderSection }

                Section {
                    Segments("Pixel scale", selection: $scale, [1, 2, 4, 8].map { ($0, "\($0)×") })
                } header: {
                    Text("Pixel scale")
                } footer: {
                    Text("Upscales with hard pixels, for engines or viewers that blur small textures. "
                         + "1× is best when you can set the engine to point/nearest filtering."
                         + (doc.materials.contains { $0.smooth } ? " Smooth textures always stay at 1×." : ""))
                }

                Section {
                    Toggle("Include model (.glb)", isOn: $includeGLB)
                    if includeGLB { Segments("Structure", selection: $preserveParts, [(true,"Preserve parts"),(false,"Combine")]) }
                } footer: {
                    Text("A binary glTF with your textures applied and their filtering set to match their style, at 1× scale. "
                         + "Opens in Blender, Godot, Unity (with glTFast), Unreal and most viewers.")
                }

                Section {
                    Button {
                        startExport()
                    } label: {
                        HStack {
                            Text(working ? "Preparing…" : "Export…")
                            if working { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(working)
                } footer: {
                    Text("Saves a folder named \"\(Exporter.safeName(doc.modelName.isEmpty ? "Model" : doc.modelName)) textures\" "
                         + "wherever you choose in Files (iCloud Drive, On My iPad, OneDrive…).")
                }
                }.listRowBackground(Theme.well)
            }
            .sheetStyle()
            .onAppear { shaders = doc.exportedShaders() }
            .scrollBounceBehavior(.basedOnSize)
            .interactiveDismissDisabled(working)
            .alert("Export failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) }
            }
            .fileExporter(isPresented: $saving, document: folder, contentType: .folder,
                          defaultFilename: folder?.wrapper.preferredFilename) { result in
                switch result {
                case .success:
                    doc.flash("Export saved.")
                    dismiss()
                case .failure(let error):
                    failure = error.localizedDescription
                }
                folder = nil
            }
        }
    }

    private var shaderSection: some View {
        Section {
            Segments("Shaders", selection: $formRaw, [(ShaderForm.hlsl.rawValue, "HLSL"), (ShaderForm.nodes.rawValue, "Nodes to paste")])
            ForEach(shaders) { shader in
                Toggle(isOn: Binding(get: { !skipped.contains(shader.id) }, set: { on in
                    if on { skipped.remove(shader.id) } else { skipped.insert(shader.id) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shader.name)
                        Text(shader.problem == nil ? shader.names(form).joined(separator: ", ") : "Has a mistake to fix first")
                            .font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            }
        } header: {
            Text("Shaders")
        } footer: {
            Text(shaderHelp)
        }
    }

    private var shaderHelp: String {
        let how = form == .hlsl
            ? "The code for each shader, and the same code as one finished Custom node that you can paste into an Unreal material."
            : "The whole graph as separate Unreal nodes. Bigger, but easier to change in Unreal afterwards."
        let listed = Set(shaders.map(\.id))
        let others = doc.materials.filter { !listed.contains($0.id.uuidString) }.map(\.name)
        switch others.count {
        case 0: return how
        case 1: return how + " \(others[0]) isn’t listed because it has no shader of its own."
        case 2: return how + " \(others[0]) and \(others[1]) aren’t listed because they have no shader of their own."
        default: return how + " \(others.count) materials aren’t listed because they have no shader of their own."
        }
    }

    private var presetHelp: String {
        switch preset {
        case .separate: return "Base color, roughness, metallic, opacity, height, normal (OpenGL), emissive and AO."
        case .gltf: return "Base color with opacity in alpha; ORM = AO (R), roughness (G), metallic (B); OpenGL normal; emissive."
        case .unity: return "Albedo with opacity in alpha; metallic with smoothness in alpha; OpenGL normal; occlusion; emission; height."
        case .unreal: return "Base color; ORM packed; DirectX normal (green flipped); emissive; opacity."
        case .godot: return "Albedo with opacity in alpha; ORM packed; OpenGL normal; emission; height."
        case .specGloss: return "Diffuse and specular (glossiness in alpha), converted from metallic/roughness; normal; emissive; AO."
        }
    }

    private func startExport() {
        working = true
        let wanted = preset == .unreal ? Set(shaders.map(\.id)).subtracting(skipped) : []
        let options = Exporter.Options(preset: preset, scale: scale, includeGLB: includeGLB, preserveParts: preserveParts, shaders: wanted, form: form)
        Exporter.export(doc, options: options) { result in
            working = false
            switch result {
            case .success(let wrapper):
                folder = FolderDocument(wrapper: wrapper)
                saving = true
            case .failure(let error):
                failure = error.localizedDescription
            }
        }
    }
}
