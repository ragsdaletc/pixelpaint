import Foundation
import simd

struct ObjectDetails {
    let position: SIMD3<Float>
    let degrees: SIMD3<Float>
    let scale: SIMD3<Float>

    init(_ item: SceneItem, implicitOrigin: SIMD3<Float>? = nil) {
        // The renderer stores Y-up, while the gizmo presents X, -Z, Y.
        let p = item.origin ?? implicitOrigin ?? item.transform?.offset ?? .zero
        position = SIMD3(p.x, -p.z, p.y)
        let m = item.transform?.linear ?? matrix_identity_float3x3
        scale = SIMD3(simd_length(m.columns.0), simd_length(m.columns.2), simd_length(m.columns.1))
        degrees = Self.degrees(item.rotation)
    }

    static func rotation(degrees: SIMD3<Float>) -> simd_quatf {
        var out = simd_quatf(real: 1, imag: .zero)
        for k in 0..<3 {
            out = simd_quatf(angle: degrees[k] * .pi / 180, axis: TransformGizmo.axes[k]) * out
        }
        return out.normalized
    }

    static func degrees(_ rotation: simd_quatf) -> SIMD3<Float> {
        let q = rotation.vector
        let axes = simd_float3x3(simd_quatf(vector: SIMD4(q.x,-q.z,q.y,q.w)))
        let (a,b,c) = axes.columns
        let horizontal = hypotf(a.x,a.y)
        let pitch = atan2f(-a.z, horizontal)
        // XYZ Euler angles. At a pole choose Z = 0 for a stable representation.
        let roll = horizontal > 1e-6 ? atan2f(b.z,c.z) : atan2f(-c.y,b.y)
        let yaw: Float = horizontal > 1e-6 ? atan2f(a.y,a.x) : 0
        return SIMD3(roll,pitch,yaw) * (180 / Float.pi)
    }
}

extension ModelEdit {
    func objectDetails(_ index: Int) -> ObjectDetails {
        let mesh = preview ?? doc.mesh
        let item = mesh.objects[index]
        if item.origin != nil { return ObjectDetails(item) }
        // Imported meshes and older projects can have translation baked into
        // their vertices. Use the same welded points as the Origin gizmo.
        let points = objectTargets(mesh.branch([index]))
        return ObjectDetails(item, implicitOrigin: points.isEmpty ? nil : targetCenter(points))
    }

    func objectTargets(_ objects: Set<Int>) -> Set<Int> {
        var points = Set<Int>()
        for i in objects {
            for v in doc.mesh.objects[i].vertices { points.insert(topology.corner[v]) }
        }
        return points
    }

    func targetCenter(_ points: Set<Int>) -> SIMD3<Float> {
        guard !points.isEmpty else { return .zero }
        let mesh = preview ?? doc.mesh
        var center = SIMD3<Float>.zero
        for i in points.sorted() { center += mesh.vertices[i].position }
        return center / Float(points.count)
    }

    func selectHierarchyItem(_ i: Int) {
        guard mode == .object, !busy, doc.mesh.objects.indices.contains(i), visible(i), doc.mesh.objects[i].selectionLocked != true else { return }
        beginSelection()
        defer { endSelection() }
        releaseIdle()
        tapSelection(i)
    }
}

extension ModelEdit {
    /// Absolute values in the Details panel use the same Z-up axes as the gizmo.
    func setDetail(_ id: UUID, _ action: MeshAction, axis: Int, value: Float, uniform: Bool = false, interactive:Bool = false) {
        guard mode == .object, !busy, drawing == nil, selection.count == 1, !lockedAxes(action).contains(axis),
              let index = selection.first, doc.mesh.objects.indices.contains(index),
              doc.mesh.objects[index].id == id, (0...2).contains(axis),
              value.isFinite, abs(value) <= 1_000_000 else { return }
        let item = doc.mesh.objects[index]
        let details = objectDetails(index)
        let p = details.position
        let center = SIMD3(p.x,p.z,-p.y)
        var translation = SIMD3<Float>.zero
        var rotation = simd_quatf(real: 1, imag: .zero)
        var matrix = matrix_identity_float3x3
        switch action {
        case .move:
            guard value != p[axis] else { return }
            translation = TransformGizmo.axes[axis] * (value - p[axis])
        case .rotate:
            var angles = details.degrees
            guard angles[axis] != value else { return }
            angles[axis] = value
            for k in 0..<3 {
                rotation = simd_quatf(angle: angles[k] * .pi / 180, axis: TransformGizmo.axes[k]) * rotation
            }
            rotation = (rotation * item.rotation.inverse).normalized
            matrix = simd_float3x3(rotation)
        case .scale:
            guard value >= 0.001 else { doc.flash("Scale must be at least 0.001."); return }
            guard details.scale[axis] > 0, details.scale[axis] != value else { return }
            let linear = item.transform?.linear ?? matrix_identity_float3x3
            var factors = SIMD3<Float>(repeating: 1)
            factors[[0,2,1][axis]] = value / details.scale[axis]
            if uniform {
                for k in 0..<3 where !lockedAxes(.scale).contains(k) { factors[[0,2,1][k]] = value/details.scale[axis] }
            }
            matrix = linear * simd_float3x3(diagonal: factors) * linear.inverse
        }
        let normals = matrix.inverse.transpose
        guard normals.determinant.isFinite else { return }
        func point(_ v: SIMD3<Float>) -> SIMD3<Float> { center + translation + matrix * (v-center) }
        releaseIdle()
        let objects = selectedObjects
        func apply(_ state:inout SceneState) {
            for i in objects {
                let source = state.mesh.objects[i]
                for v in source.vertices {
                    let vertex = state.mesh.vertices[v]
                    state.mesh.vertices[v].position = point(vertex.position)
                    let n = normals * vertex.normal
                    if simd_length_squared(n) > 0 { state.mesh.vertices[v].normal = simd_normalize(n) }
                }
                let old = source.transform
                state.mesh.objects[i].transform = ObjectTransform(matrix * (old?.linear ?? matrix_identity_float3x3),
                                                                   point(old?.offset ?? .zero))
                if let origin = source.origin { state.mesh.objects[i].origin = point(origin) }
                if action == .rotate { state.mesh.objects[i].orientation = (rotation * source.rotation).normalized.vector }
            }
            state.mesh.computeTangents()
        }
        if interactive {
            var state = SceneState(doc)
            apply(&state)
            doc.installScene(state)
        } else { doc.changeScene(apply) }
        creation?.revision = doc.geometryRevision
        retarget()
    }
}
