import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// The nodes of the shader that's open in the workspace: the small pictures on them, and the one the preview shows.
/// Both come from the code that draws the model. What depends on the model's shape is shown on a ball.
final class ShaderNodePictures {
    /// Something here looks different now.
    var finished: () -> Void = {}

    private lazy var shader = LiveShader { [weak self] in self?.compiled() }
    private var expanded: EvaluationGraph?
    private var images: [UUID: CGImage] = [:]
    private weak var material: PaintMaterial?
    private var time: Float = 0
    private var drawing = false
    private var outdated = false
    private var drawn: CFTimeInterval = 0

    var problems: [ShaderCode.Problem] { material == nil ? [] : shader.problems }
    var usesTime: Bool { material != nil && shader.ready?.code.usesTime == true }
    /// A new version is on its way.
    var isWorking: Bool { shader.isWorking }

    func thumbnail(node: UUID) -> CGImage? { images[node] }

    /// The workspace opened on this material's shader, or its graph changed.
    func show(_ m: PaintMaterial, palette: [SIMD4<Float>], time: Float) {
        guard let graph = m.shader?.graph else { return }
        if material !== m { images = [:] }
        material = m
        self.time = time
        expanded = graph.expandedForEvaluation()
        let code = ShaderCode(graph, palette: palette, every: true)
        shader.show(code, images: graph.images, passes: [.node, .nodeFlat, .thumbnail], nodes: true)
        draw()
    }

    func close() {
        material = nil
        expanded = nil
        images = [:]
    }

    func stop() {
        shader.stop("A node took too long to draw.")
        finished()
    }

    /// Time went on. A few pictures a second are enough at this size.
    func advance(to time: Float) {
        guard usesTime, CACurrentMediaTime() - drawn > 0.2 else { return }
        self.time = time
        draw()
    }

    private func compiled() {
        draw()
        finished()
    }

    // MARK: The preview

    /// One output of one node, ready to be drawn with.
    struct Shown {
        let material: PaintMaterial
        let shader: ReadyShader
        /// For shader_node_fragment: which output, and how to show it.
        let pick: SIMD4<Int32>
        /// The same everywhere on the model that has the same UV.
        let isFlat: Bool
    }

    func shown(_ inspect: NodeInspect) -> Shown? {
        guard let material, material.id == inspect.layer, let ready = shader.ready, let expanded,
              let name = inspect.socket ?? expanded.graph.node(inspect.node)?.spec.outputs.first?.name,
              let found = expanded.resolve(OutputRef(node: inspect.node, socket: name)),
              let node = expanded.graph.node(found.node),
              let outputs = ready.code.pieces[.nodes]?.outputs,
              let i = outputs.firstIndex(where: { $0.ref == OutputRef(node: node.id, socket: node.spec.outputs[found.index].name) })
        else { return nil }
        return Shown(material: material, shader: ready, pick: Self.pick(i, outputs[i], node), isFlat: !Self.needsModel(outputs[i]))
    }

    private static func needsModel(_ output: ShaderCode.NodeOutput) -> Bool { output.needs.contains { $0.needsModel } }

    private static func pick(_ i: Int, _ output: ShaderCode.NodeOutput, _ node: GraphNode?) -> SIMD4<Int32> {
        var look = output.type.gpuIndex
        // Directions go from -1 to 1.
        switch node?.kind {
        case .normal, .surfaceDirection, .cameraDirection: look = 3
        case .shaderLayers where output.ref.socket == "Normal": look = 3
        default: break
        }
        return SIMD4(Int32(i), look, 0, 0)
    }

    // MARK: Pictures

    static let size = 96
    private static let columns = 8

    private func draw() {
        guard !drawing else { outdated = true; return }
        guard let material, let ready = shader.ready, let pipeline = ready.build[.thumbnail], let square = ShaderStage.square, let ball = ShaderStage.ball,
              let all = ready.code.pieces[.nodes]?.outputs, !all.isEmpty else { return }
        // The first output of each node is its picture.
        var seen: Set<UUID> = []
        let cells = all.indices.filter { seen.insert(all[$0].ref.node).inserted }.prefix(Self.columns * 80)
        let size = Self.size, rows = (cells.count + Self.columns - 1) / Self.columns
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Self.columns * size, height: rows * size, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        guard let target = GPU.shared.device.makeTexture(descriptor: desc), let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFrontFacing(.counterClockwise)
        for (k, i) in cells.enumerated() {
            let shape = Self.needsModel(all[i]) ? ball : square
            enc.setViewport(MTLViewport(originX: Double(k % Self.columns * size), originY: Double(k / Self.columns * size),
                                        width: Double(size), height: Double(size), znear: 0, zfar: 1))
            shape.draw(enc, ready, material, pick: Self.pick(i, all[i], expanded?.graph.node(all[i].ref.node)), time: time)
        }
        enc.endEncoding()
        drawing = true
        drawn = CACurrentMediaTime()
        let nodes = cells.map { all[$0].ref.node }
        commands.addCompletedHandler { [weak self] done in
            let failed = done.gaveUp
            let sheet = done.status == .completed ? Self.picture(target) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.drawing = false
                if failed { self.stop(); return }
                self.cut(sheet, nodes)
                if self.outdated { self.outdated = false; self.draw() }
                self.finished()
            }
        }
        commands.commit()
    }

    private func cut(_ sheet: CGImage?, _ nodes: [UUID]) {
        guard material != nil, let sheet else { return }
        var out: [UUID: CGImage] = [:]
        for (k, node) in nodes.enumerated() {
            out[node] = sheet.cropping(to: CGRect(x: k % Self.columns * Self.size, y: k / Self.columns * Self.size, width: Self.size, height: Self.size))
        }
        images = out
    }

    private static func picture(_ t: MTLTexture) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&bytes, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: t.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
