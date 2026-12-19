import Foundation
import simd
import Metal

struct MeshModifier: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case subdivision = "Subdivision surface"
        case solidify = "Solidify", bevel = "Bevel"
        case mirror = "Mirror"
        case array = "Array"
    }
    var kind: Kind
    var id = UUID()
    var enabled = true
    var axis = 0
    var distance: Float = 1.25
    var count = 2
    var angle: Float = 360
    var radial = false
    var arrayPath: CurvePath?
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
        if kind == .solidify { distance = 0.05; profile = 0 }
        if kind == .bevel { distance = 0.02; angle = 30 }
        if kind == .mirror { distance = 0 }
    }

    func generate(_ input: MeshData, exporting: Bool) throws -> MeshData {
        guard let item = input.objects.first, (0...2).contains(axis), distance.isFinite,
              angle.isFinite, profile.isFinite else { throw ModelingError.invalid("Invalid modifier parameters.") }
        let direction = item.rotation.act(TransformGizmo.axes[axis])
        switch kind {
        case .subdivision:
            let levels = exporting ? exportLevel : segments
            guard (0...4).contains(levels) else { throw ModelingError.invalid("Invalid subdivision level.") }
            var result = input
            for _ in 0..<levels { result = try result.subdividedSurface() }
            return result
        case .solidify: return try input.solidified(self)
        case .bevel: return try input.beveled(self)
        case .mirror:
            return try input.mirrored(axis: direction, settings: self)
        case .array:
            guard (1...128).contains(count) else { throw ModelingError.invalid("Invalid array count.") }
            try input.checkGrowth(count)
            var result = input
            if usePath == true, let path = arrayPath {
                let center = input.modifierOrigin
                let frames = try path.locations(count)
                let first = frames[0].0
                for (n,frame) in frames.enumerated() {
                    if n > 0 { result.appendItem(item,from:input) }
                    let offset = item.rotation.act(path.world(frame.0-first))*distance
                    let tangent = item.rotation.act(path.world(frame.1))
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
        item.vertices = vertices.indices
        item.indices = indices.indices
        objects = [item]
    }

    // Each evaluation starts from the saved cage. Applying a prefix bakes only that
    // object's prefix and keeps every later modifier attached to the new cage.
    func evaluated(exporting: Bool = false, applying: (index: Int, through: Int)? = nil) throws -> MeshData {
        guard applying != nil || hasModifiers else { return self }
        var out = MeshData()
        out.materialNames = materialNames
        out.hasUVs = hasUVs
        out.imported = imported
        for (i,item) in objects.enumerated() {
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
            for modifier in stack.prefix(limit) where modifier.enabled {
                part = try modifier.generate(part, exporting: exporting)
                try part.checkGrowth(1)
                guard part.validScene(), part.validQuads() else { throw ModelingError.invalid("Modifier generated an invalid mesh.") }
            }
            var generated = part.objects[0]
            generated.parent = item.parent
            if limit < stack.count { generated.modifiers = Array(stack.dropFirst(limit)) }
            out.appendItem(generated,from:part)
            if out.indices.count > indices.count + 1_500_000 { throw ModelingError.invalid("Reduce the total modifier count.") }
        }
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
              let ib = gpu.makeBuffer(bytes: mesh.indices, length: mesh.indices.count*4,options: .storageModeShared)
        else { throw ModelingError.invalid("Not enough GPU memory for modifiers.") }
        self.mesh = mesh
        vertices = vb
        indices = ib
    }
}

extension ModelEdit {
    func changeModifiers(_ index: Int, apply: Int? = nil, update: (inout [MeshModifier]) -> Void) {
        guard !busy, doc.mesh.objects.indices.contains(index), !doc.mesh.objects[index].group else { return }
        releaseIdle()
        var mesh = doc.mesh
        var stack = mesh.objects[index].modifiers ?? []
        update(&stack)
        mesh.objects[index].modifiers = stack.isEmpty ? nil : stack
        do {
            if let apply {
                guard stack.indices.contains(apply) else { return }
                mesh = try mesh.evaluated(applying: (index,apply))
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
