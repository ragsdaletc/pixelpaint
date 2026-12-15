import SwiftUI

struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importing: Bool
    @State private var showMaterial = false

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                Menu {
                    Picker("Texture size for new imports", selection: $doc.importTextureSize) {
                        ForEach(Self.textureSizes, id: \.self) { s in
                            Text("\(s) × \(s)").tag(s)
                        }
                    }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                } primaryAction: {
                    importing = true
                }
                .fixedSize()

                Menu {
                    ForEach(doc.materials.indices, id: \.self) { i in
                        Button(doc.materials[i].name) { doc.activeMaterial = i }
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
                }
                .pickerStyle(.segmented)
                .frame(width: 150)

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

                ColorPicker("Brush color", selection: doc.brushColorBinding, supportsOpacity: false)
                    .labelsHidden()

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

    var body: some View {
        let m = doc.activeMaterialObject
        VStack(alignment: .leading, spacing: 14) {
            Text(m.name).font(.headline)

            ColorPicker("Base fill (unpainted areas)", selection: Binding(
                get: { Color(red: Double(m.fillColor.x), green: Double(m.fillColor.y), blue: Double(m.fillColor.z)) },
                set: { m.fillColor = PaintDocument.rgbaFloat(from: $0); doc.materialChanged() }
            ), supportsOpacity: false)

            VStack(alignment: .leading) {
                Text("Roughness \(m.roughness, specifier: "%.2f")")
                Slider(value: Binding(
                    get: { Double(m.roughness) },
                    set: { m.roughness = Float($0); doc.materialChanged() }), in: 0...1)
            }
            VStack(alignment: .leading) {
                Text("Metallic \(m.metallic, specifier: "%.2f")")
                Slider(value: Binding(
                    get: { Double(m.metallic) },
                    set: { m.metallic = Float($0); doc.materialChanged() }), in: 0...1)
            }
            Text("Roughness and metallic are whole-material values for now. Painting them comes with full PBR (M3).")
                .font(.caption)
                .foregroundStyle(.secondary)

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
        }
        .onAppear {
            width = m.width
            height = m.height
        }
    }
}
