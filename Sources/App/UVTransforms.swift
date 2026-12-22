import SwiftUI
import simd

enum UVTransform: String, CaseIterable {
    case select = "Select", box = "Box", lasso = "Lasso", brush = "Brush", move = "Move", rotate = "Rotate", scale = "Scale"
    var icon: String {
        switch self {
        case .select: return "cursorarrow"
        case .box: return "rectangle"
        case .lasso: return "lasso"
        case .brush: return "paintbrush"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: return "rotate.right"
        case .scale: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

extension UVEditor {
    func transform(by amount: UVPoint) {
        let source = chart.coordinates
        guard !affected.isEmpty else { return }
        let roots = Set(affected.map { chart.vertex[$0] })
        let center = roots.reduce(UVPoint.zero) { $0+source[$1] }/Float(roots.count)
        var result = source
        let a = amount.x * Float.pi/180
        for i in affected {
            let v = source[i]-center
            switch transformTool {
            case .select,.box,.lasso,.brush: return
            case .move: result[i] += amount
            case .scale: result[i] = center + v*amount
            case .rotate:
                result[i] = center + UVPoint(v.x*cos(a)-v.y*sin(a),v.x*sin(a)+v.y*cos(a))
            }
        }
        preview(result)
    }
}

struct UVPrecision:View {
    @ObservedObject var edit:UVEditor
    @Binding var open:Bool
    @State private var pixels = false
    @State private var linked = true
    @State private var delta = UVPoint.zero
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    private var scale:Bool { edit.transformTool == .scale }
    private var move:Bool { edit.transformTool == .move }
    private var resolution:UVPoint {
        let m = edit.doc.materials.indices.contains(edit.chart.material) ? edit.doc.materials[edit.chart.material] : edit.doc.activeMaterialObject
        return UVPoint(Float(m.width),Float(m.height))
    }
    private func field(_ axis:Int)->some View {
        let unit:Float = move && pixels ? resolution[axis] : 1
        let binding = Binding<Float>(get:{ delta[axis]*unit+(scale ? 1 : 0) },set:{ value in
            delta[axis] = (value-(scale ? 1 : 0))/unit
            if scale && linked { delta = UVPoint(repeating:delta[axis]) }
            edit.transform(by:scale ? delta+UVPoint(repeating:1) : delta)
        })
        return HStack {
            Text(edit.transformTool == .rotate ? "Degrees" : (axis == 0 ? "U" : "V"))
            Spacer()
            NumberField(value:binding,range:scale ? 0.0001...10000 : -10000...10000,clamp:true) {
                if edit.liveCorners != nil && edit.uv != edit.chart.coordinates { edit.commit(edit.uv) }
                else { edit.cancelPreview() }
                delta = .zero
            }
        }.disabled(edit.affected.isEmpty)
    }
    var body:some View {
        VStack(spacing:8) {
            HStack {
                Label(edit.transformTool.rawValue,systemImage:"line.3.horizontal").bold()
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace:.global).updating($drag) { g,d,_ in d = g.translation }
                        .onEnded { g in offset.width += g.translation.width; offset.height += g.translation.height })
                Button { open = false } label: { Image(systemName:"xmark.circle.fill").frame(width:44,height:44) }
            }
            if move {
                Picker("Units",selection:$pixels) { Text("UV").tag(false); Text("Pixels").tag(true) }.pickerStyle(.segmented)
            }
            if scale { Toggle("Proportional",isOn:$linked) }
            field(0)
            if move || (scale && !linked) { field(1) }
            if edit.transformTool == .rotate {
                Picker("Snap",selection:$edit.angleStep) {
                    Text("Free").tag(Float(0))
                    ForEach([5,15,45,90],id:\.self) { n in Text("\(n)°").tag(Float(n)) }
                }.pickerStyle(.segmented)
            }
        }.padding(12).frame(width:260).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
            .offset(x:offset.width+drag.width,y:offset.height+drag.height)
    }
}
