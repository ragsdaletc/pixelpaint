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
        let key = ExposedDragKey(layer: m.id, path: path, node: node, param: param)
        guard let shader = changed(m.shader, key, value, live: live, record: { undo.pushShader(m, m.shader) }) else { return }
        m.shader = shader
        shaderChanged(m)
    }

    private func shaderChanged(_ m: PaintMaterial) {
        if editingShader == m.id { shaders.showNodes(m) }
        refreshUndoState()
        noteChange()
        requestRedraw()
    }

    // MARK: The post process

    /// Replaces the post process, as one undo step.
    func setPost(_ shader: ShaderGraph?) {
        guard postProcess != shader else { return }
        endExposedParamDrag()
        undo.pushPost(postProcess)
        postProcess = shader
        postChanged()
    }

    /// A change made in the node workspace, which has its own undo.
    func setPostGraph(_ graph: NodeGraph) {
        guard postProcess?.graph != graph else { return }
        postProcess?.graph = graph
        postChanged()
    }

    /// A starred value changed in the View menu. Everything from one drag is one undo step.
    func setPostValue(path: [UUID] = [], node: UUID, param: String, _ value: NodeValue, live: Bool) {
        let key = ExposedDragKey(layer: PostShader.id, path: path, node: node, param: param)
        guard let shader = changed(postProcess, key, value, live: live, record: { undo.pushPost(postProcess) }) else { return }
        postProcess = shader
        postChanged()
    }

    private func postChanged() {
        if editingPost, let postProcess { shaders.showPostNodes(postProcess.graph) }
        refreshUndoState()
        noteChange()
        requestRedraw()
    }

    // MARK: Starred values

    /// The shader with another value, or nil when that changes nothing. `record` keeps the undo step a drag starts with.
    private func changed(_ old: ShaderGraph?, _ key: ExposedDragKey, _ value: NodeValue, live: Bool, record: () -> Void) -> ShaderGraph? {
        guard var shader = old else { return nil }
        shader.graph = shader.graph.updatingSubgraph(at: key.path) { $0 = GraphEditing.setParam($0, node: key.node, param: key.param, value) }
        guard shader != old else { return nil }
        if live, exposedDrag == key {
            exposedDragEnd?.cancel()
            exposedDragEnd = nil
        } else {
            endExposedParamDrag()
            record()
            exposedDrag = live ? key : nil
        }
        return shader
    }
}
