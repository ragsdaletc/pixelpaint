import SwiftUI

enum WorkspaceMode { case model, uv, paint }

/// The one-row top bar. Tools, brush, color and stencil live in the radial menu.
struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importMode: ImportMode?
    var onSaveProject: () -> Void
    @Binding var modeling: WorkspaceMode
    @State private var confirmNew = false
    var drawing = false
    func duringCurve(_ active: Bool) -> Self {
        var bar = self
        bar.drawing = active
        return bar
    }
    @State private var showExport = false
    @State private var showTextureSetup = false
    @State private var showPalette = false

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048]

    /// Fill tolerance presets, plus the current value if it's not one of them.
    static func tolerances(including v: Int) -> [Int] {
        Array(Set([0, 4, 8, 16, 24, 32, 48, 64, 96, 128, v])).sorted()
    }

    var body: some View {
        HStack(spacing: 6) {
            fileMenu.disabled(drawing)
            materialMenu.disabled(drawing)
            WorkspaceViewMenu(doc:doc,workspace:modeling)
            HStack(spacing: 0) {
                workspace("Model", .model)
                workspace("UV", .uv)
                workspace("Paint", .paint)
            }.background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .disabled(drawing)
            Divider().frame(height: 28)
            if modeling == .paint {
                ScrollView(.horizontal, showsIndicators: false) { paintControls }
                    .scrollBounceBehavior(.basedOnSize)
                ToggleIcon(on: doc.showLayers, systemImage: "square.3.stack.3d", label: "Layers") {
                    doc.showLayers.toggle()
                }
            }
        }.padding(.horizontal, 8).frame(height: 56)
    }

    private func workspace(_ name: String, _ model: WorkspaceMode) -> some View {
        Button { modeling = model } label: {
            Text(name).font(.callout.weight(.medium)).frame(width: model == .uv ? 44 : 62, height: 44)
                .background(modeling == model ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(modeling == model ? .isSelected : [])
        .disabled((model != .model && doc.mesh.indices.isEmpty) || (model != .paint && (doc.strokeInProgress || doc.editingNodeLayer != nil)))
    }

    private var paintControls: some View {
        HStack(spacing: 5) {
            toolOptions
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
                    .font(.callout).frame(minHeight: 44).contentShape(Rectangle())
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
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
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
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    .background(doc.dither != .off ? Color.accentColor.opacity(0.2) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .accessibilityLabel("Dither: \(doc.dither.label)")

            HStack(spacing: 4) {
                ToggleText(on: doc.mirrorX, text: "X", label: "Mirror X") { doc.mirrorX.toggle() }
                ToggleText(on: doc.mirrorY, text: "Y", label: "Mirror Y") { doc.mirrorY.toggle() }
                ToggleText(on: doc.mirrorZ, text: "Z", label: "Mirror Z") { doc.mirrorZ.toggle() }
            }
        }

    }

    /// Options that only matter for the current tool.
    @ViewBuilder
    private var toolOptions: some View {
        if [.fill, .islandFill, .triangleFill].contains(doc.tool) {
            Picker("Fill", selection: $doc.tool) {
                Text("Color").tag(Tool.fill)
                Text("Island").tag(Tool.islandFill)
                Text("Triangle").tag(Tool.triangleFill)
            }.pickerStyle(.segmented).frame(width: 238)
        }
        switch doc.tool {
        case .fill:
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
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            .accessibilityLabel("Fill options")
        case .line, .rect, .ellipse, .triangle, .polygon:
            Picker("Draw shape", selection: $doc.tool) {
                ForEach([RadialAction.line, .rect, .ellipse, .triangle, .polygon]) { item in
                    Label(item.label, systemImage: item.icon).labelStyle(.iconOnly)
                        .tag(Tool(rawValue: item.rawValue) ?? .line)
                }
            }.pickerStyle(.segmented).frame(width: 235)
            if doc.tool != .line {
                ToggleIcon(on: doc.shapeFilled, systemImage: doc.shapeFilled ? "square.fill" : "square", label: "Filled") {
                    doc.shapeFilled.toggle()
                }
            }
            Menu {
                Toggle("Draw from center", isOn: $doc.fromCenter)
                Toggle(doc.tool == .line ? "Snap to 45°" : "Equal width and height", isOn: $doc.constrainShape)
                if doc.tool == .polygon {
                    Picker("Sides", selection: $doc.polygonSides) {
                        ForEach(3...32, id: \.self) { Text(String($0)).tag($0) }
                    }
                }
                if doc.tool == .rect {
                    Picker("Corner radius", selection: $doc.cornerRadius) {
                        ForEach(0...32, id: \.self) { Text("\($0) px").tag($0) }
                    }
                }
            } label: { Image(systemName:"slider.horizontal.3").frame(width:44,height:44) }
            .accessibilityLabel("Shape options")
        default:
            EmptyView()
        }
    }

    private var fileMenu: some View {
        Menu {
            Section {
                Button("New project…",systemImage:"doc.badge.plus") { confirmNew = true }
                    .disabled(doc.strokeInProgress || doc.isLoading)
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
            Text("File").frame(width: 48, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("File")
        .alert("Start an empty project?",isPresented:$confirmNew) {
            Button("Cancel",role:.cancel) {}
            Button("New project",role:.destructive) {
                modeling = .model
                doc.newModelProject()
            }
        } message: {
            Text("This replaces the current session and its autosave. Save a project file first to keep your work.")
        }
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
            Text("Material").frame(width: 78, height: 44).contentShape(Rectangle())
        }
        .sheet(isPresented: $showTextureSetup) {
            TextureSetupSheet(doc: doc)
        }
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
                .padding(11)
                .contentShape(Rectangle())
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
                .frame(width: 44, height: 44)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The second tap restores the workspace's normal selection behavior.
struct SelectionHeader: View {
    @ObservedObject var edit: ModelEdit

    var body: some View {
        HStack(spacing:2) {
            ToggleIcon(on:edit.selectionOp == .add,systemImage:"plus",label:"Add to selection") {
                edit.selectionOp = edit.selectionOp == .add ? .replace : .add
            }
            ToggleIcon(on:edit.selectionOp == .subtract,systemImage:"minus",label:"Subtract from selection") {
                edit.selectionOp = edit.selectionOp == .subtract ? .replace : .subtract
            }
            if edit.regionTool == .brush {
                Image(systemName:"paintbrush").accessibilityHidden(true)
                Slider(value:$edit.brushRadius,in:5...100,step:1)
                    .frame(width:110).accessibilityLabel("Selection brush radius")
                Text("\(Int(edit.brushRadius))").font(.callout.monospacedDigit()).frame(width:34)
            }
        }
    }
}
