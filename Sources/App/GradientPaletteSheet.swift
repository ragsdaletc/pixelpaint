import SwiftUI
import UIKit

/// Builds an n-step ramp between two colors and saves it as a palette.
struct GradientPaletteSheet: View {
    @Bindable var doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var start = Color.black
    @State private var end = Color.white
    @State private var steps = 6
    @State private var blend: RampBlend = .straight
    @State private var hueShift: Double = 0.5
    @State private var name = "Ramp"
    @State private var seeded = false

    private var ramp: [RGB8] {
        ColorRamp.generate(from: Self.rgb8(start), to: Self.rgb8(end), steps: steps,
                           blend: blend, hueShift: Float(hueShift))
    }

    var body: some View {
        let _ = doc.changes
        NavigationStack {
            Form {
                Group {
                Section {
                    ColorWell("Start color", $start.rgba)
                    ColorWell("End color", $end.rgba)
                    Bar("Steps", $steps, ColorRamp.minSteps...ColorRamp.maxSteps)
                    Segments("Blend", selection: $blend, RampBlend.allCases.map { ($0, $0.label) })
                    if blend == .hueShifted {
                        Bar(percent: "Hue shift", $hueShift)
                    }
                }
                Section("Preview") {
                    HStack(spacing: 0) {
                        ForEach(Array(ramp.enumerated()), id: \.offset) { _, c in
                            Rectangle().fill(ColorPanel.color(c))
                        }
                    }
                    .frame(height: 36)
                }
                Section {
                    TextField("Name", text: $name)
                }
                }.listRowBackground(Theme.well)
            }
            .sheetStyle()
            .navigationTitle("Gradient palette")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        doc.addRampPalette(name: name, colors: ramp)
                        dismiss()
                    }
                }
            }
            .onAppear {
                // Seed once: coming back from the color picker re-fires onAppear.
                guard !seeded else { return }
                seeded = true
                let previous = doc.recentColors.count > 1 ? doc.recentColors[1] : RGB8(0, 0, 0)
                start = ColorPanel.color(previous)
                end = ColorPanel.color(RGB8(doc.brush.color))
            }
        }
    }

    private static func rgb8(_ color: Color) -> RGB8 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> UInt8 { UInt8(min(255, max(0, (v * 255).rounded()))) }
        return RGB8(byte(r), byte(g), byte(b))
    }
}
