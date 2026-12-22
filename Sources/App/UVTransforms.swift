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

struct UVPrecision: View {
    @ObservedObject var edit: UVEditor
    @Environment(\.dismiss) private var dismiss
    @State private var x: Float = 0
    @State private var y: Float = 0
    @State private var uniform = true
    private var amount: UVPoint { UVPoint(x,edit.transformTool == .scale && uniform ? x : y) }
    var body: some View {
        VStack(spacing:14) {
            Text(edit.transformTool.rawValue).bold()
            HStack {
                Text(edit.transformTool == .rotate ? "Degrees" : "U")
                NumberField(value:$x,range:-10000...10000,clamp:true)
            }
            if edit.transformTool == .scale { Toggle("Uniform",isOn:$uniform) }
            if edit.transformTool == .move || (edit.transformTool == .scale && !uniform) {
                HStack {
                    Text("V")
                    NumberField(value:$y,range:-10000...10000,clamp:true)
                }
            }
            Button("Transform") {
                edit.transform(by:amount)
                edit.commit(edit.uv)
                dismiss()
            }.buttonStyle(.borderedProminent)
        }.padding().frame(width:240)
            .onChange(of:amount) { _,v in edit.transform(by:v) }
            .onDisappear { if edit.liveCorners != nil { edit.cancelPreview() } }
            .onAppear { if edit.transformTool == .scale { x = 1; y = 1 } }
    }
}
