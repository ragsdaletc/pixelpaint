import simd
import Foundation

enum UVProjection: String, CaseIterable {
    case view = "From view", flat = "Flat", cube = "Cube", cylinder = "Cylinder", sphere = "Sphere"
    /// The kinds with a shape in the 3D view that can be moved, turned and scaled.
    static let shapes: [UVProjection] = [.flat, .cube, .cylinder, .sphere]
}

/// A projection placed around the model. Flat looks along its own Z; cylinder and sphere
/// stand on their own Y, with the seam at the back (-Z).
struct UVProjectionShape: Equatable {
    typealias P = SIMD3<Float>
    var method: UVProjection
    var center = P.zero
    var rotation = simd_quatf(real: 1, imag: .zero)
    /// Full width, height and depth along its own axes.
    var size = P(repeating: 1)
    /// The size it was first fitted at, which sets how large islands are next to each other.
    var natural = P(repeating: 1)

    static let sizes: ClosedRange<Float> = 0.0001...100_000

    // MARK: Direction

    /// Upright, with Z pointing along n.
    static func facing(_ n: P) -> simd_quatf {
        let up: P = abs(n.y) < 0.95 ? P(0, 1, 0) : P(0, 0, n.y > 0 ? -1 : 1)
        let right = simd_normalize(simd_cross(up, n))
        return simd_quatf(simd_float3x3(columns: (right, simd_cross(n, right), n))).normalized
    }

    /// `axis` is X, Y or Z as the handles label them. Flat looks from +X, the front, or the top.
    static func rotation(_ method: UVProjection, axis: Int) -> simd_quatf {
        if method == .flat { return facing([P(1, 0, 0), P(0, 0, 1), P(0, 1, 0)][axis]) }
        return simd_quatf(from: P(0, 1, 0), to: TransformGizmo.axes[axis]).normalized
    }

    // MARK: Handles

    /// The shape after dragging a handle by `delta` screen points from where it started.
    func dragged(_ drag: TransformGizmo.Drag, _ delta: SIMD2<Float>, right: P, up: P, units: Float) -> UVProjectionShape {
        var out = self
        switch drag.handle.operation {
        case .move:
            if drag.handle.kind == .plane || drag.handle.kind == .hub {
                out.center += drag.displacement(delta, right: right, up: up, frame: rotation, units: units)
            } else {
                out.center += rotation.act(TransformGizmo.axes[drag.axis]) * drag.change(delta)
            }
        case .rotate:
            let axis = rotation.act(TransformGizmo.axes[drag.axis])
            out.rotation = (simd_quatf(angle: drag.change(delta) * .pi / 180, axis: axis) * rotation).normalized
        case .scale:
            let factor = max(0.01, 1 + drag.change(delta))
            for axis in drag.handle.constraint {
                let k = [0, 2, 1][axis]
                out.size[k] = min(max(size[k] * factor, Self.sizes.lowerBound), Self.sizes.upperBound)
            }
        }
        let far = simd_reduce_max(simd_abs(out.center))
        return far.isFinite && far <= 1_000_000 ? out : self
    }

    // MARK: Outline

    private func world(_ p: P) -> P { center + rotation.act(p * size) }

    /// Lines to draw in the 3D view.
    var outline: [[P]] {
        func ring(_ point: (Float, Float) -> P) -> [P] {
            (0...48).map { n in
                let a = Float(n) * .pi / 24
                return world(point(cosf(a) / 2, sinf(a) / 2))
            }
        }
        func rectangle(_ z: Float) -> [P] {
            let corners = [P(-0.5, -0.5, z), P(0.5, -0.5, z), P(0.5, 0.5, z), P(-0.5, 0.5, z), P(-0.5, -0.5, z)]
            return corners.map(world)
        }
        switch method {
        case .view: return []
        case .flat:
            // The arrowhead on the top edge shows which way is up on the sheet.
            let tick = [P(-0.06, 0.5, 0.5), P(0, 0.58, 0.5), P(0.06, 0.5, 0.5)].map(world)
            return [rectangle(0.5), tick, [world(P(0, 0, 0.5)), world(.zero)]]
        case .cube:
            var lines = [rectangle(0.5), rectangle(-0.5)]
            for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] as [(Float, Float)] {
                lines.append([world(P(x, y, -0.5)), world(P(x, y, 0.5))])
            }
            return lines
        case .cylinder:
            var lines = [ring { P($0, 0.5, $1) }, ring { P($0, -0.5, $1) }]
            for (x, z) in [(0.5, 0), (-0.5, 0), (0, 0.5)] as [(Float, Float)] {
                lines.append([world(P(x, -0.5, z)), world(P(x, 0.5, z))])
            }
            return lines
        case .sphere:
            return [ring { P($0, 0, $1) }, ring { P($0, $1, 0) }, ring { P(0, $0, $1) }]
        }
    }

    /// Where a cylinder or sphere is cut open.
    var seam: [P] {
        switch method {
        case .cylinder: return [world(P(0, -0.5, -0.5)), world(P(0, 0.5, -0.5))]
        case .sphere:
            return (0...24).map { n in
                let a = Float(n) * .pi / 24
                return world(P(0, cosf(a) / 2, -sinf(a) / 2))
            }
        default: return []
        }
    }

    // MARK: Mapping

    private static let wrap = 6

    /// Which part of the shape a face belongs to: ±X, ±Y, ±Z as 0...5, or the round part.
    fileprivate func side(_ n: P) -> Int {
        let length = simd_length(n)
        let a = simd_abs(n), close = length * 1e-4
        switch method {
        case .flat, .view: return n.z >= -close ? 4 : 5
        case .cylinder:
            guard length > 0, a.y > 0.85 * length else { return Self.wrap }
            return n.y > 0 ? 2 : 3
        case .sphere: return Self.wrap
        case .cube:
            // Ties go the same way every time, so slanted faces don't alternate.
            if a.z >= a.x - close && a.z >= a.y - close { return n.z >= 0 ? 4 : 5 }
            if a.x >= a.y - close { return n.x >= 0 ? 0 : 1 }
            return n.y >= 0 ? 2 : 3
        }
    }

    fileprivate func angle(_ q: P) -> Float? { abs(q.x) + abs(q.z) < 1e-6 ? nil : atan2f(q.x, q.z) }

    /// q is a point in the shape's own space, where the shape spans -0.5...0.5. When laid out,
    /// islands keep their real proportions; otherwise the shape covers the sheet exactly.
    fileprivate func map(_ q: P, side: Int, facing: Float, laidOut: Bool) -> UVPoint {
        guard side == Self.wrap else {
            let shown = method == .flat && !laidOut ? 4 : side
            let normals = [P(1, 0, 0), P(-1, 0, 0), P(0, 1, 0), P(0, -1, 0), P(0, 0, 1), P(0, 0, -1)]
            let n = normals[shown]
            let up = shown == 2 ? P(0, 0, -1) : (shown == 3 ? P(0, 0, 1) : P(0, 1, 0))
            let p = laidOut ? q * natural : q
            let flat = UVPoint(simd_dot(p, simd_cross(up, n)), -simd_dot(p, up))
            return laidOut ? flat : flat + 0.5
        }
        var a = angle(q) ?? facing
        a -= 2 * .pi * ((a - facing) / (2 * .pi)).rounded()
        let u = a / (2 * .pi)
        let around = Float.pi * (natural.x + natural.z) / 2
        if method == .cylinder {
            return laidOut ? UVPoint(u * around, -q.y * natural.y) : UVPoint(u, -q.y) + 0.5
        }
        let length = simd_length(q)
        let down = length < 1e-9 ? 0 : acosf(min(1, max(-1, q.y / length))) / .pi - 0.5
        return laidOut ? UVPoint(u * around, down * .pi * natural.y / 2) : UVPoint(u, down) + 0.5
    }
}

extension UVChart {
    func projected(from view: simd_float4x4, aspect: Float, faces: Set<Int>, margin: UVPoint) throws -> [UVPoint] {
        let ids = corners.filter { faces.isEmpty || faces.contains(topo.faceID[$0/3]) }
        guard let first = ids.first else { throw ModelingError.invalid("Select an object with faces first.") }
        var values = coordinates
        for i in ids {
            let q = view * SIMD4<Float>(position(i),1)
            guard q.w > 1e-6 else { throw ModelingError.invalid("Frame all selected faces before projecting.") }
            values[i] = UVPoint(q.x*aspect,-q.y)/q.w
        }
        var low = values[first], high = low
        for i in ids { low = simd_min(low,values[i]); high = simd_max(high,values[i]) }
        let span = high-low
        let available = UVPoint(repeating:1)-2*margin
        guard simd_reduce_max(span)>1e-8, simd_reduce_min(available)>0 else {
            throw ModelingError.invalid("Change the projection or reduce the UV margin.")
        }
        let factor = simd_reduce_min(available/simd_max(span,UVPoint(repeating:1e-8)))
        for i in ids { values[i] = UVPoint(repeating:0.5)+(values[i]-(low+high)/2)*factor }
        return values
    }

    /// Faces a projection may change: the chosen ones (empty means all) that aren't pinned.
    private func projectable(_ chosen: Set<Int>) -> Set<Int> {
        let held = Set(pinned.map { island[$0/3] })
        return Set(triangles.map { topo.faceID[$0] })
            .filter { (chosen.isEmpty || chosen.contains($0)) && !held.contains(island[$0]) }
    }

    /// The average direction of the faces, or nil when they face every way.
    func direction(of chosen: Set<Int>) -> SIMD3<Float>? {
        var sum = SIMD3<Float>.zero, total: Float = 0
        for f in projectable(chosen) {
            let n = topo.normal(f,in:mesh)
            sum += n
            total += simd_length(n)
        }
        return total > 0 && simd_length(sum) > 0.2*total ? simd_normalize(sum) : nil
    }

    /// A shape turned as given and sized to hold the faces.
    func fitted(_ method: UVProjection, rotation: simd_quatf, faces chosen: Set<Int>, margin: UVPoint) -> UVProjectionShape {
        let faces = projectable(chosen), back = rotation.inverse
        var low = SIMD3<Float>(repeating:.infinity), high = -low
        for i in corners where faces.contains(topo.faceID[i/3]) {
            let p = back.act(position(i))
            low = simd_min(low,p)
            high = simd_max(high,p)
        }
        guard low.x <= high.x else { return UVProjectionShape(method:method,rotation:rotation) }
        let extent = high-low
        let largest = max(simd_reduce_max(extent),0.001)
        var size = SIMD3<Float>(repeating:largest)
        switch method {
        case .flat, .view:
            // Square, so pictures aren't stretched, with the margin left around the faces.
            let room = max(0.1,1-2*simd_reduce_max(margin))
            let side = max(extent.x,extent.y,largest*0.001)/room
            size = SIMD3(side,side,extent.z)
        case .cylinder:
            let across = max(extent.x,extent.z)
            size = SIMD3(across,extent.y,across)
        case .cube, .sphere: break
        }
        size = simd_max(size,SIMD3(repeating:largest*0.01))
        return UVProjectionShape(method:method,center:rotation.act((low+high)/2),rotation:rotation,size:size,natural:size)
    }

    /// Projects the faces and reports where the result is cut. `laidOut` spreads the islands over
    /// the sheet without overlaps; otherwise the shape itself is the sheet.
    func projected(_ shape: UVProjectionShape, faces chosen: Set<Int>, laidOut: Bool,
                   margin: UVPoint) throws -> (values: [UVPoint], seams: Set<Int>) {
        let faces = projectable(chosen)
        guard !faces.isEmpty else { throw ModelingError.invalid("Every face here is pinned. Unpin an island to project it.") }
        let back = shape.rotation.inverse
        var values = coordinates
        var sides = [Int:Int]()
        for f in faces {
            let side = shape.side(back.act(topo.normal(f,in:mesh)))
            sides[f] = side
            let ids = topo.triangleIDs(f).flatMap { [3*$0,3*$0+1,3*$0+2] }
            let points = ids.map { back.act(position($0)-shape.center)/shape.size }
            let middle = points.reduce(SIMD3<Float>.zero,+)/Float(points.count)
            let facing = shape.angle(middle) ?? 0
            for (k,i) in ids.enumerated() {
                values[i] = shape.map(points[k],side:side,facing:facing,laidOut:laidOut)
            }
        }

        // Cut wherever neighbors landed apart. Seams outside the projected faces stay.
        let apart = 1e-4*(laidOut ? simd_reduce_max(shape.natural) : 1)
        let marked = markedEdges
        var seams = Set<Int>()
        for (e,list) in pairs.enumerated() where !list.isEmpty {
            let owners = list.map { sides[topo.faceID[$0/3]] }
            if owners.allSatisfy({ $0 == nil }) {
                if marked.contains(e) { seams.insert(e) }
                continue
            }
            guard list.count == 2 else { continue }
            let a = list[0], b = list[1]
            let c = EditTopology.next(a), d = EditTopology.next(b)
            if owners[0] != owners[1] || simd_distance(values[a],values[d]) > apart
                || simd_distance(values[c],values[b]) > apart { seams.insert(e) }
        }
        guard laidOut else { return (values,seams) }

        let flat = UVChart(mesh,material:material,topo:topo,seams:seams,respectUV:false,batches:batches)
        let tiny = 1e-9*simd_length_squared(shape.natural)
        var skipped = Set<Int>(), placed = false
        for (key,ids) in flat.groups {
            guard faces.contains(topo.faceID[ids[0]/3]) else {
                if !chosen.isEmpty { skipped.insert(key) }
                continue
            }
            var area: Float = 0
            for i in ids where i%3 == 0 { area += flat.areas(i/3,values).y }
            if area > tiny { placed = true; continue }
            // Seen edge-on: nothing to show.
            for i in ids { values[i] = UVPoint(repeating:0.5) }
            skipped.insert(key)
        }
        guard placed else { throw ModelingError.invalid("The faces are edge-on to this projection. Turn it first.") }
        values = try flat.packed(values,margin:margin,normalize:false,fixed:chosen.isEmpty ? pinned : [],ignoring:skipped)
        return (values,seams)
    }
}

extension UVEditor {
    /// Projects from the camera straight away, or places a shape to adjust and apply.
    func project(_ method: UVProjection) {
        guard !processing else { return }
        guard method != .view else {
            let faces = mode == .face ? selected : []
            action { try chart.projected(from:projectionView,aspect:projectionAspect,faces:faces,margin:paddingUV) }
            return
        }
        projectionFaces = smartFaces
        projectionLaidOut = method != .flat
        placeProjection(method)
    }

    /// Fits a shape of this kind around the faces, turned the way that usually suits it.
    func placeProjection(_ method: UVProjection) {
        var turn = UVProjectionShape.rotation(method,axis:method == .flat ? 1 : 2)
        if method == .flat, let way = chart.direction(of:projectionFaces) { turn = UVProjectionShape.facing(way) }
        fitProjection(method,turn)
    }

    func fitProjection(_ method: UVProjection, _ rotation: simd_quatf) {
        projection = chart.fitted(method,rotation:rotation,faces:projectionFaces,margin:paddingUV)
    }

    /// Turns the shape to face the camera.
    func aimProjectionAtView() {
        guard let shape = projection else { return }
        let m = projectionView.transpose
        let right = SIMD3(m.columns.0.x,m.columns.0.y,m.columns.0.z)
        let up = SIMD3(m.columns.1.x,m.columns.1.y,m.columns.1.z)
        guard simd_length(right) > 1e-8, simd_length(up) > 1e-8 else { return }
        let r = simd_normalize(right), u = simd_normalize(up)
        let turn = simd_quatf(simd_float3x3(columns:(r,u,simd_cross(r,u)))).normalized
        fitProjection(shape.method,turn)
    }

    func cancelProjection() {
        guard projection != nil else { return }
        projection = nil
        projectionProblem = nil
        cancelPreview()
    }

    /// Previews the newest shape. One runs at a time, off the main thread; samples in between are skipped.
    func refreshProjection() {
        guard let shape = projection else { return }
        guard !projecting else { projectionStale = true; return }
        projecting = true
        projectionStale = false
        let source = chart, faces = projectionFaces, spread = projectionLaidOut, gap = paddingUV
        let revision = doc.geometryRevision
        DispatchQueue.global(qos:.userInteractive).async {
            let result = Result { try source.projected(shape,faces:faces,laidOut:spread,margin:gap).values }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.projecting = false
                if self.projection != nil, self.doc.geometryRevision == revision, self.chart.material == source.material {
                    do {
                        self.preview(try result.get())
                        self.projectionProblem = nil
                    } catch ModelingError.invalid(let reason) { self.projectionProblem = reason }
                    catch { self.projectionProblem = "This projection didn't work." }
                }
                if self.projectionStale { self.refreshProjection() }
            }
        }
    }

    func applyProjection() {
        guard let shape = projection, !processing else { return }
        let source = chart, faces = projectionFaces, spread = projectionLaidOut, mark = projectionSeams, gap = paddingUV
        let revision = doc.geometryRevision
        processing = true
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try source.projected(shape,faces:faces,laidOut:spread,margin:gap) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processing = false
                guard self.projection != nil, self.doc.geometryRevision == revision,
                      self.chart.material == source.material else { return }
                do {
                    let made = try result.get()
                    self.projection = nil
                    self.commit(made.values,seams:mark ? made.seams : nil)
                } catch ModelingError.invalid(let reason) { self.doc.errorMessage = reason }
                catch { self.doc.errorMessage = "Projection failed." }
            }
        }
    }
}
