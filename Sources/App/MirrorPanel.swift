import SwiftUI

/// Where the paint mirror sits on the object being painted.
struct MirrorPanel: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Symmetry").font(.panelTitle)
            Segments("Around",selection:$doc.mirrorAround,MirrorAround.allCases.map { ($0,$0.rawValue) })
            Text("Mirror").font(.section)
            row("X",$doc.mirrorX,$doc.mirrorOffset.x)
            row("Y",$doc.mirrorY,$doc.mirrorOffset.y)
            row("Z",$doc.mirrorZ,$doc.mirrorOffset.z)
            Text("Repeat around an axis").font(.section)
            Segments("Repeat around",selection:$doc.radialAxis,[(Int?.none,"Off"),(0,"X"),(1,"Y"),(2,"Z")])
            if doc.radialAxis != nil { Bar("Times in a full turn",$doc.radialCount,2...24) }
            Text("Offsets are along the object's own axes.").font(.note).foregroundStyle(Theme.dim)
            Button("Reset offsets") { doc.mirrorOffset = .zero }.disabled(doc.mirrorOffset == .zero).buttonStyle(.panel)
        }.padding().frame(width:300).popoverStyle()
    }

    private func row(_ axis: String, _ on: Binding<Bool>, _ offset: Binding<Float>) -> some View {
        HStack(spacing:12) {
            ToggleText(on:on.wrappedValue,text:axis,label:"Mirror " + axis) { on.wrappedValue.toggle() }
            Text("Offset")
            Spacer()
            NumberField(length:offset,in:doc.unit,range:nil,clamp:false).frame(width:120)
        }
    }
}
