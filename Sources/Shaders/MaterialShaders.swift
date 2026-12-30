import Foundation
import Metal
import Observation
import simd

/// The shaders of the open model's materials.
@Observable
final class MaterialShaders {
    /// What's wrong with each material's shader, by the material's id.
    private(set) var problems: [UUID: [ShaderCode.Problem]] = [:]
    /// The View menu's Material shaders.
    var shown = UserDefaults.standard.object(forKey: "shaders.shown") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(shown, forKey: "shaders.shown")
            doc?.requestRedraw()
        }
    }
    /// The View menu's Play time.
    var playsTime = UserDefaults.standard.object(forKey: "shaders.time") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(playsTime, forKey: "shaders.time")
            clock.plays = playsTime
            doc?.requestRedraw()
        }
    }
    @ObservationIgnored let clock = ShaderClock()
    /// The nodes of the shader that's open in the workspace.
    @ObservationIgnored let nodes = ShaderNodePictures()
    /// Goes up when a shader starts to look different.
    @ObservationIgnored private(set) var revision = 0

    @ObservationIgnored private weak var doc: PaintDocument?
    @ObservationIgnored private var states: [UUID: State] = [:]

    private final class State {
        var revision = -1
        var palette: [RGB8] = []
        var live = false
        var plain = true
        let shader: LiveShader
        init(_ shader: LiveShader) { self.shader = shader }
    }

    func attach(_ doc: PaintDocument) {
        self.doc = doc
        clock.plays = playsTime
        clock.advanced = { [weak doc] in doc?.redrawMoving() }
        nodes.finished = { [weak self, weak doc] in
            guard let self, let doc else { return }
            if let id = doc.editingShader { self.publish(id) }
            if self.nodes.usesTime { self.clock.keepGoing() }
            doc.nodeThumbnailsChanged()
        }
    }

    /// Another model was opened.
    func reset() {
        states = [:]
        if !problems.isEmpty { problems = [:] }
        nodes.close()
    }

    /// The workspace shows this material's shader, or changed it.
    func showNodes(_ m: PaintMaterial) {
        nodes.show(m, palette: palette.map(Self.color), time: clock.time)
        publish(m.id)
    }

    private var palette: [RGB8] { doc?.activePalette?.colors ?? [] }

    /// Brings a material's shader up to date, and gives the version to draw now. Nil shows the painted layers.
    func update(_ m: PaintMaterial, live: Bool) -> ReadyShader? {
        guard let shader = m.shader, shader.on || doc?.editingShader == m.id else {
            if states.removeValue(forKey: m.id) != nil { publish(m.id) }
            return nil
        }
        let id = m.id
        let state = states[id] ?? State(LiveShader { [weak self] in self?.compiled(id) })
        states[id] = state
        let palette = palette
        if state.revision != m.shaderRevision || state.palette != palette || state.live != live {
            state.revision = m.shaderRevision
            state.palette = palette
            state.live = live
            state.plain = shader.isPlain
            revision += 1
            if !state.plain {
                let code = ShaderCode(shader.graph, palette: palette.map(Self.color))
                state.shader.show(code, images: shader.graph.images, passes: ShaderBuild.passes(for: code), live: live)
            }
            publish(m.id)
        }
        return state.plain ? nil : state.shader.ready
    }

    /// The version that's being drawn.
    func ready(_ m: PaintMaterial) -> ReadyShader? {
        guard let shader = m.shader, shader.on || doc?.editingShader == m.id, let state = states[m.id], !state.plain else { return nil }
        return state.shader.ready
    }

    static func color(_ c: RGB8) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), 255) / 255 }

    private func compiled(_ id: UUID) {
        revision += 1
        publish(id)
        doc?.requestRedraw()
    }

    /// Views are only told when the list changed. The workspace's nodes include the ones that aren't connected.
    private func publish(_ id: UUID) {
        var list = states[id].map { $0.plain ? [] : $0.shader.problems } ?? []
        if doc?.editingShader == id {
            for p in nodes.problems where !list.contains(where: { $0.node == p.node && $0.line == p.line }) { list.append(p) }
        }
        if (problems[id] ?? []) != list { problems[id] = list.isEmpty ? nil : list }
    }

    /// The graphics chip gave up on a frame that these materials were in.
    func tookTooLong(_ ids: Set<UUID>) {
        guard let doc else { return }
        let drawn = doc.materials.filter { ids.contains($0.id) && ready($0) != nil }
        // Only typed code can go on forever.
        let typed = drawn.filter { ready($0)?.code.hasTypedCode == true }
        for m in typed.isEmpty ? drawn : typed {
            let message = "\u{201C}\(m.name)\u{201D} took too long to draw, so its shader is off until you change it."
            states[m.id]?.shader.stop(message)
            publish(m.id)
            doc.flash(message)
        }
        revision += 1
        doc.requestRedraw()
    }
}
