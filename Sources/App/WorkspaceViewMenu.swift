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
    @ObservedObject var doc: PaintDocument
    let workspace: WorkspaceMode
    @State private var open = false
    @State private var radial = false
    @AppStorage("view.menu.lighting") private var lightingPage = false

    var body: some View {
        Button { open = true } label: {
            Text("View").frame(width:48,height:44).contentShape(Rectangle())
        }
        .popover(isPresented:$open) {
            VStack(spacing:14) {
                Picker("Page",selection:$lightingPage) {
                    Text("Display").tag(false)
                    Text("Lighting").tag(true)
                }.pickerStyle(.segmented).frame(width:264)
                if lightingPage {
                    FittedScroll { LightingPage(doc:doc).frame(width:300) }
                } else {
                    HStack(alignment:.top,spacing:16) {
                        display.frame(width:278)
                        Divider()
                        channels.frame(width:248)
                    }.fixedSize()
                }
            }.fixedSize(horizontal:true,vertical:false).padding(18).preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented:$radial) { RadialEditor(page:RadialEditor.page(workspace,doc)) }
    }

    private func icon(_ mode:ModelEdit.Display,_ symbol:String) -> some View {
        Button {
            doc.display3D = mode
            if mode == .material { doc.viewMode = .lit }
        } label: {
            Image(systemName:symbol).font(.title2)
                .frame(maxWidth:.infinity,minHeight:44)
                .background(doc.display3D == mode ? Color.accentColor : Color.clear,in:RoundedRectangle(cornerRadius:9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(mode.rawValue)
            .accessibilityAddTraits(doc.display3D == mode ? .isSelected : [])
    }

    private var display:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("3D DISPLAY").font(.caption.bold()).foregroundStyle(.secondary)
            HStack(spacing:0) {
                icon(.material,"circle.lefthalf.filled")
                icon(.solid,"circle.fill")
                icon(.wire,"globe")
            }.background(.black.opacity(0.3),in:RoundedRectangle(cornerRadius:9))
            if doc.display3D == .wire {
                opacity("Surface opacity",Binding(get:{ Double(doc.xrayOpacity) },set:{ doc.xrayOpacity = Float($0) }))
                Text("Selection passes through faces").font(.caption).foregroundStyle(.secondary)
            }
            Divider().padding(.vertical,4)
            Picker("Projection",selection:$doc.orthographic) {
                Text("Perspective").tag(false)
                Text("Orthographic").tag(true)
            }.pickerStyle(.segmented).frame(height:44)
            Button("Frame whole model",systemImage:"viewfinder") { open = false; doc.requestFrame() }.frame(height:44)
            Toggle("Show hidden faces",isOn:$doc.faceVisibility.showHidden).frame(height:44)
            // Model and UV have this above their hierarchies.
            if workspace == .paint, doc.isolated != nil {
                Button("Exit isolation") { doc.isolated = nil }.frame(height:44)
            }
            Divider()
            ColorWell("WIRE OVERLAYS",$doc.wireColor.rgba)
                .font(.caption.bold()).foregroundStyle(.secondary).frame(height:44)
            HStack(spacing:20) {
                Toggle("3D model",isOn:Binding(get:{ doc.modelWire(editing:workspace == .uv || (workspace == .model && doc.currentEditor?.mode != .object)) },set:{ doc.show3DWire = $0 }))
                Toggle("UV",isOn:$doc.showUVWire).fixedSize()
            }.frame(height:44)
            opacity("Line opacity",$doc.wireOpacity)
        }.font(.callout)
    }

    private var channels:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("CHANNELS").font(.caption.bold()).foregroundStyle(.secondary)
            Grid(horizontalSpacing:6,verticalSpacing:5) {
                ForEach(0..<5,id:\.self) { r in
                    GridRow {
                        ForEach(ViewMode.allCases.filter { $0.rawValue/2 == r }) { channel in
                            let selected = doc.viewMode == channel && doc.display3D == .material
                            Button { doc.chooseChannel(channel) } label: {
                                Text(channel.label).frame(maxWidth:.infinity,minHeight:44)
                                    .background(selected ? Color.accentColor : Color.secondary.opacity(0.2),in:RoundedRectangle(cornerRadius:9))
                            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
            Divider()
            Toggle("3D grid",isOn:$doc.showGrid).frame(height:44)
            opacity("Grid opacity",$doc.gridOpacity)
            Divider()
            Button {
                open = false
                radial = true
            } label: {
                Label("Customize radial menu",systemImage:"circle.circle").frame(minHeight:44)
            }
        }.font(.callout)
    }

    private func opacity(_ label:String,_ value:Binding<Double>) -> some View {
        HStack {
            Text(label).fixedSize()
            Slider(value:value,in:0...1).accessibilityLabel(label)
            Text(value.wrappedValue,format:.percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(width:44,alignment:.trailing)
        }.font(.subheadline).frame(minHeight:44)
    }
}
