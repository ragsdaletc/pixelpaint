import SwiftUI

struct CurveDefaultsPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = CurveDefaults.load()

    var body: some View {
        NavigationStack {
            Form {
                Section("Preset paths") {
                    HStack {
                        Text("Size (m)")
                        Spacer()
                        NumberField(value: $settings.size, range: 0.01...10000, clamp: true, integer: false)
                            .frame(width: 140)
                    }
                    Picker("Plane", selection: $settings.plane) {
                        Text("XZ").tag(0)
                        Text("XY").tag(1)
                        Text("YZ").tag(2)
                    }.pickerStyle(.segmented)
                }
                Section("New curves and freehand paths") {
                    HStack {
                        Text("Bevel radius (m)")
                        Spacer()
                        NumberField(value: $settings.radius, range: 0.001...2, clamp: true, integer: false)
                            .frame(width: 140)
                    }
                    Stepper("Sides  \(settings.sides)", value: $settings.sides, in: 3...96)
                    Stepper("Smoothing steps  \(settings.steps)", value: $settings.steps, in: 1...16)
                    Toggle("Cap open ends", isOn: $settings.caps)
                }
                Button("Restore defaults") { settings = CurveDefaults() }
            }
            .navigationTitle("Curve defaults")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { settings.save(); dismiss() } }
            }
        }
    }
}
