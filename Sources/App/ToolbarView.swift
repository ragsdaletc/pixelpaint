import SwiftUI

/// The one-row top bar. Tools, brush, color and stencil live in the radial menu.
struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importMode: ImportMode?
    var onSaveProject: () -> Void
    @State private var modeling = false
    @State private var showWireStyle = false
    @State private var showExport = false
    @State private var showTextureSetup = false
    @State private var showPalette = false
    @State private var showRadialEditor = false

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048]

    /// Fill tolerance presets, plus the current value if it's not one of them.
    static func tolerances(including v: Int) -> [Int] {
        Array(Set([0, 4, 8, 16, 24, 32, 48, 64, 96, 128, v])).sorted()
    }

    var body: some View {
        HStack(spacing: 12) {
            fileMenu
                .fullScreenCover(isPresented: $modeling) { ModelWorkspace(doc: doc) }
            materialMenu

            Divider().frame(height: 28)

            HStack(spacing: 6) {
                Circle().fill(doc.displayedBrushColor)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
                Slider(value: Binding(get: { Double(doc.brushSize) },
                                      set: { doc.brushSize = Int($0.rounded()) }),
                       in: 1...64, step: 1)
                    .frame(minWidth: 70, maxWidth: 110)
                Text("\(doc.brushSize)")
                    .font(.callout.monospacedDigit())
                    .frame(width: 24, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Brush size \(doc.brushSize)")

            Picker("Shape", selection: $doc.brushShape) {
                Image(systemName: "square.fill").tag(BrushShape.square)
                Image(systemName: "circle.fill").tag(BrushShape.round)
            }
            .pickerStyle(.segmented)
            .frame(width: 70)

            Button {
                doc.pressureMode = doc.pressureMode.next
            } label: {
                Label(doc.pressureMode.label, systemImage: "hand.draw")
                    .font(.callout)
            }
            .fixedSize()
            .accessibilityLabel("Pressure: \(doc.pressureMode.label)")

            if #available(iOS 17.5, *) {
                ToggleIcon(on: doc.barrelRoll, systemImage: "arrow.clockwise.circle",
                           label: "Barrel roll") { doc.barrelRoll.toggle() }
            }

            ToggleIcon(on: doc.tool == .shade, systemImage: "circle.lefthalf.filled", label: "Shade") {
                doc.tool = doc.tool == .shade ? .brush : .shade
            }

            toolOptions

            Divider().frame(height: 28)

            Button { showPalette = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "swatchpalette")
                    if doc.restrictToPalette, let p = doc.activePalette {
                        ViewThatFits(in: .horizontal) {
                            Text(p.name).font(.caption).lineLimit(1).frame(maxWidth: 90)
                            EmptyView()
                        }
                    }
                }
            }
            .foregroundStyle(doc.restrictToPalette ? Color.accentColor : Color.primary)
            .accessibilityLabel("Palettes")
            .popover(isPresented: $showPalette) {
                PalettePanel(doc: doc).frame(width: 360, height: 560)
            }

            Menu {
                Picker("Dither", selection: $doc.dither) {
                    ForEach(DitherPattern.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } label: {
                Image(systemName: "checkerboard.rectangle")
                    .foregroundStyle(doc.dither != .off ? Color.accentColor : Color.primary)
                    .padding(6)
                    .background(doc.dither != .off ? Color.accentColor.opacity(0.2) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .accessibilityLabel("Dither: \(doc.dither.label)")

            HStack(spacing: 4) {
                ToggleText(on: doc.mirrorX, text: "X", label: "Mirror X") { doc.mirrorX.toggle() }
                ToggleText(on: doc.mirrorY, text: "Y", label: "Mirror Y") { doc.mirrorY.toggle() }
                ToggleText(on: doc.mirrorZ, text: "Z", label: "Mirror Z") { doc.mirrorZ.toggle() }
            }

            Spacer(minLength: 0)

            Menu {
                Picker("Layout", selection: $doc.layout) {
                    Label("Model", systemImage: "cube").tag(ViewLayout.model)
                    Label("Split", systemImage: "rectangle.split.2x1").tag(ViewLayout.split)
                    Label("UV", systemImage: "squareshape.split.2x2").tag(ViewLayout.uv)
                }
            } label: {
                Image(systemName: layoutIcon)
            }
            .accessibilityLabel("Layout")

            viewMenu

            ToggleIcon(on: doc.showLayers, systemImage: "square.3.stack.3d", label: "Layers") {
                doc.showLayers.toggle()
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var layoutIcon: String {
        switch doc.layout {
        case .model: return "cube"
        case .split: return "rectangle.split.2x1"
        case .uv: return "squareshape.split.2x2"
        }
    }

    /// Options that only matter for the current tool.
    @ViewBuilder
    private var toolOptions: some View {
        switch doc.tool {
        case .fill, .islandFill, .triangleFill:
            Divider().frame(height: 28)
            Menu {
                Toggle("Only connected texels", isOn: $doc.fillContiguous)
                Picker("Match colors on", selection: $doc.fillAllLayers) {
                    Text("All visible layers").tag(true)
                    Text("Active layer").tag(false)
                }
                Picker("Tolerance: \(doc.fillTolerance)", selection: $doc.fillTolerance) {
                    ForEach(Self.tolerances(including: doc.fillTolerance), id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.menu)
            } label: {
                Label("Fill", systemImage: "paintbucket")
                    .labelStyle(.iconOnly)
                    .padding(6)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            .accessibilityLabel("Fill options")
        case .rect:
            Divider().frame(height: 28)
            ToggleIcon(on: doc.shapeFilled, systemImage: "rectangle.fill", label: "Filled rectangles") {
                doc.shapeFilled.toggle()
            }
        default:
            EmptyView()
        }
    }

    private var fileMenu: some View {
        Menu {
            Section {
                Button("Model workspace", systemImage: "cube.transparent") { modeling = true }
                    .disabled(doc.mesh.indices.isEmpty || doc.strokeInProgress || doc.editingNodeLayer != nil)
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
            Image(systemName: "doc")
        }
        .accessibilityLabel("File")
        .sheet(isPresented: $showExport) {
            ExportSheet(doc: doc)
        }
    }

    private var materialMenu: some View {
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
            Label(doc.materials.isEmpty ? "-" : doc.activeMaterialObject.name, systemImage: "square.stack.3d.up")
                .lineLimit(1)
                .frame(minWidth: 40, maxWidth: 150, alignment: .leading)
        }
        .sheet(isPresented: $showTextureSetup) {
            TextureSetupSheet(doc: doc)
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("View", selection: $doc.viewMode) {
                ForEach(ViewMode.allCases) { Text($0.label).tag($0) }
            }
            Section("Wireframe") {
                Button("Color and opacity…") { showWireStyle = true }
                Toggle("On the model", isOn: $doc.show3DWire)
                Toggle("In the UV view", isOn: $doc.showUVWire)
            }
            Button("Customize radial menu…", systemImage: "circle.circle") { showRadialEditor = true }
        } label: {
            Image(systemName: "eye")
        }
        .accessibilityLabel("View: \(doc.viewMode.label)")
        .popover(isPresented: $showWireStyle) {
            VStack(spacing: 16) {
                ColorPicker("Wireframe color", selection: $doc.wireColor, supportsOpacity: false)
                HStack {
                    Text("Opacity")
                    Spacer()
                    Text(doc.wireOpacity, format: .percent.precision(.fractionLength(0)))
                }
                Slider(value: $doc.wireOpacity, in: 0...1).accessibilityLabel("Wireframe opacity")
            }
            .frame(width: 260).padding()
        }
        .sheet(isPresented: $showRadialEditor) { RadialEditor() }
    }
}

/// Icon button that looks pressed while on.
struct ToggleIcon: View {
    let on: Bool
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 22, height: 22)
                .padding(5)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Text button (mirror axes) that looks pressed while on.
struct ToggleText: View {
    let on: Bool
    let text: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.callout.weight(.semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
