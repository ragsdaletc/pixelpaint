import Foundation
import simd

enum SolidOperation: Int32, Codable, CaseIterable {
    case difference, union, intersection
    var title: String {
        switch self {
        case .difference: return "Difference"
        case .union: return "Union"
        case .intersection: return "Intersection"
        }
    }
}

// Subdivision emits per-face corners. Reconnect only identical attributes
// within the same material before classifying open borders for reduction.
private struct ReductionCorner: Hashable {
    let p, n: SIMD3<Float>
    let uv: SIMD2<Float>
}

extension MeshData {
    // Preserve material boundaries even when the importer shared vertices across slots.
    private func withGeometry<T>(weld: Bool = false, _ body: (PPGeometry) throws -> T) throws -> T {
        try checkGrowth(1)
        var floats = [Float](), ids = [UInt32]()
        for sub in submeshes {
            var map = [UInt32:UInt32]()
            var shared = [ReductionCorner:UInt32]()
            for i in sub.indexStart..<(sub.indexStart+sub.indexCount) {
                let key = indices[i]
                if let id = map[key] { ids.append(id); continue }
                let v = vertices[Int(key)], p = v.position, n = v.normal
                let id = UInt32(floats.count/9)
                if weld {
                    let corner = ReductionCorner(p:p,n:n,uv:v.uv)
                    if let match = shared[corner] {
                        map[key] = match
                        ids.append(match)
                        continue
                    }
                    shared[corner] = id
                }
                map[key] = id
                ids.append(id)
                floats += [p.x,p.y,p.z,n.x,n.y,n.z,v.uv.x,v.uv.y,Float(sub.materialIndex)]
            }
        }
        guard !ids.isEmpty, floats.allSatisfy({ $0.isFinite }) else {
            throw ModelingError.invalid("Check the mesh for empty or invalid geometry.")
        }
        return try floats.withUnsafeMutableBufferPointer { v in
            try ids.withUnsafeMutableBufferPointer { i in
                try body(PPGeometry(vertices:v.baseAddress,indices:i.baseAddress,
                                    vertexCount:Int32(v.count/9),indexCount:Int32(i.count)))
            }
        }
    }

    func solidEdit(_ modifier: MeshModifier, operand: MeshData?) throws -> MeshData {
        var output = PPGeometry()
        defer { pp_release_geometry(output) }
        let status = try withGeometry(weld:modifier.kind == .decimate) { input -> Int32 in
            if modifier.kind == .remesh {
                let resolution = modifier.resolution ?? 24, passes = modifier.smoothingPasses ?? 1
                guard (8...64).contains(resolution), (0...4).contains(passes) else {
                    throw ModelingError.invalid("Use 8–64 voxels and 0–4 smoothing passes.")
                }
                return pp_remesh(input,Int32(resolution),Int32(passes),&output)
            }
            if modifier.kind == .decimate {
                let percent = modifier.remainingPercent ?? 50
                guard (1...100).contains(percent) else { throw ModelingError.invalid("Use a percentage from 1 to 100.") }
                return pp_decimate(input,percent/100,modifier.lockBorder == false ? 0 : 1,&output)
            }
            guard let operand else { throw ModelingError.invalid("Choose another mesh as the Boolean tool.") }
            let operation = modifier.operation ?? .difference
            return try operand.withGeometry { pp_boolean(input,$0,operation.rawValue,&output) }
        }
        switch status {
        case 0: break
        case 2: throw ModelingError.invalid("The result would be empty. Check the operation and object positions.")
        case 3: throw ModelingError.invalid("Result exceeds the preview budget. Reduce detail first.")
        default: throw ModelingError.invalid("Use closed meshes with outward-facing normals. Check for holes and non-manifold edges.")
        }
        var result = self
        result.vertices = []
        result.indices = []
        result.submeshes = []
        result.quads = []
        var slots = [Int]()
        for i in 0..<Int(output.vertexCount) {
            let p = output.vertices.advanced(by:i*9)
            let n = SIMD3<Float>(p[3],p[4],p[5])
            let normal = simd_length_squared(n) > 1e-12 ? simd_normalize(n) : SIMD3<Float>(0,1,0)
            result.vertices.append(Vertex(position:SIMD3(p[0],p[1],p[2]),normal:normal,uv:SIMD2(p[6],p[7])))
            slots.append(Int(p[8].rounded()))
        }
        var batches = [Int:[UInt32]]()
        for i in stride(from:0,to:Int(output.indexCount),by:3) {
            let slot = slots[Int(output.indices[i])]
            batches[slot,default:[]] += [output.indices[i],output.indices[i+1],output.indices[i+2]]
        }
        for slot in batches.keys.sorted() {
            let ids = batches[slot]!
            result.submeshes.append(Submesh(indexStart:result.indices.count,indexCount:ids.count,materialIndex:slot))
            result.indices += ids
        }
        if modifier.kind == .remesh {
            // Projection walks each object's corner range. The original cage's
            // ranges no longer describe the voxel surface.
            result.collapseCopies()
            let unwrapped = AutoUV.generate(result,textureSize:2048)
            result.vertices = unwrapped.vertices
            result.indices = unwrapped.indices
            result.hasUVs = true
        }
        result.objects[0].rimLayers = nil
        result.objects[0].uvMarks = nil
        result.objects[0].sharpSides = nil
        result.collapseCopies()
        return result
    }
}
