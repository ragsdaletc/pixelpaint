import Foundation
import simd

/// What gets copied from the exported file and pasted into an Unreal material: nodes, below lines that say what to do.
/// Unreal skips everything in front of the first node, so the whole file can be copied.
struct UnrealPaste {
    let nodes: UnrealNodes
    let text: String

    init(_ nodes: UnrealNodes, _ setup: ShaderExport.Setup, isPost: Bool) {
        var spread = nodes
        spread.prune()
        spread.spread()
        self.nodes = spread
        text = Self.head(spread, setup, isPost) + "\n" + spread.text(setup.name)
    }

    /// The code as finished Custom nodes, with everything they need connected to them. What the graph leaves as it is
    /// comes as textures to connect straight to the material.
    init(_ export: ShaderExport) {
        let setup = export.setup, code = export.code
        var nodes = UnrealNodes()
        var y: Float = 0
        for node in export.nodes {
            var known: [String: Int] = [:]
            var inputs: [(name: String, wire: UnrealNodes.Wire)] = []
            for (i, input) in node.inputs.enumerated() {
                let wire = nodes.source(input, &known, at: SIMD2(-420, y + Float(i) * 80))
                inputs.append((input.name, wire))
            }
            let title = setup.name.replacingOccurrences(of: "\n", with: " ") + (node.suffix.isEmpty ? "" : " " + node.suffix.lowercased())
            let custom = nodes.custom(title, node.code, inputs, node.outputs, at: SIMD2(0, y))
            for (k, output) in node.outputs.enumerated() { nodes.say(output.pin, from: UnrealNodes.Wire(node: custom, output: k)) }
            y += max(UnrealNodes.size(nodes.nodes[custom]).y, Float(node.inputs.count) * 120) + 60
        }
        var known: [String: Int] = [:]
        for pin in NodeCatalog.materialPins where code.pins[pin] == .layer {
            var wire = nodes.layer(pin, setup, &known, at: SIMD2(0, y))
            if pin == "Emissive", setup.emissiveStrength != 1 { wire = nodes.stronger(wire, setup.emissiveStrength, at: SIMD2(300, y)) }
            nodes.say(pin, from: wire)
            y += 60
        }
        self.init(nodes, setup, isPost: code.use == .post)
    }

    // MARK: The lines in front

    private static func head(_ nodes: UnrealNodes, _ setup: ShaderExport.Setup, _ isPost: Bool) -> String {
        var out = [setup.name.replacingOccurrences(of: "\n", with: " ") + (isPost ? ": a post process" : ": a material shader")
                   + " made in PixelPaint, as nodes for Unreal Engine", ""]
        var step = 0
        func add(_ text: String) {
            step += 1
            out.append("\(step). \(text)")
        }
        let textures = nodes.textures
        if !textures.isEmpty {
            add("Import these exported textures with the settings next to them. Set the Filter of each to Nearest.")
            out += ShaderExport.columns(textures.map { ($0.name, $0.file) })
        }
        add("Make a material." + (isPost ? " Set its Material Domain to Post Process and its Blendable Location to Scene Color After Tonemapping." : ""))
        add("Copy everything in this file and paste it into the material's graph.")
        if !textures.isEmpty { add("Pick the texture in every texture node. The node has the name from the list.") }
        add("Connect the nodes to the material. The note above a node says where it goes.")
        if isPost { add("Add the material to a camera or a Post Process Volume, under Post Process Materials.") }
        if nodes.nodes.contains(where: { $0.comment.contains(ShaderExport.unreal("Opacity")) }) {
            out += ["", "Opacity only does something when the material's Blend Mode is Masked or Translucent."]
        }
        if nodes.nodes.contains(where: { $0.type == "SceneTexture" && !$0.settings.contains("SceneTextureId=PPI_PostProcessInput0") }) {
            out += ["", ShaderExport.flicker]
        }
        return out.map { $0.isEmpty ? "//" : "// " + $0 }.joined(separator: "\n") + "\n"
    }
}

extension UnrealNodes {
    /// A color times a number.
    mutating func stronger(_ wire: Wire, _ strength: Float, at position: SIMD2<Float>) -> Wire {
        Wire(node: add(Node(type: "Multiply", inputs: [Input(name: "A", wire: wire), Input(name: "B")],
                            settings: ["ConstB=" + Self.number(strength)], position: position)))
    }
}
