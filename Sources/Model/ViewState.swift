import simd

/// Where the 3D views look from. Only good for the model it was looking at.
struct ViewCamera: Equatable {
    var target: SIMD3<Float>
    var distance: Float
    var yaw: Float
    var pitch: Float
    var axis = AxisProjection()
    var mesh: Int

    /// Part of the way to another view, turning the short way round.
    func toward(_ goal: ViewCamera, _ t: Float) -> ViewCamera {
        if t >= 1 { return goal }
        var c = self
        c.target += (goal.target - target) * t
        c.distance = distance * powf(max(goal.distance, 1e-6) / max(distance, 1e-6), t)
        c.yaw += remainderf(goal.yaw - yaw, 2 * .pi) * t
        c.pitch += (goal.pitch - pitch) * t
        if axis != goal.axis { c.axis.moved() }
        return c
    }
}

extension PaintDocument {
    /// Whether an object is shown, in every workspace. Isolated objects are shown even if they're
    /// hidden, and without their children. A group has nothing of its own to show, so it keeps what's inside it.
    func objectVisible(_ i: Int) -> Bool {
        guard mesh.objects.indices.contains(i) else { return false }
        let path = [i] + mesh.ancestors(i)
        if let isolated {
            return path.contains { isolated.contains(mesh.objects[$0].id) && ($0 == i || mesh.objects[$0].group) }
        }
        return !path.contains { mesh.objects[$0].hidden }
    }

    /// Index ranges of `paintMesh` a tool on the model can reach, with their material.
    func paintableRanges() -> [(material: Int, range: Range<Int>)] {
        let mesh = paintMesh
        return mesh.submeshes.flatMap { sub -> [(material: Int, range: Range<Int>)] in
            guard materials.indices.contains(sub.materialIndex),
                  mesh.owner(sub).map(objectVisible) ?? true else { return [] }
            return faceVisibility.visibleRanges(sub, in: mesh).map { (sub.materialIndex, $0) }
        }
    }
}
