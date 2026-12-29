import SwiftUI

/// Where the paint mirror sits on the object being painted.
struct MirrorPanel: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Mirror").font(.panelTitle)
            Segments("Around",selection:$doc.mirrorAround,MirrorAround.allCases.map { ($0,$0.rawValue) })
            row("X",$doc.mirrorX,$doc.mirrorOffset.x)
            row("Y",$doc.mirrorY,$doc.mirrorOffset.y)
            row("Z",$doc.mirrorZ,$doc.mirrorOffset.z)
            Text("Offsets are in meters, along the object's own axes.").font(.note).foregroundStyle(Theme.dim)
            Button("Reset offsets") { doc.mirrorOffset = .zero }.disabled(doc.mirrorOffset == .zero).buttonStyle(.panel)
        }.padding().frame(width:300).popoverStyle()
    }

    private func row(_ axis: String, _ on: Binding<Bool>, _ offset: Binding<Float>) -> some View {
        HStack(spacing:12) {
            ToggleText(on:on.wrappedValue,text:axis,label:"Mirror " + axis) { on.wrappedValue.toggle() }
            Text("Offset")
            Spacer()
            NumberField(value:offset,range:nil,clamp:false).frame(width:120)
        }
    }
}
