import SwiftUI

/// The settings of the "Baked maps" group.
struct BakeControls: View {
    @Bindable var doc: PaintDocument
    let layer: LayerNode
    @State private var opening = false

    private var settings: BakeSettings { doc.activeMaterialObject.layers.find(layer.id)?.bake?.settings ?? BakeSettings() }
    private var baked: Bool { layer.bake?.model != nil }
    private var fromItself: Bool { settings.source == .itself }

    private func value<T>(_ path: WritableKeyPath<BakeSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: path] }, set: { now in doc.setBake(layer.id) { $0[keyPath: path] = now } })
    }

    var body: some View {
        let _ = doc.changes
        let s = settings
        VStack(alignment: .leading, spacing: 10) {
            if doc.outdatedBakes.contains(layer.id) {
                Label("The model or its UVs changed since this was baked.", icon: "warning")
                    .font(.note).foregroundStyle(Theme.accent)
            }
            Text("Bake from").font(.section)
            source
            maps
            if !fromItself {
                Bar("Reach", value(\.reach), 0.1...20, limits: 0.01...100, unit: "%", onEnd: refreshPreview)
                preview
            }
            if s.made.contains(.ao) {
                Divider()
                Text("Ambient occlusion").font(.section)
                Bar("Distance", value(\.distance), 1...100, limits: 0.1...200, unit: "%")
                Segments("Quality", selection: value(\.rays), [(32, "Draft"), (128, "Good"), (512, "Best")])
                Segments("Steps", selection: value(\.steps), [(0, "Smooth"), (5, "5 steps")])
            }
            if s.made.contains(.curvature) {
                Divider()
                Text("Curvature").font(.section)
                Bar("Width", value(\.width), 0.1...10, limits: 0.01...50, unit: "%")
            }
            Divider()
            Text("Looks per pixel").font(.section)
            Segments("Looks per pixel", selection: value(\.detail), [(1, "1"), (2, "4"), (4, "16")])
            Toggle(fromItself ? "Each object on its own" : "Match objects by name", isOn: value(\.byName))
            Text(fromItself ? "Objects don't darken each other."
                            : "Door_low only sees Door_high, so neighbors leave no marks on it. Objects without a partner see the rest.")
                .font(.note).foregroundStyle(Theme.dim)
            action
            Text("Percentages are of the model's size. Curvature, and Height when there is a normal map, start hidden: "
                 + "other layers can read them with a Layer node.")
                .font(.note).foregroundStyle(Theme.dim)
        }
        .onDisappear { if doc.bakeView?.layer == layer.id { doc.bakeView = nil } }
        .fileImporter(isPresented: $opening, allowedContentTypes: ImportMode.model.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): if !urls.isEmpty { doc.openBakeFile(urls, layer: layer.id) }
            case .failure(let error): doc.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Where it comes from

    private var title: String {
        switch settings.source {
        case .itself: return "This model"
        case .object(let id): return doc.mesh.objects.first { $0.id == id }?.name ?? "Choose an object"
        case .file(let name): return name
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                Button("This model", icon: "cube") { choose(.itself) }
                Menu("An object in the scene", icon: "data") {
                    ForEach(doc.mesh.objects.filter { !$0.isPath }) { item in
                        Button(item.name) { choose(.object(item.id)) }
                    }
                }
                Button("A file\u{2026}", icon: "folder") { opening = true }
            } label: {
                HStack {
                    Text(title).lineLimit(1)
                    Spacer()
                    Icon("down", size: 16)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.panel)
            .accessibilityLabel("Bake from").accessibilityValue(title)
            if case .file(let name) = settings.source, doc.bakeFile?.name != name {
                Text("Choose the file again to bake from it. The project only keeps its name.")
                    .font(.note).foregroundStyle(Theme.dim)
            }
        }
    }

    private func choose(_ source: BakeSettings.Source) {
        doc.setBake(layer.id) { $0.source = source }
        doc.bakeView = nil
    }

    private var maps: some View {
        VStack(spacing: 0) {
            ForEach(BakedMap.allCases.filter { !fromItself || BakedMap.fromItself.contains($0) }) { map in
                let on = settings.maps.contains(map)
                Button {
                    doc.setBake(layer.id) { if on { $0.maps.remove(map) } else { $0.maps.insert(map) } }
                } label: {
                    HStack(spacing: 6) {
                        Icon(on ? "choiceon" : "choiceoff").foregroundStyle(on ? Theme.accent : Theme.dim)
                        Text(map.label)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    // MARK: Preview and bake

    private var previewing: Bool { doc.bakeView?.layer == layer.id }

    private func refreshPreview() {
        if previewing { doc.startBake(layer.id, preview: true) }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Preview on the model", isOn: Binding(get: { previewing }, set: { on in
                if on { doc.startBake(layer.id, preview: true) } else { doc.bakeView = nil }
            }))
            if let view = doc.bakeView, view.layer == layer.id {
                Text(view.missed > 0 ? "Red: nothing found there (\(PaintDocument.share(view.missed))). Try a longer reach."
                                     : "The dense model was found everywhere.")
                    .font(.note).foregroundStyle(Theme.dim)
            }
        }
    }

    @ViewBuilder private var action: some View {
        if let work = doc.baking, work.layer == layer.id, !work.preview {
            HStack(spacing: 10) {
                ProgressView(value: work.progress).tint(Theme.accent)
                Button("Stop") { doc.stopBaking() }.buttonStyle(.panel)
            }
            .frame(minHeight: 44)
        } else {
            Button(baked ? "Bake again" : "Bake") { doc.startBake(layer.id) }.buttonStyle(.main)
        }
    }
}
