import SwiftUI

/// What a moved selection lands on, and how much of its surroundings goes along.
struct MoveOptions: View {
    @ObservedObject var edit: ModelEdit
    let op: MeshAction

    var body: some View {
        if op == .move {
            VStack(alignment: .leading, spacing: 4) {
                Text("Snap to")
                Segments("Snap to", selection: Binding(get: { edit.doc.snapTarget }, set: { edit.doc.snapTarget = $0 }),
                         SnapTarget.allCases.map { ($0, $0.rawValue) })
            }
        }
        if edit.mode != .object {
            Toggle("Soft selection", isOn: Binding(get: { edit.softSelection.on }, set: { edit.softSelection.on = $0 }))
            if edit.softSelection.on {
                Bar("Radius", Binding(get: { (edit.softSelection.radius ?? edit.span) * edit.units },
                                      set: { edit.softSelection.radius = max(0, $0 / edit.units) }),
                    0...(edit.span * edit.units), limits: 0...(edit.span * edit.units * 20))
                Segments("Falloff", selection: Binding(get: { edit.softSelection.shape }, set: { edit.softSelection.shape = $0 }),
                         SoftSelection.Shape.allCases.map { ($0, $0.rawValue) })
            }
        }
    }
}
