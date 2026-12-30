import Foundation
import Metal
import SwiftUI
import simd

extension PaintDocument {
    // MARK: Painting support

    func positionMap(for index: Int) -> PositionMap {
        let m = materials[index]
        if let pm = m.positionMap { return pm }
        let pm = PositionMap(mesh: paintMesh, materialIndex: index, width: m.width, height: m.height)
        m.positionMap = pm
        return pm
    }

    /// What a brush on the model can reach: the position map without hidden objects and faces.
    func paintMap(for index: Int) -> PositionMap {
        let m = materials[index]
        if let pm = m.visibleMap { return pm }
        let full = positionMap(for: index)
        let base = showBaseForHiddenFaces
        let mesh = base ? self.mesh : paintMesh
        var parts = [Int: [Range<Int>]]()
        var hides = base
        for sub in mesh.submeshes where sub.materialIndex == index {
            let ranges = mesh.owner(sub).map(objectVisible) == false ? [] : faceVisibility.visibleRanges(sub, in: mesh)
            if ranges.reduce(0, { $0 + $1.count }) != sub.indexCount { hides = true }
            parts[sub.indexStart] = ranges
        }
        let pm = hides ? PositionMap(mesh: mesh, materialIndex: index, width: m.width, height: m.height, parts: parts) : full
        m.visibleMap = pm
        return pm
    }

    /// Model maps (position in texels, normal, curvature, AO, island, coverage) for node
    /// inputs. Cached per material; the completion runs on the main thread. Concurrent
    /// requests for one material share a single bake.
    func modelMaps(for index: Int, completion: @escaping (ModelMapData) -> Void) {
        guard let m = materials[safe: index] else { return }
        if let cached = m.modelMaps {
            completion(cached)
            return
        }
        m.modelMapWaiters.append(completion)
        startModelMapBake(m, index: index)
    }

    private func startModelMapBake(_ m: PaintMaterial, index: Int) {
        guard !m.modelMapBaking else { return }
        m.modelMapBaking = true
        let generation = m.modelMapGeneration
        let pm = positionMap(for: index)
        let meshCopy = paintMesh
        DispatchQueue.global(qos: .userInitiated).async {
            let data = ModelMapData.build(mesh: meshCopy, positionMap: pm)
            DispatchQueue.main.async {
                m.modelMapBaking = false
                if generation != m.modelMapGeneration {
                    // Mesh, UVs or size changed while baking; the result is stale.
                    if !m.modelMapWaiters.isEmpty, let i = self.materials.firstIndex(where: { $0 === m }) {
                        self.startModelMapBake(m, index: i)
                    }
                    return
                }
                m.modelMaps = data
                let waiters = m.modelMapWaiters
                m.modelMapWaiters = []
                for w in waiters { w(data) }
            }
        }
    }

    /// Drops every cached model map (curvature, AO, ...) so the next request re-bakes.
    func rebakeModelMaps() {
        for m in materials { m.positionMap = nil; m.invalidateModelMaps() }
    }

    /// UV wireframe as a line list (pairs of UV points) for a material.
    func wireframe(for index: Int) -> (buffer: MTLBuffer?, count: Int) {
        let m = materials[index]
        if let w = m.wireframe { return w }
        let mesh = showBaseForHiddenFaces ? self.mesh : paintMesh
        var seen = Set<UInt64>()
        var points: [SIMD2<Float>] = []
        for sub in mesh.submeshes where sub.materialIndex == index {
            if let id = paintObject,let i = mesh.owner(sub),mesh.objects[i].id != id { continue }
            if let i = mesh.owner(sub), !objectVisible(i) { continue }
            for range in faceVisibility.visibleRanges(sub, in: mesh) {
                for t in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                    let tri = [mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]]
                    for e in 0..<3 {
                        let a = tri[e], b = tri[(e + 1) % 3]
                        let key = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
                        if seen.insert(key).inserted {
                            points.append(mesh.vertices[Int(a)].uv)
                            points.append(mesh.vertices[Int(b)].uv)
                        }
                    }
                }
            }
        }
        let buffer = points.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared)
        let result = (buffer: buffer, count: points.count)
        m.wireframe = result
        return result
    }

    /// Model edges of one material as a line list in world space, for the 3D wireframe.
    func wireframe3D(for index: Int) -> (buffer: MTLBuffer?, count: Int) {
        if let w = wire3DCache[index] { return w }
        let mesh = showBaseForHiddenFaces ? self.mesh : paintMesh
        var seen = Set<UInt64>()
        var points: [SIMD4<Float>] = []
        // Weld by position so UV seams don't show as doubled edges.
        var weld: [SIMD3<Float>: UInt32] = [:]
        func id(_ i: UInt32) -> UInt32 {
            let p = mesh.vertices[Int(i)].position
            if let w = weld[p] { return w }
            weld[p] = i
            return i
        }
        for sub in mesh.submeshes where sub.materialIndex == index {
            if let i = mesh.owner(sub), !objectVisible(i) { continue }
            for range in faceVisibility.visibleRanges(sub, in: mesh) {
                for t in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                    let tri = [id(mesh.indices[t]), id(mesh.indices[t + 1]), id(mesh.indices[t + 2])]
                    for e in 0..<3 {
                        let a = tri[e], b = tri[(e + 1) % 3]
                        let key = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
                        if seen.insert(key).inserted {
                            points.append(SIMD4(mesh.vertices[Int(a)].position, 1))
                            points.append(SIMD4(mesh.vertices[Int(b)].position, 1))
                        }
                    }
                }
            }
        }
        let buffer = points.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<SIMD4<Float>>.stride,
            options: .storageModeShared)
        let result = (buffer: buffer, count: points.count)
        wire3DCache[index] = result
        return result
    }

    func sampleColor(material: Int, x: Int, y: Int) {
        guard material < materials.count else { return }
        let m = materials[material]
        guard x >= 0, y >= 0, x < m.width, y < m.height else { return }
        // Pick up every channel's value, so the brush reproduces this exact material.
        var b = brush
        for ch in Channel.allCases {
            b.setValue(ch, m.displayValue(ch, x, y))
        }
        brush = b
    }
}
