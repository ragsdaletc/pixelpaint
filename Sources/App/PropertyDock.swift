import SwiftUI

enum PropertyTab:String, CaseIterable {
    case object = "Object Properties", modifiers = "Modifiers", data = "Data", material = "Material"
    case uv = "UV Properties", layer = "Layer Properties", brush = "Brush Properties", projection = "Projection"
    var tint:Color {
        switch self {
        case .object: return Theme.warning
        case .modifiers,.projection: return Theme.accent
        case .data,.uv: return Color.mint
        case .material: return Color.pink
        case .layer: return Color.purple
        case .brush: return Color.cyan
        }
    }

    var icon:String {
        switch self {
        case .object: return "cube"
        case .modifiers: return "wrench"
        case .data: return "data"
        case .material: return "ball"
        case .uv: return "uv"
        case .layer: return "layers"
        case .brush: return "brush"
        case .projection: return "project"
        }
    }
}

struct PropertyDock<Upper:View,Lower:View>:View {
    let tabs:[PropertyTab]
    let doc:PaintDocument
    let objectID:UUID?
    let paint:(()->Void)?
    let upper:Upper
    let lower:(PropertyTab)->Lower
    @AppStorage private var tab:String
    @AppStorage private var split:Double
    @AppStorage private var width:Double
    @State private var focus = 0
    @GestureState private var dx:CGFloat = 0
    @GestureState private var dy:CGFloat = 0

    init(_ workspace:String, tabs:[PropertyTab], doc:PaintDocument, object:Int?, paint:(()->Void)? = nil, @ViewBuilder upper:()->Upper,
         @ViewBuilder lower:@escaping (PropertyTab)->Lower) {
        self.doc = doc
        self.objectID = object.flatMap { doc.mesh.objects.indices.contains($0) ? doc.mesh.objects[$0].id : nil }
        self.paint = paint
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

    private var trail:some View {
        let mesh = doc.mesh
        let valid = mesh.objects.firstIndex { $0.id == objectID }
        let slots = valid.map { mesh.slots($0) } ?? []
        let material = slots.contains(doc.activeMaterial) || tabs.contains(.layer) ? doc.activeMaterial : slots.first
        return ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:8) {
                if let i = valid {
                    Button(mesh.objects[i].name) {
                        if tabs.contains(.layer) { doc.inspectorModelRequest = true }
                        else { focus = 0; tab = tabs[0].rawValue }
                    }
                    Icon("right",size:16).foregroundStyle(Theme.dim)
                }
                if let m = material, doc.materials.indices.contains(m) {
                    let mat = doc.materials[m]
                    if let i = valid, let slot = mesh.objectSlots(i).first(where:{ $0.material == m }), slot.name != mat.name {
                        Button(slot.name) { focus = 0; tab = PropertyTab.material.rawValue }
                        Icon("right",size:16).foregroundStyle(Theme.dim)
                    }
                    Button(mat.name) { focus = 0; doc.activeMaterial = m; tab = PropertyTab.material.rawValue }
                    if let layer = mat.activeLayer, !mat.baseSelected {
                        Icon("right",size:16).foregroundStyle(Theme.dim)
                        Button(doc.paintingMask && tabs.contains(.layer) ? layer.name + " • Mask" : layer.name) {
                            doc.activeMaterial = m
                            focus = 0
                            if let paint {
                                if let objectID, doc.mesh.objects.contains(where: { $0.id == objectID }) { doc.paintObject = objectID }
                                doc.showLayers = true
                                UserDefaults.standard.set(PropertyTab.layer.rawValue,forKey:"properties.paint.tab")
                                paint()
                            }
                            else { tab = PropertyTab.layer.rawValue }
                        }.disabled(doc.strokeInProgress)
                    }
                } else {
                    Button("Material") { tab = PropertyTab.material.rawValue; focus = 0 }
                }
            }.font(.item).foregroundStyle(Theme.accent).padding(.horizontal,10).frame(height:42)
        }.frame(height:42).background(Theme.bar)
    }

    var body:some View {
        HStack(spacing:0) {
            Stepped(.small).fill(Theme.dim).frame(width:4,height:48)
                .frame(width:16).frame(maxHeight:.infinity).contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace:.global).updating($dx) { v,x,_ in x = v.translation.width }
                    .onEnded { width = Double(size($0.translation.width)) })
                .accessibilityLabel("Panel width")
            GeometryReader { geo in
                let h = max(1,geo.size.height-86)
                let top = min(h*0.76,max(h*0.24,h*CGFloat(split)+dy))
                VStack(spacing:0) {
                    trail
                    if focus != 2 { upper.frame(height:focus == 1 ? h : top).clipped() }
                    HStack(spacing:8) {
                        maximize(1,"Maximize upper panel or restore")
                        Stepped(.small).fill(Theme.dim).frame(width:52,height:4).frame(maxWidth:.infinity,minHeight:44)
                            .contentShape(Rectangle())
                            .onTapGesture(count:2) { focus = focus == 0 ? (split > 0.5 ? 1 : 2) : 0 }
                            .gesture(DragGesture(coordinateSpace:.global).updating($dy) { v,y,_ in y = v.translation.height }
                                .onEnded { v in
                                    focus = 0
                                    split = max(0.24,min(0.76,split+Double(v.translation.height/h)))
                                })
                        maximize(2,"Maximize properties or restore")
                    }.background(Theme.bar)
                    if focus != 1 {
                        HStack(alignment:.top,spacing:6) {
                            ScrollView(showsIndicators:false) {
                                VStack(spacing:2) {
                                    ForEach(tabs,id:\.self) { item in
                                        Button { tab = item.rawValue } label: {
                                            Icon(item.icon).foregroundStyle(current == item ? Theme.ink : item.tint)
                                                .frame(width:44,height:44)
                                                .background(current == item ? item.tint.opacity(0.34) : Color.clear,in:Stepped(.small))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).accessibilityLabel(item.rawValue)
                                            .accessibilityAddTraits(current == item ? .isSelected : [])
                                    }
                                }
                            }.frame(width:44)
                            Theme.line.frame(width:1)
                            VStack(alignment:.leading,spacing:6) {
                                Text(current.rawValue).font(.panelTitle)
                                lower(current).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                                    .modifier(Arrive(offset:CGSize(width:14,height:0)))
                                    .id(current)
                            }.padding(.trailing,10)
                        }.padding(.vertical,6).frame(height:focus == 2 ? h : h-top).clipped()
                    }
                }
            }
        }.frame(width:size(dx)).font(.item).buttonStyle(.words).background(Theme.panel)
    }

    private func maximize(_ part:Int,_ label:String)->some View {
        Button { focus = focus == part ? 0 : part } label: {
            Icon(focus == part ? "contract" : "expand",size:16).foregroundStyle(Theme.dim).frame(width:44,height:44)
        }.accessibilityLabel(label)
    }
}

struct PaintProperties:View {
    @Bindable var doc: PaintDocument
    let addImage:(Channel)->Void
    var body:some View {
        let _ = doc.changes
        PropertyDock("paint",tabs:[.layer,.projection,.material,.brush],doc:doc,object:doc.mesh.objects.firstIndex { $0.id == doc.paintObject }) {
            LayersPanel(doc:doc,addImage:addImage)
        } lower: { tab in
            switch tab {
            case .projection: ProjectionTab(doc:doc)
            case .material: MaterialProperties(doc:doc)
            case .brush: BrushPanel(doc:doc)
            default:
                let m = doc.activeMaterialObject
                ScrollView {
                    if m.baseSelected { BaseSettings(doc:doc) }
                    else if let layer = m.activeLayer {
                        LayerSettings(doc:doc,layer:layer,locked:m.layers.isLocked(layer.id)).id(layer.id)
                    } else { Text("Select a layer to edit its properties.").foregroundStyle(Theme.dim) }
                }
            }
        }
    }
}
