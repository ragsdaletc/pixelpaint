import SwiftUI

enum WorkspaceMode { case model, uv, paint }

/// How much of Paint's controls the bar has room for. What doesn't fit moves into a More button.
enum PaintBarFit { case full, compact, small, tool, minimal }

/// Where a brush size is on its slider, from 0 to 1.
enum BrushScale {
    static func place(_ size: Int) -> Double { log(Double(max(1, size))) / log(Double(PaintDocument.largestBrush)) }
    static func size(_ place: Double) -> Int {
        min(PaintDocument.largestBrush, max(1, Int(pow(Double(PaintDocument.largestBrush), place).rounded())))
    }
}

/// A row of choices, or a menu where there's no room for one.
struct BarChoice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let items: [(Value, String)]
    let width: CGFloat
    let compact: Bool

    var body: some View {
        if compact {
            Menu {
                Picker(label, selection: $selection) {
                    ForEach(items, id: \.0) { Text($0.1).tag($0.0) }
                }
            } label: { BarMenuLabel(text: items.first { $0.0 == selection }?.1 ?? label) }
            .accessibilityLabel(label)
        } else {
            Segments(label, selection: $selection, items).frame(width: width)
        }
    }
}

/// What a menu in the bar looks like closed.
struct BarMenuLabel: View {
    var icon: String?
    var text: String?

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Icon(icon) }
            if let text { Text(text).font(.item).lineLimit(1).fixedSize() }
            Icon("down", size: 16).foregroundStyle(Theme.dim)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 8)
        .frame(height: 36)
        .wellStyle()
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct BarDivider: View {
    var body: some View { Theme.line.frame(width: 1, height: 28).padding(.horizontal, 3) }
}

/// The one-row top bar. Tools, brush, color and stencil live in the radial menu.
struct ToolbarView: View {
    @Bindable var doc: PaintDocument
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
    @State private var showColor = false
    @State private var showMirror = false
    @State private var showMore = false

    static let textureSizes = [16, 32, 64, 128, 256, 512, 1024, 2048, 4096]

    /// Fill tolerance presets, plus the current value if it's not one of them.
    static func tolerances(including v: Int) -> [Int] {
        Array(Set([0, 4, 8, 16, 24, 32, 48, 64, 96, 128, v])).sorted()
    }

    var body: some View {
        let _ = doc.changes
        HStack(spacing: 6) {
            fileMenu.disabled(drawing).overlay(alignment:.topTrailing) {
                if doc.unsaved { Rectangle().fill(Theme.warning).frame(width:6,height:6).padding(.top,6).accessibilityLabel("Unsaved changes") }
            }
            WorkspaceViewMenu(doc:doc,workspace:modeling)
            HStack(spacing: 0) {
                workspace("Model", .model)
                workspace("UV", .uv)
                workspace("Paint", .paint)
            }.background(Theme.well.frame(height: 36).clipShape(Stepped(.small)))
            .disabled(drawing)
            HStack(spacing: 0) {
                history("Undo", redo: false)
                history("Redo", redo: true)
            }
            Button {
                showExport = true
            } label: { Icon("export").frame(width:44,height:44) }
            .accessibilityLabel("Export asset").disabled(drawing || doc.strokeInProgress)
            if doc.inspectExportUV && modeling == .uv {
                Button("Checks") { doc.resumeExport = true; doc.inspectExportUV = false; showExport = true }
            }
            BarDivider()
            if modeling == .paint {
                Segments("Paint layout",selection:$doc.layout,icons:ViewLayout.allCases.map { ($0,$0.label,$0.icon) })
                    .frame(width:120)
                ViewThatFits(in: .horizontal) {
                    paintControls(.full)
                    paintControls(.compact)
                    paintControls(.small)
                    paintControls(.tool)
                    paintControls(.minimal)
                }.frame(maxWidth: .infinity, alignment: .leading)
                PanelsButton(on: $doc.showLayers).disabled(doc.editingNodes != nil)
            }
        }.padding(.horizontal, 8).frame(height: 56).foregroundStyle(Theme.ink)
    }

    /// Undo and Redo sit in the same place in Model, UV and Paint, and answer the same keys.
    private func history(_ name: String, redo: Bool) -> some View {
        ToggleIcon(on: false, systemImage: redo ? "redo" : "undo", label: name) {
            doc.history(redo: redo, in: modeling)
        }
        .keyboardShortcut("z", modifiers: redo ? [.command, .shift] : .command)
        .disabled(doc.editingNodes != nil || !(drawing || (redo ? doc.canRedo : doc.canUndo)))
    }

    private func open(_ mode:ImportMode) {
        if doc.unsaved { pendingOpen = mode } else { importMode = mode }
    }

    private func workspace(_ name: String, _ model: WorkspaceMode) -> some View {
        Button { modeling = model } label: {
            Text(name).font(.section).frame(width: model == .uv ? 44 : 62, height: 36)
                .foregroundStyle(modeling == model ? Theme.onAccent : Theme.ink)
                .background(modeling == model ? Theme.accent : Color.clear, in: Stepped(.small))
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(modeling == model ? .isSelected : [])
        .disabled((model != .model && doc.mesh.indices.isEmpty) || (model != .paint && (doc.strokeInProgress || doc.editingNodes != nil)))
    }

    /// Whether the brush's size, shape and pressure matter to the current tool.
    private var usesBrush: Bool { doc.tool != .select && doc.tool != .gradient }

    private func paintControls(_ fit: PaintBarFit) -> some View {
        let roomy = fit == .full || fit == .compact
        let tight = fit == .tool || fit == .minimal
        return HStack(spacing: 5) {
            if fit != .minimal { toolOptions(compact: fit != .full) }
            if !doc.tool.retouches, !tight || (fit == .tool && doc.tool != .select) { brushColor }
            if !tight && usesBrush { brushSize(slider: fit == .full ? 96 : 70) }
            if roomy && usesBrush {
                brushShape
                pressure
                barrelRoll
            }
            if fit != .minimal { shade }
            if !tight {
                BarDivider()
                palette(named: fit == .full)
            }
            if roomy { dither }
            if fit == .full {
                mirrorAxes
            } else if !tight {
                ToggleIcon(on: doc.repeatsPaint, systemImage: doc.radialAxis == nil ? "flipu" : "radial", label: "Mirror") { showMirror = true }
                    .popover(isPresented: $showMirror) { MirrorPanel(doc: doc) }
            }
            if !roomy {
                ToggleIcon(on: false, systemImage: "more", label: "More") { showMore = true }
                    .popover(isPresented: $showMore) { more(fit) }
            }
        }.fixedSize()
    }

    /// What the bar has no room for.
    private func more(_ fit: PaintBarFit) -> some View {
        let tight = fit == .tool || fit == .minimal
        return VStack(alignment: .leading, spacing: 12) {
            if fit == .minimal { HStack(spacing: 5) { toolOptions(compact: true) } }
            if tight {
                HStack(spacing: 5) {
                    if !doc.tool.retouches, fit == .minimal || doc.tool == .select { brushColor }
                    if usesBrush { brushSize(slider: 170) }
                }
            }
            if usesBrush { HStack(spacing: 5) { brushShape; pressure; barrelRoll } }
            HStack(spacing: 5) {
                dither
                if fit == .minimal { shade }
                if tight { palette(named: false) }
            }
            if tight { mirrorAxes }
        }.padding().frame(minWidth: 280, alignment: .leading).foregroundStyle(Theme.ink).popoverStyle()
    }

    /// The brush color; a tap opens the picker.
    private var brushColor: some View {
        Button { showColor = true } label: {
            Stepped(.small).fill(doc.displayedBrushColor)
                .overlay(Stepped(.small).strokeBorder(Theme.ink.opacity(0.8), lineWidth: 2))
                .frame(width: 32, height: 32)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Brush color")
        .popover(isPresented: $showColor) {
            ColorPanel(doc: doc).frame(width: 340, height: 560).popoverStyle()
        }
    }

    private func brushSize(slider: CGFloat) -> some View {
        HStack(spacing: 6) {
            // Each step to the right makes it a little larger than it is, so small sizes get most of the room.
            Slider(value: Binding(get: { BrushScale.place(doc.brushSize) },
                                  set: { doc.brushSize = BrushScale.size($0) }), in: 0...1)
                .frame(width: slider)
            Text("\(doc.brushSize)")
                .font(.item.monospacedDigit())
                .frame(width: 30, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Brush size \(doc.brushSize)")
    }

    private var brushShape: some View {
        Segments("Brush shape", selection: $doc.brushShape,
                 icons: [(.square, "Square", "fillsquare"), (.round, "Round", "fillcircle")])
            .frame(width: 80)
    }

    private var pressure: some View {
        Button {
            doc.pressureMode = doc.pressureMode.next
        } label: {
            HStack(spacing: 4) {
                Icon("pressure")
                Text(doc.pressureMode.label).font(.item)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Pressure: \(doc.pressureMode.label)")
    }

    @ViewBuilder
    private var barrelRoll: some View {
        if #available(iOS 17.5, *) {
            ToggleIcon(on: doc.barrelRoll, systemImage: "rotate",
                       label: "Barrel roll") { doc.barrelRoll.toggle() }
        }
    }

    private var shade: some View {
        HStack(spacing: 5) {
            ToggleIcon(on: doc.tool == .select, systemImage: "select", label: "Select pixels") {
                doc.tool = doc.tool == .select ? .brush : .select
            }
            ToggleIcon(on: doc.tool == .shade, systemImage: "half", label: "Shade") {
                doc.tool = doc.tool == .shade ? .brush : .shade
            }
            ToggleIcon(on: doc.tool.retouches, systemImage: "clone", label: "Clone, smudge and blur") {
                doc.tool = doc.tool.retouches ? .brush : doc.lastRetouch
            }
        }
    }

    private func palette(named: Bool) -> some View {
        Button { showPalette = true } label: {
            HStack(spacing: 4) {
                Icon("palette")
                if named, doc.restrictToPalette, let p = doc.activePalette {
                    Text(p.name).font(.note).lineLimit(1).frame(maxWidth: 90)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        .foregroundStyle(doc.restrictToPalette ? Theme.accent : Theme.ink)
        .accessibilityLabel("Palettes")
        .popover(isPresented: $showPalette) {
            PalettePanel(doc: doc).frame(width: 360, height: 560).popoverStyle()
        }
    }

    private var dither: some View {
        Menu {
            Picker("Dither", selection: $doc.dither) {
                ForEach(DitherPattern.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } label: {
            BarIcon("dither", on: doc.dither != .off)
        }
        .accessibilityLabel("Dither: \(doc.dither.label)")
    }

    private var mirrorAxes: some View {
        HStack(spacing: 4) {
            ToggleText(on: doc.mirrorX, text: "X", label: "Mirror X") { doc.mirrorX.toggle() }
            ToggleText(on: doc.mirrorY, text: "Y", label: "Mirror Y") { doc.mirrorY.toggle() }
            ToggleText(on: doc.mirrorZ, text: "Z", label: "Mirror Z") { doc.mirrorZ.toggle() }
            ToggleIcon(on: doc.radialAxis != nil, systemImage: doc.radialAxis == nil ? "sliders" : "radial", label: "Mirror settings") { showMirror = true }
                .popover(isPresented: $showMirror) { MirrorPanel(doc: doc) }
        }
    }

    /// Options that only matter for the current tool.
    @ViewBuilder
    private func toolOptions(compact: Bool) -> some View {
        if [.fill, .islandFill, .triangleFill, .gradient].contains(doc.tool) {
            BarChoice(label: "Fill", selection: $doc.tool,
                      items: [(.fill, "Color"), (.islandFill, "Island"), (.triangleFill, "Triangle"), (.gradient, "Gradient")],
                      width: 290, compact: compact)
        }
        if doc.tool.retouches {
            BarChoice(label: "Retouch", selection: $doc.tool, items: [(.clone, "Clone"), (.smudge, "Smudge"), (.blur, "Blur")],
                      width: 210, compact: compact)
        }
        switch doc.tool {
        case .clone:
            ToggleIcon(on: doc.needsCloneSource, systemImage: "picker", label: "Set where to copy from") { doc.pickingClone.toggle() }
            ToggleIcon(on: doc.cloneAligned, systemImage: "pin", label: "Keep the distance between strokes") { doc.cloneAligned.toggle() }
        case .smudge, .blur:
            Bar(percent: "Strength", $doc.retouchStrength, from: 0.05).frame(width: compact ? 130 : 160)
        case .fill:
            colorMatching("Fill options")
        case .gradient:
            gradientOptions
        case .select:
            BarChoice(label: "Select by", selection: $doc.selectMethod, items: SelectMethod.allCases.map { ($0, $0.rawValue) },
                      width: 220, compact: compact)
            ToggleIcon(on: doc.pixelSelectionOp == .add, systemImage: "plus", label: "Add to selection") {
                doc.pixelSelectionOp = doc.pixelSelectionOp == .add ? .replace : .add
            }
            ToggleIcon(on: doc.pixelSelectionOp == .subtract, systemImage: "minus", label: "Subtract from selection") {
                doc.pixelSelectionOp = doc.pixelSelectionOp == .subtract ? .replace : .subtract
            }
            if doc.selectMethod == .color { colorMatching("Same color options") }
            if doc.activeMaterialObject.smooth {
                Menu {
                    softEdge(Binding(get: { doc.selectionSoftness }, set: { doc.setSelectionSoftness($0) }))
                } label: { BarIcon("blur", on: doc.selectionSoftness > 0) }
                .accessibilityLabel("Soft edge")
            }
        case .line, .rect, .ellipse, .triangle, .polygon:
            let shapes = [RadialAction.line, .rect, .ellipse, .triangle, .polygon]
            if compact {
                BarChoice(label: "Draw shape", selection: $doc.tool,
                          items: shapes.map { (Tool(rawValue: $0.rawValue) ?? .line, $0.label) }, width: 0, compact: true)
            } else {
                Segments("Draw shape", selection: $doc.tool,
                         icons: shapes.map { (Tool(rawValue: $0.rawValue) ?? .line, $0.label, $0.icon) }).frame(width: 200)
            }
            if doc.tool != .line {
                ToggleIcon(on: doc.shapeFilled, systemImage: "fillsquare", label: "Filled") {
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
            } label: { BarIcon("sliders", on: false) }
            .accessibilityLabel("Shape options")
        default:
            EmptyView()
        }
    }

    /// Which texels count as the same color, for the color fill and for selecting.
    private func colorMatching(_ label: String) -> some View {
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
            if doc.tool == .fill, doc.activeMaterialObject.smooth { softEdge($doc.fillSoftness) }
        } label: {
            BarIcon("sliders", on: false)
        }
        .accessibilityLabel(label)
    }

    private func softEdge(_ value: Binding<Int>) -> some View {
        Picker("Soft edge: \(value.wrappedValue) px", selection: value) {
            ForEach(SoftEdge.choices, id: \.self) { Text($0 == 0 ? "None" : "\($0) px").tag($0) }
        }
        .pickerStyle(.menu)
    }

    /// The color a gradient ends in, next to the brush color it starts with.
    @ViewBuilder
    private var gradientOptions: some View {
        if !doc.gradient.fades {
            Button {
                let start = doc.brush
                doc.brush = doc.gradientEnd
                doc.brush.channels = start.channels
                doc.gradientEnd = start
            } label: {
                HStack(spacing: 4) {
                    Stepped(.small).fill(doc.displayedColor(doc.gradientEnd.color))
                        .overlay(Stepped(.small).strokeBorder(Theme.line, lineWidth: 2))
                        .frame(width: 26, height: 26)
                    Text("Swap").font(.item)
                }
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).fixedSize()
            .accessibilityLabel("Gradient end color")
            .accessibilityHint("Swaps it with the brush color")
        }
        Menu {
            Picker("Shape", selection: $doc.gradient.radial) {
                Text("Straight").tag(false)
                Text("Round").tag(true)
            }
            Picker("Ends in", selection: $doc.gradient.fades) {
                Text("The second color").tag(false)
                Text("Nothing (fades out)").tag(true)
            }
            Picker(doc.gradient.steps == 0 ? "Colors: smooth" : "Colors: \(doc.gradient.steps)", selection: $doc.gradient.steps) {
                Text("Smooth").tag(0)
                ForEach([2, 3, 4, 5, 6, 8, 12, 16], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Dither between colors", isOn: $doc.gradient.dithered).disabled(doc.gradient.steps == 0)
            Toggle("Only the island I start on", isOn: $doc.gradient.island)
        } label: { BarIcon("sliders", on: false) }
        .accessibilityLabel("Gradient options")
    }

    private var fileMenu: some View {
        Menu {
            Section {
                Button("Start screen", icon: "home") { doc.showStart = true }
                    .disabled(doc.strokeInProgress || doc.isLoading || doc.editingNodes != nil)
                Button("Library…", icon: "library") { doc.library = LibraryRequest(tab: .brushes) }
            }
            Section {
                Button("New project…",icon: "newlayer") { confirmNew = true }
                    .disabled(doc.strokeInProgress || doc.isLoading)
                Button("Import model…", icon: "cube") { open(.model) }
                Picker(selection: $doc.importTextureSize) {
                    ForEach(Self.textureSizes, id: \.self) { s in
                        Text("\(s) × \(s)").tag(s)
                    }
                } label: {
                    Label("Texture size for models without textures", icon: "dither")
                }
                .pickerStyle(.menu)
                Picker(selection: $doc.normalsGreenUp) {
                    Text("Green up (OpenGL)").tag(true)
                    Text("Green down (DirectX)").tag(false)
                } label: {
                    Label("Normal maps you bring in", icon: "normals")
                }
                .pickerStyle(.menu)
            }
            Section {
                Button("Open project…", icon: "folder") { open(.project) }
                Button("Save", icon: "import") { onSaveProject(false) }.keyboardShortcut("s")
                Button("Save As…",icon: "duplicate") { onSaveProject(true) }.keyboardShortcut("s",modifiers:[.command,.shift])
            }
            Section {
                Button("Export textures and model…", icon: "export") { showExport = true }
            }
        } label: {
            Text("File").font(.item).foregroundStyle(Theme.ink).frame(width: 48, height: 44).contentShape(Rectangle())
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
            ExportSheet(doc: doc,inspect:{
                doc.inspectExportUV = true
                UserDefaults.standard.set(true,forKey:"properties.uv.open")
                UserDefaults.standard.set(PropertyTab.uv.rawValue,forKey:"properties.uv.tab")
                modeling = .uv
            })
        }
    }



}

/// An icon in the bar, lit while on.
struct BarIcon: View {
    let name: String
    let on: Bool

    init(_ name: String, on: Bool) {
        self.name = name
        self.on = on
    }

    var body: some View {
        Icon(name)
            .foregroundStyle(on ? Theme.onAccent : Theme.ink)
            .frame(width: 40, height: 36)
            .background(on ? Theme.accent : Color.clear, in: Stepped(.small))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// Icon button that looks pressed while on.
struct ToggleIcon: View {
    let on: Bool
    let systemImage: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) { BarIcon(systemImage, on: on) }
            .buttonStyle(.plain)
            .opacity(enabled ? 1 : 0.35)
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Shows and hides the side panel. It sits in the same corner in Model, UV and Paint.
struct PanelsButton: View {
    @Binding var on: Bool

    var body: some View {
        ToggleIcon(on: on, systemImage: "panels", label: "Panels") { on.toggle() }
            .keyboardShortcut("l", modifiers: .command)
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
                .font(.section)
                .frame(width: 40, height: 36)
                .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                .wellStyle(on: on)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The bar's Select menu: how to select, then what. Model and UV have the same list.
struct SelectMenu<Commands: View>: View {
    let methods: [(name: String, icon: String)]
    let method: String
    let choose: (String) -> Void
    var compact = false
    @ViewBuilder let commands: () -> Commands

    var body: some View {
        Menu {
            Picker("Method", selection: Binding(get: { method }, set: choose)) {
                ForEach(methods, id: \.name) { item in
                    Label { Text(item.name) } icon: {
                        if let image = PixelIcon.image(item.icon, size: 16) { Image(uiImage: image) }
                    }.tag(item.name)
                }
            }.pickerStyle(.inline)
            commands()
        } label: {
            BarMenuLabel(icon: methods.first { $0.name == method }?.icon ?? "select", text: compact ? nil : "Select")
        }
        .accessibilityLabel("Select")
        .accessibilityValue(method)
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
                Icon("brushselect")
                Slider(value:$edit.brushRadius,in:5...100,step:1)
                    .frame(width:96).accessibilityLabel("Selection brush radius")
                Text("\(Int(edit.brushRadius))").font(.item.monospacedDigit()).frame(width:30)
            }
        }
    }
}
