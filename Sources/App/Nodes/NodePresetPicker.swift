import Foundation
import SwiftUI

struct NodePresetPicker: View {
    let onPick: (NodePreset) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var presets: [NodePreset] = []

    var body: some View {
        NavigationStack {
            List {
                Section("Starters") {
                    ForEach(presets.filter { $0.builtIn }) { p in
                        row(p.name, systemImage: "sparkles", subtitle: nil) { pick(p) }
                    }
                }
                Section("My presets") {
                    let mine = presets.filter { !$0.builtIn }
                    if mine.isEmpty {
                        Text("Save a graph preset from the workspace.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(mine) { p in
                        row(p.name, systemImage: "point.3.connected.trianglepath.dotted", subtitle: nil) { pick(p) }
                            .contextMenu {
                                Button("Delete", systemImage: "trash", role: .destructive) { delete(p) }
                            }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Graph presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear {
            presets = NodePresetStore.load()
        }
    }

    private func row(_ title: String, systemImage: String, subtitle: String?,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .frame(width: 28)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func pick(_ p: NodePreset) {
        onPick(p)
        dismiss()
    }

    private func delete(_ p: NodePreset) {
        guard !p.builtIn else { return }
        NodePresetStore.delete(p.id)
        presets.removeAll { $0.id == p.id }
    }
}
