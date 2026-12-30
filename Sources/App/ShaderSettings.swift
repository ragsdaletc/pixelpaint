import SwiftUI
import UIKit

/// The Shader part of the Material tab: the switch, the graph, and the values starred in it.
struct ShaderSettings: View {
    @Bindable var doc: PaintDocument
    let material: PaintMaterial

    var body: some View {
        let _ = doc.changes
        let shader = material.shader
        VStack(alignment: .leading, spacing: 8) {
            Theme.line.frame(height: 1).padding(.vertical, 4)
            Toggle(isOn: Binding(get: { shader?.on == true }, set: turn)) { Text("Shader").font(.section) }.frame(height: 44)
            Button("Edit shader", icon: "graph") { doc.openShaderWorkspace(material) }.buttonStyle(.main)
            if let shader, shader.on {
                if let problem = doc.shaders.problems[material.id]?.first {
                    Label(problem.message, icon: "warning").font(.note).foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !doc.shaders.shown {
                    Text("Material shaders are off in the View menu.").font(.note).foregroundStyle(Theme.dim)
                }
                values(shader)
            }
            HStack(spacing: 8) {
                Button("Library") { doc.library = LibraryRequest(tab: .shaders) }.buttonStyle(.panel)
                Button("Reset") {
                    doc.setShader(nil, for: material)
                    doc.flash("\(material.name) shows its layers as they are. Undo brings the shader back.")
                }
                .buttonStyle(.panel).disabled(shader == nil)
            }
        }
        // A drag with no end event (color wells) must not outlive the settings.
        .onDisappear { doc.endExposedParamDrag() }
    }

    private func turn(_ on: Bool) {
        var shader = material.shader ?? .starter()
        shader.on = on
        // Without a graph of its own there's nothing to keep.
        doc.setShader(!on && shader.isPlain ? nil : shader, for: material)
    }

    private func values(_ shader: ShaderGraph) -> some View {
        let doc = doc, m = material
        return ExposedParamsView(graph: shader.graph, layerRows: [], readable: [], palettes: doc.allPalettes,
                                 activePaletteID: doc.activePaletteID, inShader: true) { e in
            ParamActions(set: { value, record in doc.setShaderValue(m, path: e.path, node: e.node, param: e.param, value, live: !record) },
                         commit: { doc.endExposedParamDrag() },
                         commitSoon: { doc.endExposedParamDragSoon() })
        }
    }
}

/// The View menu's third page.
struct ShadersPage: View {
    let doc: PaintDocument
    @Bindable var shaders: MaterialShaders
    /// The menu makes room for what a button opens.
    let close: () -> Void

    var body: some View {
        let post = doc.postProcess
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $shaders.shown) { Text("Material shaders").font(.section) }.frame(height: 44)
            Text("Off shows your layers with plain lighting.").font(.note).foregroundStyle(Theme.dim)
            Toggle("Play time", isOn: $shaders.playsTime).frame(height: 44).disabled(!shaders.shown && post?.on != true)
            Theme.line.frame(height: 1).padding(.vertical, 4)
            Toggle(isOn: Binding(get: { post?.on == true }, set: turn)) { Text("Post process").font(.section) }.frame(height: 44)
            Text("Changes the finished picture of the 3D view. Your paint stays as it is.").font(.note).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button("Edit post process", icon: "graph") {
                close()
                doc.openPostWorkspace()
            }
            .buttonStyle(.main)
            if let post, post.on {
                if let problem = shaders.post.problems.first {
                    Label(problem.message, icon: "warning").font(.note).foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if doc.display3D != .material || doc.viewMode != .lit {
                    Text("It shows when 3D display is set to Material.").font(.note).foregroundStyle(Theme.dim)
                }
                values(post)
            }
            HStack(spacing: 8) {
                Button("Library") {
                    close()
                    doc.openLibrary(.shaders)
                }
                .buttonStyle(.panel)
                Button("Reset") {
                    doc.setPost(nil)
                    doc.flash("The view shows without a post process. Undo brings it back.")
                }
                .buttonStyle(.panel).disabled(post == nil)
            }
        }
        // A drag with no end event (color wells) must not outlive the menu.
        .onDisappear { doc.endExposedParamDrag() }
    }

    private func turn(_ on: Bool) {
        var shader = doc.postProcess ?? .starter(for: .post)
        shader.on = on
        // Without a graph of its own there's nothing to keep.
        doc.setPost(!on && shader.isPlain ? nil : shader)
    }

    private func values(_ shader: ShaderGraph) -> some View {
        let doc = doc
        return ExposedParamsView(graph: shader.graph, layerRows: [], readable: [], palettes: doc.allPalettes,
                                 activePaletteID: doc.activePaletteID, inShader: true) { e in
            ParamActions(set: { value, record in doc.setPostValue(path: e.path, node: e.node, param: e.param, value, live: !record) },
                         commit: { doc.endExposedParamDrag() },
                         commitSoon: { doc.endExposedParamDragSoon() })
        }
        .padding(.vertical, 6)
    }
}

/// Files to hand to another app.
struct SharedFile: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
