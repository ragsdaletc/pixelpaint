import SwiftUI

enum WorkspaceMode { case model, uv, paint }

/// How much of Paint's controls the bar has room for. What doesn't fit moves into a More button.
enum PaintBarFit { case full, compact, small, minimal }

extension View {
    /// A segmented picker, or a menu where there's no room for one.
    @ViewBuilder func barPicker(width: CGFloat, compact: Bool) -> some View {
        if compact { pickerStyle(.menu).fixedSize() } else { pickerStyle(.segmented).frame(width: width) }
    }
}

/// The one-row top bar. Tools, brush, color and stencil live in the radial menu.
struct ToolbarView: View {
    @ObservedObject var doc: PaintDocument
    @Binding var importMode: ImportMode?
    var onSaveProject: (Bool) -> Void
    @Binding var modeling: WorkspaceMode
    @State private var pendingOpen:ImportMode?
    @State private var confirmNew = false
    var drawing = false
    func duringCurve(_ active: Bool) -> Self {
        var bar = self
        bar.drawing = active
        return bar
    }
    @State private var showExport = false
    @State private var showPalette = false
    @State private var showMirror = false
    @State private var showMore = false

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048]

    /// Fill tolerance presets, plus the current value if it's not one of them.
    static func tolerances(including v: Int) -> [Int] {
        Array(Set([0, 4, 8, 16, 24, 32, 48, 64, 96, 128, v])).sorted()
    }

    var body: some View {
        HStack(spacing: 6) {
            fileMenu.disabled(drawing).overlay(alignment:.topTrailing) {
                if doc.unsaved { Circle().fill(.orange).frame(width:6,height:6).padding(.top,6).accessibilityLabel("Unsaved changes") }
            }
            WorkspaceViewMenu(doc:doc,workspace:modeling)
            HStack(spacing: 0) {
                workspace("Model", .model)
                workspace("UV", .uv)
                workspace("Paint", .paint)
            }.background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .disabled(drawing)
            Divider().frame(height: 28)
            if modeling == .paint {
                Picker("Paint layout",selection:$doc.layout) {
                    ForEach(ViewLayout.allCases,id:\.self) { layout in
                        Image(systemName:layout.icon).accessibilityLabel(layout.label).tag(layout)
                    }
                }.pickerStyle(.segmented).frame(width:144)
                ViewThatFits(in: .horizontal) {
                    paintControls(.full)
                    paintControls(.compact)
                    paintControls(.small)
                    paintControls(.minimal)
                }.frame(maxWidth: .infinity, alignment: .leading)
                ToggleIcon(on: doc.showLayers, systemImage: "square.3.stack.3d", label: "Layers") {
                    doc.showLayers.toggle()
                }
            }
        }.padding(.horizontal, 8).frame(height: 56)
    }

    private func open(_ mode:ImportMode) {
        if doc.unsaved { pendingOpen = mode } else { importMode = mode }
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

    private func paintControls(_ fit: PaintBarFit) -> some View {
        HStack(spacing: 5) {
            if fit != .minimal {
                toolOptions(compact: fit != .full)
                brushSize(slider: fit == .full ? 110 : 70)
            }
            if fit == .full || fit == .compact {
                brushShape
                pressure
                barrelRoll
            }
            if fit != .minimal {
                shade
                Divider().frame(height: 28)
                palette(named: fit == .full)
            }
            if fit == .full || fit == .compact { dither }
            if fit == .full {
                mirrorAxes
            } else if fit != .minimal {
                ToggleIcon(on: !doc.mirrorAxes.isEmpty, systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Mirror") { showMirror = true }
                    .popover(isPresented: $showMirror) { MirrorPanel(doc: doc) }
            }
            if fit == .small || fit == .minimal {
                ToggleIcon(on: false, systemImage: "ellipsis.circle", label: "More") { showMore = true }
                    .popover(isPresented: $showMore) { more(fit) }
            }
        }.fixedSize()
    }

    /// What the bar has no room for.
    private func more(_ fit: PaintBarFit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if fit == .minimal {
                HStack(spacing: 5) { toolOptions(compact: true) }
                brushSize(slider: 170)
            }
            HStack(spacing: 5) { brushShape; pressure; barrelRoll }
            HStack(spacing: 5) {
                dither
                if fit == .minimal { shade; palette(named: false) }
            }
            if fit == .minimal { mirrorAxes }
        }.padding().frame(minWidth: 280, alignment: .leading).presentationCompactAdaptation(.popover)
    }

    private func brushSize(slider: CGFloat) -> some View {
        HStack(spacing: 6) {
            Circle().fill(doc.displayedBrushColor)
                .frame(width: 12, height: 12)
                .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
            Slider(value: Binding(get: { Double(doc.brushSize) },
                                  set: { doc.brushSize = Int($0.rounded()) }),
                   in: 1...64, step: 1)
                .frame(width: slider)
            Text("\(doc.brushSize)")
                .font(.callout.monospacedDigit())
                .frame(width: 24, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Brush size \(doc.brushSize)")
    }

    private var brushShape: some View {
        Picker("Shape", selection: $doc.brushShape) {
            Image(systemName: "square.fill").tag(BrushShape.square)
            Image(systemName: "circle.fill").tag(BrushShape.round)
        }
        .pickerStyle(.segmented)
        .frame(width: 70)
    }

    private var pressure: some View {
        Button {
            doc.pressureMode = doc.pressureMode.next
        } label: {
            Label(doc.pressureMode.label, systemImage: "hand.draw")
                .font(.callout).frame(minHeight: 44).contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel("Pressure: \(doc.pressureMode.label)")
    }

    @ViewBuilder
    private var barrelRoll: some View {
        if #available(iOS 17.5, *) {
            ToggleIcon(on: doc.barrelRoll, systemImage: "arrow.clockwise.circle",
                       label: "Barrel roll") { doc.barrelRoll.toggle() }
        }
    }

    private var shade: some View {
        ToggleIcon(on: doc.tool == .shade, systemImage: "circle.lefthalf.filled", label: "Shade") {
            doc.tool = doc.tool == .shade ? .brush : .shade
        }
    }

    private func palette(named: Bool) -> some View {
        Button { showPalette = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "swatchpalette")
                if named, doc.restrictToPalette, let p = doc.activePalette {
                    Text(p.name).font(.caption).lineLimit(1).frame(maxWidth: 90)
                }
            }
        }
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        .foregroundStyle(doc.restrictToPalette ? Color.accentColor : Color.primary)
        .accessibilityLabel("Palettes")
        .popover(isPresented: $showPalette) {
            PalettePanel(doc: doc).frame(width: 360, height: 560)
        }
    }

    private var dither: some View {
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
    }

    private var mirrorAxes: some View {
        HStack(spacing: 4) {
            ToggleText(on: doc.mirrorX, text: "X", label: "Mirror X") { doc.mirrorX.toggle() }
            ToggleText(on: doc.mirrorY, text: "Y", label: "Mirror Y") { doc.mirrorY.toggle() }
            ToggleText(on: doc.mirrorZ, text: "Z", label: "Mirror Z") { doc.mirrorZ.toggle() }
            ToggleIcon(on: false, systemImage: "slider.horizontal.3", label: "Mirror settings") { showMirror = true }
                .popover(isPresented: $showMirror) { MirrorPanel(doc: doc) }
        }
    }

    /// Options that only matter for the current tool.
    @ViewBuilder
    private func toolOptions(compact: Bool) -> some View {
        if [.fill, .islandFill, .triangleFill].contains(doc.tool) {
            Picker("Fill", selection: $doc.tool) {
                Text("Color").tag(Tool.fill)
                Text("Island").tag(Tool.islandFill)
                Text("Triangle").tag(Tool.triangleFill)
            }.barPicker(width: 238, compact: compact)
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
                Label("Fill", systemImage: "drop")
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
            }.barPicker(width: 235, compact: compact)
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
                Button("Import model…", systemImage: "cube") { open(.model) }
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
                Button("Open project…", systemImage: "folder") { open(.project) }
                Button("Save", systemImage: "square.and.arrow.down") { onSaveProject(false) }.keyboardShortcut("s")
                Button("Save As…",systemImage:"doc.on.doc") { onSaveProject(true) }.keyboardShortcut("s",modifiers:[.command,.shift])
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
        .alert("Replace unsaved changes?",isPresented:Binding(get:{ pendingOpen != nil },set:{ if !$0 { pendingOpen = nil } }),presenting:pendingOpen) { mode in
            Button("Cancel",role:.cancel) {}
            Button("Continue",role:.destructive) { importMode = mode }
        } message: { _ in Text("Save your project first to keep your changes.") }
        .sheet(isPresented: $showExport) {
            ExportSheet(doc: doc)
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

/// With neither button on, each selection replaces the last.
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
