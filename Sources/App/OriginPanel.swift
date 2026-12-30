import SwiftUI
import simd

struct OriginPanel: View {
    @ObservedObject var edit: ModelEdit
    let done: () -> Void
    @State private var point = SIMD3<Float>.zero
    @State private var low = SIMD3<Float>.zero
    @State private var high = SIMD3<Float>.zero

    private func display(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x,-v.z,v.y) }

    var body: some View {
        VStack(spacing: 12) {
            Text("Measured from the center of the world").font(.note).foregroundStyle(Theme.dim)
            ForEach(0..<3, id: \.self) { i in
                HStack {
                    NumberField(length: Binding(get: { point[i] }, set: { point[i] = $0 }), in: edit.doc.unit,
                                range: -1000000...1000000, width: 130, label: ["X","Y","Z"][i])
                    Button("Min") { point[i] = low[i] }
                    Button("Center") { point[i] = (low[i]+high[i])/2 }
                    Button("Max") { point[i] = high[i] }
                }.frame(height: 44)
            }
            HStack {
                Button("Geometry") { point = display(edit.targetCenter(edit.objectTargets(edit.pickedObjects))) }
                Button("Bounds") { point = (low+high)/2 }
                Button("World") { point = .zero }
            }
            Button("Set origin") {
                edit.setOrigin(SIMD3(point.x,point.z,-point.y))
                done()
            }.buttonStyle(.main)
        }.buttonStyle(.panel).controlSize(.small).padding().onAppear {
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
