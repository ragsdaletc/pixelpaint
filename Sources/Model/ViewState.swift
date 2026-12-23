import simd

/// Where a workspace's 3D view was left. Only good for the model it was looking at.
struct ViewCamera {
    var target: SIMD3<Float>
    var distance: Float
    var yaw: Float
    var pitch: Float
    var axis = AxisProjection()
    var mesh: Int
}

extension PaintDocument {
    /// Whether an object is shown, in every workspace. An isolated object is shown even if it's hidden.
    func objectVisible(_ i: Int) -> Bool {
        guard mesh.objects.indices.contains(i) else { return false }
        let path = [i] + mesh.ancestors(i)
        if let isolated { return path.contains { mesh.objects[$0].id == isolated } }
        return !path.contains { mesh.objects[$0].hidden }
    }
}
