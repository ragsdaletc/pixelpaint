import SwiftUI

struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importMode: ImportMode?
    var onSaveProject: () -> Void
    @State private var showExport = false
    @State private var showMaterial = false
    @State private var showBrush = false
    @State private var showOptions = false
    @State private var showColor = false
    @AppStorage("quickbar.visible") private var quickVisible = true

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048]

    /// Highlights the options button while something there changes how strokes behave.
    private var optionsBadge: Bool {
        doc.dither != .off || !doc.mirrorAxes.isEmpty || (doc.stencil != nil && doc.stencilVisible)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                Menu {
                    Section {
                        Button("Import model…", systemImage: "cube") { importMode = .model }
                        Picker(selection: $doc.importTextureSize) {
                            ForEach(Self.textureSizes, id: \.self) { s in
                                Text("\(s) × \(s)").tag(s)
                            }
                        } label: {
                            Label("Texture size for models without textures", systemImage: "square.grid.4x3.fill")
                        }
                        .pickerStyle(.menu)
                    }
                    Section {
                        Button("Open project…", systemImage: "folder") { importMode = .project }
                        Button("Save project…", systemImage: "square.and.arrow.down") { onSaveProject() }
                    }
                    Section {
                        Button("Export textures and model…", systemImage: "square.and.arrow.up") { showExport = true }
                        Menu {
                            ForEach(Channel.allCases) { ch in
                                Button(ch.label) { importMode = .imageLayer(ch) }
                            }
                        } label: {
                            Label("Import image as layer", systemImage: "photo.badge.plus")
                        }
                    }
                } label: {
                    Label("File", systemImage: "doc")
                }
                .fixedSize()
                .sheet(isPresented: $showExport) {
                    ExportSheet(doc: doc)
                }

                Menu {
                    Section("Paint on") {
                        ForEach(doc.materials.indices, id: \.self) { i in
                            Button {
                                doc.activeMaterial = i
                            } label: {
                                if i == doc.activeMaterial {
                                    Label(doc.materials[i].name, systemImage: "checkmark")
                                } else {
                                    Text(doc.materials[i].name)
                                }
                            }
                        }
                    }
                    Section("Show") {
                        ForEach(doc.materials.indices, id: \.self) { i in
                            Toggle(doc.materials[i].name, isOn: Binding(
                                get: { !doc.hiddenMaterials.contains(i) },
                                set: { doc.setMaterialHidden(i, !$0) }))
                        }
                        Button("Isolate current material", systemImage: "scope") { doc.isolateActiveMaterial() }
                        Button("Show all", systemImage: "eye") { doc.showAllMaterials() }
                    }
                } label: {
                    Label(doc.materials.isEmpty ? "-" : doc.activeMaterialObject.name,
                          systemImage: "square.stack.3d.up")
                }
                .fixedSize()

                Button {
                    showMaterial = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .popover(isPresented: $showMaterial) {
                    MaterialPanel(doc: doc)
                        .frame(width: 340)
                        .padding()
                }

                Divider().frame(height: 28)

                Picker("Tool", selection: $doc.tool) {
                    Image(systemName: "paintbrush.pointed").tag(Tool.brush)
                    Image(systemName: "eraser").tag(Tool.eraser)
                    Image(systemName: "eyedropper").tag(Tool.eyedropper)
                    Image(systemName: "drop.fill").tag(Tool.fill)
                    Image(systemName: "puzzlepiece").tag(Tool.islandFill)
                    Image(systemName: "line.diagonal").tag(Tool.line)
                    Image(systemName: "rectangle").tag(Tool.rect)
                }
                .pickerStyle(.segmented)
                .frame(width: 320)

                Button {
                    showOptions = true
                } label: {
                    Image(systemName: optionsBadge ? "slider.vertical.3" : "gearshape")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(optionsBadge ? Color.accentColor : Color.primary)
                }
                .popover(isPresented: $showOptions) {
                    ToolOptionsPanel(doc: doc)
                        .frame(width: 380, height: 620)
                }

                Stepper("Size \(doc.brushSize)", value: $doc.brushSize, in: 1...64)
                    .fixedSize()

                Picker("Shape", selection: $doc.brushShape) {
                    Image(systemName: "square.fill").tag(BrushShape.square)
                    Image(systemName: "circle.fill").tag(BrushShape.round)
                }
                .pickerStyle(.segmented)
                .frame(width: 90)

                Menu {
                    Picker("Pencil pressure controls", selection: $doc.pressureMode) {
                        ForEach(PressureMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                } label: {
                    Label("Pressure: \(doc.pressureMode.label)", systemImage: "hand.draw")
                }
                .fixedSize()

                Button {
                    showColor = true
                } label: {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(doc.brushColorBinding.wrappedValue)
                        .frame(width: 28, height: 28)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary, lineWidth: 1))
                }
                .accessibilityLabel("Brush color")
                .popover(isPresented: $showColor) {
                    ColorPanel(doc: doc)
                        .frame(width: 360, height: 600)
                }

                Button {
                    showBrush = true
                } label: {
                    Label(doc.brush.name, systemImage: "paintpalette")
                }
                .fixedSize()
                .popover(isPresented: $showBrush) {
                    BrushPanel(doc: doc)
                        .frame(width: 360, height: 560)
                }

                Divider().frame(height: 28)

                Button { doc.performUndo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!doc.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                Button { doc.performRedo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!doc.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])

                Divider().frame(height: 28)

                Picker("Layout", selection: $doc.layout) {
                    Image(systemName: "cube").tag(ViewLayout.model)
                    Image(systemName: "rectangle.split.2x1").tag(ViewLayout.split)
                    Image(systemName: "squareshape.split.2x2").tag(ViewLayout.uv)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)

                Menu {
                    Picker("View", selection: $doc.viewMode) {
                        ForEach(ViewMode.allCases) { Text($0.label).tag($0) }
                    }
                    Section("Wireframe") {
                        Toggle("On the model", isOn: $doc.show3DWire)
                        Toggle("In the UV view", isOn: $doc.showUVWire)
                    }
                    Toggle("Quick bar", isOn: $quickVisible)
                } label: {
                    Label("View: \(doc.viewMode.label)", systemImage: "eye")
                }
                .fixedSize()

                Button {
                    doc.requestFrame()
                    doc.requestUVFit()
                } label: {
                    Label("Fit", systemImage: "viewfinder")
                }
                .fixedSize()

                Button {
                    doc.showLayers.toggle()
                } label: {
                    Label("Layers", systemImage: "square.3.stack.3d")
                }
                .fixedSize()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }
}

struct MaterialPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var width = 256
    @State private var height = 256
    @AppStorage("targetDensity") private var targetDensity = 32
    @State private var confirmUV = false

    var body: some View {
        let m = doc.activeMaterialObject
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(m.name).font(.headline)
                Text("Values shown where no layer has paint for that channel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(Channel.allCases) { ch in
                    if ch.isColor {
                        ColorPicker(ch.label, selection: doc.fillColorBinding(ch), supportsOpacity: false)
                    } else {
                        ValueSlider(label: ch.label, value: doc.fillBinding(ch))
                    }
                }

                Divider()

                ValueSlider(label: "Normal strength", value: Binding(
                    get: { Double(m.normalStrength) },
                    set: { m.normalStrength = Float($0); doc.materialChanged() }), range: 0...10)
                ValueSlider(label: "Emissive strength", value: Binding(
                    get: { Double(m.emissiveStrength) },
                    set: { m.emissiveStrength = Float($0); doc.materialChanged() }), range: 0...8)

                Divider()

                Text("Texture size: \(m.width) × \(m.height)").font(.subheadline)
                HStack {
                    Picker("Width", selection: $width) {
                        ForEach(ToolbarView.textureSizes, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Text("×")
                    Picker("Height", selection: $height) {
                        ForEach(ToolbarView.textureSizes, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Button("Apply") { doc.resizeActive(width: width, height: height) }
                        .disabled(width == m.width && height == m.height)
                }
                Text("Resizing keeps your pixels hard (nearest neighbor) and clears undo history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                Text("Texel density").font(.subheadline)
                let density = doc.texelDensity
                Text(density > 0 ? String(format: "%.1f px per unit (1 unit = 1 m in most engines)", density)
                                 : "Needs UVs to measure.")
                    .foregroundStyle(.secondary)
                Stepper("Target: \(targetDensity) px/m", value: $targetDensity, in: 4...512, step: 4)
                if let s = doc.suggestedSize(forDensity: Float(targetDensity)) {
                    Button("Resize to \(s.0) × \(s.1) for about \(targetDensity) px/m") {
                        doc.resizeActive(width: s.0, height: s.1)
                        width = s.0
                        height = s.1
                    }
                    .disabled(s.0 == m.width && s.1 == m.height)
                }
                Text("Keep the same density across models so their pixels match in size.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                Button("Make UVs automatically (box projection)", systemImage: "cube.transparent") {
                    if doc.mesh.hasUVs { confirmUV = true } else { doc.generateBoxUVs() }
                }
                .confirmationDialog("Replace this model's UVs?", isPresented: $confirmUV, titleVisibility: .visible) {
                    Button("Replace UVs", role: .destructive) { doc.generateBoxUVs() }
                } message: {
                    Text("Paint you've done will land in different places. Undo history is cleared.")
                }
            }
            .padding()
        }
        .frame(maxHeight: 620)
        .onAppear {
            width = m.width
            height = m.height
        }
    }
}

struct ValueSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) \(value, specifier: "%.2f")")
            Slider(value: $value, in: range)
        }
    }
}
