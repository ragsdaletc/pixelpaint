import SwiftUI

/// As tall as its content, but scrolls when there isn't room for all of it.
struct FittedScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 640

    var body: some View {
        ScrollView {
            content().background(GeometryReader { geo in
                Color.clear.onAppear { height = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in height = h }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: 0, idealHeight: height, maxHeight: height)
    }
}

struct WorkspaceViewMenu: View {
    @Bindable var doc: PaintDocument
    let workspace: WorkspaceMode
    @State private var open = false
    @State private var radial = false
    @State private var testing = false
    @State private var outlines = SmoothOutlines.isOn
    @AppStorage("view.menu.page") private var page = Page.display
    @AppStorage(Timing.key) private var timing = false

    private enum Page: String { case display, lighting, shaders }

    var body: some View {
        let _ = doc.changes
        Button { open = true } label: {
            Text("View").font(.item).foregroundStyle(Theme.ink).frame(width:48,height:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented:$open) {
            VStack(spacing:14) {
                Segments("Page",selection:$page,[(.display,"Display"),(.lighting,"Lighting"),(.shaders,"Shaders")]).frame(width:300)
                switch page {
                case .lighting: FittedScroll { LightingPage(doc:doc).frame(width:300) }
                case .shaders: FittedScroll { ShadersPage(doc:doc,shaders:doc.shaders,close:{ open = false }).frame(width:300) }
                case .display:
                    HStack(alignment:.top,spacing:16) {
                        display.frame(width:278)
                        Theme.line.frame(width:1)
                        channels.frame(width:248)
                    }.fixedSize()
                }
            }.fixedSize(horizontal:true,vertical:false).font(.item).padding(18).popoverStyle()
        }
        .sheet(isPresented:$radial) { RadialEditor(page:RadialEditor.page(workspace,doc)) }
    }

    private var display:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("3D display").font(.section)
            Segments("3D display",selection:Binding(get:{ doc.display3D },set:{ mode in
                doc.display3D = mode
                if mode == .material { doc.viewMode = .lit }
            }),icons:[(.material,"Material","ball"),(.solid,"Solid","fillcircle"),(.wire,"Wire","wireframe")])
            if doc.display3D == .wire {
                Bar(percent:"Surface opacity",Binding(get:{ Double(doc.xrayOpacity) },set:{ doc.xrayOpacity = Float($0) }))
                Text("Selection passes through faces").font(.note).foregroundStyle(Theme.dim)
            }
            line
            Segments("Projection",selection:$doc.orthographic,[(false,"Perspective"),(true,"Orthographic")])
            HStack(spacing:10) {
                Text("Units")
                Segments("Units",selection:Binding(get:{ doc.unit },set:{ doc.chooseUnit($0) }),SceneUnit.allCases.map { ($0,$0.rawValue) })
            }.frame(height:44)
            if SmoothOutlines.isSupported {
                Toggle("Smooth outlines",isOn:Binding(get:{ outlines },set:{ on in
                    outlines = on
                    SmoothOutlines.isOn = on
                    doc.requestRedraw()
                })).frame(height:44)
            }
            Toggle("Show hidden faces",isOn:$doc.faceVisibility.showHidden).frame(height:44)
            Button("Unhide all faces",icon:"eye") { doc.unhideFaces() }.frame(height:44).disabled(doc.faceVisibility.isEmpty)
            // Model and UV have this above their hierarchies.
            if workspace == .paint, doc.isolated != nil {
                Button("Exit isolation") { doc.isolated = nil }.frame(height:44)
            }
            Toggle("Reference picture",isOn:Binding(get:{ doc.referenceShown },set:{ on in
                doc.referenceShown = on
                if on && doc.reference == nil { open = false }
            })).frame(height:44)
            line
            ColorWell("Wire overlays",$doc.wireColor.rgba).font(.section).frame(height:44)
            HStack(spacing:20) {
                Toggle("3D model",isOn:Binding(get:{ doc.modelWire(editing:workspace == .uv || (workspace == .model && doc.currentEditor?.mode != .object)) },set:{ doc.show3DWire = $0 }))
                Toggle("UV",isOn:$doc.showUVWire).fixedSize()
            }.frame(height:44)
            Bar(percent:"Line opacity",$doc.wireOpacity)
        }
    }

    private var line:some View { Theme.line.frame(height:1).padding(.vertical,4) }

    private var channels:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Channels").font(.section)
            Grid(horizontalSpacing:6,verticalSpacing:5) {
                ForEach(0..<5,id:\.self) { r in
                    GridRow {
                        ForEach(ViewMode.allCases.filter { $0.rawValue/2 == r }) { channel in
                            let selected = doc.viewMode == channel && doc.display3D == .material
                            Button { doc.chooseChannel(channel) } label: {
                                Text(channel.label).foregroundStyle(selected ? Theme.onAccent : Theme.ink)
                                    .frame(maxWidth:.infinity,minHeight:44).wellStyle(on:selected)
                            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
            line
            Toggle("3D grid",isOn:$doc.showGrid).frame(height:44)
            Bar(percent:"Grid opacity",$doc.gridOpacity)
            line
            Button("Customize radial menu",icon:"wheel") {
                open = false
                radial = true
            }.frame(minHeight:44)
            Toggle("Timing readout",isOn:Binding(get:{ timing },set:{ timing = $0; Timing.on = $0 })).frame(height:44)
            if timing {
                Button("Open a heavy test project") { testing = true }.frame(minHeight:44)
                    .alert("Open a heavy test project?",isPresented:$testing) {
                        Button("Cancel",role:.cancel) {}
                        ForEach(TestProject.sizes,id:\.self) { size in
                            Button("\(String(size)) × \(String(size))",role:.destructive) {
                                open = false
                                doc.openTestProject(size:size)
                            }
                        }
                    } message: {
                        Text("A sphere with five painted layers, to measure with. It replaces what's open, so save your project first.")
                    }
            }
        }
    }
}

extension PaintDocument {
    /// Shows every hidden face again, in any workspace.
    func unhideFaces() {
        if let currentEditor { currentEditor.unhideAllFaces() } else { faceVisibility.reveal() }
        requestRedraw()
    }
}
