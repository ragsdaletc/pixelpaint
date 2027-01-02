import SwiftUI
import UniformTypeIdentifiers

@main
struct PixelPaintApp: App {
    var body: some Scene {
        WindowGroup {
            // Unit tests only need the app as a host; CI's simulator can't build the
            // programmable-blending pipelines, so don't start the GPU there.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                Color.clear
            } else {
                ContentView()
            }
        }
    }
}

/// What the shared file picker is choosing.
enum ImportMode: Equatable {
    case model, project, imageLayer(Channel)

    var types: [UTType] {
        switch self {
        case .model: return [.item]
        case .project: return [.pixelPaintProject, .data]
        case .imageLayer: return [.image]
        }
    }

    /// What to do with the picked file. A project always opens as a project.
    func handling(_ url: URL) -> ImportMode {
        self == .model && url.pathExtension.lowercased() == "pxpaint" ? .project : self
    }
}

/// Makes the document once. `@State` would build a new one each time the view is made again.
private final class OpenDocument: ObservableObject {
    let doc = PaintDocument()
}

struct ContentView: View {
    @StateObject private var open = OpenDocument()
    private var doc: PaintDocument { open.doc }
    @Environment(\.scenePhase) private var scenePhase
    @State private var importMode: ImportMode?
    /// The last thing asked for. The picker can close, clearing importMode, before it hands over the file.
    @State private var picking = ImportMode.model
    @State private var projectDoc: ProjectDocument?
    @State private var modeling = WorkspaceMode.model
    @State private var savedSerial = 0
    @State private var savingProject = false

    // One long chain of modifiers takes the compiler too long, so it's in parts.
    var body: some View {
        covered
            .overlay {
                if doc.isLoading {
                    ProgressView("Working...")
                        .padding(24)
                        .panelStyle()
                }
            }
            .overlay { MessageOverlay(doc: doc) }
            .overlay(alignment: .bottom) { TimingReadout() }
            .foregroundStyle(Theme.ink, Theme.dim, Theme.dim.opacity(0.6))
            .tint(Theme.accent)
            .background(Theme.bar.ignoresSafeArea())
            .preferredColorScheme(.dark)
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            let ribbon = ToolbarView(doc: doc, importMode: $importMode, onSaveProject: saveProject, modeling: Binding(get: { modeling }, set: { next in
                doc.currentEditor?.saveWorkspace()
                modeling = next
            }))
            if modeling == .uv {
                UVWorkspace(doc: doc, ribbon: ribbon)
            } else if modeling == .model {
                ModelWorkspace(doc: doc, ribbon: ribbon).id(doc.meshRevision)
            } else {
            ribbon.background(Theme.bar)
            Theme.line.frame(height: 1)
            HStack(spacing: 0) {
                CanvasArea(doc: doc)
                SidePanel(open: doc.showLayers) {
                    Theme.line.frame(width: 1)
                    PaintProperties(doc:doc) { importMode = .imageLayer($0) }
                }
            }
            .modifier(Arrive())
            }
        }
        .ignoresSafeArea(.container, edges: modeling == .paint ? [] : .bottom)
        .environment(\.nodePalettes, NodePaletteSet(palettes: doc.allPalettes, activeID: doc.activePaletteID))
        .onChange(of:doc.mesh.indices.isEmpty,initial:true) { _,empty in
            if empty { modeling = .model }
        }
        .disabled(doc.deliveryOpen)
        .overlay(alignment:.trailing) {
            if doc.deliveryOpen {
                GeometryReader { frame in
                    ZStack(alignment:.trailing) {
                        Color.black.opacity(0.14).contentShape(Rectangle()).onTapGesture {}
                        ExportSheet(doc:doc,inspect:{
                            doc.currentEditor?.saveWorkspace()
                            doc.inspectExportUV = true
                            UserDefaults.standard.set(true,forKey:"properties.uv.open")
                            UserDefaults.standard.set(PropertyTab.uv.rawValue,forKey:"properties.uv.tab")
                            modeling = .uv
                        })
                        .frame(width:min(460,frame.size.width))
                        .shadow(radius:18)
                    }
                }
            }
        }
        .background(EndEditingOnTap())
        .background(PencilWatch(doc: doc))
        .background { if modeling == .paint && !doc.showStart { KeyboardShortcuts(doc: doc) } }
        .onChange(of: importMode) { _, mode in if let mode { picking = mode } }
    }

    private var filing: some View {
        workspace
        .fileImporter(isPresented: Binding(get: { importMode != nil }, set: { if !$0 { importMode = nil } }),
                      allowedContentTypes: (importMode ?? picking).types,
                      allowsMultipleSelection: (importMode ?? picking) == .model) { result in
            importMode = nil
            switch result {
            case .success(let urls):
                guard let first = urls.first else { return }
                switch picking.handling(first) {
                case .model:
                    modeling = .paint
                    doc.showStart = false
                    doc.importFiles(urls)
                case .project:
                    modeling = .paint
                    doc.showStart = false
                    doc.openProject(url: first)
                case .imageLayer(let ch):
                    let scoped = first.startAccessingSecurityScopedResource()
                    defer { if scoped { first.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: first) {
                        doc.importImageLayer(data: data, name: first.deletingPathExtension().lastPathComponent, channel: ch)
                    } else {
                        doc.errorMessage = "That image couldn't be read."
                    }
                }
            case .failure(let error):
                doc.errorMessage = error.localizedDescription
            }
        }
        .background(
            Color.clear.fileExporter(isPresented: $savingProject, document: projectDoc,
                                     contentType: .pixelPaintProject,
                                     defaultFilename: Exporter.safeName(doc.modelName.isEmpty ? "Project" : doc.modelName)) { result in
                if case .failure(let error) = result { doc.errorMessage = error.localizedDescription }
                else if case .success(let url) = result {
                    if doc.editSerial == savedSerial { doc.unsaved = false }
                    doc.projectSettled(at: url, id: RecentProjects.note(url))
                    doc.autosaveNow()
                    doc.flash("Project saved.")
                }
                projectDoc = nil
            }
        )
        .onReceive(Timer.publish(every:300,on:.main,in:.common).autoconnect()) { _ in
            if scenePhase == .active && doc.unsaved && !doc.isLoading && !doc.strokeInProgress { doc.autosaveNow() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { doc.autosaveNow() }
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { doc.errorMessage != nil },
                                    set: { if !$0 { doc.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(doc.errorMessage ?? "")
        }
    }

    /// Everything that can lie over the workspace.
    private var covered: some View {
        filing
        .overlay { ReferenceOverlay(doc: doc) }
        .overlay { FloatingPanelOverlay(doc: doc) }
        .overlay { if modeling == .paint { RadialMenuOverlay(doc: doc) } }
        .onChange(of:doc.inspectorModelRequest) { _,requested in
            if requested {
                doc.inspectorModelRequest = false
                if let id = doc.paintObject {
                    doc.session.objects = [id]
                    doc.session.scope = nil
                }
                doc.hierarchyOpen = true
                modeling = .model
            }
        }
        .onChange(of:modeling) { _,mode in
            if mode != .paint { doc.paintObject = nil }
            if mode != .uv { doc.inspectExportUV = false }
            doc.closeRadial()
        }
        .onChange(of:doc.editingNodes) { _,_ in doc.closeRadial() }
        .overlay {
            if let target = doc.editingNodes {
                NodeWorkspace(doc: doc, target: target)
                    .id(target.id)
                    .transition(.opacity)
            }
        }
        .overlay {
            if doc.showStart { start.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: doc.showStart)
        .onAppear { doc.showStart = UserDefaults.standard.object(forKey: StartView.key) as? Bool ?? true }
        .sheet(item: Binding(get: { doc.library }, set: { doc.library = $0 })) { LibraryView(doc: doc, request: $0) }
    }

    private var start: some View {
        StartView(doc: doc, pick: { importMode = $0 }, open: { item in
            doc.showStart = false
            modeling = .paint
            doc.openRecent(item)
        }, new: {
            doc.showStart = false
            modeling = .model
            doc.newModelProject()
        }, close: { doc.showStart = false })
    }
}

extension ContentView {
    func saveProject(_ saveAs:Bool) {
        guard !doc.isLoading,!savingProject,!doc.strokeInProgress else { return }
        savedSerial = doc.editSerial
        let destination = saveAs ? nil : doc.projectURL
        let snap = ProjectFile.snapshot(doc)
        doc.isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> Data? in
                let data = try ProjectFile.encode(snap)
                guard let destination else { return data }
                try ProjectFile.overwrite(data,at:destination)
                return nil
            }
            DispatchQueue.main.async {
                doc.isLoading = false
                switch result {
                case .success(let data):
                    guard let data else {
                        if doc.editSerial == savedSerial { doc.unsaved = false }
                        if let destination { doc.projectSettled(at: destination, id: RecentProjects.note(destination)) }
                        doc.autosaveNow()
                        doc.flash("Project saved.")
                        return
                    }
                    projectDoc = ProjectDocument(data: data)
                    savingProject = true
                case .failure(let error):
                    doc.errorMessage = error.localizedDescription + " Try Save As to choose another location."
                }
            }
        }
    }
}

struct WorkspaceDivider: View {
    @Binding var fraction: CGFloat
    let width: CGFloat
    @GestureState private var dragging = false
    @State private var start: CGFloat?

    static func clamp(_ value: CGFloat) -> CGFloat { min(0.8,max(0.2,value)) }

    var body: some View {
        Theme.line.frame(width:4,height:44)
            .frame(width:20).frame(maxHeight:.infinity)
            .background(Theme.bar).contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace:.global)
                .onChanged { value in
                    if start == nil { start = fraction }
                    fraction = Self.clamp((start ?? fraction) + value.translation.width / width)
                }
                .updating($dragging) { _,active,_ in active = true }
                .onEnded { _ in start = nil })
            .onChange(of:dragging) { _,active in if !active { start = nil } }
            .accessibilityLabel("Resize views")
            .accessibilityValue("\(Int(fraction * 100)) percent left")
            .accessibilityAdjustableAction { direction in
                fraction = Self.clamp(fraction + (direction == .increment ? 0.05 : -0.05))
            }
    }
}

/// Keeps both canvases alive (so camera and zoom survive layout changes) and
/// collapses the hidden one to zero width.
struct CanvasArea: View {
    @Bindable var doc: PaintDocument

    @State private var split: CGFloat = 0.5

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - (doc.layout == .split ? 20 : 0))
            let left = doc.layout == .split ? width * split : (doc.layout == .uv ? 0 : width)
            HStack(spacing: 0) {
                ViewportRepresentable(doc: doc)
                .frame(width:left)
                .overlay(alignment: .bottomLeading) {
                    if !doc.mesh.hasUVs {
                        HStack(spacing: 12) {
                            Text("This model has no UVs, so it can't be painted yet.")
                                .font(.item)
                            Button("Make UVs automatically") { doc.generateBoxUVs() }
                                .buttonStyle(.main)
                        }
                            .padding(10)
                            .panelStyle()
                            .padding()
                    }
                }
                .clipped()
                if doc.layout == .split {
                    WorkspaceDivider(fraction:$split,width:width)
                }
                UVRepresentable(doc:doc).frame(width:width-left).clipped()
            }
        }
        .background(Theme.canvas)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                ChannelChip(doc: doc)
                ReferenceChip(doc: doc)
            }.padding(12)
        }
        .overlay(alignment: .bottom) { PixelSelectionBar(doc: doc).padding(16) }
        .overlay(alignment: .bottomTrailing) {
            let tool = RadialAction(rawValue: doc.tool.rawValue) ?? .brush
            ToolBadge(doc: doc, icon: tool.icon, title: tool.label, detail: doc.paintingMask ? "Mask" : nil,
                      swatch: [.eraser, .shade, .select].contains(doc.tool) || doc.tool.retouches ? nil : doc.displayedBrushColor,
                      warning: doc.tool == .eraser)
                .paintSearch(doc)
        }
        .ignoresSafeArea(edges: .bottom)
    }
}

/// Paint's keyboard shortcuts (invisible buttons). Undo, Redo and Panels have theirs on the bar.
private struct KeyboardShortcuts: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        // Off while the node workspace is open: it has its own shortcuts and history.
        if doc.editingNodes == nil { shortcuts }
    }

    private var shortcuts: some View {
        ZStack {
            Group {
                Button("Brush") { doc.tool = .brush }.keyboardShortcut("b", modifiers: [])
                Button("Eraser") { doc.tool = .eraser }.keyboardShortcut("e", modifiers: [])
                Button("Eyedropper") { doc.tool = .eyedropper }.keyboardShortcut("i", modifiers: [])
                Button("Fill") { doc.tool = .fill }.keyboardShortcut("g", modifiers: [])
                Button("Island fill") { doc.tool = .islandFill }.keyboardShortcut("f", modifiers: [])
                Button("Triangle fill") { doc.tool = .triangleFill }
                Button("Line") { doc.tool = .line }.keyboardShortcut("l", modifiers: [])
                Button("Rectangle") { doc.tool = .rect }.keyboardShortcut("r", modifiers: [])
            }
            Button("Clone") { doc.tool = .clone }.keyboardShortcut("s", modifiers: [])
            Button("Select pixels") { doc.tool = .select }.keyboardShortcut("m", modifiers: [])
            Group {
                Button("Select all") { doc.selectAllPixels() }.keyboardShortcut("a")
                Button("Deselect") { doc.deselectPixels() }.keyboardShortcut("d")
                Button("Copy pixels") { doc.copyPixels() }.keyboardShortcut("c")
                Button("Cut pixels") { doc.copyPixels(); doc.deletePixels() }.keyboardShortcut("x")
                Button("Paste pixels") { doc.pastePixels() }.keyboardShortcut("v")
                Button("Delete pixels") { doc.deletePixels() }.keyboardShortcut(.delete, modifiers: [])
            }
            .disabled(doc.tool != .select || doc.strokeInProgress)
            Button("Cycle dither") {
                let all = DitherPattern.allCases
                doc.dither = all[(all.firstIndex(of: doc.dither)! + 1) % all.count]
            }.keyboardShortcut("d", modifiers: [])
            Button("Mirror X") { doc.mirrorX.toggle() }.keyboardShortcut("x", modifiers: [])
            Button("Wireframe") { doc.show3DWire.toggle() }.keyboardShortcut("w", modifiers: [])
            Button("Smaller brush") { doc.brushSize = max(1, doc.brushSize - 1) }.keyboardShortcut("[", modifiers: [])
            Button("Larger brush") { doc.brushSize = min(PaintDocument.largestBrush, doc.brushSize + 1) }.keyboardShortcut("]", modifiers: [])
            Button("New layer") { doc.addLayer() }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The 3D view; `preview` makes the look-only copy in the node workspace's preview window.
struct ViewportRepresentable: UIViewRepresentable {
    let doc: PaintDocument
    var preview = false
    func makeUIView(context: Context) -> ViewportView { ViewportView(doc: doc, preview: preview) }
    func updateUIView(_ uiView: ViewportView, context: Context) { uiView.setNeedsDisplay() }
}

struct UVRepresentable: UIViewRepresentable {
    let doc: PaintDocument
    var preview = false
    /// The node workspace, for a Transform node's handles in the preview.
    var handles: TransformHandles?
    /// Only here so a change of it draws the preview again.
    var frame: TransformFrame?
    func makeUIView(context: Context) -> UVView { UVView(doc: doc, preview: preview) }
    func updateUIView(_ uiView: UVView, context: Context) {
        uiView.nodeHandles = handles
        uiView.setNeedsDisplay()
    }
}
