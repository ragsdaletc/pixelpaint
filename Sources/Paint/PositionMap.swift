import Foundation
import simd

/// For one material: where on the model every texel is, found by drawing the mesh's triangles in UV space. A 3D brush
/// paints every texel whose position falls inside it, which is what lets strokes continue across UV seams.
/// It only keeps which triangle a texel is on. Its position and normal are worked out again when they're needed.
final class PositionMap {
    let width: Int
    let height: Int

    private struct Triangle {
        var a: UInt32, b: UInt32, c: UInt32
        /// Triangles sharing a UV point are one island.
        var island: Int32
        var owner: Int32
    }
    /// The triangle in the upper 28 bits. The others are 0 if it covers the texel itself, or say which neighbor's
    /// place the texel uses (see `dilate`).
    private let codes: UnsafeMutablePointer<UInt32>
    private static let none = UInt32.max
    private let triangles: UnsafeMutablePointer<Triangle>
    private let triangleCount: Int
    /// The corners the triangles use.
    private let corners: UnsafeMutablePointer<Vertex>
    private let cornerCount: Int
    /// Approximate world-space size of one texel.
    let texelWorldSize: Float
    let isEmpty: Bool

    /// Another spot on the model that shows a texel. Faces that share UVs give one texel several
    /// spots: `spot` gives the last one, and these are the rest.
    struct Place {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var texel: Int32
        var owner: Int32
    }
    let shared: [Place]
    /// Keeps a model with very many stacked faces from using up the memory.
    static let sharedLimit = 1_500_000

    /// `parts` limits submeshes (by first index) to these index ranges.
    init(mesh: MeshData, materialIndex: Int, width: Int, height: Int, parts: [Int: [Range<Int>]]? = nil) {
        var pieces: [(sub: Submesh, range: Range<Int>)] = []
        for sub in mesh.submeshes where sub.materialIndex == materialIndex {
            let whole = sub.indexStart..<(sub.indexStart + sub.indexCount)
            for range in parts?[sub.indexStart] ?? [whole] { pieces.append((sub, range)) }
        }
        self.width = width
        self.height = height
        let n = width * height

        // Union-find over UV points so every triangle knows its island.
        var parent: [Int] = []
        var keyIndex: [SIMD2<Int32>: Int] = [:]
        func find(_ i: Int) -> Int {
            var r = i
            while parent[r] != r { r = parent[r] }
            var c = i
            while parent[c] != r { let next = parent[c]; parent[c] = r; c = next }
            return r
        }
        func node(_ uv: SIMD2<Float>) -> Int {
            let k = SIMD2<Int32>(Int32(clamping: Int((uv.x * Float(width) * 64).rounded())),
                                 Int32(clamping: Int((uv.y * Float(height) * 64).rounded())))
            if let i = keyIndex[k] { return i }
            parent.append(parent.count)
            keyIndex[k] = parent.count - 1
            return parent.count - 1
        }
        var list: [Triangle] = []
        var used: [UInt32] = []
        var place = [UInt32](repeating: .max, count: mesh.vertices.count)
        func corner(_ t: Int) -> UInt32 {
            let v = Int(mesh.indices[t])
            if place[v] == .max {
                place[v] = UInt32(used.count)
                used.append(UInt32(v))
            }
            return place[v]
        }
        for piece in pieces {
            let object = Int32(mesh.owner(piece.sub) ?? -1)
            var t = piece.range.lowerBound
            while t + 2 < piece.range.upperBound {
                let a = node(mesh.vertices[Int(mesh.indices[t])].uv)
                let b = node(mesh.vertices[Int(mesh.indices[t + 1])].uv)
                let c = node(mesh.vertices[Int(mesh.indices[t + 2])].uv)
                let ra = find(a), rb = find(b)
                if ra != rb { parent[rb] = ra }
                let ra2 = find(a), rc = find(c)
                if ra2 != rc { parent[rc] = ra2 }
                list.append(Triangle(a: corner(t), b: corner(t + 1), c: corner(t + 2), island: Int32(a), owner: object))
                t += 3
            }
        }
        for k in list.indices { list[k].island = Int32(find(Int(list[k].island))) }

        triangleCount = list.count
        triangles = .allocate(capacity: max(1, list.count))
        triangles.initialize(from: list, count: list.count)
        cornerCount = used.count
        corners = .allocate(capacity: max(1, used.count))
        for (k, v) in used.enumerated() { (corners + k).initialize(to: mesh.vertices[Int(v)]) }
        codes = .allocate(capacity: max(1, n))
        codes.initialize(repeating: Self.none, count: n)

        var area: Double = 0
        var coveredCount = 0, sharedCount = 0
        var others: [Place] = []
        let W = Float(width), H = Float(height)
        for k in 0..<min(list.count, Int(Self.none >> 4)) {
            let a = corners[Int(list[k].a)], b = corners[Int(list[k].b)], c = corners[Int(list[k].c)]
            let face = simd_length(simd_cross(b.position - a.position, c.position - a.position)) * 0.5
            area += Double(face)
            let p0 = SIMD2<Float>(a.uv.x * W, a.uv.y * H)
            let p1 = SIMD2<Float>(b.uv.x * W, b.uv.y * H)
            let p2 = SIMD2<Float>(c.uv.x * W, c.uv.y * H)
            guard p0.x.isFinite, p0.y.isFinite, p1.x.isFinite, p1.y.isFinite,
                  p2.x.isFinite, p2.y.isFinite else { continue }
            let denom = (p1.y - p2.y) * (p0.x - p2.x) + (p2.x - p1.x) * (p0.y - p2.y)
            if abs(denom) < 1e-10 { continue }
            // Half a texel on this face. Triangles that only share an edge are closer than that.
            let apart = 0.5 * face / abs(denom)

            let minX = max(0, Int(max(-1, min(p0.x, p1.x, p2.x).rounded(.down))))
            let maxX = min(width - 1, Int(min(W, max(p0.x, p1.x, p2.x).rounded(.up))))
            let minY = max(0, Int(max(-1, min(p0.y, p1.y, p2.y).rounded(.down))))
            let maxY = min(height - 1, Int(min(H, max(p0.y, p1.y, p2.y).rounded(.up))))
            if minX > maxX || minY > maxY { continue }

            for y in minY...maxY {
                let py = Float(y) + 0.5
                for x in minX...maxX {
                    let px = Float(x) + 0.5
                    let w0 = ((p1.y - p2.y) * (px - p2.x) + (p2.x - p1.x) * (py - p2.y)) / denom
                    let w1 = ((p2.y - p0.y) * (px - p2.x) + (p0.x - p2.x) * (py - p2.y)) / denom
                    let w2 = 1 - w0 - w1
                    let eps: Float = -1e-4
                    if w0 < eps || w1 < eps || w2 < eps { continue }
                    let i = y * width + x
                    if codes[i] == Self.none {
                        coveredCount += 1
                    } else {
                        let p = a.position * w0 + b.position * w1 + c.position * w2
                        let before = Self.work(out: list[Int(codes[i] >> 4)], x, y, corners, W, H)
                        if simd_distance_squared(before.position, p) > apart {
                            sharedCount += 1
                            if others.count < Self.sharedLimit {
                                others.append(Place(position: before.position, normal: before.normal, texel: Int32(i),
                                                    owner: list[Int(codes[i] >> 4)].owner))
                            }
                        }
                    }
                    codes[i] = UInt32(k) << 4
                }
            }
        }

        Self.dilate(codes, width, height)
        if !others.isEmpty {
            // What's next to several spots belongs to all of them too.
            var stacked: [Int32: [Int]] = [:]
            for k in others.indices { stacked[others[k].texel, default: []].append(k) }
            for i in 0..<n where codes[i] != Self.none && codes[i] & 15 != 0 {
                for k in stacked[Int32(Self.source(i, codes[i], width))] ?? [] {
                    var place = others[k]
                    place.texel = Int32(i)
                    others.append(place)
                }
            }
        }
        shared = others
        isEmpty = coveredCount == 0
        // Every spot counts, so stacked faces don't make a texel look larger than it is.
        let tws = coveredCount > 0 ? Float((area / Double(coveredCount + sharedCount)).squareRoot()) : 0.01
        texelWorldSize = tws > 0 ? tws : 0.01

        across = (width + 63) / 64
        down = (height + 63) / 64
        levels = [8, 64, 512].map { Level(side: $0, width, height) }
        measure()
    }

    deinit {
        codes.deallocate()
        triangles.deallocate()
        corners.deallocate()
        for level in levels { level.low.deallocate(); level.high.deallocate() }
    }

    /// Edge texels whose centers miss every triangle are still visible on the model (nearest sampling), so they get
    /// the place of a neighbor.
    private static func dilate(_ codes: UnsafeMutablePointer<UInt32>, _ width: Int, _ height: Int) {
        DispatchQueue.concurrentPerform(iterations: height) { y in
            for x in 0..<width where codes[y * width + x] == none {
                search: for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                        // One that only got its own place now doesn't count.
                        let there = codes[ny * width + nx]
                        if there != none, there & 15 == 0 {
                            codes[y * width + x] = there | UInt32((dy + 1) * 3 + dx + 2)
                            break search
                        }
                    }
                }
            }
        }
    }

    /// The texel whose place this one has.
    @inline(__always) private static func source(_ i: Int, _ code: UInt32, _ width: Int) -> Int {
        let way = Int(code & 15)
        if way == 0 { return i }
        return i + ((way - 1) / 3 - 1) * width + (way - 1) % 3 - 1
    }

    @inline(__always)
    private static func work(out t: Triangle, _ x: Int, _ y: Int, _ corners: UnsafePointer<Vertex>,
                             _ W: Float, _ H: Float) -> (position: SIMD3<Float>, normal: SIMD3<Float>) {
        let a = corners[Int(t.a)], b = corners[Int(t.b)], c = corners[Int(t.c)]
        let p0 = SIMD2<Float>(a.uv.x * W, a.uv.y * H)
        let p1 = SIMD2<Float>(b.uv.x * W, b.uv.y * H)
        let p2 = SIMD2<Float>(c.uv.x * W, c.uv.y * H)
        let denom = (p1.y - p2.y) * (p0.x - p2.x) + (p2.x - p1.x) * (p0.y - p2.y)
        let px = Float(x) + 0.5, py = Float(y) + 0.5
        let w0 = ((p1.y - p2.y) * (px - p2.x) + (p2.x - p1.x) * (py - p2.y)) / denom
        let w1 = ((p2.y - p0.y) * (px - p2.x) + (p0.x - p2.x) * (py - p2.y)) / denom
        let w2 = 1 - w0 - w1
        let p = a.position * w0 + b.position * w1 + c.position * w2
        let nn = a.normal * w0 + b.normal * w1 + c.normal * w2
        return (p, simd_length_squared(nn) > 1e-20 ? simd_normalize(nn) : .zero)
    }

    // MARK: One texel

    /// Where a texel is on the model, if any triangle shows it.
    @inline(__always) func spot(_ i: Int) -> (position: SIMD3<Float>, normal: SIMD3<Float>)? {
        let code = codes[i]
        if code == Self.none { return nil }
        let from = Self.source(i, code, width)
        return Self.work(out: triangles[Int(code >> 4)], from % width, from / width, corners, Float(width), Float(height))
    }

    @inline(__always) func isCovered(_ i: Int) -> Bool { codes[i] != Self.none }
    /// Covered by a triangle itself, not only next to one.
    @inline(__always) func isDrawn(_ i: Int) -> Bool { codes[i] != Self.none && codes[i] & 15 == 0 }
    /// UV island id (-1 = no triangle).
    @inline(__always) func island(_ i: Int) -> Int32 { codes[i] == Self.none ? -1 : triangles[Int(codes[i] >> 4)].island }
    @inline(__always) func owner(_ i: Int) -> Int32 { codes[i] == Self.none ? -1 : triangles[Int(codes[i] >> 4)].owner }

    /// One of the above for every texel, row by row.
    struct Each<Element>: RandomAccessCollection {
        fileprivate let map: PositionMap
        fileprivate let value: (PositionMap, Int) -> Element
        var startIndex: Int { 0 }
        var endIndex: Int { map.width * map.height }
        subscript(i: Int) -> Element {
            precondition(i >= 0 && i < endIndex)
            return value(map, i)
        }
    }

    var positions: Each<SIMD3<Float>> { Each(map: self) { $0.spot($1)?.position ?? .zero } }
    var normals: Each<SIMD3<Float>> { Each(map: self) { $0.spot($1)?.normal ?? .zero } }
    var covered: Each<Bool> { Each(map: self) { $0.isCovered($1) } }
    var drawn: Each<Bool> { Each(map: self) { $0.isDrawn($1) } }
    var islands: Each<Int32> { Each(map: self) { $0.island($1) } }
    var owners: Each<Int32> { Each(map: self) { $0.owner($1) } }

    // MARK: Near a place

    /// How far the texels of each square of the texture reach on the model. An empty one has `low` above `high`.
    private final class Level {
        let side: Int, across: Int, down: Int
        let low: UnsafeMutablePointer<SIMD3<Float>>, high: UnsafeMutablePointer<SIMD3<Float>>

        init(side: Int, _ width: Int, _ height: Int) {
            self.side = side
            across = (width + side - 1) / side
            down = (height + side - 1) / side
            low = .allocate(capacity: across * down)
            high = .allocate(capacity: across * down)
            low.initialize(repeating: SIMD3(repeating: .infinity), count: across * down)
            high.initialize(repeating: SIMD3(repeating: -.infinity), count: across * down)
        }

        @inline(__always) func add(_ i: Int, _ a: SIMD3<Float>, _ b: SIMD3<Float>) {
            low[i] = simd_min(low[i], a)
            high[i] = simd_max(high[i], b)
        }

        @inline(__always) func touches(_ i: Int, _ center: SIMD3<Float>, _ reach: Float) -> Bool {
            let a = low[i], b = high[i]
            if a.x > b.x { return false }
            let d = simd_max(simd_max(a - center, center - b), SIMD3(repeating: 0))
            return simd_length_squared(d) <= reach
        }
    }
    /// From small to large squares.
    private let levels: [Level]
    /// How many blocks there are. They're the same 64 × 64 ones images have.
    let across: Int, down: Int
    /// For each block, where its other spots begin in `sharedOrder`. Empty without any.
    private var sharedStart: [Int32] = []
    private var sharedOrder: [Int32] = []
    private var sharedLow: [SIMD3<Float>] = []
    private var sharedHigh: [SIMD3<Float>] = []
    private var sharedBlocks: [Int] = []

    private func measure() {
        let small = levels[0], width = self.width, height = self.height
        DispatchQueue.concurrentPerform(iterations: small.down) { ty in
            for y in ty * 8..<min(height, ty * 8 + 8) {
                for x in 0..<width {
                    if let p = spot(y * width + x)?.position { small.add(ty * small.across + x / 8, p, p) }
                }
            }
        }
        for k in 1..<levels.count {
            let from = levels[k - 1], to = levels[k], many = to.side / from.side
            for y in 0..<from.down {
                for x in 0..<from.across where from.low[y * from.across + x].x <= from.high[y * from.across + x].x {
                    to.add(y / many * to.across + x / many, from.low[y * from.across + x], from.high[y * from.across + x])
                }
            }
        }
        guard !shared.isEmpty else { return }
        let count = across * down
        var start = [Int32](repeating: 0, count: count + 1)
        sharedLow = [SIMD3<Float>](repeating: SIMD3(repeating: .infinity), count: count)
        sharedHigh = [SIMD3<Float>](repeating: SIMD3(repeating: -.infinity), count: count)
        for place in shared {
            let b = block(of: Int(place.texel))
            start[b + 1] += 1
            sharedLow[b] = simd_min(sharedLow[b], place.position)
            sharedHigh[b] = simd_max(sharedHigh[b], place.position)
        }
        for b in 0..<count { start[b + 1] += start[b] }
        var next = start
        sharedOrder = [Int32](repeating: 0, count: shared.count)
        for k in shared.indices {
            let b = block(of: Int(shared[k].texel))
            sharedOrder[Int(next[b])] = Int32(k)
            next[b] += 1
        }
        sharedStart = start
        sharedBlocks = (0..<count).filter { start[$0] < start[$0 + 1] }
    }

    @inline(__always) private func block(of texel: Int) -> Int { texel / width / 64 * across + texel % width / 64 }

    /// A little further than `radius`, so nothing is missed by rounding.
    @inline(__always) private static func reach(_ radius: Float) -> Float { radius * radius * 1.0001 + 1e-20 }

    /// Calls `body` with every 8 × 8 square (by column and row) that reaches into the ball.
    @inline(__always)
    private func squares(near center: SIMD3<Float>, _ radius: Float, _ body: (Int, Int) -> Void) {
        let reach = Self.reach(radius), small = levels[0], middle = levels[1], large = levels[2]
        for ly in 0..<large.down {
            for lx in 0..<large.across where large.touches(ly * large.across + lx, center, reach) {
                for my in ly * 8..<min(middle.down, ly * 8 + 8) {
                    for mx in lx * 8..<min(middle.across, lx * 8 + 8) where middle.touches(my * middle.across + mx, center, reach) {
                        for sy in my * 8..<min(small.down, my * 8 + 8) {
                            for sx in mx * 8..<min(small.across, mx * 8 + 8) where small.touches(sy * small.across + sx, center, reach) {
                                body(sx, sy)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The blocks with any spot that might lie within `radius` of `center`.
    func blocks(near center: SIMD3<Float>, radius: Float) -> [Int] {
        let reach = Self.reach(radius), middle = levels[1], large = levels[2]
        var out: [Int] = []
        for ly in 0..<large.down {
            for lx in 0..<large.across where large.touches(ly * large.across + lx, center, reach) {
                for by in ly * 8..<min(down, ly * 8 + 8) {
                    for bx in lx * 8..<min(across, lx * 8 + 8) where middle.touches(by * across + bx, center, reach) {
                        out.append(by * across + bx)
                    }
                }
            }
        }
        for b in sharedBlocks where !middle.touches(b, center, reach) && sharedTouches(b, center, reach) { out.append(b) }
        return out
    }

    private func sharedTouches(_ b: Int, _ center: SIMD3<Float>, _ reach: Float) -> Bool {
        Self.touches(sharedLow[b], sharedHigh[b], center, reach)
    }

    private static func touches(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ center: SIMD3<Float>, _ reach: Float) -> Bool {
        simd_length_squared(simd_max(simd_max(low - center, center - high), SIMD3(repeating: 0))) <= reach
    }

    /// Calls `body` with the texel, position and normal of every spot in a block that might lie within `radius` of
    /// `center`. A texel that several faces share can come up more than once. `skip` can leave out texels by column and row.
    @inline(__always)
    func forEachPlace(inBlock b: Int, near center: SIMD3<Float>, radius: Float, skip: (Int, Int) -> Bool = { _, _ in false },
                      _ body: (Int, SIMD3<Float>, SIMD3<Float>) -> Void) {
        let reach = Self.reach(radius), small = levels[0], bx = b % across, by = b / across
        if levels[1].touches(b, center, reach) {
            for sy in by * 8..<min(small.down, by * 8 + 8) {
                for sx in bx * 8..<min(small.across, bx * 8 + 8) where small.touches(sy * small.across + sx, center, reach) {
                    for y in sy * 8..<min(height, sy * 8 + 8) {
                        for x in sx * 8..<min(width, sx * 8 + 8) where !skip(x, y) {
                            let i = y * width + x
                            if let s = spot(i) { body(i, s.position, s.normal) }
                        }
                    }
                }
            }
        }
        forEachShared(b) { place in body(Int(place.texel), place.position, place.normal) }
    }

    /// The other spots of a block's texels.
    @inline(__always) private func forEachShared(_ b: Int, _ body: (Place) -> Void) {
        guard !sharedStart.isEmpty else { return }
        for k in Int(sharedStart[b])..<Int(sharedStart[b + 1]) { body(shared[Int(sharedOrder[k])]) }
    }

    /// The same for the whole texture.
    func forEachPlace(near center: SIMD3<Float>, radius: Float, _ body: (Int, SIMD3<Float>, SIMD3<Float>) -> Void) {
        squares(near: center, radius) { sx, sy in
            for y in sy * 8..<min(height, sy * 8 + 8) {
                for x in sx * 8..<min(width, sx * 8 + 8) {
                    if let s = spot(y * width + x) { body(y * width + x, s.position, s.normal) }
                }
            }
        }
        let reach = Self.reach(radius)
        for b in sharedBlocks where sharedTouches(b, center, reach) {
            forEachShared(b) { place in body(Int(place.texel), place.position, place.normal) }
        }
    }

    /// Calls `body` with the texel, position, normal and object of every spot there is.
    func forEachPlace(_ body: (Int, SIMD3<Float>, SIMD3<Float>, Int) -> Void) {
        for i in 0..<width * height {
            if let s = spot(i) { body(i, s.position, s.normal, Int(owner(i))) }
        }
        for place in shared { body(Int(place.texel), place.position, place.normal, Int(place.owner)) }
    }

    /// What `body` makes of every spot there is, block by block. Several cores work on it at once.
    func collect<T>(_ body: (Int, SIMD3<Float>, SIMD3<Float>, Int, inout [T]) -> Void) -> [T] {
        var found = [[T]](repeating: [], count: across * down)
        found.withUnsafeMutableBufferPointer { found in
            let out = found.baseAddress!
            DispatchQueue.concurrentPerform(iterations: across * down) { b in
                var list: [T] = []
                let x0 = b % across * 64, y0 = b / across * 64
                for y in y0..<min(height, y0 + 64) {
                    for x in x0..<min(width, x0 + 64) {
                        let i = y * width + x
                        if let s = spot(i) { body(i, s.position, s.normal, Int(owner(i)), &list) }
                    }
                }
                forEachShared(b) { place in body(Int(place.texel), place.position, place.normal, Int(place.owner), &list) }
                out[b] = list
            }
        }
        return Array(found.joined())
    }

    /// Calls `body` with every texel index that might lie within `radius` of `center`.
    func forEachCandidate(near center: SIMD3<Float>, radius: Float, _ body: (Int) -> Void) {
        squares(near: center, radius) { sx, sy in
            for y in sy * 8..<min(height, sy * 8 + 8) {
                for x in sx * 8..<min(width, sx * 8 + 8) where isCovered(y * width + x) { body(y * width + x) }
            }
        }
    }

    /// Settles which of two spots comes first when both are equally far: always the same one, wherever it is on the texture.
    func comes(_ a: SIMD3<Float>, _ i: Int, before b: SIMD3<Float>, _ j: Int) -> Bool {
        let cell = max(texelWorldSize * 4, 1e-5), p = (a / cell).rounded(.down), q = (b / cell).rounded(.down)
        if p.z != q.z { return p.z < q.z }
        if p.y != q.y { return p.y < q.y }
        if p.x != q.x { return p.x < q.x }
        return i < j
    }
}
