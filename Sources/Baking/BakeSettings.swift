import Foundation

/// What baking can make.
enum BakedMap: String, Codable, CaseIterable, Identifiable {
    case normal, ao, height, curvature, colors
    var id: String { rawValue }

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .ao: return "Ambient occlusion"
        case .height: return "Height"
        case .curvature: return "Curvature"
        case .colors: return "Material colors"
        }
    }

    /// Where its layer holds it.
    var channel: Channel {
        switch self {
        case .normal: return .normal
        case .ao: return .ao
        case .height: return .height
        case .curvature, .colors: return .baseColor
        }
    }

    /// What can be read from the model being painted itself.
    static let fromItself: Set<BakedMap> = [.ao, .curvature]
}

struct BakeSettings: Codable, Equatable {
    enum Source: Codable, Equatable {
        /// The model being painted.
        case itself
        /// Another object in the scene, with everything under it.
        case object(UUID)
        /// A file that isn't part of the project. Only its name is kept.
        case file(String)
    }

    var source = Source.itself
    var maps: Set<BakedMap> = Set(BakedMap.allCases)
    /// How far from the surface to look for the dense model, as a percentage of the model's largest dimension.
    var reach: Float = 3
    /// How far away something can be and still darken, in the same way.
    var distance: Float = 25
    var rays = 128
    /// 0 leaves AO smooth.
    var steps = 0
    /// How wide the edges that curvature finds are, in the same way.
    var width: Float = 1
    /// Places looked at across one pixel, each way.
    var detail = 2
    /// Objects only see their namesakes: Door_low and Door_high.
    var byName = true

    /// What will be made, out of the maps that are on.
    var made: Set<BakedMap> { source == .itself ? maps.intersection(BakedMap.fromItself) : maps }

    static func starting(smooth: Bool) -> BakeSettings {
        var s = BakeSettings()
        if !smooth {
            s.steps = 5
            s.detail = 1
        }
        return s
    }
}

/// Kept on the group that holds the baked layers.
struct BakeRecord: Codable, Equatable {
    var settings: BakeSettings
    /// What the model was like when it was baked (MapBaker.stamps). Nil before the first time.
    var model: UInt64?
    var dense: UInt64?
}

/// Which objects belong together, by name.
enum BakeNames {
    private static let endings = ["low", "high", "lowpoly", "highpoly", "lp", "hp", "lo", "hi"]

    /// "Door_low", "door-HP" and "Door_high.001" are all "door".
    static func base(_ name: String) -> String {
        var n = name.lowercased().trimmingCharacters(in: .whitespaces)
        while true {
            let before = n
            if let dot = n.lastIndex(of: "."), n.index(after: dot) < n.endIndex, n[n.index(after: dot)...].allSatisfy(\.isNumber) {
                n = String(n[..<dot])
            }
            n = n.replacingOccurrences(of: "low_poly", with: "lowpoly").replacingOccurrences(of: "high_poly", with: "highpoly")
            for tail in endings where n.hasSuffix(tail) {
                let rest = n.dropLast(tail.count)
                if let last = rest.last, "_- .".contains(last) {
                    n = String(rest.dropLast())
                    break
                }
            }
            if n == before || n.isEmpty { return before }
        }
    }

    /// For each painted object, the dense ones it looks at. `dense`: an object's own name, then those of what it's in.
    /// Objects without a partner get the dense ones without one.
    static func partners(_ painted: [String], _ dense: [[String]]) -> [[Int]] {
        let names = painted.map(base)
        var out = [[Int]](repeating: [], count: painted.count)
        var alone: [Int] = []
        for (k, chain) in dense.enumerated() {
            var found: Int?
            for name in chain.map(base) where found == nil {
                found = names.firstIndex(of: name)
                    ?? names.indices.filter { !names[$0].isEmpty && name.hasPrefix(names[$0] + "_") }.max { names[$0].count < names[$1].count }
            }
            guard let found else { alone.append(k); continue }
            // Two parts with the same name share what was made for them.
            for i in names.indices where names[i] == names[found] { out[i].append(k) }
        }
        for i in out.indices where out[i].isEmpty { out[i] = alone }
        return out
    }
}
