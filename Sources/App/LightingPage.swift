import SwiftUI
import simd

/// The View menu's Lighting page, for Model, UV and Paint. Narrow, so the model stays in sight while adjusting.
struct LightingPage: View {
    @ObservedObject var doc: PaintDocument
    @State private var light = SunGizmo.defaultDirection
    @State private var camera: CameraBasis?
    /// Kept while the light is straight overhead, where it has no direction.
    @State private var around: Float = 0

    private var shown: Bool { doc.display3D == .material && doc.viewMode == .lit }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !shown {
                Button("Show the lit material", icon: "ball") {
                    doc.display3D = .material
                    doc.viewMode = .lit
                }.buttonStyle(.panel)
                Text("Lighting only shows on the lit material.").font(.note).foregroundStyle(Theme.dim)
                Theme.line.frame(height: 1)
            }
            Text("Main light").font(.section)
            HStack(spacing: 14) {
                LightBall(doc: doc, light: light, camera: camera ?? doc.cameraBasis)
                VStack(spacing: 0) {
                    angle("Direction", around, 0...360) { doc.lightDirection = SunGizmo.direction(around: $0, height: height) }
                    angle("Height", height, -90...90) { doc.lightDirection = SunGizmo.direction(around: around, height: $0) }
                }
            }
            Bar("Strength", $doc.lighting.strength, 0...5, unit: "×")
            ColorWell("Color", color.rgba)
            Theme.line.frame(height: 1)
            Text("Environment").font(.section)
            Grid(horizontalSpacing: 6, verticalSpacing: 5) {
                GridRow { choice(.studio); choice(.outdoor) }
                GridRow { choice(.overcast); choice(.simple) }
            }
            Bar("Strength", $doc.lighting.environmentStrength, 0...3, unit: "×")
            Bar("Rotate", $doc.lighting.rotation, 0...360, integer: true, unit: "°")
                .disabled(doc.lighting.environment == .simple)
            Theme.line.frame(height: 1)
            Text("Color").font(.section)
            Bar("Exposure", $doc.lighting.exposure, -4...4)
            Theme.line.frame(height: 1)
            Button("Reset lighting", icon: "reset") {
                doc.lighting = ViewportLighting()
                doc.lightDirection = SunGizmo.defaultDirection
            }.frame(height: 44).disabled(doc.lighting == ViewportLighting() && light == SunGizmo.defaultDirection)
        }.font(.item)
            .onAppear(perform: follow)
            .onReceive(doc.sunChanged) { follow() }
    }

    private var height: Float { SunGizmo.angles(light).height }

    /// The light and the camera aren't published.
    private func follow() {
        light = doc.lightDirection
        camera = doc.cameraBasis
        if abs(height) < 89.9 {
            let now = SunGizmo.angles(light).direction
            if abs(now - around) > 0.01, abs(abs(now - around) - 360) > 0.01 { around = now }
        }
    }

    private func angle(_ label: String, _ value: Float, _ range: ClosedRange<Float>,
                       _ set: @escaping (Float) -> Void) -> some View {
        Bar(label, Binding(get: { value }, set: { v in
            if range.lowerBound == 0 { around = v }
            set(v)
        }), range, unit: "°")
    }

    private func choice(_ environment: ViewportLighting.Environment) -> some View {
        let selected = doc.lighting.environment == environment
        return Button { doc.lighting.environment = environment } label: {
            Text(environment.rawValue).foregroundStyle(selected ? Theme.onAccent : Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 44).wellStyle(on: selected)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The light is stored linear; the picker works in display colors.
    private var color: Binding<Color> {
        Binding(get: {
            let c = doc.lighting.color
            return Color(.sRGBLinear, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
        }, set: { picked in
            let c = picked.resolve(in: EnvironmentValues())
            doc.lighting.color = simd_clamp(SIMD3(c.linearRed, c.linearGreen, c.linearBlue), .zero, .one)
        })
    }
}
