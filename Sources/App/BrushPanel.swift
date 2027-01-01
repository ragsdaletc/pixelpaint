import SwiftUI

/// The brush menu: presets, the channels a stroke writes, the tip, stroke settings and pressure curve.
/// Two columns where there's room, as in the View window.
struct BrushPanel: View {
    @Bindable var doc: PaintDocument

    var body: some View {
        let _ = doc.changes
        GeometryReader { geo in
            ScrollView {
                BrushMenu(doc: doc, wide: geo.size.width >= BrushMenu.wideWidth)
            }
            .reportsPanelHeight()
        }
    }
}

struct BrushMenu: View {
    /// The narrowest panel that shows two columns.
    static let wideWidth: CGFloat = 430
    @Bindable var doc: PaintDocument
    let wide: Bool
    @State private var showStroke = false
    @State private var showCurve = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        let _ = doc.changes
        VStack(alignment: .leading, spacing: 12) {
            presets
            Divider()
            if wide {
                HStack(alignment: .top, spacing: 14) {
                    channels.frame(maxWidth: .infinity)
                    Divider()
                    stroke.frame(maxWidth: .infinity)
                }
                // The line between the columns is as tall as they are.
                .fixedSize(horizontal: false, vertical: true)
            } else {
                channels
                Divider()
                stroke
            }
        }
        .font(.item)
        .padding(wide ? 14 : 10)
        .alert("Save preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { doc.savePreset(named: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Presets

    @ViewBuilder private var presets: some View {
        let save = Button {
            newName = ""
            naming = true
        } label: {
            Label("Save current brush as preset", icon: "plus")
                .lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 32)
        }.buttonStyle(.panel)
        if wide {
            HStack(spacing: 10) {
                BrushPresetMenu(doc: doc).frame(maxWidth: .infinity)
                save.fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                BrushPresetMenu(doc: doc)
                save
            }
        }
    }

    // MARK: Channels

    private var channels: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrushMenuTitle("Channels this brush paints")
            ForEach(Channel.allCases) { channelRow($0) }
        }
    }

    private func channelRow(_ ch: Channel) -> some View {
        let on = doc.brush.channels.contains(ch)
        return HStack(spacing: 6) {
            Button { doc.setBrushChannel(ch, !on) } label: {
                HStack(spacing: 6) {
                    Icon(on ? "choiceon" : "choiceoff")
                        .foregroundStyle(on ? Theme.accent : Theme.dim)
                    Text(ch.label).foregroundStyle(on ? Theme.ink : Theme.dim)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ch.label)
            .accessibilityAddTraits(on ? .isSelected : [])
            if ch == .baseColor {
                ColorWell("", doc.brushColorBinding.rgba)
            } else if ch == .emissive {
                ColorWell("", emissive.rgba)
            } else if ch == .normal {
                Text(doc.stencil != nil && doc.stencilUse == .normals ? "Stencil" : "Flat")
                    .font(.note).foregroundStyle(Theme.dim).frame(width: 92)
            } else {
                NumberField(value: scalar(ch), range: 0...1, clamp: true, width: 92)
                    .disabled(!on).opacity(on ? 1 : 0.4)
                    .accessibilityLabel(ch.label)
            }
        }
    }

    private var emissive: Binding<Color> {
        Binding(
            get: {
                let e = doc.brush.emissive
                return Color(red: Double(e.x) / 255, green: Double(e.y) / 255, blue: Double(e.z) / 255)
            },
            set: { doc.brush.emissive = PaintDocument.rgba8(from: $0) })
    }

    private func scalar(_ ch: Channel) -> Binding<Float> {
        switch ch {
        case .metallic: return $doc.brush.metallic
        case .opacity: return $doc.brush.opacity
        case .height: return $doc.brush.height
        case .ao: return $doc.brush.ao
        default: return $doc.brush.roughness
        }
    }

    // MARK: Stroke

    private var stroke: some View {
        VStack(alignment: .leading, spacing: 8) {
            if doc.tool == .shade {
                Segments("Shade direction", selection: $doc.shadeDirection,
                         [(ShadeDirection.lighten, "Lighten"), (ShadeDirection.darken, "Darken")])
            }
            BrushSample(setup: doc.brushSetup, smooth: doc.activeMaterialObject.smooth)
                .aspectRatio(8.0 / 3.0, contentMode: .fit)
                .clipShape(Stepped(.small))
            if doc.activeMaterialObject.smooth, doc.dynamics.tip == nil {
                Bar("Hardness", $doc.dynamics.edge, 0...100, unit: "%")
            }
            Bar("Flow", $doc.dynamics.rate, 1...100, unit: "%")
            section("Brush & eraser", $showStroke) { BrushStrokeControls(doc: doc) }
            Divider()
            section("Pressure curve (\(doc.pressureMode.label))", $showCurve) {
                PressureCurveEditor(curve: $doc.pressureCurve).controlSize(.small)
            }
        }
    }

    private func section<Content: View>(_ title: String, _ open: Binding<Bool>,
                                        @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: open) {
            content().padding(.top, 4)
        } label: {
            Text(title).font(.section).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        }
    }
}

struct BrushMenuTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.section).foregroundStyle(Theme.dim)
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

// MARK: - Presets

extension PaintDocument {
    /// The brush's tip, size and stroke settings as a preset would save them.
    var brushSetup: BrushSetup {
        BrushSetup(dynamics: dynamics, size: paintSize, round: brushShape == .round,
                   pressure: pressureMode.rawValue, curve: pressureCurve)
    }

    /// Every preset: saved favorites, other saved brushes, then the built-in ones.
    var orderedPresets: [BrushMaterial] {
        let builtIn = BrushMaterial.builtIn
        let starred = Set(builtIn.filter { LibraryFavorites.contains(.brush($0)) }.map(\.id))
        return savedPresets.filter { $0.favorite == true } + savedPresets.filter { $0.favorite != true }
            + builtIn.filter { starred.contains($0.id) } + builtIn.filter { !starred.contains($0.id) }
    }

    /// The preset the brush matches now, if any.
    var currentPreset: BrushMaterial? {
        orderedPresets.first { p in
            var plain = p
            plain.setup = nil
            plain.favorite = nil
            plain.id = brush.id
            plain.name = brush.name
            return plain == brush && (p.setup == nil || p.setup == brushSetup)
        }
    }
}

/// One dropdown for saved and built-in brushes.
struct BrushPresetMenu: View {
    /// Saved brushes it takes for the filter box to appear.
    static let filterAfter = 10
    @Bindable var doc: PaintDocument
    @State private var open = false

    var body: some View {
        let _ = doc.changes
        Button { open = true } label: {
            HStack(spacing: 8) {
                Text("Preset").foregroundStyle(Theme.dim)
                if let p = doc.currentPreset {
                    BrushSwatch(preset: p)
                    Text(p.name).foregroundStyle(.primary).lineLimit(1)
                } else {
                    Text("Choose…").foregroundStyle(.primary)
                }
                Spacer(minLength: 0)
                Icon("down", size: 16).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 44)
            .wellStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open) {
            BrushPresetList(doc: doc) { open = false }
                .popoverStyle()
        }
    }
}

struct BrushSwatch: View {
    let preset: BrushMaterial
    var body: some View {
        let ch = preset.channels.contains(.baseColor) ? Channel.baseColor : preset.channels.first ?? .baseColor
        let c = preset.sourceColor(ch)
        Stepped(.small)
            .fill(Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255))
            .frame(width: 20, height: 20)
            .overlay(Stepped(.small).stroke(Theme.line))
    }
}

struct BrushPresetList: View {
    @Bindable var doc: PaintDocument
    let done: () -> Void
    @State private var filter = ""
    /// The saved brush whose trash was tapped; the next tap deletes it.
    @State private var deleting: UUID?

    private var filters: Bool { doc.savedPresets.count > BrushPresetMenu.filterAfter }

    var body: some View {
        let _ = doc.changes
        let shown = doc.orderedPresets.filter {
            !filters || filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
        }
        let mine = Set(doc.savedPresets.map(\.id))
        VStack(spacing: 8) {
            if filters {
                TextField("Filter brushes", text: $filter).textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
            }
            FittedScroll {
                VStack(alignment: .leading, spacing: 0) {
                    if shown.isEmpty { Text("No matching brushes").foregroundStyle(Theme.dim).frame(height: 44) }
                    if shown.contains(where: { mine.contains($0.id) }) { BrushMenuTitle("Saved") }
                    ForEach(shown.filter { mine.contains($0.id) }) { row($0, saved: true) }
                    if shown.contains(where: { !mine.contains($0.id) }) { BrushMenuTitle("Built in").padding(.top, 6) }
                    ForEach(shown.filter { !mine.contains($0.id) }) { row($0, saved: false) }
                }
            }
            Button("Open the Library", icon: "library") {
                done()
                doc.openLibrary(.brushes)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .font(.item).padding(14).frame(width: 360)
    }

    private func row(_ p: BrushMaterial, saved: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                doc.applyPreset(p)
                done()
            } label: {
                HStack(spacing: 8) {
                    if let setup = p.setup { BrushSample(setup: setup).frame(width: 58, height: 28) }
                    BrushSwatch(preset: p)
                    VStack(alignment: .leading) {
                        Text(p.name).foregroundStyle(.primary).lineLimit(1)
                        Text(detail(p)).font(.note).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if saved {
                Button { doc.toggleBrushFavorite(p.id) } label: {
                    Icon(p.favorite == true ? "starfull" : "star")
                        .foregroundStyle(Theme.warning).frame(width: 40, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(p.favorite == true ? "Unfavorite" : "Favorite")
                if deleting == p.id {
                    Button("Delete", role: .destructive) {
                        deleting = nil
                        doc.deletePreset(p.id)
                    }.buttonStyle(.main)
                } else {
                    Button { deleting = p.id } label: {
                        Icon("trash").foregroundStyle(Theme.dim)
                            .frame(width: 40, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Delete")
                }
            }
        }
    }

    private func detail(_ p: BrushMaterial) -> String {
        let paints = p.channels.count == 1 ? (p.channels.first?.label ?? "") : "\(p.channels.count) channels"
        guard let setup = p.setup else { return paints }
        let tip = setup.dynamics.tip != nil ? "Image tip" : (setup.round ? "Round" : "Square")
        return "\(setup.size) px · \(tip) · \(paints)"
    }
}
