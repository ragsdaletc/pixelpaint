import Foundation
import Observation
import simd

/// The project's post process: the version that's drawn, and what's wrong with it.
@Observable
final class PostShader {
    /// Stands in for the id of a layer or material where the node workspace needs one. There's one post process.
    static let id = UUID.derived(from: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), salt: "post process")

    private(set) var problems: [ShaderCode.Problem] = []
    /// The graph asks which way things face.
    @ObservationIgnored private(set) var readsNormals = false

    @ObservationIgnored private weak var doc: PaintDocument?
    @ObservationIgnored private lazy var shader = LiveShader { [weak self] in self?.compiled() }
    @ObservationIgnored private var seen: (revision: Int, palette: [RGB8])?
    @ObservationIgnored private var plain = true

    func attach(_ doc: PaintDocument) { self.doc = doc }

    func reset() {
        seen = nil
        plain = true
        readsNormals = false
        if !problems.isEmpty { problems = [] }
    }

    /// Brings it up to date, and gives the version to draw now. Nil leaves the picture as it is.
    func update() -> ReadyShader? {
        guard let doc, let own = doc.postProcess, own.on || doc.editingPost else {
            if seen != nil { reset() }
            return nil
        }
        let palette = doc.activePalette?.colors ?? []
        if seen?.revision != doc.postRevision || seen?.palette != palette {
            seen = (doc.postRevision, palette)
            plain = own.isPlain
            readsNormals = false
            if !plain {
                let code = ShaderCode(own.graph, for: .post, palette: palette.map(MaterialShaders.color))
                readsNormals = code.readsNormals
                shader.show(code, images: own.graph.images, passes: [.post])
            }
            publish()
        }
        return plain ? nil : shader.ready
    }

    private func compiled() {
        publish()
        doc?.requestRedraw()
    }

    /// The workspace's nodes include the ones that aren't connected.
    func publish() {
        var list = plain ? [] : shader.problems
        if let doc, doc.editingPost {
            for p in doc.shaders.nodes.problems where !list.contains(where: { $0.node == p.node && $0.line == p.line }) { list.append(p) }
        }
        if problems != list { problems = list }
    }

    var hasTypedCode: Bool { !plain && shader.ready?.code.hasTypedCode == true }

    func stop() {
        guard !plain, shader.ready != nil else { return }
        let message = "The post process took too long to draw, so it\u{2019}s off until you change it."
        shader.stop(message)
        publish()
        doc?.flash(message)
    }
}
