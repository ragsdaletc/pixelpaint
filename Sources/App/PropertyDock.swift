import SwiftUI

enum PropertyTab:String, CaseIterable {
    case object = "Object Properties", modifiers = "Modifiers", data = "Data", material = "Material"
    case uv = "UV Properties", layer = "Layer Properties", brush = "Brush Properties", projection = "Projection"
    var symbol:String {
        switch self {
        case .object: return "square.dashed"
        case .modifiers: return "wrench.fill"
        case .data: return "triangle"
        case .material: return "circle.lefthalf.filled"
        case .uv: return "square.grid.3x3"
        case .layer: return "square.3.layers.3d"
        case .brush: return "paintbrush.fill"
        case .projection: return "cube.transparent"
        }
    }
    var tint:Color {
        switch self {
        case .object: return .orange
        case .modifiers: return .cyan
        case .data: return .green
        case .material: return .red
        case .uv: return .yellow
        case .layer: return .blue
        case .brush: return .purple
        case .projection: return .mint
        }
    }
}

struct PropertyDock<Upper:View,Lower:View>:View {
    let tabs:[PropertyTab]
    let upper:Upper
    let lower:(PropertyTab)->Lower
    @AppStorage private var tab:String
    @AppStorage private var split:Double
    @AppStorage private var width:Double
    @State private var focus = 0
    @GestureState private var dx:CGFloat = 0
    @GestureState private var dy:CGFloat = 0

    init(_ workspace:String, tabs:[PropertyTab], @ViewBuilder upper:()->Upper,
         @ViewBuilder lower:@escaping (PropertyTab)->Lower) {
        self.tabs = tabs
        self.upper = upper()
        self.lower = lower
        let key = "properties."+workspace+"."
        _tab = AppStorage(wrappedValue:tabs[0].rawValue,key+"tab")
        _split = AppStorage(wrappedValue:0.46,key+"split")
        _width = AppStorage(wrappedValue:366.0,key+"width")
    }

    private var current:PropertyTab { tabs.first { $0.rawValue == tab } ?? tabs[0] }
    private func size(_ drag:CGFloat)->CGFloat { min(510,max(342,CGFloat(width)-drag)) }

    var body:some View {
        HStack(spacing:0) {
            Capsule().fill(.secondary).frame(width:4,height:48)
                .frame(width:16).frame(maxHeight:.infinity).contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace:.global).updating($dx) { v,x,_ in x = v.translation.width }
                    .onEnded { width = Double(size($0.translation.width)) })
                .accessibilityLabel("Panel width")
            GeometryReader { geo in
                let h = max(1,geo.size.height-32)
                let top = min(h*0.76,max(h*0.24,h*CGFloat(split)+dy))
                VStack(spacing:0) {
                    if focus != 2 { upper.frame(height:focus == 1 ? h : top).clipped() }
                    HStack(spacing:8) {
                        Image(systemName:focus == 1 ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .frame(width:44,height:32).contentShape(Rectangle())
                            .onTapGesture { focus = focus == 1 ? 0 : 1 }.accessibilityLabel("Maximize upper panel or restore")
                        Capsule().fill(.secondary).frame(width:52,height:4).frame(maxWidth:.infinity,minHeight:32)
                            .contentShape(Rectangle())
                            .onTapGesture(count:2) { focus = focus == 0 ? (split > 0.5 ? 1 : 2) : 0 }
                            .gesture(DragGesture(coordinateSpace:.global).updating($dy) { v,y,_ in y = v.translation.height }
                                .onEnded { v in
                                    focus = 0
                                    split = max(0.24,min(0.76,split+Double(v.translation.height/h)))
                                })
                        Image(systemName:focus == 2 ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .frame(width:44,height:32).contentShape(Rectangle())
                            .onTapGesture { focus = focus == 2 ? 0 : 2 }.accessibilityLabel("Maximize properties or restore")
                    }.font(.caption).foregroundStyle(.secondary).background(.quaternary)
                    if focus != 1 {
                        HStack(alignment:.top,spacing:6) {
                            ScrollView(showsIndicators:false) {
                                VStack(spacing:2) {
                                    ForEach(tabs,id:\.self) { item in
                                        Button { tab = item.rawValue } label: {
                                            Image(systemName:item.symbol).font(.title3).foregroundStyle(item.tint)
                                                .frame(width:44,height:44)
                                                .background(item.tint.opacity(current == item ? 0.22 : 0),in:RoundedRectangle(cornerRadius:9))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).accessibilityLabel(item.rawValue)
                                            .accessibilityAddTraits(current == item ? .isSelected : [])
                                    }
                                }
                            }.frame(width:44)
                            Divider()
                            VStack(alignment:.leading,spacing:6) {
                                Text(current.rawValue).font(.headline).foregroundStyle(current.tint)
                                lower(current).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                            }.padding(.trailing,10)
                        }.padding(.vertical,6).frame(height:focus == 2 ? h : h-top).clipped()
                    }
                }
            }
        }.frame(width:size(dx)).background(.regularMaterial)
    }
}

struct PaintProperties:View {
    @ObservedObject var doc:PaintDocument
    var body:some View {
        PropertyDock("paint",tabs:[.layer,.projection,.material,.brush]) {
            LayersPanel(doc:doc)
        } lower: { tab in
            switch tab {
            case .projection: ProjectionTab(doc:doc)
            case .material: MaterialProperties(doc:doc)
            case .brush: BrushPanel(doc:doc).listStyle(.plain)
            default:
                let m = doc.activeMaterialObject
                ScrollView {
                    if m.baseSelected { BaseSettings(doc:doc) }
                    else if let layer = m.activeLayer {
                        LayerSettings(doc:doc,layer:layer,locked:m.layers.isLocked(layer.id)).id(layer.id)
                    } else { Text("Select a layer to edit its properties.").foregroundStyle(.secondary) }
                }
            }
        }
    }
}

struct MaterialSelector:View {
    @ObservedObject var doc:PaintDocument
    var body:some View {
        Menu {
            ForEach(doc.materials.indices,id:\.self) { i in
                Button { doc.paintObject = nil; doc.activeMaterial = i } label: {
                    if doc.activeMaterial == i { Label(doc.materials[i].name,systemImage:"checkmark") }
                    else { Text(doc.materials[i].name) }
                }
            }
        } label: {
            HStack {
                Image(systemName:"circle.lefthalf.filled").foregroundStyle(.red)
                Text(doc.activeMaterialObject.name).lineLimit(1)
                Spacer()
                Image(systemName:"chevron.down")
            }.padding(.horizontal,10).frame(minHeight:44).contentShape(Rectangle())
        }.accessibilityLabel("Active material").accessibilityValue(doc.activeMaterialObject.name)
    }
}
