import Foundation
import simd

// Mesh positions stay in world space for the painter. Store only the affine
// transform since Apply so Reset can also work after reopening the project.
struct ObjectTransform: Codable, Equatable {
    var x: SIMD3<Float>, y: SIMD3<Float>, z: SIMD3<Float>, offset: SIMD3<Float>
    var linear: simd_float3x3 { simd_float3x3(columns: (x,y,z)) }
    init(_ matrix: simd_float3x3, _ translation: SIMD3<Float>) {
        x = matrix.columns.0
        y = matrix.columns.1
        z = matrix.columns.2
        offset = translation
    }
}

extension ModelEdit {
    func objectTransforms(reset: Bool) throws -> MeshResult {
        var mesh = doc.mesh
        for i in selectedObjects {
            let item = mesh.objects[i]
            if item.liveCurve == true && !reset { throw ModelingError.invalid("Convert the curve to a mesh before applying transforms.") }
            if reset, let t = item.transform {
                let inverse = t.linear.inverse
                guard inverse.determinant.isFinite else { throw ModelingError.invalid("Cannot invert transform.") }
                for v in item.vertices {
                    let p = inverse * (mesh.vertices[v].position-t.offset)
                    let n = t.linear.transpose * mesh.vertices[v].normal
                    mesh.vertices[v].position = p
                    if simd_length_squared(n) > 0 { mesh.vertices[v].normal = simd_normalize(n) }
                }
                if let origin = item.origin { mesh.objects[i].origin = inverse * (origin-t.offset) }
            }
            mesh.objects[i].orientation = nil
            mesh.objects[i].transform = nil
        }
        mesh.computeTangents()
        return MeshResult(mesh: mesh, selection: selection, mode: .object)
    }

    func joinObjects() throws -> MeshResult {
        let mesh = doc.mesh
        if selection.contains(where:{ mesh.objects[$0].liveCurve == true }) {
            throw ModelingError.invalid("Convert curves to meshes before joining.")
        }
        guard let base = selection.min(), selection.count > 1,
              selection.allSatisfy({ !mesh.objects[$0].group && mesh.ancestors($0).allSatisfy { !selection.contains($0) } }) else {
            throw ModelingError.invalid("Select independent mesh objects.")
        }
        let removed = Set(selection.map { mesh.objects[$0].id })
        var out = MeshData()
        out.materialNames = mesh.materialNames
        out.hasUVs = mesh.hasUVs
        for (i,var item) in mesh.objects.enumerated() where !selection.contains(i) {
            if let parent = item.parent, removed.contains(parent) { item.parent = mesh.objects[base].id }
            out.appendItem(item,from: mesh)
        }
        let index = out.objects.count
        let v = out.vertices.count, t = out.indices.count
        for i in selection.sorted() {
            out.appendItem(mesh.objects[i],from: mesh)
            out.objects.removeLast()
        }
        var joined = mesh.objects[base]
        joined.combineCornerData(selection.sorted().map { mesh.objects[$0] },mesh:mesh)
        joined.vertices = v..<out.vertices.count
        joined.indices = t..<out.indices.count
        joined.transform = nil
        joined.orientation = nil
        out.objects.append(joined)
        isolated = nil
        return MeshResult(mesh: out, selection: [index], mode: .object)
    }

    func separateFaces() throws -> MeshResult {
        let mesh = doc.mesh
        let ids = Set(selection.flatMap { topology.triangleIDs($0) })
        guard let owner = mesh.objects.firstIndex(where: { item in
            !ids.isEmpty && ids.allSatisfy { item.indices.contains($0*3) } && item.indices.count > ids.count*3
        }) else { throw ModelingError.invalid("Choose part of a single mesh.") }
        var keep = MeshBuilder(mesh,slot:0), extract = MeshBuilder(mesh,slot:0)
        keep.removed = ids
        extract.removed = Set(mesh.objects[owner].indices.map { $0/3 }).subtracting(ids)
        var out = try keep.build().mesh
        let part = try extract.build().mesh
        var item = part.objects[owner]
        item.id = UUID()
        item.name += " split"
        item.origin = nil
        let index = out.objects.count
        out.appendItem(item,from: part)
        isolated = nil
        return MeshResult(mesh: out, selection: [index], mode: .object)
    }
}
