import Foundation
import simd

/// Looks from every pixel of a texture at the model, or at a denser one around it, and writes down what is there.
final class MapBaker {
    struct Job {
        /// The model being painted, and which of its materials.
        var mesh: MeshData
        var material: Int
        var width: Int
        var height: Int
        /// The dense model. Nil when it's in `mesh`, or when the model is baked from itself.
        var dense: MeshData?
        /// Which objects of the dense model count. In `mesh`, these aren't painted.
        var denseObjects: Set<Int> = []
        var settings: BakeSettings
        /// Only finds out where there is something, and how it's turned.
        var preview = false
        /// Height and Normal come out with 16 bits.
        var deep = false

        func size(_ map: BakedMap) -> Int { deep && map.channel.canBeDeep ? 8 : 4 }
    }

    struct Result {
        let width: Int
        let height: Int
        /// RGBA, one byte for each, or two in Height and Normal with 16 bits.
        var maps: [BakedMap: [UInt8]] = [:]
        /// The dense model as a picture, with red where there is none.
        var preview: [UInt8]?
        /// Pixels on the model, and how many of them found nothing.
        var covered = 0
        var missed = 0
    }

    /// What one object is baked from.
    private final class Target {
        let scene: RayScene
        /// One for each corner of a triangle.
        let normals: [SIMD3<Float>]
        /// The material of each triangle.
        let materials: [Int32]

        init(_ points: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ materials: [Int32]) {
            scene = RayScene(points)
            self.normals = normals
            self.materials = materials
        }
    }

    /// One place on the painted model.
    private struct Place {
        var point: SIMD3<Float>
        var frame: TexelFrame
        /// Square to the triangle itself.
        var flat: SIMD3<Float>
    }

    private struct Found {
        var point: SIMD3<Float>
        var normal: SIMD3<Float>
        var flat: SIMD3<Float>
        /// Over the painted surface, from -1 to 1 times the reach.
        var height: Float
        var material: Int32
    }

    private let job: Job
    /// The painted model's own, where every thread can read them without counting references.
    private let vertices: UnsafeMutablePointer<Vertex>
    private let indices: UnsafeMutablePointer<UInt32>
    private let lock = NSLock()
    private var stopped = false
    private var rows = 0
    /// Called now and then with how far it is, from 0 to 1. Not on the main thread.
    var progress: ((Double) -> Void)?

    init(_ job: Job) {
        self.job = job
        vertices = .allocate(capacity: max(1, job.mesh.vertices.count))
        vertices.initialize(from: job.mesh.vertices, count: job.mesh.vertices.count)
        indices = .allocate(capacity: max(1, job.mesh.indices.count))
        indices.initialize(from: job.mesh.indices, count: job.mesh.indices.count)
    }

    deinit {
        vertices.deallocate()
        indices.deallocate()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    // MARK: Getting ready

    /// Objects of the painted model that use the material, without the dense ones.
    static func painted(_ job: Job) -> [Int] {
        let mesh = job.mesh
        var out: [Int] = []
        for sub in mesh.submeshes where sub.materialIndex == job.material && sub.indexCount > 0 {
            guard let i = mesh.owner(sub), !out.contains(i), job.dense != nil || !job.denseObjects.contains(i) else { continue }
            out.append(i)
        }
        return out.sorted()
    }

    private func target(_ mesh: MeshData, _ objects: [Int]) -> Target {
        var points: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], materials: [Int32] = []
        let total = objects.reduce(0) { $0 + mesh.objects[$1].indices.count }
        points.reserveCapacity(total)
        normals.reserveCapacity(total)
        for i in objects {
            let range = mesh.objects[i].indices
            for sub in mesh.submeshes where range.contains(sub.indexStart) {
                for k in sub.indexStart..<(sub.indexStart + sub.indexCount / 3 * 3) {
                    let v = mesh.vertices[Int(mesh.indices[k])]
                    points.append(v.position)
                    normals.append(v.normal)
                }
                materials += [Int32](repeating: Int32(sub.materialIndex), count: sub.indexCount / 3)
            }
        }
        return Target(points, normals, materials)
    }

    /// What each painted object looks at, as indices into the targets.
    private func targets(_ painted: [Int]) -> (list: [Target], of: [Int: Int]) {
        let mesh = job.mesh, itself = job.settings.source == .itself
        let source = job.dense ?? mesh
        let parts: [Int]
        if itself {
            parts = mesh.objects.indices.filter { i in
                !mesh.objects[i].indices.isEmpty && (painted.contains(i) || !(mesh.objects[i].hidden || mesh.ancestors(i).contains { mesh.objects[$0].hidden }))
            }
        } else {
            parts = job.denseObjects.sorted().filter { source.objects.indices.contains($0) && !source.objects[$0].indices.isEmpty }
        }
        guard job.settings.byName, painted.count > 1 || parts.count > 1 else {
            return ([target(source, parts)], Dictionary(uniqueKeysWithValues: painted.map { ($0, 0) }))
        }
        let sets: [[Int]]
        if itself {
            sets = painted.map { [$0] }
        } else {
            let chains = parts.map { i in ([i] + source.ancestors(i)).map { source.objects[$0].name } }
            sets = BakeNames.partners(painted.map { mesh.objects[$0].name }, chains).map { $0.map { parts[$0] } }
        }
        var list: [Target] = [], known: [[Int]: Int] = [:], of: [Int: Int] = [:]
        for (i, set) in zip(painted, sets) {
            if let k = known[set] { of[i] = k; continue }
            known[set] = list.count
            of[i] = list.count
            list.append(target(source, set))
        }
        return (list, of)
    }

    // MARK: Baking

    /// Nil if it was stopped, or the material isn't on the model.
    func run() -> Result? {
        let mesh = job.mesh, w = job.width, h = job.height, n = w * h
        let painted = Self.painted(job)
        guard !painted.isEmpty, n > 0 else { return nil }

        // Which triangle each pixel's middle is on.
        var onto = [Int32](repeating: -1, count: n), looks = [Int32](repeating: 0, count: n)
        let (list, of) = targets(painted)
        if isStopped { return nil }
        let size = SIMD2(Float(w), Float(h))
        var covered = 0
        for sub in mesh.submeshes where sub.materialIndex == job.material {
            guard let owner = mesh.owner(sub), let target = of[owner] else { continue }
            for t in stride(from: sub.indexStart, to: sub.indexStart + sub.indexCount - 2, by: 3) {
                guard let c = triangle(t, size) else { continue }
                let low = simd_min(c.a, simd_min(c.b, c.c)), high = simd_max(c.a, simd_max(c.b, c.c))
                guard low.x < size.x, low.y < size.y, high.x > 0, high.y > 0 else { continue }
                let x0 = Int(max(0, low.x)), x1 = Int(min(size.x - 1, high.x))
                let y0 = Int(max(0, low.y)), y1 = Int(min(size.y - 1, high.y))
                for y in y0...y1 {
                    for x in x0...x1 {
                        let at = c.weights(SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                        guard simd_reduce_min(at) >= -1e-4 else { continue }
                        let i = y * w + x
                        if onto[i] < 0 { covered += 1 }
                        onto[i] = Int32(t)
                        looks[i] = Int32(target)
                    }
                }
            }
        }

        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for i in painted {
            for v in mesh.objects[i].vertices {
                low = simd_min(low, mesh.vertices[v].position)
                high = simd_max(high, mesh.vertices[v].position)
            }
        }
        let extent = max(simd_reduce_max(high - low), 1e-6)
        let wanted = job.preview ? [] : job.settings.made
        var result = Result(width: w, height: h)
        result.covered = covered
        // One block for each map, and the preview's after them.
        let order = BakedMap.allCases.filter(wanted.contains)
        let sizes = order.map(job.size) + (job.preview ? [4] : [])
        var blocks = sizes.map { [UInt8](repeating: 0, count: n * $0) }
        var misses = [Int](repeating: 0, count: h)
        withPointers(&blocks) { out in
            onto.withUnsafeBufferPointer { onto in
                looks.withUnsafeBufferPointer { looks in
                    misses.withUnsafeMutableBufferPointer { buffer in
                        let misses = buffer
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            if self.isStopped { return }
                            var missed = 0
                            for x in 0..<w {
                                let i = y * w + x
                                guard onto[i] >= 0 else { continue }
                                let look = list[Int(looks[i])]
                                if !self.pixel(x, y, Int(onto[i]), look, size, extent, order, out, i) { missed += 1 }
                            }
                            misses[y] = missed
                            self.finishedRow(of: h)
                        }
                    }
                }
            }
        }
        if isStopped { return nil }
        result.missed = misses.reduce(0, +)
        for k in blocks.indices { Self.grow(&blocks[k], sizes[k], onto, w, h) }
        for (k, map) in order.enumerated() { result.maps[map] = blocks[k] }
        if job.preview { result.preview = blocks.last }
        return result
    }

    private func finishedRow(of all: Int) {
        lock.lock()
        rows += 1
        let now = rows
        lock.unlock()
        if now % max(1, all / 50) == 0 { progress?(Double(now) / Double(all)) }
    }

    private func withPointers(_ blocks: inout [[UInt8]], _ body: ([UnsafeMutablePointer<UInt8>]) -> Void) {
        // Written to by many threads at once, each its own rows.
        let pointers = blocks.map { block -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, block.count))
            p.initialize(repeating: 0, count: block.count)
            return p
        }
        body(pointers)
        for (k, p) in pointers.enumerated() {
            blocks[k] = Array(UnsafeBufferPointer(start: p, count: blocks[k].count))
            p.deallocate()
        }
    }

    /// Pixels at the edge of an island that no triangle has the middle of show too, so they get a neighbor's.
    private static func grow(_ block: inout [UInt8], _ size: Int, _ onto: [Int32], _ w: Int, _ h: Int) {
        let from = block
        for y in 0..<h {
            for x in 0..<w where onto[y * w + x] < 0 {
                search: for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                        let k = ny * w + nx
                        // Alpha is last, and all of it or nothing.
                        guard onto[k] >= 0, from[k * size + size - 1] > 0 else { continue }
                        for c in 0..<size { block[(y * w + x) * size + c] = from[k * size + c] }
                        break search
                    }
                }
            }
        }
    }

    /// A triangle on the texture, in pixels.
    private struct UVTriangle {
        let a, b, c: SIMD2<Float>
        let area: Float

        init?(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) {
            self.a = a
            self.b = b
            self.c = c
            area = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
            guard area.isFinite, abs(area) > 1e-10, simd_reduce_max(simd_abs(a)) < 1e7, simd_reduce_max(simd_abs(b)) < 1e7 else { return nil }
        }

        func weights(_ p: SIMD2<Float>) -> SIMD3<Float> {
            let d = p - c
            let first = ((b.y - c.y) * d.x + (c.x - b.x) * d.y) / area
            let second = ((c.y - a.y) * d.x + (a.x - c.x) * d.y) / area
            return SIMD3(first, second, 1 - first - second)
        }
    }

    private func triangle(_ t: Int, _ size: SIMD2<Float>) -> UVTriangle? {
        UVTriangle(vertices[Int(indices[t])].uv * size, vertices[Int(indices[t + 1])].uv * size, vertices[Int(indices[t + 2])].uv * size)
    }

    /// The place on a triangle, with the same directions the 3D view lights it by.
    private func place(_ t: Int, _ weights: SIMD3<Float>) -> Place? {
        let a = vertices[Int(indices[t])], b = vertices[Int(indices[t + 1])], c = vertices[Int(indices[t + 2])]
        var k = simd_max(weights, .zero)
        k /= k.x + k.y + k.z
        var point = a.position * k.x
        point += b.position * k.y
        point += c.position * k.z
        let cross = simd_cross(b.position - a.position, c.position - a.position), size = simd_length(cross)
        guard size > 0 else { return nil }
        let flat = cross / size
        var n = a.normal * k.x
        n += b.normal * k.y
        n += c.normal * k.z
        n = simd_length_squared(n) > 1e-12 ? simd_normalize(n) : flat
        var tangent = a.tangent * k.x
        tangent += b.tangent * k.y
        tangent += c.tangent * k.z
        var right = SIMD3(tangent.x, tangent.y, tangent.z)
        right -= n * simd_dot(n, right)
        guard simd_length_squared(right) > 1e-12 else { return nil }
        right = simd_normalize(right)
        let down = simd_cross(n, right) * (tangent.w < 0 ? -1 : 1)
        // A triangle can be wound against its own normals.
        return Place(point: point, frame: TexelFrame(normal: n, right: right, down: down), flat: simd_dot(flat, n) < 0 ? -flat : flat)
    }

    private func find(_ at: Place, _ target: Target, _ reach: Float) -> Found? {
        let n = at.frame.normal
        guard let hit = target.scene.hit(from: at.point + n * reach, along: -n, limit: 2 * reach, facing: true) else { return nil }
        let k = hit.triangle * 3
        let flat = target.scene.flat(hit, near: n)
        var mixed = target.normals[k] * (1 - hit.second - hit.third)
        mixed += target.normals[k + 1] * hit.second
        mixed += target.normals[k + 2] * hit.third
        return Found(point: at.point + n * (reach - hit.distance), normal: simd_length_squared(mixed) > 1e-12 ? simd_normalize(mixed) : flat,
                     flat: flat, height: 1 - hit.distance / reach, material: target.materials[hit.triangle])
    }

    /// Writes one pixel. False if nothing was found there.
    private func pixel(_ x: Int, _ y: Int, _ t: Int, _ target: Target, _ size: SIMD2<Float>, _ extent: Float,
                       _ maps: [BakedMap], _ out: [UnsafeMutablePointer<UInt8>], _ index: Int) -> Bool {
        let s = job.settings, itself = s.source == .itself
        guard let uv = triangle(t, size) else { return false }
        let across = job.preview ? 1 : max(1, s.detail)
        let reach = max(s.reach, 0.001) / 100 * extent
        let rays = max(8, s.rays / (across * across))
        var normal = SIMD3<Float>.zero, ao: Float = 0, height: Float = 0, bend: Float = 0, count: Float = 0
        var material: Int32?
        for k in 0..<(across * across) {
            let corner = SIMD2(Float(k % across), Float(k / across))
            let p = SIMD2(Float(x), Float(y)) + (corner + 0.5) / Float(across)
            guard let at = place(t, uv.weights(p)) else { continue }
            let found: Found
            if itself {
                found = Found(point: at.point, normal: at.frame.normal, flat: at.flat, height: 0, material: 0)
            } else {
                guard let hit = find(at, target, reach) else { continue }
                found = hit
            }
            count += 1
            normal += job.preview ? found.normal : at.frame.local(found.normal)
            height += found.height
            // Mixing two would give the color of a third, so the first one counts.
            if material == nil { material = found.material }
            if maps.contains(.ao) {
                ao += Self.openness(found.point, found.normal, found.flat, target.scene, reach: max(s.distance, 0.01) / 100 * extent,
                                    rays: rays, nudge: extent * 2e-5, turn: Self.random(x, y, k))
            }
            if maps.contains(.curvature) {
                bend += Self.curvature(found.point, found.normal, target.scene, width: max(s.width, 0.01) / 100 * extent,
                                       looks: max(12, min(48, rays / 2)))
            }
        }
        func write(_ block: Int, _ c: SIMD4<UInt8>) {
            for i in 0..<4 { out[block][index * 4 + i] = c[i] }
        }
        func writeDeep(_ block: Int, _ c: SIMD4<UInt16>) {
            UnsafeMutableRawPointer(out[block]).storeBytes(of: c, toByteOffset: index * 8, as: SIMD4<UInt16>.self)
        }
        func gray(_ v: Float) -> SIMD4<UInt8> {
            let b = Painter.byte(v * 255)
            return SIMD4(b, b, b, 255)
        }
        if job.preview {
            let light = simd_normalize(SIMD3<Float>(0.45, 0.75, 0.5))
            let lit: Float = 1 + simd_dot(NormalMath.unit(normal), light)
            write(0, count == 0 ? SIMD4(255, 32, 48, 255) : gray(0.3 + 0.3 * lit))
            return count > 0
        }
        guard count > 0 else { return false }
        for (block, map) in maps.enumerated() {
            switch map {
            case .normal:
                let n = NormalMath.unit(normal)
                if job.deep { writeDeep(block, UInt16.normal(n, alpha: 65535)) } else { write(block, NormalMath.pixel(n)) }
            case .ao:
                var v = ao / count
                if s.steps > 1 { v = (v * Float(s.steps - 1)).rounded() / Float(s.steps - 1) }
                write(block, gray(v))
            case .height:
                let v: Float = 0.5 + 0.5 * height / count
                if job.deep {
                    let b = UInt16.near(v * 65535)
                    writeDeep(block, SIMD4(b, b, b, 65535))
                } else { write(block, gray(v)) }
            case .curvature: write(block, gray(bend / count))
            case .colors: write(block, Self.color(Int(material ?? 0)))
            }
        }
        return true
    }

    // MARK: Has it changed?

    /// A number that is different once something changes that was baked from: the painted model or its UVs, and the dense objects.
    /// The second is nil when the dense model isn't in the scene.
    static func stamps(_ job: Job) -> (model: UInt64, dense: UInt64?) {
        var h: UInt64 = 14695981039346656037
        func add(_ v: Float) { h = (h ^ UInt64(v.bitPattern)) &* 1099511628211 }
        func add(_ v: SIMD3<Float>) { add(v.x); add(v.y); add(v.z) }
        let mesh = job.mesh
        add(Float(job.width))
        add(Float(job.height))
        let painted = Set(Self.painted(job))
        for sub in mesh.submeshes where sub.materialIndex == job.material {
            guard let i = mesh.owner(sub), painted.contains(i) else { continue }
            for k in sub.indexStart..<(sub.indexStart + sub.indexCount) {
                let v = mesh.vertices[Int(mesh.indices[k])]
                add(v.position)
                add(v.normal)
                add(v.uv.x)
                add(v.uv.y)
            }
        }
        let model = h
        guard job.dense == nil, !job.denseObjects.isEmpty else { return (model, nil) }
        h = 14695981039346656037
        for i in job.denseObjects.sorted() where mesh.objects.indices.contains(i) {
            for k in mesh.objects[i].indices {
                let v = mesh.vertices[Int(mesh.indices[k])]
                add(v.position)
                add(v.normal)
            }
        }
        return (model, h)
    }

    // MARK: Measuring

    /// A color for each material, as different as they can be.
    static func color(_ material: Int) -> SIMD4<UInt8> {
        let hue = (Float(material) * 0.618034).truncatingRemainder(dividingBy: 1)
        let strength: Float = material % 3 == 1 ? 0.55 : 0.85, bright: Float = material % 2 == 0 ? 1 : 0.7
        let c = Adjustment.hsvToRgb(SIMD3(hue, strength, bright))
        return SIMD4(Painter.byte(c.x * 255), Painter.byte(c.y * 255), Painter.byte(c.z * 255), 255)
    }

    /// The same number from 0 to 1 every time for a place.
    static func random(_ x: Int, _ y: Int, _ k: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 73856093
        h ^= UInt32(truncatingIfNeeded: y) &* 19349663
        h ^= UInt32(truncatingIfNeeded: k) &* 83492791
        h ^= h >> 15
        h = h &* 2246822519
        h ^= h >> 13
        return Float(h >> 8) / 16777216
    }

    private static func sides(_ n: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let u = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        return (u, simd_cross(n, u))
    }

    /// How much of the surroundings a point sees: 1 is all of it. What is farther than `reach` doesn't count, and darkens less the
    /// closer it is to that.
    static func openness(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ flat: SIMD3<Float>, _ scene: RayScene, reach: Float, rays: Int,
                         nudge: Float, turn: Float) -> Float {
        let (u, v) = sides(n), start = p + flat * nudge
        var closed: Float = 0, looked: Float = 0
        for k in 0..<rays {
            // Evenly spread, more of them straight up, and turned a little differently at each pixel.
            let out = (Float(k) + 0.5) / Float(rays), r = out.squareRoot()
            let angle = (Float(k) * 0.618034 + turn) * 2 * .pi
            var way = u * (cos(angle) * r)
            way += v * (sin(angle) * r)
            way += n * (1 - out).squareRoot()
            // On a rounded model made of flat faces, some ways point into the face itself.
            guard simd_dot(way, flat) > 0.001 else { continue }
            looked += 1
            if let hit = scene.hit(from: start, along: way, limit: reach) { closed += 1 - hit.distance / reach }
        }
        return looked > 0 ? 1 - closed / looked : 1
    }

    /// 0.5 is flat, more is an edge that sticks out, less is a groove. `width`: how far around to look.
    static func curvature(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ scene: RayScene, width: Float, looks: Int) -> Float {
        let (u, v) = sides(n), up = p + n * width
        var sum: Float = 0
        for k in 0..<looks {
            let r = ((Float(k) + 0.5) / Float(looks)).squareRoot() * width, angle = Float(k) * 2.39996323
            let way = u * cos(angle) + v * sin(angle)
            if scene.hit(from: up, along: way, limit: r, any: true) != nil {
                sum += 1
            } else if let hit = scene.hit(from: up + way * r, along: -n, limit: 2 * width) {
                sum += 1 - hit.distance / width
            } else {
                sum -= 1
            }
        }
        // At the edge of a box half of the surroundings are gone. That counts as the most there is.
        let all = sum / Float(looks)
        return min(1, max(0, 0.5 - all))
    }
}
