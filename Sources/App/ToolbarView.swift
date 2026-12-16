import SwiftUI

struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importMode: ImportMode?
    var onSaveProject: () -> Void
    @State private var showExport = false
    @State private var showTextureSetup = false
    @State private var showBrush = false
    @State private var showOptions = false
    @State private var showColor = false
    @State private var showRadialEditor = false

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
                    Section {
                        Button("Texture setup…", systemImage: "square.resize") { showTextureSetup = true }
                    }
                } label: {
                    Label(doc.materials.isEmpty ? "-" : doc.activeMaterialObject.name,
                          systemImage: "square.stack.3d.up")
                }
                .fixedSize()
                .sheet(isPresented: $showTextureSetup) {
                    TextureSetupSheet(doc: doc)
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
                    Button("Customize radial menu…", systemImage: "circle.circle") { showRadialEditor = true }
                } label: {
                    Label("View: \(doc.viewMode.label)", systemImage: "eye")
                }
                .fixedSize()
                .sheet(isPresented: $showRadialEditor) { RadialEditor() }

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
