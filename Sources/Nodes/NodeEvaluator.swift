import CoreGraphics
import Foundation
import Metal
import simd

/// What a node layer's graph can read. Independent of PaintDocument; the layer manager
/// (Task 9) fills it in. Textures must come from `NodeGPU.shared`'s device.
struct NodeInputs {
    /// The material's texture style is Smooth: pictures are read between their pixels.
    var smooth = false
    var projectionFrame = SIMD4<Float>(0, 0, 0, 1)
    var paint: [Channel: MTLTexture] = [:]
    var paintMask: MTLTexture?
    var corrections: MTLTexture?
    var maskInverted = false
    var analysis: MTLBuffer?
    var maps: ModelMaps?
    /// A layer's own channel textures (straight-alpha rgba8), or nil if it doesn't exist.
    var layer: (UUID) -> [Channel: MTLTexture]?
    var layerMask: (UUID) -> MTLTexture? = { _ in nil }
    var processedLayer: (UUID) -> [Channel: MTLTexture]? = { _ in nil }
    /// What reaches the anchor that a node reads in another layer, and its type.
    var anchor: (GraphNode) -> (texture: MTLTexture, type: SocketType)? = { _ in nil }
    /// The combined result of everything below the node layer, per channel.
    var below: [Channel: MTLTexture]
    /// Image node pictures by image id (rgba8, straight alpha).
    var images: [UUID: MTLTexture]
    /// The mask a Part mask node reads, or nil when its part isn't on the model.
    var part: (GraphNode) -> MTLTexture? = { _ in nil }
    /// The active palette (Snap to palette with "Active palette").
    var palette: [SIMD4<Float>]

    init(maps: ModelMaps? = nil, layer: @escaping (UUID) -> [Channel: MTLTexture]? = { _ in nil },
         below: [Channel: MTLTexture] = [:], images: [UUID: MTLTexture] = [:],
         palette: [SIMD4<Float>] = []) {
        self.maps = maps
        self.layer = layer
        self.below = below
        self.images = images
        self.palette = palette
    }
}

/// Evaluates one node layer's graph on the GPU: one kernel per node into per-node textures,
/// then `node_output_pack` into rgba8 channel textures that are read back into bytes.
/// Use from the main thread.
final class NodeEvaluator {
    let width: Int
    let height: Int

    static let thumbnailSize = 48

    /// Encode a thumbnail for every node that runs. Background evaluation (no workspace
    /// open) turns this off.
    var wantsThumbnails = true
    /// Evaluate every node, not only those that reach Output (while the workspace is open).
    var evaluatesAllNodes = false
    /// An output the preview shows (a pin's `OutputRef`, before flattening): its texture is
    /// kept even when nothing reads it. Changing it reallocates on the next evaluation.
    var previewSocket: OutputRef?

    /// Anchors that other layers read (before flattening): worked out and kept, also when nothing here uses them.
    var anchors: Set<OutputRef> = []
    /// The nodes the last `evaluate` ran.
    private var ran = Set<UUID>()

    struct SocketKey: Hashable {
        let node: UUID
        let socket: Int
    }

    private struct NodeShape: Equatable {
        let id: UUID
        let kind: NodeKind
    }

    private struct Structure: Equatable {
        let nodes: [NodeShape]
        let links: Set<NodeLink>
        let allNodes: Bool
        let thumbnails: Bool
        let preview: OutputRef?
        let anchors: Set<OutputRef>
    }

    private let gpu: NodeGPU?
    /// Allocated output textures for sockets something reads (and socket 0, for thumbnails).
    private var pool: [SocketKey: MTLTexture] = [:]
    /// Outputs produced by the last run of each node; absent = reads as unconnected.
    private var results: [SocketKey: MTLTexture] = [:]
    private var converted: [SocketKey: MTLTexture] = [:]
    private var coverageScratch: [UUID: MTLTexture] = [:]
    /// Work space for filters that take several passes; every such node reuses it.
    private var filterScratch: [MTLTexture] = []
    private var structure: Structure?
    func surfaceGraph() -> SurfaceGraph? {
        guard let g = lastGraph else { return nil }
        let flat = EvaluationGraph(graph:g,owner:[:],outputAlias:lastAlias,splitOutputs:lastSplits)
        return SurfaceGraph(flat) { ref in
            guard let index = g.node(ref.node)?.spec.outputs.firstIndex(where:{ $0.name == ref.socket }) else { return nil }
            return self.results[SocketKey(node:ref.node,socket:index)]
        }
    }

    private var lastGraph: NodeGraph?
    /// `outputAlias` of the expanded graph last evaluated (for `resultTexture(for:)`).
    private var lastAlias: [OutputRef: OutputRef] = [:]
    /// `splitOutputs` of the expanded graph last evaluated.
    private var lastSplits: [OutputRef: UUID] = [:]
    private var dummyOut: MTLTexture?

    private var region: PixelBox?
    private var live = false
    private(set) var preview: LivePaint?

    /// Only follow wires leaving changed Paint sockets. This runs on the expanded
    /// graph, where group and component connections have already been resolved.
    static func paintBranches(_ graph: NodeGraph, paint: UUID, changed: Set<Channel>) -> Set<UUID> {
        let names = Set(LayerNode.socketChannels.filter { changed.contains($0.1) }.map { $0.0 })
        let starts = graph.links.filter { $0.from == paint && names.contains($0.fromSocket) }
        return graph.affectedNodes(Set(starts.map { $0.to })).union([paint])
    }

    /// How many texels away a node looks, and whether it looks past the edge at the other side. Nil if that's not known beforehand.
    static func reach(_ node: GraphNode) -> (texels: Int, wraps: Bool)? {
        if pointwise(node.kind) { return (0, false) }
        let p = NodeParams.pack(node)
        switch node.kind {
        case .blur, .edgeDetect: return (max(1, min(64, Int(p.f[0].x + 0.5))), p.i[0].x != 0)
        case .growShrink: return (min(64, abs(Int(p.i[0].x))), p.i[0].y != 0)
        default: return nil
        }
    }

    /// The kernels work in groups of up to this many texels a side, so the passes before the last one do that much more.
    private static let passMargin = 64

    /// Where each of these nodes gives something else after the paint changed in `box`. Nil if it could be anywhere.
    static func areas(_ nodes: [UUID], in graph: NodeGraph, painted box: PixelBox, width: Int, height: Int) -> [UUID: PixelBox]? {
        var out: [UUID: PixelBox] = [:]
        for id in nodes {
            guard let node = graph.node(id), let reach = reach(node) else { return nil }
            var area: PixelBox?
            for link in graph.incomingLinks(id) { if let a = out[link.from] { area = a.union(area) } }
            var b = area ?? box
            if reach.texels > 0 {
                let far = reach.texels + ((firstPasses(node.kind)?.count ?? 0) * (reach.texels + passMargin))
                if reach.wraps, b.x0 < far || b.y0 < far || b.x1 + far >= width || b.y1 + far >= height { return nil }
                guard let grown = b.grown(reach.texels, width, height) else { return nil }
                b = grown
            }
            out[id] = b
        }
        return out
    }

    static func pointwise(_ kind: NodeKind) -> Bool {
        switch kind {
        case .paint, .paintMask, .blend, .levels, .invert, .hsvAdjust, .threshold, .posterize,
             .colorRamp, .math, .vectorMath, .colorLerp, .mapRange, .clamp, .splitColor, .combineColor,
             .splitVector, .combineVector, .switcher, .partMask, .output: return true
        default: return false
        }
    }

    private var channelTextures: [MTLTexture] = []
    private var coverageTexture: MTLTexture?
    private var channelBuffers: [MTLBuffer] = []
    private var coverageBuffer: MTLBuffer?
    /// Channels written by the last pack; nil until something was packed.
    private var packedChannels: [Channel]?

    private var thumbTextures: [UUID: MTLTexture] = [:]
    private var thumbBuffers: [UUID: MTLBuffer] = [:]

    private var pending = 0
    private var waiters: [([Channel: [UInt8]], [UInt8]) -> Void] = []

    private static var loggedMissing: Set<NodeKind> = []

    /// Height and Normal come out with 16 bits.
    let deep: Bool

    init(width: Int, height: Int, deep: Bool = false) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.deep = deep
        gpu = NodeGPU.shared
    }

    // MARK: - Evaluate

    /// Encodes the nodes that need to run (all of them after a structure change, else the
    /// dirty nodes, nodes whose params changed, and everything downstream) plus the output
    /// pack and readback blits. Returns false when there was nothing to do.
    /// Runs on `graph.expandedForEvaluation()`: split pins become hidden split/combine nodes,
    /// which are dirty whenever their owner is (and get no thumbnails).
    func evaluate(graph source: NodeGraph, inputs: NodeInputs, dirty: Set<UUID>, commands: MTLCommandBuffer,
                  live: Bool = false, bounds: PixelBox? = nil, changedPaint: Set<Channel>? = nil,
                  sharing: Bool = false) -> Bool {
        ran = []
        shared = nil
        guard let gpu else { return false }
        let expanded = source.expandedForEvaluation()
        var graph = expanded.graph
        graph.nodes.removeAll { $0.kind == .frame }
        let owner = expanded.owner
        let kept = anchors.compactMap { expanded.resolve($0) }
        let order = evaluatesAllNodes ? graph.fullEvaluationOrder() : graph.evaluationOrder(also: kept.map { $0.node })
        let shape = Structure(nodes: graph.nodes.map { NodeShape(id: $0.id, kind: $0.kind) },
                              links: Set(graph.links), allNodes: evaluatesAllNodes,
                              thumbnails: wantsThumbnails, preview: previewSocket, anchors: anchors)
        let structureChanged = shape != structure
        var toRun = Set<UUID>()
        if structureChanged {
            structure = shape
            let shown = previewSocket.flatMap { expanded.resolve($0) }
            if sharing {
                pool = [:]
                filterScratch = []
                shared = Shared(Self.socketsToAllocate(graph: graph, order: order, preview: shown, kept: kept),
                                graph: graph, order: order, kept: kept)
            } else { allocate(graph: graph, order: order, preview: shown, kept: kept, gpu: gpu) }
            results.removeAll()
            converted.removeAll()
            toRun = Set(order)
        } else {
            var changed = dirty
            if let last = lastGraph {
                let prior = Dictionary(last.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for n in graph.nodes {
                    let old = prior[n.id]
                    if old?.params != n.params || old?.inputValues != n.inputValues { changed.insert(n.id) }
                }
            }
            for (hidden, ownerID) in owner where changed.contains(ownerID) { changed.insert(hidden) }
            toRun = graph.affectedNodes(changed)
        }
        let reuse = live && !structureChanged && preview != nil && lastGraph == graph
        var affected: Set<Channel>?
        if reuse, anchors.isEmpty, let changedPaint, let paint = graph.paintID, dirty == [paint], let output = graph.outputNode {
            let branches = Self.paintBranches(graph, paint: paint, changed: changedPaint)
            guard branches.contains(output.id) else { return false }
            toRun = branches
            let sockets = Set(graph.links.filter { $0.to == output.id && branches.contains($0.from) }.map { $0.toSocket })
            if !sockets.contains("Mask") {
                affected = Set(LayerNode.socketChannels.filter { sockets.contains($0.0) }.map { $0.1 })
            }
        }
        preview = nil
        self.live = live
        lastGraph = graph
        lastAlias = expanded.outputAlias
        lastSplits = expanded.splitOutputs

        // No Output node: the layer contributes nothing.
        let hasOutput = graph.outputNode != nil
        if !hasOutput && structureChanged { packedChannels = [] }
        let runList = order.filter { toRun.contains($0) }
        ran = Set(runList)
        if runList.isEmpty { return !hasOutput && structureChanged }

        let areas = reuse ? bounds.flatMap { Self.areas(runList, in: graph, painted: $0, width: width, height: height) } : nil
        defer {
            region = nil
            if shared != nil {
                // The steps are gone, so the next run does all of them.
                shared = nil
                structure = nil
                converted = [:]
                filterScratch = []
            }
        }
        texelNodes = Self.texelNodes(in: graph)
        modelNodes = Self.texelNodes(in: graph, onModel: true)
        for id in runList {
            guard let node = graph.node(id) else { continue }
            region = areas?[id]
            if let shared {
                for s in node.spec.outputs.indices {
                    let key = SocketKey(node: id, socket: s)
                    if let format = shared.needs[key] { pool[key] = texture(format, gpu: gpu) }
                }
            }
            defer { passOn(after: id) }
            if node.kind == .output {
                encodeOutputPack(node, graph: graph, inputs: inputs, gpu: gpu, commands: commands)
            } else {
                encodeNode(node, graph: graph, inputs: inputs, gpu: gpu, commands: commands)
                if wantsThumbnails && owner[id] == nil { encodeThumbnail(node, gpu: gpu, commands: commands) }
            }
        }

        preview?.affected = affected
        preview?.area = graph.outputNode.flatMap { areas?[$0.id] }
        pending += 1
        // Strong on purpose (one-shot): a dropped evaluator still answers its waiters.
        commands.addCompletedHandler { _ in
            DispatchQueue.main.async { self.commandsCompleted() }
        }
        return true
    }

    /// The output textures an evaluation of `graph` (expanded) keeps: socket 0 of every node in
    /// `order`, sockets something reads, the previewed socket, and those that reach anchors (`kept`).
    static func socketsToAllocate(graph: NodeGraph, order: [UUID], preview: (node: UUID, index: Int)?,
                                  kept: [(node: UUID, index: Int)] = []) -> [SocketKey: MTLPixelFormat] {
        var needed: [SocketKey: MTLPixelFormat] = [:]
        for id in order {
            guard let node = graph.node(id) else { continue }
            if node.kind == .paint || node.kind == .anchorInput { continue }
            let outs = node.spec.outputs
            for (s, socket) in outs.enumerated() {
                let read = graph.links.contains { $0.from == id && $0.fromSocket == socket.name }
                let previewed = preview?.node == id && preview?.index == s
                if s == 0 || read || previewed || kept.contains(where: { $0.node == id && $0.index == s }) {
                    needed[SocketKey(node: id, socket: s)] = socket.type == .vector ? .rgba32Float : .rgba16Float
                }
            }
        }
        return needed
    }

    /// Textures that go from node to node in one run: each is free again after the last one that reads it.
    private struct Shared {
        let needs: [SocketKey: MTLPixelFormat]
        /// What nobody needs any more once a node is done.
        var done: [UUID: [SocketKey]] = [:]
        var free: [MTLTexture] = []
        var lent: [MTLTexture] = []

        init(_ needs: [SocketKey: MTLPixelFormat], graph: NodeGraph, order: [UUID], kept: [(node: UUID, index: Int)]) {
            self.needs = needs
            var last: [SocketKey: UUID] = [:]
            for key in needs.keys { last[key] = key.node }
            for id in order {
                for link in graph.incomingLinks(id) {
                    guard let s = graph.node(link.from)?.spec.outputs.firstIndex(where: { $0.name == link.fromSocket }) else { continue }
                    let key = SocketKey(node: link.from, socket: s)
                    if needs[key] != nil { last[key] = id }
                }
            }
            for k in kept { last[SocketKey(node: k.node, socket: k.index)] = nil }
            for (key, id) in last { done[id, default: []].append(key) }
        }
    }
    private var shared: Shared?
    /// The most textures a sharing run had at once, for tests.
    private(set) var texturesMade = 0

    private func texture(_ format: MTLPixelFormat, gpu: NodeGPU) -> MTLTexture? {
        if let i = shared?.free.firstIndex(where: { $0.pixelFormat == format }) { return shared?.free.remove(at: i) }
        texturesMade += 1
        return gpu.makeTexture(width: width, height: height, format: format)
    }

    private func passOn(after id: UUID) {
        guard var s = shared else { return }
        for key in s.done[id] ?? [] {
            if let t = pool.removeValue(forKey: key) { s.free.append(t) }
            results[key] = nil
        }
        s.free += s.lent
        s.lent = []
        shared = s
    }

    private func allocate(graph: NodeGraph, order: [UUID], preview: (node: UUID, index: Int)?,
                          kept: [(node: UUID, index: Int)], gpu: NodeGPU) {
        let needed = Self.socketsToAllocate(graph: graph, order: order, preview: preview, kept: kept)
        var next: [SocketKey: MTLTexture] = [:]
        for (key, format) in needed {
            if let t = pool[key], t.pixelFormat == format {
                next[key] = t
            } else if let t = gpu.makeTexture(width: width, height: height, format: format) {
                next[key] = t
            }
        }
        pool = next
        let ids = Set(order)
        coverageScratch = coverageScratch.filter { ids.contains($0.key) }
        if !graph.nodes.contains(where: { ids.contains($0.id) && Self.firstPasses($0.kind) != nil }) { filterScratch = [] }
        let keepThumbs = wantsThumbnails
        thumbTextures = thumbTextures.filter { keepThumbs && ids.contains($0.key) }
        thumbBuffers = thumbBuffers.filter { keepThumbs && ids.contains($0.key) }
    }

    // MARK: - Nodes

    /// Kernels that run before the node's own, for filters split into passes.
    static func firstPasses(_ kind: NodeKind) -> [String]? {
        switch kind {
        case .blur: return ["node_blurRows"]
        case .edgeDetect: return ["node_edgeMask", "node_edgeRows"]
        case .growShrink: return ["node_growRows"]
        default: return nil
        }
    }

    private func encodeNode(_ node: GraphNode, graph: NodeGraph, inputs: NodeInputs, gpu: NodeGPU,
                            commands: MTLCommandBuffer) {
        for s in node.spec.outputs.indices { results[SocketKey(node: node.id, socket: s)] = nil }
        if node.kind == .paint {
            for s in node.spec.outputs.indices {
                let source = inputs.paint[Channel.allCases[s]]
                results[SocketKey(node: node.id, socket: s)] = source ?? gpu.constant(.zero)
            }
            return
        }
        if node.kind == .anchorInput {
            let key = SocketKey(node: node.id, socket: 0)
            let read = inputs.anchor(node).flatMap {
                convert($0.texture, from: $0.type, to: node.anchorType, key: key, gpu: gpu, commands: commands)
            }
            results[key] = read ?? gpu.constant(.zero)
            return
        }
        guard let pipe = gpu.pipeline(node.kind) else {
            if !Self.loggedMissing.contains(node.kind) {
                Self.loggedMissing.insert(node.kind)
                print("NodeEvaluator: no kernel for \(node.kind.rawValue); its outputs read as unconnected")
            }
            return
        }
        var params = NodeParams.pack(node)
        params.info.x = UInt32(width)
        params.info.y = UInt32(height)
        let extra = node.isSurfaceInput && !node.kind.requiresAnalysis ? (inputs.maps?.frames ?? []) : Array(NodeParams.extraData(for: node, inputs: inputs).prefix(256))
        params.setInt(NodeParams.extraCountSlot, Int32(extra.count))

        var ins: [MTLTexture] = []
        var mask: UInt32 = 0
        let sockets = node.spec.inputs
        for k in 0..<4 {
            if k < sockets.count, let t = resolveInput(node, k, graph: graph, gpu: gpu, commands: commands) {
                ins.append(t)
                mask |= 1 << UInt32(k)
            } else {
                // Non-editable sockets (Blend Factor) ignore any stale typed-in value.
                let value = k < sockets.count
                    ? (sockets[k].editable ? node.inputDefault(sockets[k].name) : sockets[k].defaultValue)
                    : NodeGPU.defaultValue(.value)
                guard let d = gpu.constant(value) else { return }
                ins.append(d)
            }
        }
        if node.kind == .paintMask {
            guard let white = gpu.constant(SIMD4(repeating: 1)), let clear = gpu.constant(.zero) else { return }
            ins[1] = inputs.paintMask ?? white
            ins[2] = inputs.corrections ?? clear
            params.setInt(0, inputs.maskInverted ? 1 : 0)
        }
        if node.kind == .partMask, let mask = inputs.part(node) { ins[0] = mask }
        if node.kind == .image {
            params.f[15] = inputs.projectionFrame
            // What's wired into Color comes before the picture.
            if mask & (1 << 1) == 0, case .image(let imageID?) = node.value("image"), let t = inputs.images[imageID] {
                ins[1] = t
                mask |= 1 << 1
            }
            if inputs.smooth {
                let many = TextureMapping(node).density(SIMD2(ins[1].width, ins[1].height), texture: SIMD2(width, height),
                                                        unit: 1 / max(inputs.projectionFrame.w, 1e-6))
                params.f[8].w = max(1, min(4096, many))
            }
        }
        if node.kind == .warp { params.setInt(2, graph.warpsByValue(node) ? 1 : 0) }
        // A place on the model has no texture edge where a pattern should meet.
        let onModel = Self.coordsAreTexels(node, graph: graph, texelNodes: modelNodes)
        if node.kind == .noise, onModel { params.setInt(3, 0) }
        if node.kind == .bricks { params.setInt(2, onModel ? 0 : 1) }
        if Self.coordsAreTexels(node, graph: graph, texelNodes: texelNodes) { mask |= Self.texelCoordsBit }
        if inputs.smooth { mask |= Self.smoothBit }
        params.info.z = mask
        let scene = node.isSurfaceInput && node.kind.requiresAnalysis ? inputs.analysis : nil
        if scene != nil { params.f[15].x = inputs.maps?.unit ?? 1 }

        guard let maps = mapTextures(inputs, gpu: gpu), let dummy = dummyTexture(gpu) else { return }
        if let passes = Self.firstPasses(node.kind) {
            while filterScratch.count < 2 {
                guard let t = gpu.makeTexture(width: width, height: height, format: .rgba16Float) else { return }
                filterScratch.append(t)
            }
            let area = region, reach = Self.reach(node)?.texels ?? 0
            defer { region = area }
            for (k, name) in passes.enumerated() {
                guard let first = gpu.pipeline(named: name) else { return }
                region = area?.grown((reach + Self.passMargin) * (passes.count - k), width, height)
                if node.kind == .growShrink {
                    dispatch(first, textures: ins + filterScratch + maps, params: params, extra: extra, commands: commands)
                    ins[1] = filterScratch[0]
                    ins[2] = filterScratch[1]
                } else {
                    dispatch(first, textures: ins + [filterScratch[k], dummy] + maps, params: params, extra: extra,
                             commands: commands)
                    ins[0] = filterScratch[k]
                }
            }
            region = area
        }
        let isLayer = node.kind == .layerInput || node.kind == .everythingBelow
        let channels = isLayer ? layerChannels(node, inputs: inputs) : [:]
        let count = node.spec.outputs.count

        // More than two outputs: one dispatch per pair of sockets (NodeCommon.h).
        for base in stride(from: 0, to: max(count, 1), by: 2) {
            let k0 = SocketKey(node: node.id, socket: base)
            let k1 = SocketKey(node: node.id, socket: base + 1)
            // The layers' Coverage socket (8) is computed separately below.
            let o0 = (isLayer && base == 8) ? nil : pool[k0]
            let o1 = pool[k1]
            if count > 2 && o0 == nil && o1 == nil { continue }
            var p = params
            p.setInt(NodeParams.pairBaseSlot, Int32(base))
            var bound = ins
            if isLayer {
                guard let c0 = layerTexture(channels, base, gpu: gpu),
                      let c1 = layerTexture(channels, base + 1, gpu: gpu) else { return }
                bound[0] = c0
                if base == 8, node.kind == .layerInput, case .layer(let id?) = node.value("layer") {
                    bound[1] = inputs.layerMask(id) ?? c1
                } else {
                    bound[1] = c1
                }
            }
            let textures = bound + [o0 ?? dummy, o1 ?? dummy] + maps
            dispatch(pipe, textures: textures, params: p, extra: extra, commands: commands, scene:scene)
            if let o0 { results[k0] = o0 }
            if let o1 { results[k1] = o1 }
        }

        if isLayer, let cov = pool[SocketKey(node: node.id, socket: 8)] {
            if encodeCoverage(node.id, channels: channels, into: cov, gpu: gpu, maps: maps, dummy: dummy,
                              commands: commands) {
                results[SocketKey(node: node.id, socket: 8)] = cov
            }
        }
    }

    /// The typed-in value an unconnected input binds as a constant; nil when the socket is wired
    /// (or doesn't exist).
    static func unconnectedValue(_ node: GraphNode, socket: String, graph: NodeGraph) -> SIMD4<Float>? {
        guard node.spec.inputs.contains(where: { $0.name == socket }),
              graph.link(into: node.id, socket: socket) == nil else { return nil }
        return node.inputDefault(socket)
    }

    /// Bit of `info.z` set when the node's Coords input carries texel units (NodeCommon.h).
    static let texelCoordsBit: UInt32 = 1 << 8
    static let smoothBit: UInt32 = 1 << 9

    /// Nodes of the graph being evaluated whose vector output carries texel coordinates.
    private var texelNodes = Set<UUID>()
    /// The same, with places in the object's box too.
    private var modelNodes = Set<UUID>()

    /// True when the node has a Coords input that carries texel units: its link traces upstream
    /// to a Position or Texel node, directly or through coordinate-preserving nodes.
    /// - Transform and Warp pass the flag through their first input (Color).
    /// - Vector math passes it only for component-wise ops (add, subtract, multiply, divide, min,
    ///   max; either input) and only through its Vector output; normalize, dot, length, cross etc.
    ///   and the Value output read as UV.
    /// - Split vector outputs carry it when their input does; Combine vector's output when any
    ///   connected input does (split pins, through the expanded graph).
    /// Kinds without a Coords input are always false.
    static func coordsAreTexels(_ node: GraphNode, graph: NodeGraph) -> Bool {
        let expanded = graph.expandedForEvaluation().graph
        return coordsAreTexels(node, graph: expanded, texelNodes: texelNodes(in: expanded))
    }

    static func coordsAreTexels(_ node: GraphNode, graph: NodeGraph, texelNodes: Set<UUID>) -> Bool {
        guard node.spec.inputs.contains(where: { $0.name == "Coords" }),
              let link = graph.link(into: node.id, socket: "Coords") else { return false }
        return carriesTexels(link, graph: graph, texelNodes: texelNodes)
    }

    private static func carriesTexels(_ link: NodeLink, graph: NodeGraph, texelNodes: Set<UUID>) -> Bool {
        guard texelNodes.contains(link.from), let src = graph.node(link.from) else { return false }
        if src.kind == .uvMapping { return link.fromSocket == "Coords" }
        return src.kind != .vectorMath || link.fromSocket == "Vector"
    }

    /// Vector math ops whose Vector output stays in texel units when an input is in texels.
    private static let componentWiseOps: Set<String> = ["add", "subtract", "multiply", "divide"]
    /// Single-vector ops (A only; Amount is a value input).
    private static let singleVectorOps: Set<String> = ["scale", "rotate"]

    /// Nodes whose vector output holds texel coordinates, computed once per graph (memoised, so
    /// fan-in chains stay linear). `graph` is the expanded graph the evaluator runs.
    /// With `onModel`, also those that hold places in the object's box.
    static func texelNodes(in graph: NodeGraph, onModel: Bool = false) -> Set<UUID> {
        var memo: [UUID: Bool] = [:]
        func visit(_ id: UUID) -> Bool {
            if let known = memo[id] { return known }
            memo[id] = false   // cycle guard
            guard let n = graph.node(id) else { return false }
            var result = false
            switch n.kind {
            case .position, .texel:
                result = onModel || !n.isSurfaceInput
            case .transform, .warp:
                if let first = n.spec.inputs.first, let l = graph.link(into: id, socket: first.name) {
                    result = visit(l.from)
                }
            case .uvMapping:
                // Texel units pass through the first input unless polar mode turns them into angle/distance.
                var polar = false
                if case .bool(let b) = n.value("polar") { polar = b }
                if !polar, let first = n.spec.inputs.first, let l = graph.link(into: id, socket: first.name),
                   visit(l.from) {
                    result = carriesTexels(l, graph: graph, texelNodes: [l.from])
                }
            case .vectorMath:
                var op = "add"
                if case .option(let name) = n.value("op") { op = name }
                if componentWiseOps.contains(op) || singleVectorOps.contains(op) {
                    for input in n.spec.inputs where input.type == .vector {
                        if singleVectorOps.contains(op) && input.name != "A" { continue }
                        guard let l = graph.link(into: id, socket: input.name), visit(l.from) else { continue }
                        if carriesTexels(l, graph: graph, texelNodes: [l.from]) { result = true }
                    }
                }
            case .splitVector, .combineVector:
                for input in n.spec.inputs {
                    guard let l = graph.link(into: id, socket: input.name), visit(l.from) else { continue }
                    if carriesTexels(l, graph: graph, texelNodes: [l.from]) { result = true }
                }
            default:
                break
            }
            memo[id] = result
            return result
        }
        for n in graph.nodes { _ = visit(n.id) }
        return Set(memo.filter { $0.value }.keys)
    }

    /// The texture feeding input k, converted to the socket's type; nil = unconnected.
    private func resolveInput(_ node: GraphNode, _ k: Int, graph: NodeGraph, gpu: NodeGPU,
                              commands: MTLCommandBuffer) -> MTLTexture? {
        let socket = node.spec.inputs[k]
        guard let link = graph.link(into: node.id, socket: socket.name),
              let src = graph.node(link.from),
              let si = src.spec.outputs.firstIndex(where: { $0.name == link.fromSocket }),
              let tex = results[SocketKey(node: src.id, socket: si)] else { return nil }
        return convert(tex, from: src.spec.outputs[si].type, to: socket.type, key: SocketKey(node: node.id, socket: k),
                       gpu: gpu, commands: commands)
    }

    /// The texture as another type, kept under `key`.
    private func convert(_ tex: MTLTexture, from fromType: SocketType, to type: SocketType, key: SocketKey, gpu: NodeGPU,
                         commands: MTLCommandBuffer) -> MTLTexture? {
        if fromType == type { return tex }
        let format: MTLPixelFormat = type == .vector ? .rgba32Float : .rgba16Float
        if shared != nil {
            converted[key] = texture(format, gpu: gpu)
            if let t = converted[key] { shared?.lent.append(t) }
        } else if converted[key]?.pixelFormat != format {
            converted[key] = gpu.makeTexture(width: width, height: height, format: format)
        }
        guard let dst = converted[key], let pipe = gpu.pipeline(named: "node_convert"),
              let maps = mapTextures(nil, gpu: gpu), let dummy = dummyTexture(gpu),
              let zero = gpu.constant(.zero) else { return nil }
        var p = NodeParams()
        p.info = SIMD4<UInt32>(UInt32(width), UInt32(height), 1, 0)
        p.setInt(0, fromType.gpuIndex)
        p.setInt(1, type.gpuIndex)
        let textures = [tex, zero, zero, zero, dst, dummy] + maps
        dispatch(pipe, textures: textures, params: p, extra: [], commands: commands)
        return dst
    }

    private func layerChannels(_ node: GraphNode, inputs: NodeInputs) -> [Channel: MTLTexture] {
        if node.kind == .everythingBelow { return inputs.below }
        guard case .layer(let id?) = node.value("layer") else { return [:] }
        if case .option("Processed") = node.value("source") { return inputs.processedLayer(id) ?? [:] }
        return inputs.layer(id) ?? [:]
    }

    /// Channel texture for layer socket s (0...7), transparent black when missing.
    private func layerTexture(_ channels: [Channel: MTLTexture], _ s: Int, gpu: NodeGPU) -> MTLTexture? {
        if s < Channel.allCases.count, let t = channels[Channel.allCases[s]] { return t }
        return gpu.constant(.zero)
    }

    /// Coverage = max alpha over the layer's channels, in two passes.
    private func encodeCoverage(_ id: UUID, channels: [Channel: MTLTexture], into out: MTLTexture, gpu: NodeGPU,
                                maps: [MTLTexture], dummy: MTLTexture, commands: MTLCommandBuffer) -> Bool {
        guard let pipe = gpu.pipeline(named: "node_layer_coverage") else { return false }
        if coverageScratch[id] == nil {
            coverageScratch[id] = gpu.makeTexture(width: width, height: height, format: .rgba16Float)
        }
        guard let scratch = coverageScratch[id], let none = gpu.constant(.zero) else { return false }
        var tex: [MTLTexture] = []
        for s in Channel.allCases.indices {
            guard let t = layerTexture(channels, s, gpu: gpu) else { return false }
            tex.append(t)
        }
        var p = NodeParams()
        p.info = SIMD4<UInt32>(UInt32(width), UInt32(height), 0, 0)
        dispatch(pipe, textures: [tex[0], tex[1], tex[2], tex[3], scratch, dummy, none] + maps.dropFirst(),
                 params: p, extra: [], commands: commands)
        dispatch(pipe, textures: [tex[4], tex[5], tex[6], scratch, out, dummy, tex[7]] + maps.dropFirst(),
                 params: p, extra: [], commands: commands)
        return true
    }

    /// position, normal, scalar (1x1 defaults without model maps).
    private func mapTextures(_ inputs: NodeInputs?, gpu: NodeGPU) -> [MTLTexture]? {
        if let m = inputs?.maps { return [m.position, m.normal, m.scalar] }
        guard let zero = gpu.constant(.zero), let scalar = gpu.constant(NodeGPU.defaultScalar) else { return nil }
        return [zero, zero, scalar]
    }

    private func dummyTexture(_ gpu: NodeGPU) -> MTLTexture? {
        if dummyOut == nil { dummyOut = gpu.makeTexture(width: 1, height: 1, format: .rgba16Float) }
        return dummyOut
    }

    private func dispatch(_ pipe: MTLComputePipelineState, textures: [MTLTexture], params: NodeParams,
                          extra: [SIMD4<Float>]?, commands: MTLCommandBuffer,
                          grid: (Int, Int)? = nil, scene:MTLBuffer? = nil) {
        guard let enc = commands.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pipe)
        if let scene { enc.setBuffer(scene,offset:0,index:2) }
        else {
            var zero = SIMD4<Float>.zero
            enc.setBytes(&zero,length:16,index:2)
        }
        for (i, t) in textures.enumerated() { enc.setTexture(t, index: i) }
        var p = params
        if let r = region {
            p.i[3].x = Int32(r.x0)
            p.i[3].y = Int32(r.y0)
        }
        let bytes = p.bytes
        bytes.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        if let extra {
            let data = extra.isEmpty ? [SIMD4<Float>.zero] : extra
            data.withUnsafeBytes {
                if $0.count > 4096 {
                    let buffer = pipe.device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared)
                    enc.setBuffer(buffer,offset:0,index:1)
                } else { enc.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            }
        }
        let gw = grid?.0 ?? region?.width ?? width
        let gh = grid?.1 ?? region?.height ?? height
        let tw = max(1, pipe.threadExecutionWidth)
        let th = max(1, pipe.maxTotalThreadsPerThreadgroup / tw)
        let groups = MTLSize(width: (gw + tw - 1) / tw, height: (gh + th - 1) / th, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        enc.endEncoding()
    }

    // MARK: - Output

    private func encodeOutputPack(_ node: GraphNode, graph: NodeGraph, inputs: NodeInputs, gpu: NodeGPU,
                                  commands: MTLCommandBuffer) {
        // The compositor reads passthrough paint directly. Release any old filter
        // targets when the final processed wire is removed in the editor.
        if graph.paintID != nil && !graph.links.contains(where: { $0.to == node.id }) {
            channelTextures = []
            channelBuffers = []
            allocatedChannels = []
            coverageBuffer = nil
            coverageTexture = nil
            packedChannels = []
            return
        }
        guard let pipe = gpu.pipeline(named: "node_output_pack"), ensurePackTargets(gpu, node: node, graph: graph),
              let coverage = coverageTexture, let coverageBuffer,
              let maps = mapTextures(inputs, gpu: gpu) else { return }
        let sockets = node.spec.inputs
        var ins: [MTLTexture] = []
        var mask: UInt32 = 0
        for k in sockets.indices {
            if let t = resolveInput(node, k, graph: graph, gpu: gpu, commands: commands) {
                ins.append(t)
                mask |= 1 << UInt32(k)
            } else {
                guard let d = gpu.constant(NodeGPU.defaultValue(sockets[k].type)) else { return }
                ins.append(d)
            }
        }
        var p = NodeParams()
        p.info = SIMD4<UInt32>(UInt32(width), UInt32(height), mask, graph.paintID == nil ? 0 : 1)
        let textures = ins + [maps[2]] + channelTextures + [coverage]
        dispatch(pipe, textures: textures, params: p, extra: nil, commands: commands)

        if live {
            var channels: [Channel: MTLTexture] = [:]
            for (c, channel) in Channel.allCases.enumerated() where mask & (1 << UInt32(c)) != 0 {
                channels[channel] = channelTextures[c]
            }
            preview = LivePaint(channels: channels, mask: graph.hasMaskOutput ? coverage : nil)
            packedChannels = nil
            return
        }
        var written: [Channel] = []
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        for (c, channel) in Channel.allCases.enumerated() where mask & (1 << UInt32(c)) != 0 {
            copy(channelTextures[c], to: channelBuffers[c], bytesPerPixel: size(channel), blit: blit)
            written.append(channel)
        }
        copy(coverage, to: coverageBuffer, bytesPerPixel: 1, blit: blit)
        blit.endEncoding()
        packedChannels = written
    }

    private func size(_ channel: Channel) -> Int { deep && channel.canBeDeep ? 8 : 4 }

    private func copy(_ tex: MTLTexture, to buf: MTLBuffer, bytesPerPixel: Int, blit: MTLBlitCommandEncoder) {
        blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: tex.width, height: tex.height, depth: 1),
                  to: buf, destinationOffset: 0, destinationBytesPerRow: tex.width * bytesPerPixel,
                  destinationBytesPerImage: tex.width * tex.height * bytesPerPixel)
    }

    private var allocatedChannels = Set<Channel>()
    private func ensurePackTargets(_ gpu: NodeGPU, node: GraphNode, graph: NodeGraph) -> Bool {
        let needed = LayerNode.wiredChannels(graph)
        if allocatedChannels == needed, coverageTexture != nil { return true }
        let n = width * height
        var texs: [MTLTexture] = []
        var bufs: [MTLBuffer] = []
        for channel in Channel.allCases {
            let active = needed.contains(channel)
            guard let t = gpu.makeTexture(width: active ? width : 1, height: active ? height : 1,
                                          format: size(channel) == 8 ? .rgba16Unorm : .rgba8Unorm),
                  let b = gpu.device.makeBuffer(length: active ? n * size(channel) : 8, options: .storageModeShared) else { return false }
            texs.append(t)
            bufs.append(b)
        }
        guard let cov = gpu.makeTexture(width: width, height: height, format: .r8Unorm),
              let covBuf = gpu.device.makeBuffer(length: n, options: .storageModeShared) else { return false }
        allocatedChannels = needed
        channelTextures = texs
        channelBuffers = bufs
        coverageTexture = cov
        coverageBuffer = covBuf
        return true
    }

    // MARK: - Readback

    private func commandsCompleted() {
        pending = max(0, pending - 1)
        guard pending == 0 else { return }
        let ready = waiters
        waiters = []
        if ready.isEmpty { return }
        let (channels, coverage) = readBytes()
        for w in ready { w(channels, coverage) }
    }

    /// Bytes of the last pack, on the main queue once the GPU work has finished:
    /// straight-alpha rgba8 per connected Output channel (unconnected channels are absent; two bytes
    /// for each number in Height and Normal if they have 16 bits),
    /// and coverage (one byte per texel: Mask x covered).
    func outputBytes(completion: @escaping ([Channel: [UInt8]], [UInt8]) -> Void) {
        if pending > 0 {
            waiters.append(completion)
            return
        }
        let (channels, coverage) = readBytes()
        DispatchQueue.main.async { completion(channels, coverage) }
    }

    private func readBytes() -> ([Channel: [UInt8]], [UInt8]) {
        let n = width * height
        if lastGraph?.paintID != nil && coverageBuffer == nil { return ([:], []) }
        guard lastGraph?.outputNode != nil, let written = packedChannels, let coverageBuffer else {
            return ([:], [UInt8](repeating: 0, count: n))
        }
        var out: [Channel: [UInt8]] = [:]
        for channel in written {
            guard let c = Channel.allCases.firstIndex(of: channel), c < channelBuffers.count else { continue }
            out[channel] = bytes(channelBuffers[c], count: n * size(channel))
        }
        return (out, bytes(coverageBuffer, count: n))
    }

    private func bytes(_ buf: MTLBuffer, count: Int) -> [UInt8] {
        let ptr = buf.contents().bindMemory(to: UInt8.self, capacity: count)
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    // MARK: - Thumbnails

    private func encodeThumbnail(_ node: GraphNode, gpu: NodeGPU, commands: MTLCommandBuffer) {
        let key = SocketKey(node: node.id, socket: 0)
        guard let src = results[key], let type = node.spec.outputs.first?.type,
              let pipe = gpu.pipeline(named: "node_thumbnail") else { return }
        let s = Self.thumbnailSize
        if thumbTextures[node.id] == nil {
            thumbTextures[node.id] = gpu.makeTexture(width: s, height: s, format: .rgba8Unorm)
            thumbBuffers[node.id] = gpu.device.makeBuffer(length: s * s * 4, options: .storageModeShared)
        }
        guard let tex = thumbTextures[node.id], let buf = thumbBuffers[node.id] else { return }
        var p = NodeParams()
        p.info = SIMD4<UInt32>(UInt32(s), UInt32(s), 0, 0)
        p.setInt(0, node.isSurfaceInput && node.kind == .normal ? 3 : type.gpuIndex)
        dispatch(pipe, textures: [src, tex], params: p, extra: nil, commands: commands, grid: (s, s))
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        copy(tex, to: buf, bytesPerPixel: 4, blit: blit)
        blit.endEncoding()
    }

    /// A node's first output from the last run that produced it (full size) and its type, or nil.
    func resultTexture(for id: UUID) -> (texture: MTLTexture, type: SocketType)? {
        result(id, 0)
    }

    /// An output (a group pin, a split component, any socket) from the last run that produced
    /// it, and its type (`.value` for a component), or nil. Only an output something reads,
    /// socket 0 or `previewSocket` has a texture.
    func resultTexture(for ref: OutputRef) -> (texture: MTLTexture, type: SocketType)? {
        guard let g = lastGraph,
              let r = EvaluationGraph(graph: g, owner: [:], outputAlias: lastAlias, splitOutputs: lastSplits)
                .resolve(ref) else { return nil }
        return result(r.node, r.index)
    }

    /// Whether the last `evaluate` ran the node that an output comes from.
    func didRun(_ ref: OutputRef) -> Bool {
        guard let g = lastGraph else { return false }
        let flat = EvaluationGraph(graph: g, owner: [:], outputAlias: lastAlias, splitOutputs: lastSplits)
        return flat.resolve(ref).map { ran.contains($0.node) } ?? false
    }

    private func result(_ id: UUID, _ index: Int) -> (texture: MTLTexture, type: SocketType)? {
        guard let n = lastGraph?.node(id), index < n.spec.outputs.count,
              let t = results[SocketKey(node: id, socket: index)] else { return nil }
        return (t, n.spec.outputs[index].type)
    }

    /// A 48x48 nearest-downsampled picture of a node's first output, from the last
    /// evaluation that ran it (valid once that command buffer has completed).
    func thumbnail(for id: UUID) -> CGImage? {
        guard let buf = thumbBuffers[id] else { return nil }
        let s = Self.thumbnailSize
        let data = Data(bytes(buf, count: s * s * 4))
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: s, height: s, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

extension NodeGraph {
    /// Every node, dependencies first (Output, if any, after its inputs).
    func fullEvaluationOrder() -> [UUID] {
        var order: [UUID] = []
        var seen = Set<UUID>()
        func visit(_ id: UUID) {
            if seen.contains(id) { return }
            seen.insert(id)
            guard let n = node(id) else { return }
            for l in incomingLinks(id) { visit(l.from) }
            order.append(id)
        }
        for n in nodes { visit(n.id) }
        return order
    }
}
