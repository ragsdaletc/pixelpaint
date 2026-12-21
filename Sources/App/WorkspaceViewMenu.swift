import SwiftUI

struct WorkspaceViewMenu: View {
    @ObservedObject var doc: PaintDocument
    let workspace: WorkspaceMode
    @State private var open = false
    @State private var radial = false
    @State private var page: Page?

    private enum Page: String {
        case shading = "3D display", channels = "Channels", wires = "Wireframes"
        case grid = "Grid", layout = "Paint layout"
    }

    var body: some View {
        Button { page = nil; open = true } label: {
            Text("View").frame(width:48,height:44).contentShape(Rectangle())
        }
        .popover(isPresented:$open) {
            VStack(spacing:0) {
                if let page {
                    HStack {
                        Button { self.page = nil } label: {
                            Label("View",systemImage:"chevron.left").frame(minHeight:44)
                        }
                        Spacer()
                        Text(page.rawValue).font(.headline)
                    }
                    Divider().padding(.bottom,8)
                    details(page)
                } else {
                    link(.shading,"cube",doc.display3D.rawValue)
                    link(.channels,"square.3.layers.3d",doc.viewMode.label)
                    link(.wires,"square.grid.3x3")
                    link(.grid,"grid",doc.showGrid ? "On" : "Off")
                    Toggle("Show Hidden Faces", isOn: $doc.faceVisibility.showHidden)
                        .frame(minHeight: 44)
                    Picker("Projection",selection:$doc.orthographic) {
                        Text("Perspective").tag(false)
                        Text("Orthographic").tag(true)
                    }.pickerStyle(.segmented).padding(.vertical,10)
                    Divider()
                    link(.layout,"rectangle.split.2x1")
                    Button {
                        open = false
                        radial = true
                    } label: {
                        Label("Customize radial menu…",systemImage:"circle.circle")
                            .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                    }
                }
            }.frame(width:298).padding(16).preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented:$radial) { RadialEditor(start:workspace == .model ? "Model" : workspace == .uv ? "UV" : "Paint") }
    }

    private func link(_ item: Page, _ icon: String, _ detail: String = "") -> some View {
        Button { page = item } label: {
            HStack {
                Image(systemName:icon).frame(width:24).foregroundStyle(Color.accentColor)
                Text(item.rawValue)
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight:46).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func option(_ title:String, _ selected:Bool, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName:"checkmark").foregroundStyle(Color.accentColor) }
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func opacity(_ label:String, _ value:Binding<Double>) -> some View {
        HStack {
            Text("Opacity")
            Slider(value:value,in:0...1).accessibilityLabel(label)
            Text(value.wrappedValue,format:.percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(width:54,alignment:.trailing)
        }.frame(minHeight:44)
    }

    @ViewBuilder private func details(_ target:Page) -> some View {
        switch target {
        case .shading:
            ForEach(ModelEdit.Display.allCases,id:\.self) { mode in
                option(mode.rawValue,doc.display3D == mode) {
                    doc.display3D = mode
                    if mode == .material { doc.viewMode = .lit }
                }
            }
            if doc.display3D == .xray {
                HStack {
                    Text("Opacity")
                    Slider(value:$doc.xrayOpacity,in:0.05...0.95).accessibilityLabel("X-ray opacity")
                }.frame(minHeight:44)
            }
            if doc.display3D == .wire || doc.display3D == .xray {
                Text("Model selections pass through geometry.").font(.caption).foregroundStyle(.secondary)
            }
        case .channels:
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:2) {
                ForEach(ViewMode.allCases) { channel in
                    option(channel.label,doc.viewMode == channel && doc.display3D == .material) {
                        doc.chooseChannel(channel)
                    }
                }
            }
        case .wires:
            Toggle("3D model overlay",isOn:Binding(get:{ doc.modelWire(editing:workspace != .paint) },set:{ doc.show3DWire = $0 }))
                .frame(minHeight:44)
            ColorPicker("Model color",selection:$doc.wireColor,supportsOpacity:false).frame(minHeight:44)
            opacity("Model wire opacity",$doc.wireOpacity)
            Divider().padding(.vertical,8)
            Toggle("UV overlay",isOn:$doc.showUVWire).frame(minHeight:44)
            ColorPicker("UV color",selection:$doc.uvWireColor,supportsOpacity:false).frame(minHeight:44)
            opacity("UV wire opacity",$doc.uvWireOpacity)
        case .grid:
            Toggle("Show 3D grid",isOn:$doc.showGrid).frame(minHeight:44)
            opacity("Grid opacity",$doc.gridOpacity)
        case .layout:
            option("Model",doc.layout == .model) { doc.layout = .model }
            option("Split",doc.layout == .split) { doc.layout = .split }
            option("UV",doc.layout == .uv) { doc.layout = .uv }
        }
    }
}
