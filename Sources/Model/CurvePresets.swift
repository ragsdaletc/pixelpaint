import Foundation
import simd

enum CurvePreset: String, CaseIterable {
    case line = "Line", arc = "Arc", circle = "Circle", rectangle = "Rectangle"
}

/// Personal starting settings only. Each curve stores its own fully resolved recipe.
struct CurveDefaults: Codable, Equatable {
    var size: Float = 1
    var plane = 0
    var radius: Float = 0.1
    var sides = 16
    var steps = 6
    var caps = true

    private static let key = "curveDefaults.v1"
    static func load(from store: UserDefaults = .standard) -> Self {
        guard let data = store.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              (0.01...10000).contains(value.size), (0...2).contains(value.plane),
              (0.001...2).contains(value.radius), (3...96).contains(value.sides),
              (1...16).contains(value.steps) else { return Self() }
        return value
    }

    func save(to store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key) }
    }

    func recipe(_ preset: CurvePreset?) -> CurveSurface {
        typealias P = SIMD2<Float>
        let r = size / 2
        var path = CurvePath(steps: steps, plane: plane)
        switch preset {
        case .line:
            path.points = [P(-r,0), P(r,0)]
            path.smooth = false
        case .arc, .circle:
            path.closed = preset == .circle
            for i in 0..<(path.closed ? 12 : 7) {
                let angle = Float(i) * .pi / 6
                let y = sinf(angle) - (path.closed ? 0 : 0.5)
                path.points.append(P(cosf(angle), y) * r)
            }
        case .rectangle:
            path.closed = true
            path.smooth = false
            let h = r * 0.6
            path.points = [P(-r,-h), P(r,-h), P(r,h), P(-r,h)]
        case nil: break
        }
        let positions = path.points.map { path.world($0) }
        return CurveSurface(path: path, radius: radius, sides: sides, caps: caps, spatial: positions, bevel: false)
    }
}
