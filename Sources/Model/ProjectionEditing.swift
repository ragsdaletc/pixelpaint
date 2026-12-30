import Foundation
import simd

/// What the Projection tab and its handles change: a layer's pictures, one channel of them, or an
/// Image node in the layer's graph.
struct ProjectionTarget: Hashable {
    let layer: UUID
    var channel: Channel?
    var path: [UUID] = []
    var node: UUID?
}

extension TextureMapping {
    /// The settings of an Image node.
    init(_ node: GraphNode) {
        self.init()
        func number(_ name: String) -> Float { if case .float(let x) = node.value(name) { return x }; return 0 }
        func vector(_ name: String) -> SIMD3<Float> { if case .vector(let v) = node.value(name) { return v }; return .zero }
        if case .option(let o) = node.value("projection") { projection = Projection(rawValue: o) ?? .uv }
        if case .option(let o) = node.value("wrap") { wrap = Wrap(rawValue: o) ?? .tile }
        tileU = number("tileU")
        tileV = number("tileV")
        angle = number("angle")
        offsetU = number("offsetU")
        offsetV = number("offsetV")
        sharpness = number("sharpness")
        position = vector("position")
        turn = vector("turn")
        size = vector("size")
        // Not a setting of the node; only the tab uses it.
        if case .bool(true) = node.value("_linked") { linked = true }
    }

    /// Writes the settings to an Image node.
    func write(to node: inout GraphNode) {
        node.set("projection", .option(projection.rawValue))
        node.set("wrap", .option(wrap.rawValue))
        for (name, x) in [("tileU", tileU), ("tileV", tileV), ("angle", angle), ("offsetU", offsetU),
                          ("offsetV", offsetV), ("sharpness", sharpness ?? 4)] { node.set(name, .float(x)) }
        node.set("position", .vector(position ?? .zero))
        node.set("turn", .vector(turn ?? .zero))
        node.set("size", .vector(size ?? SIMD3(repeating: 1)))
        node.set("_linked", .bool(linked == true))
    }
}

extension NodeGraph {
    /// Every Image node, with the groups it's in and a name to tell it apart.
    func imageNodes(_ path: [UUID] = []) -> [(path: [UUID], node: GraphNode, name: String)] {
        var out: [(path: [UUID], node: GraphNode, name: String)] = []
        for n in nodes {
            if n.kind == .image { out.append((path, n, n.name ?? n.spec.label)) }
            if n.kind == .group, let inner = n.subgraph {
                out += inner.imageNodes(path + [n.id]).map { ($0.path, $0.node, n.spec.label + " \u{203A} " + $0.name) }
            }
        }
        return out
    }
}

extension PaintDocument {
    /// What can be projected in a layer: its pictures first, then the graph's Image nodes.
    func projectionChoices(_ layer: LayerNode) -> [(target: ProjectionTarget, name: String)] {
        var out: [(target: ProjectionTarget, name: String)] = []
        if layer.canMapTexture {
            out.append((ProjectionTarget(layer: layer.id), layer.sources.isEmpty ? "Painted pixels" : "Layer images"))
        }
        let images = layer.nodeGraph?.imageNodes() ?? []
        var counts: [String: Int] = [:]
        for image in images {
            let n = (counts[image.name] ?? 0) + 1
            counts[image.name] = n
            out.append((ProjectionTarget(layer: layer.id, path: image.path, node: image.node.id),
                        n == 1 ? image.name : "\(image.name) \(n)"))
        }
        return out
    }

    /// The chosen target, or the active layer's first when that isn't in it.
    var projectionTarget: ProjectionTarget? {
        let m = activeMaterialObject
        guard !m.baseSelected, let layer = m.activeLayer else { return nil }
        let all = projectionChoices(layer).map { $0.target }
        guard let picked = pickedProjection else { return all.first }
        var whole = picked
        whole.channel = nil
        guard all.contains(whole) else { return all.first }
        if let ch = picked.channel, layer.sources[ch] == nil { return whole }
        return picked
    }

    func projection(of target: ProjectionTarget) -> TextureMapping? {
        guard let m = materials.first(where: { $0.layers.find(target.layer) != nil }), let layer = m.layers.find(target.layer) else { return nil }
        if let id = target.node {
            return layer.nodeGraph?.subgraph(at: target.path)?.node(id).map { TextureMapping($0) }
        }
        if let live = m.mappingPreview, live.layer == layer.id, live.channel == target.channel { return live.settings }
        return target.channel.flatMap { layer.overrides[$0] } ?? layer.mapping
    }

    /// What the handles show: nil unless the Projection tab is open on a layer that can be changed.
    var projectionMapping: TextureMapping? {
        guard projectionOpen, editingNodeLayer == nil, let target = projectionTarget,
              !activeMaterialObject.layers.isLocked(target.layer) else { return nil }
        return projection(of: target)
    }

    /// A step of a drag. Everything up to endProjection is one undo step.
    func previewProjection(_ settings: TextureMapping) {
        guard let target = projectionTarget else { return }
        if target.node != nil { setProjection(settings, node: target, live: true) }
        else { previewMapping(settings, layer: target.layer, channel: target.channel) }
        projectionChanged.send()
    }

    func endProjection(commit: Bool) {
        guard let target = projectionTarget else { return }
        if target.node != nil {
            let dragged = exposedDrag != nil
            endExposedParamDrag()
            if !commit, dragged { performUndo() }
        } else { endMappingPreview(layer: target.layer, commit: commit) }
        projectionChanged.send()
    }

    /// A change that is an undo step of its own.
    func setProjection(_ settings: TextureMapping) {
        guard let target = projectionTarget else { return }
        if target.node != nil { setProjection(settings, node: target, live: false) }
        else { setMapping(settings, layer: target.layer, channel: target.channel) }
        projectionChanged.send()
    }

    private func setProjection(_ settings: TextureMapping, node target: ProjectionTarget, live: Bool) {
        guard let id = target.node, let graph = activeMaterialObject.layers.find(target.layer)?.nodeGraph,
              !refusedByLock(target.layer) else { return }
        let next = graph.updatingSubgraph(at: target.path) { g in
            guard let i = g.nodes.firstIndex(where: { $0.id == id }) else { return }
            settings.write(to: &g.nodes[i])
        }
        guard next != graph else { return }
        exposedDragEnd?.cancel()
        exposedDragEnd = nil
        let key = ExposedDragKey(layer: target.layer, path: target.path, node: id, param: "projection")
        let first = !live || exposedDrag != key
        exposedDrag = live ? key : nil
        setNodeGraph(next, layer: target.layer, changed: [NodeGraph.flatID(id, path: target.path)], undoable: first)
    }
}

/// A picture's outline on the texture, in UV units (0...1), with handles to move, turn and scale it.
protocol SheetFrame {
    var center: SIMD2<Float> { get }
    /// A place on the picture, where it spans -0.5...0.5.
    func point(_ local: SIMD2<Float>) -> SIMD2<Float>
}

extension SheetFrame {
    /// Clockwise from the top left.
    var corners: [SIMD2<Float>] { [SIMD2(-0.5, -0.5), SIMD2(0.5, -0.5), SIMD2(0.5, 0.5), SIMD2(-0.5, 0.5)].map(point) }
}

/// The outline of a projected picture in the UV view, and what dragging it does.
struct ProjectionFrame: SheetFrame {
    enum Handle: Equatable { case move, rotate, corner(Int) }
    var mapping: TextureMapping

    var center: SIMD2<Float> { SIMD2(mapping.offsetU, mapping.offsetV) + 0.5 }

    private func turned(_ v: SIMD2<Float>, back: Bool = false) -> SIMD2<Float> {
        let r = mapping.angle * .pi / 180 * (back ? -1 : 1)
        return SIMD2(cos(r) * v.x - sin(r) * v.y, sin(r) * v.x + cos(r) * v.y)
    }

    func point(_ local: SIMD2<Float>) -> SIMD2<Float> {
        center + turned(local / SIMD2(max(mapping.tileU, 0.0001), max(mapping.tileV, 0.0001)))
    }

    func dragged(_ handle: Handle, from a: SIMD2<Float>, to b: SIMD2<Float>) -> TextureMapping {
        var out = mapping
        switch handle {
        case .move:
            out.offsetU += b.x - a.x
            out.offsetV += b.y - a.y
        case .rotate:
            let u = a - center, v = b - center
            guard simd_length(u) > 1e-5, simd_length(v) > 1e-5 else { return mapping }
            let degrees = mapping.angle + (atan2(v.y, v.x) - atan2(u.y, u.x)) * 180 / .pi
            out.angle = degrees - 360 * (degrees / 360).rounded()
        case .corner:
            let u = simd_abs(turned(a - center, back: true)), v = simd_abs(turned(b - center, back: true))
            func scaled(_ tiles: Float, _ was: Float, _ now: Float) -> Float {
                min(1000, max(0.01, tiles * was / max(now, 0.0001)))
            }
            if mapping.linked == true {
                out.tileU = scaled(mapping.tileU, simd_length(u), simd_length(v))
                out.tileV = out.tileU
            } else {
                if u.x > 1e-5 { out.tileU = scaled(mapping.tileU, u.x, v.x) }
                if u.y > 1e-5 { out.tileV = scaled(mapping.tileV, u.y, v.y) }
            }
        }
        return out
    }
}
