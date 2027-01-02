import Foundation
import simd
import Metal

struct MeshModifier: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case curve = "Curve", simple = "Simple Deform"
        case boolean = "Boolean"
        case remesh = "Remesh"
        case decimate = "Decimate"
        case subdivision = "Subdivision surface"
        case solidify = "Solidify", bevel = "Bevel"
        case mirror = "Mirror"
        case array = "Array"
    }
    var kind: Kind
    var operandID: UUID?
    var operation: SolidOperation?
    var resolution: Int?
    var smoothingPasses: Int?
    var remainingPercent: Float?
    var detailPreview: Bool?
    var lockBorder: Bool?
    var hideTool: Bool?
    var id = UUID()
    var enabled = true
    var exportEnabled:Bool?
    var axis = 0
    var distance: Float = 1.25
    var count = 2
    var angle: Float = 360
    var radial = false
    var arrayPath: CurvePath?
    var fitPath:Bool?
    var groupName:String?
    var style:DeformStyle?
    var pathObjectID: UUID?
    var arrayControls: [SIMD3<Float>]?
    var alignPath: Bool?
    var usePath: Bool?
    var weld = true
    var caps = true
    var clip = true
    var threshold: Float = 0.0001
    var flipSide = false
    var segments = 1
    var exportLevel = 2
    var profile: Float = 0.42

    init(kind: Kind) {
        self.kind = kind
        if kind == .curve { distance = 0 }
        if kind == .simple { angle = 45; distance = 0.5 }
        if kind == .solidify { distance = 0.05; profile = 0 }
        if kind == .bevel { distance = 0.02; angle = 30 }
        if kind == .mirror { distance = 0 }
    }

    func generate(_ input: MeshData, exporting: Bool, operand: MeshData? = nil) throws -> MeshData {
        guard let item = input.objects.first, (0...2).contains(axis), distance.isFinite,
              angle.isFinite, profile.isFinite else { throw ModelingError.invalid("Invalid modifier parameters.") }
        let direction = item.rotation.act(TransformGizmo.axes[axis])
        switch kind {
        case .curve, .simple: return try (item.isPath ? input.densePath() : input).deformed(self)
        case .boolean, .decimate, .remesh: return try input.solidEdit(self,operand:operand)
        case .subdivision:
            let levels = exporting ? exportLevel : segments
            guard (0...4).contains(levels) else { throw ModelingError.invalid("Invalid subdivision level.") }
            var result = input
            for _ in 0..<levels { result = try result.subdividedSurface() }
            return result
        case .solidify: return try input.solidified(self)
        case .bevel: return try input.beveled(self)
        case .mirror:
            return try item.isPath ? input.mirroredPath(axis: direction, settings: self) : input.mirrored(axis: direction, settings: self)
        case .array:
            guard (1...128).contains(count) else { throw ModelingError.invalid("Invalid array count.") }
            try input.checkGrowth(count)
            var result = input
            if usePath == true, let path = arrayPath {
                let center = input.modifierOrigin
                let frames = try path.spatialLocations(count,controls:arrayControls)
                let first = frames[0].0
                for (n,frame) in frames.enumerated() {
                    if n > 0 { result.appendItem(item,from:input) }
                    let offset = pathObjectID == nil ? item.rotation.act(frame.0-first)*distance : frame.0-center
                    let tangent = pathObjectID == nil ? item.rotation.act(frame.1) : frame.1
                    let spin = simd_quatf(from:direction,to:tangent)
                    let start = n*input.vertices.count
                    for (i,v) in input.vertices.enumerated() {
                        var position = v.position
                        if alignPath == true {
                            position = center + spin.act(position-center)
                            result.vertices[start+i].normal = spin.act(v.normal)
                        }
                        result.vertices[start+i].position = position+offset
                    }
                }
            } else if radial {
                let center = input.modifierOrigin
                let offset = item.rotation.act(TransformGizmo.axes[(axis+1)%3])*distance
                let divisor = abs(angle) == 360 ? count : count-1
                for n in 0..<count {
                    if n > 0 { result.appendItem(item,from:input) }
                    let spin = simd_quatf(angle: angle * (.pi/180) * Float(n)/Float(max(1,divisor)), axis:direction)
                    let start = n*input.vertices.count
                    for (i,v) in input.vertices.enumerated() {
                        result.vertices[start+i].position = center + spin.act(v.position-center+offset)
                        result.vertices[start+i].normal = spin.act(v.normal)
                    }
                }
            } else {
                for n in 1..<count {
                    result.appendItem(item, from: input, offset: direction * (Float(n)*distance))
                }
            }
            result.collapseCopies()
            return result
        }
    }
}

extension MeshData {
    var hasModifiers: Bool { objects.contains { $0.modifiers?.contains(where: { $0.enabled }) == true } }

    func checkGrowth(_ factor: Int) throws {
        guard indices.count <= 1_500_000/factor, vertices.count <= 1_000_000/factor else {
            throw ModelingError.invalid("Modifier exceeds the preview budget. Reduce count, segments or levels.")
        }
    }

    mutating func collapseCopies() {
        var item = objects[0]
        let copies = objects.count
        if copies > 1 {
            item.combineCornerData(objects,mesh:self)
        }
        if item.isPath {
            let starts = objects.flatMap { $0.pathStrips.map(\.lowerBound) }
            item.pathBreaks = starts.count > 1 ? Array(starts.dropFirst()) : nil
        }
        item.vertices = vertices.indices
        item.indices = indices.indices
        objects = [item]
    }

    // Each evaluation starts from the saved cage. Applying a prefix bakes only that
    // object's prefix and keeps every later modifier attached to the new cage.
    func evaluated(exporting: Bool = false, applying: (index: Int, through: Int)? = nil) throws -> MeshData {
        if exporting {
            var copy = self
            for i in objects.indices {
                copy.objects[i].modifiers = objects[i].modifiers?.map { original in
                    var modifier = original
                    modifier.enabled = original.exportEnabled ?? original.enabled
                    return modifier
                }
            }
            return try copy.evaluateStack(exporting:true,applying:nil)
        }
        return try evaluateStack(exporting:false,applying:applying)
    }

    private func evaluateStack(exporting:Bool, applying:(index:Int,through:Int)?) throws -> MeshData {
        guard applying != nil || hasModifiers else { return self }
        var out = MeshData()
        out.materialNames = materialNames
        out.hasUVs = hasUVs
        out.imported = imported
        // Empty placeholders keep viewport picking aligned with base object indices.
        // Applying a modifier always keeps the original tool mesh.
        let suppressed = Set(objects.flatMap { obj in
            (obj.modifiers ?? []).compactMap { m -> UUID? in
                guard m.kind == .boolean, m.enabled, m.hideTool != false, m.operandID != obj.id else { return nil }
                return m.operandID
            }
        })
        for (i,item) in objects.enumerated() {
            if applying == nil && suppressed.contains(item.id) {
                var placeholder = item
                let v = out.vertices.count, t = out.indices.count
                placeholder.vertices = v..<v
                placeholder.indices = t..<t
                placeholder.modifiers = nil
                out.objects.append(placeholder)
                continue
            }
            let stack = item.modifiers ?? []
            if stack.isEmpty || item.group || (applying != nil && applying?.index != i) {
                out.appendItem(item,from:self)
                continue
            }
            var part = MeshData()
            part.materialNames = materialNames
            part.hasUVs = hasUVs
            part.appendItem(item,from:self)
            part.objects[0].parent = nil
            part.objects[0].modifiers = nil
            let center = part.modifierOrigin
            part.objects[0].origin = center
            let limit = applying.map { $0.through+1 } ?? stack.count
            for var modifier in stack.prefix(limit) where modifier.enabled && (!item.isPath || modifier.kind.worksOnPaths) {
                if modifier.kind == .curve || (modifier.kind == .array && modifier.usePath == true) {
                    let id = modifier.pathObjectID
                    if let source = objects.first(where: { $0.id == id && $0.id != item.id && $0.liveCurve == true }),
                       let recipe = source.curveRecipe {
                        let local = recipe.spatial ?? recipe.path.points.map { recipe.path.world($0) }
                        let transform = source.transform ?? ObjectTransform(matrix_identity_float3x3,.zero)
                        modifier.arrayPath = recipe.path
                        modifier.arrayControls = local.map { transform.linear * $0 + transform.offset }
                    } else {
                        if modifier.kind == .curve {
                            if applying != nil { throw ModelingError.invalid("Choose a live curve before applying.") }
                            continue
                        }
                        modifier.pathObjectID = nil
                    }
                }
                var tool: MeshData?
                if modifier.kind == .boolean {
                    guard let id = modifier.operandID, id != item.id,
                          let other = objects.first(where: { $0.id == id && !$0.group }) else { continue }
                    var source = MeshData()
                    source.materialNames = materialNames
                    source.appendItem(other,from:self)
                    source.objects[0].parent = nil
                    source.objects[0].modifiers = nil
                    tool = source
                }
                part = try modifier.generate(part, exporting: exporting, operand:tool)
                try part.checkGrowth(1)
                guard part.validScene(), part.validQuads() else { throw ModelingError.invalid("Modifier generated an invalid mesh.") }
            }
            var generated = part.objects[0]
            generated.parent = item.parent
            if limit < stack.count { generated.modifiers = Array(stack.dropFirst(limit)) }
            out.appendItem(generated,from:part)
            if out.indices.count > indices.count + 1_500_000 { throw ModelingError.invalid("Reduce the total modifier count.") }
        }
        guard !out.indices.isEmpty || out.objects.contains(where: { $0.isPath && !$0.vertices.isEmpty }) else { throw ModelingError.invalid("Keep at least one object visible. Check Boolean tools.") }
        out.computeTangents()
        return out
    }
}

final class GeneratedMesh {
    let mesh: MeshData
    let vertices: MTLBuffer
    let indices: MTLBuffer
    lazy var topology = EditTopology(mesh)
    lazy var wires: MTLBuffer? = {
        let ids = topology.wireIndices
        guard !ids.isEmpty else { return nil }
        return GPU.shared.device.makeBuffer(bytes: ids, length: ids.count*4, options: .storageModeShared)
    }()
    init(_ mesh: MeshData) throws {
        let gpu = GPU.shared.device
        guard let vb = gpu.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride,options: .storageModeShared),
              let ib = mesh.indices.isEmpty ? gpu.makeBuffer(length: 4, options: .storageModeShared) : gpu.makeBuffer(bytes: mesh.indices, length: mesh.indices.count*4,options: .storageModeShared)
        else { throw ModelingError.invalid("Not enough GPU memory for modifiers.") }
        self.mesh = mesh
        vertices = vb
        indices = ib
    }
}

extension ModelEdit {
    func changeModifiers(_ index: Int, apply: Int? = nil, update: (inout [MeshModifier]) -> Void) {
        previewModifier(index, nil)
        guard !busy, doc.mesh.objects.indices.contains(index), !doc.mesh.objects[index].group else { return }
        releaseIdle()
        var mesh = doc.mesh
        var stack = mesh.objects[index].modifiers ?? []
        update(&stack)
        mesh.objects[index].modifiers = stack.isEmpty ? nil : stack
        do {
            if let apply {
                guard stack.indices.contains(apply) else { return }
                guard !mesh.objects[index].isPath else { throw ModelingError.invalid("Sweep the curve to a mesh before applying modifiers.") }
                for m in stack.prefix(apply+1) where m.enabled && m.kind == .boolean {
                    guard mesh.objects.contains(where: { $0.id == m.operandID && !$0.group && $0.id != mesh.objects[index].id }) else {
                        throw ModelingError.invalid("Choose a Boolean tool before applying.")
                    }
                }
                mesh = try mesh.evaluated(applying: (index,apply))
                // The points can't describe the applied shape, so a curve becomes a mesh.
                mesh.objects[index].liveCurve = nil
                mesh.objects[index].curveRecipe = nil
                mesh.objects[index].curveMaterial = nil
            }
            _ = try mesh.evaluated()
            doc.changeScene { $0.mesh = mesh }
            if apply != nil { topology = EditTopology(mesh) }
            mode = .object
            selection = [index]
        } catch ModelingError.invalid(let reason) { doc.errorMessage = reason }
        catch { doc.errorMessage = "Unable to evaluate modifiers." }
    }
}
