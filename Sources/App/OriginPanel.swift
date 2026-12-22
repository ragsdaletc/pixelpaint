import SwiftUI
import simd

struct OriginPanel: View {
    @ObservedObject var edit: ModelEdit
    @Environment(\.dismiss) private var dismiss
    @State private var point = SIMD3<Float>.zero
    @State private var low = SIMD3<Float>.zero
    @State private var high = SIMD3<Float>.zero

    private func display(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x,-v.z,v.y) }

    var body: some View {
        VStack(spacing: 12) {
            Text("Object origin · world meters").bold()
            ForEach(0..<3, id: \.self) { i in
                HStack {
                    Text(["X","Y","Z"][i]).bold()
                    NumberField(value: Binding(get: { point[i] }, set: { point[i] = $0 }),
                                range: -1000000...1000000, clamp: true, integer: false).frame(width: 104)
                    Button("Min") { point[i] = low[i] }
                    Button("Center") { point[i] = (low[i]+high[i])/2 }
                    Button("Max") { point[i] = high[i] }
                }.frame(height: 44)
            }
            HStack {
                Button("Geometry") { point = display(edit.targetCenter(edit.objectTargets(edit.selectedObjects))) }
                Button("Bounds") { point = (low+high)/2 }
                Button("World") { point = .zero }
            }
            Button("Set origin") {
                edit.setOrigin(SIMD3(point.x,point.z,-point.y))
                dismiss()
            }.buttonStyle(.borderedProminent)
        }.padding().onAppear {
            guard let i = edit.selection.first else { return }
            let mesh = edit.doc.mesh
            let item = mesh.objects[i]
            low = SIMD3(repeating: Float.infinity)
            high = -low
            for v in mesh.vertices[item.vertices] {
                low = simd_min(low,display(v.position))
                high = simd_max(high,display(v.position))
            }
            point = item.origin.map(display) ?? (low+high)/2
        }
    }
}
