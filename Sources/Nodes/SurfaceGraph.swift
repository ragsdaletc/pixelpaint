import Metal
import simd
import Foundation

extension GraphNode {
    var isSurfaceInput:Bool {
        (kind == .position || kind == .normal || kind.requiresAnalysis) && params["_surface"] == .bool(true)
    }
}

// Six affine rows shared by the UV bake and live mesh shading. Positions use
// inverse object transforms, normals use the transpose. Match the Z-up gizmo.
struct SurfaceFrame {
    let rows:[SIMD4<Float>]
    init(_ mesh:MeshData,_ item:SceneItem,unit:Float = 1) {
        let transform = item.transform ?? ObjectTransform(matrix_identity_float3x3,.zero)
        let matrix = abs(transform.linear.determinant) > 1e-12 ? transform.linear : matrix_identity_float3x3
        let inverse = matrix.inverse
        var lo = SIMD3<Float>(repeating:.infinity), hi = -lo
        for i in item.vertices where mesh.vertices.indices.contains(i) {
            let p = inverse * (mesh.vertices[i].position-transform.offset)
            lo = simd_min(lo,p)
            hi = simd_max(hi,p)
        }
        let axes:[SIMD3<Float>] = [[1,0,0],[0,0,-1],[0,1,0]]
        var result = [SIMD4<Float>]()
        for axis in axes {
            let range = simd_dot(hi-lo,simd_abs(axis))
            if !range.isFinite || range < 1e-7 { result.append([0,0,0,0.5]); continue }
            let v = inverse.transpose * axis
            let start = min(simd_dot(lo,axis),simd_dot(hi,axis))
            result.append(SIMD4(v*unit,-start-simd_dot(v,transform.offset))/range)
        }
        rows = result + axes.map { SIMD4(matrix * $0,0) }
    }
}

// Capture just the UV textures entering a live branch. The rest of the
// evaluator (including its large scratch pool) can still be evicted.
struct SurfaceGraph {
    let expanded:EvaluationGraph
    let dynamic:Set<UUID>
    let textures:[OutputRef:MTLTexture]
    var graph:NodeGraph { expanded.graph }

    init?(_ expanded:EvaluationGraph, texture:(OutputRef)->MTLTexture?) {
        let g = expanded.graph
        let roots = Set(g.nodes.filter(\.isSurfaceInput).map(\.id))
        guard !roots.isEmpty else { return nil }
        self.expanded = expanded
        let live = g.affectedNodes(roots)
        dynamic = live
        var inputs = [OutputRef:MTLTexture]()
        for link in g.links where live.contains(link.to) && !live.contains(link.from) {
            let key = OutputRef(node:link.from,socket:link.fromSocket)
            inputs[key] = texture(key)
        }
        textures = inputs
    }

    func output(_ index:Int)->NodeLink? {
        guard let id = graph.outputNode?.id else { return nil }
        return graph.link(into:id,socket:NodeCatalog.outputChannels[index])
    }

    func drives(_ index:Int)->Bool {
        guard let link = output(index) else { return false }
        return dynamic.contains(link.from)
    }

    func inspected(_ inspect:NodeInspect)->OutputRef? {
        guard let name = inspect.socket ?? graph.node(inspect.node)?.spec.outputs.first?.name,
              let resolved = expanded.resolve(OutputRef(node:inspect.node,socket:name)),
              dynamic.contains(resolved.node), let node = graph.node(resolved.node) else { return nil }
        return OutputRef(node:node.id,socket:node.spec.outputs[resolved.index].name)
    }
}

// Instructions use one register each. Only supported pointwise operations
// propagate the surface domain. Neighborhood filters need a texture domain.
final class SurfaceProgram {
    typealias V = SIMD4<Float>
    enum Failure:Error { case unsupported(String), capacity, unavailable }
    enum Op:Int {
        case literal, sample, position, normal, convert, component, combine, math, vector,
             mix, blend, range, clamp, gradient, invert, levels, ramp, layer, store, inspect, hsv, threshold, posterize, curvature, ao
    }
    private(set) var analysisKinds = Set<NodeKind>()
    private(set) var code = [V]()
    private(set) var textures = [MTLTexture]()
    private var memo = [UUID:[OutputRef:Int]]()
    private var visiting = Set<OutputRef>()
    private var constants = [V:Int]()
    private var sampled = [Int:Int]()
    private var count = 0
    private var ramps = [V]()
    private var patches = [Int]()

    private func emit(_ op:Op,_ args:[Int] = [],_ config:V = .zero,_ data:[V] = []) throws -> Int {
        guard count < 64 else { throw Failure.capacity }
        var indices = V.zero
        for (i,r) in args.prefix(4).enumerated() { indices[i] = Float(r) }
        code.append(V(Float(op.rawValue),config.x,config.y,config.z))
        code.append(indices)
        code.append(V(config.w,0,0,0))
        for i in 0..<5 { code.append(i < data.count ? data[i] : .zero) }
        count += 1
        return count-1
    }

    private func constant(_ v:V)throws -> Int {
        if let r = constants[v] { return r }
        let r = try emit(.literal,[],.zero,[v])
        constants[v] = r
        return r
    }

    private func sample(_ texture:MTLTexture)throws -> Int {
        let i = textures.firstIndex { $0 === texture } ?? textures.count
        if let r = sampled[i] { return r }
        guard i < 16 else { throw Failure.capacity }
        if i == textures.count { textures.append(texture) }
        let r = try emit(.sample,[],V(Float(i),0,0,0))
        sampled[i] = r
        return r
    }

    private func input(_ s:SurfaceGraph,_ layer:UUID,_ link:NodeLink,_ type:SocketType)throws -> Int {
        let ref = OutputRef(node:link.from,socket:link.fromSocket)
        guard let src = s.graph.node(link.from),
              let from = src.spec.outputs.first(where:{ $0.name == link.fromSocket })?.type else { throw Failure.unavailable }
        let r = try evaluate(s,layer,ref)
        if from == type { return r }
        return try emit(.convert,[r],V(Float(from.gpuIndex),Float(type.gpuIndex),0,0))
    }

    private func evaluate(_ s:SurfaceGraph,_ layer:UUID,_ ref:OutputRef)throws -> Int {
        if let r = memo[layer]?[ref] { return r }
        guard visiting.insert(ref).inserted, visiting.count <= 64 else { throw Failure.capacity }
        defer { visiting.remove(ref) }
        guard let node = s.graph.node(ref.node), let index = node.spec.outputs.firstIndex(where:{ $0.name == ref.socket }) else { throw Failure.unavailable }
        if !s.dynamic.contains(node.id) {
            guard let t = s.textures[ref] else { throw Failure.unavailable }
            return try sample(t)
        }
        if node.kind == .switcher {
            let pick = node.spec.inputs[Int(NodeParams.pack(node).int(0))]
            let r = try s.graph.link(into:node.id,socket:pick.name).map { try input(s,layer,$0,pick.type) }
                ?? constant(node.inputDefault(pick.name))
            memo[layer,default:[:]][ref] = r
            return r
        }
        let op:Op
        switch node.kind {
        case .position: op = .position
        case .normal: op = .normal
        case .curvature: op = .curvature; analysisKinds.insert(.curvature)
        case .ambientOcclusion: op = .ao; analysisKinds.insert(.ambientOcclusion)
        case .splitVector,.splitColor: op = .component
        case .combineVector,.combineColor: op = .combine
        case .math: op = .math
        case .vectorMath: op = .vector
        case .colorLerp: op = .mix
        case .blend: op = .blend
        case .mapRange: op = .range
        case .clamp: op = .clamp
        case .gradient: op = .gradient
        case .invert: op = .invert
        case .levels: op = .levels
        case .colorRamp: op = .ramp
        case .hsvAdjust: op = .hsv
        case .threshold: op = .threshold
        case .posterize: op = .posterize
        default: throw Failure.unsupported(node.spec.label)
        }
        var args = [Int]()
        for socket in node.spec.inputs {
            if let link = s.graph.link(into:node.id,socket:socket.name) {
                args.append(try input(s,layer,link,socket.type))
            } else { args.append(try constant(node.inputDefault(socket.name))) }
        }
        let p = NodeParams.pack(node)
        var cfg = V(Float(p.int(0)),Float(p.int(1)),Float(p.int(2)),Float(index))
        if op == .ramp, case .ramp(let stops) = node.value("ramp") {
            let extra = NodeParams.rampData(stops)
            cfg.x = Float(ramps.count)
            cfg.y = Float(extra.count/2)
            patches.append(code.count)
            ramps += extra
        }
        let result = try emit(op,args,cfg,p.f)
        memo[layer,default:[:]][ref] = result
        return result
    }

    func inspect(_ s:SurfaceGraph,_ selection:NodeInspect)throws {
        guard let ref = s.inspected(selection), let node = s.graph.node(ref.node),
              let type = node.spec.outputs.first(where:{ $0.name == ref.socket })?.type else { return }
        let r = try evaluate(s,selection.layer,ref)
        let display:Float = node.kind == .normal ? 3 : Float(type.gpuIndex)
        _ = try emit(.inspect,[r],V(display,0,0,0))
    }

    /// Where Mask is among the Output node's inputs.
    private static let mask = NodeCatalog.outputChannels.count-1

    func compose(_ material:PaintMaterial,_ graphs:[UUID:SurfaceGraph])throws {
        for (i,ch) in Channel.allCases.enumerated() {
            guard graphs.contains(where:{ id,s in
                guard let layer = material.layers.find(id), layer.visible, layer.enabledChannels.contains(ch) else { return false }
                return s.drives(i) || (s.drives(Self.mask) && (s.output(i) != nil || layer.displayImage(ch) != nil))
            }) else { continue }
            if ch == .height { throw Failure.unsupported("Height to normal") }
            if ch == .normal { throw Failure.unsupported("A normal map") }
            if let r = try stack(material.layers,material,graphs,i,ch) {
                _ = try emit(.store,[r],V(Float(i),0,0,0))
            }
        }
    }

    private func stack(_ tree:[LayerNode],_ m:PaintMaterial,_ graphs:[UUID:SurfaceGraph],_ i:Int,_ ch:Channel,
                       baseLayer:Int? = nil,opacity:Float = 1,outer:Int? = nil)throws -> Int? {
        var dst = baseLayer
        for layer in tree.reversed() where layer.visible && layer.enabledChannels.contains(ch) {
            let cb = layer.blend(for:ch)
            let alpha = layer.opacity * cb.opacity * opacity
            guard alpha > 0 else { continue }
            let id = layer.id
            let s = graphs[id]
            let live = m.livePaint[id]
            let src:Int
            if layer.isGroup {
                if cb.mode == .passthrough {
                    let inherited = try layer.resolvedMask.map { try sample($0.gpuTexture()) } ?? outer
                    dst = try stack(layer.children,m,graphs,i,ch,baseLayer:dst,opacity:alpha,outer:inherited)
                    continue
                }
                guard let group = try stack(layer.children,m,graphs,i,ch) else { continue }
                src = group
            } else if layer.adjustment != nil { throw Failure.unsupported("Adjustment layer") }
            else if let s, let link = s.output(i), s.drives(i) || s.drives(Self.mask) {
                src = try input(s,id,link,ch.isColor ? .color : .value)
            } else if let t = live?.channels[ch] ?? layer.displayImage(ch)?.gpuTexture() {
                src = try sample(t)
            } else { continue }
            var mask:Int
            if let s,let link = s.output(Self.mask), s.drives(Self.mask) || (!layer.hasPaintSource && s.drives(i)) {
                mask = try input(s,id,link,.value)
            } else if let t = live?.mask ?? layer.resolvedMask?.gpuTexture() { mask = try sample(t) }
            else { mask = try constant(V(repeating:1)) }
            if let outer { mask = try emit(.math,[mask,outer],V(2,0,0,0)) }
            let base = try dst ?? constant(.zero)
            let flags = (layer.isGroup ? 1 : 0) + (layer.adjustsStack ? 2 : 0)
            dst = try emit(.layer,[base,src,mask],V(Float(cb.mode.rawValue),alpha,ch.isColor ? 1 : 0,Float(flags)))
        }
        return dst
    }

    func words()->[V] {
        var result = code
        for i in patches { result[i].y += Float(code.count) }
        return result + ramps
    }

    private var storage:MTLBuffer?

    func bind(_ enc:MTLRenderCommandEncoder,frame:SurfaceFrame?,empty:MTLTexture,scene:MTLBuffer? = nil,owner:Int = 0) {
        var header = [V](repeating:.zero,count:7)
        if let scene { enc.setFragmentBuffer(scene,offset:0,index:5) }
        else { enc.setFragmentBytes(&header[0],length:16,index:5) }
        header[0].y = Float(owner)
        if let frame, count > 0 {
            if storage == nil {
                storage = words().withUnsafeBytes { GPU.shared.device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared) }
            }
            if let buffer = storage {
                header[0].x = Float(count)
                header.replaceSubrange(1...6,with:frame.rows)
                enc.setFragmentBuffer(buffer,offset:0,index:4)
            }
        }
        if header[0].x == 0 { enc.setFragmentBytes(&header[0],length:16,index:4) }
        header.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:3) }
        for i in 0..<16 { enc.setFragmentTexture(i < textures.count ? textures[i] : empty,index:8+i) }
    }
}
