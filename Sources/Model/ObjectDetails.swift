import Foundation
import simd

struct ObjectDetails {
    let position: SIMD3<Float>
    let degrees: SIMD3<Float>
    let scale: SIMD3<Float>

    init(_ item: SceneItem) {
        // The renderer stores Y-up, while the gizmo presents X, -Z, Y.
        let p = item.origin ?? item.transform?.offset ?? .zero
        position = SIMD3(p.x, -p.z, p.y)
        let m = item.transform?.linear ?? matrix_identity_float3x3
        scale = SIMD3(simd_length(m.columns.0), simd_length(m.columns.2), simd_length(m.columns.1))
        let q = item.rotation.vector
        let axes = simd_float3x3(simd_quatf(vector: SIMD4(q.x,-q.z,q.y,q.w)))
        let (a,b,c) = axes.columns
        let horizontal = hypotf(a.x,a.y)
        let pitch = atan2f(-a.z, horizontal)
        // XYZ Euler angles. At a pole choose Z = 0 for a stable representation.
        let roll = horizontal > 1e-6 ? atan2f(b.z,c.z) : atan2f(-c.y,b.y)
        let yaw: Float = horizontal > 1e-6 ? atan2f(a.y,a.x) : 0
        degrees = SIMD3(roll,pitch,yaw) * (180 / Float.pi)
    }
}

extension ModelEdit {
    func selectHierarchyItem(_ i: Int) {
        guard !busy, doc.mesh.objects.indices.contains(i), visible(i) else { return }
        releaseIdle()
        mode = .object
        selection = [i]
    }
}
