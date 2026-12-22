import SwiftUI

/// The brush as a small material: which channels a stroke writes, each one's value,
/// and built-in or saved presets.
struct BrushPanel: View {
    @ObservedObject var doc: PaintDocument
    @State private var filter = ""
    @State private var favoritesOnly = false
    private var matches: [BrushMaterial] {
        doc.savedPresets.filter { p in
            (!favoritesOnly || p.favorite == true) && (filter.isEmpty || p.name.localizedCaseInsensitiveContains(filter))
        }
    }
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        List {
            BrushStrokeControls(doc: doc)
            Section {
                PressureCurveEditor(curve: $doc.pressureCurve)
            } header: {
                Text("Pressure curve (\(doc.pressureMode.label))")
            }
            if doc.tool == .shade {
                Section {
                    Picker("Shade direction", selection: $doc.shadeDirection) {
                        Text("Lighten").tag(ShadeDirection.lighten)
                        Text("Darken").tag(ShadeDirection.darken)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Shading")
                } footer: {
                    Text("Each stroke moves pixels one step along the active palette, from first (dark) to last (light).")
                }
            }
            Section("Channels this brush paints") {
                ForEach(Channel.allCases) { ch in
                    channelRow(ch)
                }
            }

            Section {
                ForEach(BrushMaterial.builtIn) { p in
                    presetRow(p)
                }
            } header: {
                Text("Presets")
            }

            Section {
                if !doc.savedPresets.isEmpty {
                    HStack {
                        TextField("Filter saved brushes", text: $filter)
                        Button { favoritesOnly.toggle() } label: {
                            Image(systemName: favoritesOnly ? "star.fill" : "star")
                        }.buttonStyle(.borderless).accessibilityLabel("Favorites only")
                    }
                    if matches.isEmpty { Text("No matching brushes").foregroundStyle(.secondary) }
                }
                ForEach(matches) { p in
                    presetRow(p)
                        .swipeActions(edge: .leading) {
                            Button { doc.toggleBrushFavorite(p.id) } label: {
                                Label(p.favorite == true ? "Unfavorite" : "Favorite", systemImage: "star")
                            }.tint(.orange)
                        }
                        .swipeActions {
                            Button(role: .destructive) { doc.deletePreset(p.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                Button {
                    newName = ""
                    naming = true
                } label: {
                    Label("Save current brush as preset", systemImage: "plus")
                }
            } header: {
                Text("My presets")
            } footer: {
                Text("Swipe right to favorite a brush. Saved brushes include the tip, size, pressure curve, stroke settings and material channels.")
            }
        }
        .listStyle(.insetGrouped)
        .reportsPanelHeight()
        .alert("Save preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { doc.savePreset(named: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func channelRow(_ ch: Channel) -> some View {
        let on = Binding(get: { doc.brush.channels.contains(ch) },
                         set: { doc.setBrushChannel(ch, $0) })
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(isOn: on) { Text(ch.label) }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .tint(on.wrappedValue ? .accentColor : .gray)
                Spacer()
                if ch == .baseColor {
                    ColorPicker("", selection: doc.brushColorBinding, supportsOpacity: false)
                        .labelsHidden()
                } else if ch == .emissive {
                    ColorPicker("", selection: emissiveBinding, supportsOpacity: false)
                        .labelsHidden()
                } else {
                    Text(String(format: "%.2f", scalar(ch).wrappedValue))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if !ch.isColor {
                Slider(value: scalar(ch), in: 0...1)
                    .disabled(!on.wrappedValue)
            }
        }
    }

    private func presetRow(_ p: BrushMaterial) -> some View {
        Button {
            doc.applyPreset(p)
        } label: {
            HStack {
                if let setup = p.setup {
                    BrushSample(setup: setup).frame(width: 58, height: 28)
                }
                if p.favorite == true { Image(systemName: "star.fill").foregroundStyle(.orange) }
                RoundedRectangle(cornerRadius: 3)
                    .fill(swatch(p))
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)))
                VStack(alignment: .leading) {
                    Text(p.name).foregroundStyle(.primary)
                    if let setup = p.setup {
                        Text("\(setup.size) px · \(setup.dynamics.tip == nil ? (setup.round ? "Round" : "Square") : "Image tip")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(p.channels.count == 1 ? (p.channels.first?.label ?? "") : "\(p.channels.count) channels")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func swatch(_ p: BrushMaterial) -> Color {
        if p.channels.contains(.baseColor) {
            return Color(red: Double(p.color.x) / 255, green: Double(p.color.y) / 255, blue: Double(p.color.z) / 255)
        }
        let ch = p.channels.first ?? .baseColor
        let c = p.sourceColor(ch)
        return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
    }

    private var emissiveBinding: Binding<Color> {
        Binding(
            get: {
                let e = doc.brush.emissive
                return Color(red: Double(e.x) / 255, green: Double(e.y) / 255, blue: Double(e.z) / 255)
            },
            set: { doc.brush.emissive = PaintDocument.rgba8(from: $0) })
    }

    private func scalar(_ ch: Channel) -> Binding<Double> {
        Binding(
            get: {
                let b = doc.brush
                switch ch {
                case .roughness: return Double(b.roughness)
                case .metallic: return Double(b.metallic)
                case .opacity: return Double(b.opacity)
                case .height: return Double(b.height)
                case .ao: return Double(b.ao)
                default: return 0
                }
            },
            set: { v in
                let f = Float(v)
                switch ch {
                case .roughness: doc.brush.roughness = f
                case .metallic: doc.brush.metallic = f
                case .opacity: doc.brush.opacity = f
                case .height: doc.brush.height = f
                case .ao: doc.brush.ao = f
                default: break
                }
            })
    }
}
