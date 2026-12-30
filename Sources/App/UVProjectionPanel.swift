import SwiftUI
import simd

/// Settings for the projection being placed. Docked beside the 3D view so it never covers the handles.
struct UVProjectionPanel: View {
    @ObservedObject var edit: UVEditor
    let shape: UVProjectionShape
    /// Angles as typed. Reading them back from the rotation would flip past 90°.
    @State private var angles = SIMD3<Float>.zero

    private func row(_ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            NumberField(value: value, range: range, clamp: range != nil)
        }
    }

    private func length(_ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            NumberField(length: value, in: edit.doc.unit, range: range, clamp: range != nil)
        }
    }

    /// X, Y and Z as the handles label them.
    private func position(_ axis: Int) -> Binding<Float> {
        let way = TransformGizmo.axes[axis]
        return Binding(get: { simd_dot(shape.center, way) }, set: { v in
            guard v.isFinite, abs(v) <= 1_000_000 else { return }
            edit.projection?.center += way * (v - simd_dot(shape.center, way))
        })
    }

    private func angle(_ axis: Int) -> Binding<Float> {
        Binding(get: { angles[axis] }, set: { v in
            guard v.isFinite else { return }
            angles[axis] = v
            edit.projection?.rotation = ObjectDetails.rotation(degrees: angles)
        })
    }

    private func size(_ k: Int) -> Binding<Float> {
        Binding(get: { shape.size[k] }, set: { edit.projection?.size[k] = $0 })
    }

    private func readAngles() {
        let dot = abs(simd_dot(ObjectDetails.rotation(degrees: angles).vector, shape.rotation.vector))
        if dot < 0.999999 { angles = ObjectDetails.degrees(shape.rotation) }
    }

    private var hint: String {
        if edit.projectionLaidOut { return "Islands are spread over the sheet so nothing overlaps." }
        return "The shape is the sheet: whatever is inside it fills the texture, and anything outside repeats."
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Projection").font(.panelTitle)
                    Segments("Shape", selection: Binding(get: { shape.method }, set: { edit.placeProjection($0) }),
                             UVProjection.shapes.map { ($0, $0.rawValue) })
                    Text(edit.projectionFaces.isEmpty ? "Whole material" : "Selected faces")
                        .font(.note).foregroundStyle(Theme.dim)

                    Text(shape.method == .flat ? "Look from" : "Axis").font(.section)
                    HStack {
                        ForEach(0..<3, id: \.self) { axis in
                            Button(["X", "Y", "Z"][axis]) {
                                edit.fitProjection(shape.method, UVProjectionShape.rotation(shape.method, axis: axis))
                            }
                        }
                        Button("View") { edit.aimProjectionAtView() }
                        if shape.method == .flat {
                            Button("Flip") {
                                let half = simd_quatf(angle: .pi, axis: SIMD3<Float>(0, 1, 0))
                                edit.projection?.rotation = (shape.rotation * half).normalized
                            }
                        }
                    }.buttonStyle(.panel)
                    Button("Fit to faces") { edit.fitProjection(shape.method, shape.rotation) }.buttonStyle(.panel)

                    Toggle("Spread out islands", isOn: $edit.projectionLaidOut)
                    Text(hint).font(.note).foregroundStyle(Theme.dim)
                    Toggle("Mark seams automatically", isOn: $edit.projectionSeams)

                    Text("Position").font(.section)
                    ForEach(0..<3, id: \.self) { length(["X", "Y", "Z"][$0], position($0)) }
                    Text("Rotation").font(.section)
                    ForEach(0..<3, id: \.self) { row(["X °", "Y °", "Z °"][$0], angle($0), -360...360) }
                    Text("Size").font(.section)
                    length("Width", size(0), UVProjectionShape.sizes)
                    length("Height", size(1), UVProjectionShape.sizes)
                    if shape.method != .flat { length("Depth", size(2), UVProjectionShape.sizes) }
                }.padding()
            }
            Divider()
            if let problem = edit.projectionProblem {
                Text(problem).font(.note).foregroundStyle(Theme.warning).padding([.horizontal, .top])
            }
            HStack {
                Button("Cancel") { edit.cancelProjection() }.buttonStyle(.panel)
                Spacer()
                Button("Apply") { edit.applyProjection() }.buttonStyle(.main)
                    .disabled(edit.projectionProblem != nil)
            }.padding()
        }
        .frame(width: 300)
        .background(Theme.panel)
        .onAppear { readAngles() }
        .onChange(of: shape.rotation) { _, _ in readAngles() }
    }
}
