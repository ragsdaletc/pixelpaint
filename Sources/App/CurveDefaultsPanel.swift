import SwiftUI

struct CurveDefaultsPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = CurveDefaults.load()

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section("Preset paths") {
                    HStack {
                        Text("Size (m)")
                        Spacer()
                        NumberField(value: $settings.size, range: 0.01...10000, clamp: true, integer: false)
                            .frame(width: 140)
                    }
                    Segments("Plane", selection: $settings.plane, [(0, "XZ"), (1, "XY"), (2, "YZ")])
                }
                Section("New curves and freehand paths") {
                    HStack {
                        Text("Bevel radius (m)")
                        Spacer()
                        NumberField(value: $settings.radius, range: 0.001...2, clamp: true, integer: false)
                            .frame(width: 140)
                    }
                    Bar("Sides", $settings.sides, 3...96)
                    Bar("Smoothing steps", $settings.steps, 1...16)
                    Toggle("Cap open ends", isOn: $settings.caps)
                }
                Button("Restore defaults") { settings = CurveDefaults() }
                }.listRowBackground(Theme.well)
            }
            .sheetStyle()
            .navigationTitle("Curve defaults")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { settings.save(); dismiss() } }
            }
        }
    }
}
