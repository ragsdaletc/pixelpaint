import SwiftUI

/// Picks an engine preset and options, builds the files, then asks where to save the folder.
struct ExportSheet: View {
    @Bindable var doc: PaintDocument
    private func dismiss() { doc.deliveryOpen = false }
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

    @State private var page = "Target"
    @State private var report: AssetReview?
    @State private var reduced = false
    var inspect: (() -> Void)? = nil

    private var preset: ExportPreset { ExportPreset(rawValue: presetRaw) ?? .gltf }
    private var form: ShaderForm { ShaderForm(rawValue: formRaw) ?? .hlsl }

    var body: some View {
        let _ = doc.changes
        NavigationStack {
            Form {
                Group {
                Section {
                    Segments("Export",selection:$page,["Target","Parts","Checks","Files"].map { ($0,$0) })
                }
                if page == "Target" { target }
                if page == "Parts" { parts }
                if page == "Checks" { checks }
                if page == "Files" { files }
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
            .onAppear {
                shaders = doc.exportedShaders()
                reduced = doc.deliveryReduced && doc.mesh.hasDetailPreview
                skipped = doc.deliverySkipped
                if doc.resumeExport { page = "Checks"; doc.resumeExport = false }
            }
            .onChange(of:reduced) { _,value in doc.deliveryReduced = value }
            .onChange(of:skipped) { _,value in doc.deliverySkipped = value }
            .task(id:reduced) {
                report = nil
                let source = doc.mesh, detail = reduced
                let result = await Task.detached(priority:.userInitiated) {
                    AssetReview(source,reduced:detail)
                }.value
                if !Task.isCancelled { report = result }
            }
            .scrollBounceBehavior(.basedOnSize)
            .disabled(working)
            .alert("Export failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working).disabled(working) }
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

    @ViewBuilder private var target:some View {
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
                } footer: {
                    Text("A binary glTF with your textures applied and their filtering set to match their style, at 1× scale. "
                         + "Opens in Blender, Godot, Unity (with glTFast), Unreal and most viewers.")
                }

    }

    @ViewBuilder private var parts:some View {
        Section {
            Toggle("Include model (.glb)",isOn:$includeGLB)
            if includeGLB {
                Segments("Structure",selection:$preserveParts,[(true,"Preserve parts"),(false,"Combine")])
                if doc.mesh.hasDetailPreview {
                    Segments("Detail",selection:$reduced,[(false,"LOD 0"),(true,"LOD 1")])
                }
            }
        }
        if includeGLB {
            Section {
                if let report {
                    if let error = report.failure { Text(error).foregroundStyle(Theme.warning) }
                    else if preserveParts {
                        ForEach(report.parts) { part in
                            HStack {
                                Icon(part.triangles == 0 ? "folder":"cube")
                                Text(part.name)
                                Spacer()
                                if part.collider { Icon("box") }
                                Text(String(part.triangles)).foregroundStyle(Theme.dim)
                            }.padding(.leading,CGFloat(min(8,part.depth))*14)
                        }
                    } else { Text("Model · \(report.triangles) triangles") }
                } else { ProgressView() }
            } header: { Text("GLB preview") } footer: {
                Text(preserveParts ? "Retains names, parents, pivots and orientation. Scale is baked into geometry." : "One static mesh. Independent pivots and attachment metadata will be lost.")
            }
        }
    }

    @ViewBuilder private var checks:some View {
        if let info = report {
            if let message = info.failure { Text(message).foregroundStyle(Theme.warning) }
            else {
                Section("Evaluated geometry") {
                    LabeledContent("Triangles",value:String(info.triangles))
                    LabeledContent("Materials in use",value:String(info.materials))
                    LabeledContent("Outdated bakes",value:String(doc.outdatedBakes.count))
                    LabeledContent("Degenerate triangles",value:String(info.degenerate))
                    LabeledContent("Triangles missing normals",value:String(info.missingNormals))
                    if includeGLB && !preserveParts { Text("Combined export drops part pivots.").foregroundStyle(Theme.warning) }
                }
                Section("Active UVs") {
                    LabeledContent("Outside 0–1",value:String(info.outside))
                    if info.skipped { Text("Large mesh. Inspect overlap in UV by selection.") }
                    else {
                        LabeledContent("Overlapping triangles",value:String(info.overlaps))
                        LabeledContent("Allowed on shared maps",value:String(info.shared))
                    }
                    if let inspect { Button("Inspect UVs") { dismiss(); inspect() } }
                }
            }
        } else { ProgressView("Checking asset…") }
    }

    private var outputNames:[String] {
        let channels:[String]
        switch preset {
        case .separate: channels = ["BaseColor","Roughness","Metallic","Opacity","Height","Normal","Emissive","AO"]
        case .gltf: channels = ["BaseColor","ORM","Normal","Emissive"]
        case .unity: channels = ["Albedo","MetallicSmoothness","Normal","Occlusion","Emission","Height"]
        case .unreal: channels = ["BaseColor","ORM","Normal","Emissive","Opacity"]
        case .godot: channels = ["Albedo","ORM","Normal","Emission","Height"]
        case .specGloss: channels = ["Diffuse","SpecularGlossiness","Normal","Emissive","AO"]
        }
        var result = Exporter.names(doc).flatMap { prefix in channels.map { prefix+"_"+$0+".png" } }
        if includeGLB { result.insert(Exporter.safeName(doc.modelName.isEmpty ? "Model":doc.modelName)+".glb",at:0) }
        if preset == .unreal {
            for shader in shaders where !skipped.contains(shader.id) {
                result += shader.names(form)
                result += Array(shader.ownMaps)
                result += shader.pictures.map { $0.name }
            }
        }
        return Array(Set(result)).sorted()
    }

    private var files:some View {
        Section("Output files") {
            ForEach(outputNames,id:\.self) { name in Text(name) }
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
        let options = Exporter.Options(preset: preset, scale: scale, includeGLB: includeGLB, preserveParts: preserveParts, reducedDetail: reduced, shaders: wanted, form: form)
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
