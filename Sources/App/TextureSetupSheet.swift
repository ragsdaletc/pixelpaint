import SwiftUI

/// Texture size, texel density and automatic UVs for the active material.
struct TextureSetupSheet: View {
    @Bindable var doc: PaintDocument
    @Environment(\.dismiss) private var dismiss
    @State private var width = 256
    @State private var height = 256
    @AppStorage("targetDensity") private var targetDensity = 32
    @State private var confirmUV = false

    var body: some View {
        let _ = doc.changes
        let m = doc.activeMaterialObject
        NavigationStack {
            Form {
                Group {
                Section {
                    TextureStyle(doc: doc)
                } header: {
                    Text("Texture style")
                } footer: {
                    Text(TextureStyle.note)
                }

                Section {
                    TextureDepth(doc: doc)
                } header: {
                    Text(TextureDepth.title)
                } footer: {
                    Text(TextureDepth.note)
                }

                Section {
                    HStack {
                        Picker("Width", selection: $width) {
                            ForEach(ToolbarView.textureSizes, id: \.self) { Text("\($0)").tag($0) }
                        }
                        Text("×")
                        Picker("Height", selection: $height) {
                            ForEach(ToolbarView.textureSizes, id: \.self) { Text("\($0)").tag($0) }
                        }
                    }
                    Button("Apply") { doc.resizeActive(width: width, height: height) }
                        .disabled(width == m.width && height == m.height)
                } header: {
                    Text("Texture size: \(m.width) × \(m.height)")
                } footer: {
                    Text(m.smooth ? "Resizing blends your pixels and clears undo history."
                                  : "Resizing keeps your pixels hard (nearest neighbor) and clears undo history.")
                }

                Section {
                    let density = doc.texelDensity
                    Text(density > 0 ? String(format: "%.1f px per unit (1 unit = 1 m in most engines)", density)
                                     : "Needs UVs to measure.")
                        .foregroundStyle(Theme.dim)
                    Bar("Target", $targetDensity, 4...512, step: 4, unit: " px/m")
                    if let s = doc.suggestedSize(forDensity: Float(targetDensity)) {
                        Button("Resize to \(s.0) × \(s.1) for about \(targetDensity) px/m") {
                            doc.resizeActive(width: s.0, height: s.1)
                            width = s.0
                            height = s.1
                        }
                        .disabled(s.0 == m.width && s.1 == m.height)
                    }
                } header: {
                    Text("Texel density")
                } footer: {
                    Text("Keep the same density across models so their pixels match in size.")
                }

                Section {
                    Button("Make UVs automatically (box projection)", icon: "project") {
                        if doc.mesh.hasUVs { confirmUV = true } else { doc.generateBoxUVs() }
                    }
                    .confirmationDialog("Replace this model's UVs?", isPresented: $confirmUV, titleVisibility: .visible) {
                        Button("Replace UVs", role: .destructive) { doc.generateBoxUVs() }
                    } message: {
                        Text("Paint you've done will land in different places. Undo history is cleared.")
                    }
                } header: {
                    Text("UVs")
                }
                }.listRowBackground(Theme.well)
            }
            .sheetStyle()
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Texture setup: \(m.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear {
            width = m.width
            height = m.height
        }
    }
}
