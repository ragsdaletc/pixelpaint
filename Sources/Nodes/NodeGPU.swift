import Foundation
import Metal
import simd

/// Metal device, queue, library and compute pipelines for node kernels. Independent of
/// `GPU.shared` so it works while the app skips its render setup (unit tests).
final class NodeGPU {
    static let shared: NodeGPU? = NodeGPU()
    static var isAvailable: Bool { shared != nil }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary

    private let lock = NSLock()
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var missing: Set<String> = []
    private var constants: [SIMD4<Float>: MTLTexture] = [:]

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: Bundle(for: NodeGPU.self)) else {
            return nil
        }
        self.device = device
        self.queue = queue
        self.library = library
    }

    /// The kernel for a node kind ("node_" + raw value), or nil if it isn't in the library.
    func pipeline(_ kind: NodeKind) -> MTLComputePipelineState? {
        pipeline(named: "node_" + kind.rawValue)
    }

    /// Any kernel by function name; nil (cached) if missing or it fails to build.
    func pipeline(named name: String) -> MTLComputePipelineState? {
        lock.lock()
        defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        if missing.contains(name) { return nil }
        guard let fn = library.makeFunction(name: name),
              let p = try? device.makeComputePipelineState(function: fn) else {
            missing.insert(name)
            return nil
        }
        pipelines[name] = p
        return p
    }

    /// A private texture node kernels can write and read.
    func makeTexture(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                            height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        return device.makeTexture(descriptor: desc)
    }

    /// A private read-only texture filled from bytes (blit from a shared buffer; waits).
    func makeTexture(width: Int, height: Int, format: MTLPixelFormat, bytes: UnsafeRawBufferPointer,
                     bytesPerRow: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                            height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .private
        guard let base = bytes.baseAddress,
              let tex = device.makeTexture(descriptor: desc),
              let buf = device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared),
              let cb = queue.makeCommandBuffer(),
              let blit = cb.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: buf, sourceOffset: 0, sourceBytesPerRow: bytesPerRow,
                  sourceBytesPerImage: bytesPerRow * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: tex, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return tex
    }

    /// A cached 1x1 rgba32Float texture holding v (unconnected inputs, missing maps).
    func constant(_ v: SIMD4<Float>) -> MTLTexture? {
        lock.lock()
        if let t = constants[v] {
            lock.unlock()
            return t
        }
        lock.unlock()
        var value = v
        let tex = withUnsafeBytes(of: &value) { raw in
            makeTexture(width: 1, height: 1, format: .rgba32Float, bytes: raw, bytesPerRow: 16)
        }
        lock.lock()
        constants[v] = tex
        lock.unlock()
        return tex
    }

    /// Default value of an unconnected input socket.
    static func defaultValue(_ type: SocketType) -> SIMD4<Float> {
        type == .color ? SIMD4<Float>(0, 0, 0, 1) : .zero
    }

    /// Scalar map without model maps: flat curvature, AO 1, island 0, covered.
    static let defaultScalar = SIMD4<Float>(0.5, 1, 0, 1)

    /// IEEE half-precision bits for f (round to nearest; NaN becomes infinity).
    static func halfBits(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        if bits & 0x7fff_ffff == 0 { return sign }
        let exp = Int((bits >> 23) & 0xff) - 127 + 15
        var mant = bits & 0x7f_ffff
        if exp >= 31 { return sign | 0x7c00 }
        if exp <= 0 {
            if exp < -10 { return sign }
            mant |= 0x80_0000
            let shift = UInt32(14 - exp)
            var h = mant >> shift
            if (mant >> (shift - 1)) & 1 != 0 { h += 1 }
            return sign | UInt16(h)
        }
        var h = (UInt32(exp) << 10) | (mant >> 13)
        if mant & 0x1000 != 0 { h += 1 }
        return sign | UInt16(h)
    }
}

extension SocketType {
    /// Type number used by node_convert and node_thumbnail.
    var gpuIndex: Int32 {
        switch self {
        case .value: return 0
        case .vector: return 1
        case .color: return 2
        }
    }
}

/// Per-node kernel parameters. Layout identical to `NodeParams` in NodeCommon.h
/// (float4 f[16]; int4 i[4]; uint4 info — 336 bytes); `bytes` serializes it. Slot rules
/// are documented in NodeCommon.h.
struct NodeParams: Equatable {
    var f = [SIMD4<Float>](repeating: .zero, count: 16)
    var i = [SIMD4<Int32>](repeating: .zero, count: 4)
    var info = SIMD4<UInt32>.zero

    static let byteCount = 336
    /// Int slots 0..11 are for params; slots 12 through 15 are reserved for the evaluator.
    static let paramIntSlots = 12
    /// Reserved slot: output pair base for kinds with more than two outputs (NODE_PAIR_BASE).
    static let pairBaseSlot = 14
    /// Reserved slot: element count of the extra buffer (NODE_EXTRA_COUNT).
    static let extraCountSlot = 15

    func int(_ slot: Int) -> Int32 { i[slot / 4][slot % 4] }

    mutating func setInt(_ slot: Int, _ v: Int32) {
        i[slot / 4][slot % 4] = v
    }

    /// The Metal struct's bytes.
    var bytes: [UInt8] {
        precondition(f.count == 16 && i.count == 4, "NodeParams needs exactly 16 f and 4 i slots")
        var out: [UInt8] = []
        out.reserveCapacity(Self.byteCount)
        for v in f { withUnsafeBytes(of: v) { out.append(contentsOf: $0) } }
        for v in i { withUnsafeBytes(of: v) { out.append(contentsOf: $0) } }
        withUnsafeBytes(of: info) { out.append(contentsOf: $0) }
        return out
    }

    /// Kinds whose kernels live in NodeKernels.metal and are packed here. Everything else
    /// packs in NodeParams+Generators.swift (generators) or NodeParams+Adjust.swift
    /// (adjust nodes and Image).
    static let coreKinds: Set<NodeKind> = [
        .uv, .position, .texel, .normal, .curvature, .ambientOcclusion, .islandID,
        .layerInput, .everythingBelow, .value, .color,
        .math, .vectorMath, .colorLerp, .mapRange, .clamp, .splitColor, .combineColor, .splitVector, .combineVector,
        .blend, .output
    ]

    /// UV mapping is listed under Adjust, but its kernel reads the generators' layout.
    private static func usesGeneratorSlots(_ kind: NodeKind) -> Bool {
        kind == .uvMapping || kind.spec.category == .generators
    }

    /// Params for a node's kernel. `info.x/y/z` are filled in by the evaluator.
    static func pack(_ node: GraphNode) -> NodeParams {
        if coreKinds.contains(node.kind) { return packCore(node) }
        if usesGeneratorSlots(node.kind) { return packGenerator(node) }
        return packAdjust(node)
    }

    /// Per-kind data for buffer(1) (ramp stops, palette colors). Empty for most kinds.
    static func extraData(for node: GraphNode, inputs: NodeInputs) -> [SIMD4<Float>] {
        if coreKinds.contains(node.kind) { return [] }
        if usesGeneratorSlots(node.kind) { return generatorExtraData(for: node, inputs: inputs) }
        return adjustExtraData(for: node, inputs: inputs)
    }

    private static func packCore(_ node: GraphNode) -> NodeParams {
        var p = packGeneric(node)
        if node.kind == .colorLerp {
            p.setInt(1, node.mixType == .value ? 1 : (node.mixType == .vector ? 2 : 0))
        }
        if node.kind == .blend {
            p.setInt(1, Int32(blendRawValue(node)))
        }
        return p
    }

    /// The BlendMode raw value of a Blend node's mode option (normal if unknown).
    static func blendRawValue(_ node: GraphNode) -> Int {
        if case .option(let name) = node.value("mode"),
           let mode = BlendMode.allCases.first(where: { String(describing: $0) == name }),
           mode != .replace, mode != .passthrough {
            return mode.rawValue
        }
        return BlendMode.normal.rawValue
    }

    /// Only `info.w` (seed) filled.
    static func infoOnly(_ node: GraphNode) -> NodeParams {
        var p = NodeParams()
        if node.kind.spec.params.contains(where: { $0.name == "seed" }), case .int(let s) = node.value("seed") {
            p.info.w = UInt32(clamping: max(0, s))
        }
        return p
    }

    /// The standard layout: float/vector/color params to f slots and int/bool/option params
    /// to int slots, each in spec order; seed to info.w. Slots follow the spec's default
    /// types, so a param always lands in the same slot.
    static func packGeneric(_ node: GraphNode) -> NodeParams {
        var p = infoOnly(node)
        p.packGenericSlots(params: node.kind.spec.params) { node.value($0) }
        return p
    }

    /// The packing loop of `packGeneric(_:)` for an explicit param list (tests use it
    /// without a catalog kind). Values missing from `values` read as the spec default.
    static func packGeneric(params: [ParamSpec], values: [String: NodeValue]) -> NodeParams {
        var p = NodeParams()
        p.packGenericSlots(params: params) { name in
            values[name] ?? params.first(where: { $0.name == name })?.defaultValue ?? .float(0)
        }
        return p
    }

    private mutating func packGenericSlots(params: [ParamSpec], valueOf: (String) -> NodeValue) {
        var fi = 0
        var ii = 0
        for spec in params where spec.name != "seed" {
            let value = valueOf(spec.name)
            switch spec.defaultValue {
            case .float, .vector, .color:
                if fi < 16 { f[fi] = Self.floatSlot(value, default: spec.defaultValue) }
                fi += 1
            case .int, .bool, .option:
                if ii < Self.paramIntSlots { setInt(ii, Self.intSlot(value, spec: spec)) }
                ii += 1
            case .ramp, .layer, .palette, .image:
                break
            }
        }
    }

    private static func floatSlot(_ v: NodeValue, default d: NodeValue) -> SIMD4<Float> {
        switch v {
        case .float(let x): return SIMD4<Float>(x, 0, 0, 0)
        case .int(let x): return SIMD4<Float>(Float(x), 0, 0, 0)
        case .vector(let x): return SIMD4<Float>(x.x, x.y, x.z, 0)
        case .color(let c): return c
        default:
            if case .float = d { return .zero }
            return floatSlot(d, default: .float(0))
        }
    }

    private static func intSlot(_ v: NodeValue, spec: ParamSpec) -> Int32 {
        switch v {
        case .int(let x): return Int32(clamping: x)
        case .bool(let b): return b ? 1 : 0
        case .float(let x): return Int32(clamping: Int(x.rounded()))
        case .option: return Int32(optionIndex(v, spec: spec))
        default: return 0
        }
    }

    /// Index of an option value in the param's options; unknown names give the default's index.
    static func optionIndex(_ v: NodeValue, spec: ParamSpec) -> Int {
        if case .option(let name) = v, let i = spec.options.firstIndex(of: name) { return i }
        if case .option(let name) = spec.defaultValue, let i = spec.options.firstIndex(of: name) { return i }
        return 0
    }
}
