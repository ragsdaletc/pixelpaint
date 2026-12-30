import Foundation

extension PaintDocument {
    // MARK: A material's shader

    /// Replaces a material's shader, as one undo step.
    func setShader(_ shader: ShaderGraph?, for m: PaintMaterial) {
        guard m.shader != shader else { return }
        endExposedParamDrag()
        undo.pushShader(m, m.shader)
        m.shader = shader
        shaderChanged(m)
    }

    /// A change made in the node workspace, which has its own undo.
    func setShaderGraph(_ graph: NodeGraph, for m: PaintMaterial) {
        guard m.shader?.graph != graph else { return }
        m.shader?.graph = graph
        shaderChanged(m)
    }

    /// A starred value changed in the Material tab. Everything from one drag is one undo step.
    func setShaderValue(_ m: PaintMaterial, path: [UUID] = [], node: UUID, param: String, _ value: NodeValue, live: Bool) {
        guard var shader = m.shader else { return }
        shader.graph = shader.graph.updatingSubgraph(at: path) { $0 = GraphEditing.setParam($0, node: node, param: param, value) }
        guard shader != m.shader else { return }
        let key = ExposedDragKey(layer: m.id, path: path, node: node, param: param)
        if live, exposedDrag == key {
            exposedDragEnd?.cancel()
            exposedDragEnd = nil
        } else {
            endExposedParamDrag()
            undo.pushShader(m, m.shader)
            exposedDrag = live ? key : nil
        }
        m.shader = shader
        shaderChanged(m)
    }

    private func shaderChanged(_ m: PaintMaterial) {
        if editingShader == m.id { shaders.showNodes(m) }
        refreshUndoState()
        noteChange()
        requestRedraw()
    }
}
