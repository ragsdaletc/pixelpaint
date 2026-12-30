import SwiftUI

/// What lengths are shown and typed in, everywhere in the scene. The scene itself stays in meters.
enum SceneUnit: String, CaseIterable {
    case m, cm, mm
    case inches = "in"
    case ft

    var perMeter: Float {
        switch self {
        case .m: return 1
        case .cm: return 100
        case .mm: return 1000
        case .inches: return 39.37008
        case .ft: return 3.28084
        }
    }

    /// Goes right after a number.
    var suffix: String { " " + rawValue }

    /// Meters as shown, without the noise of converting back and forth (10 in, not 10.000001 in).
    func shown(_ meters: Float) -> Float {
        guard self != .m, meters.isFinite else { return meters }
        let exact = Double(meters) * Double(perMeter)
        return Float(String(format: "%.6g", exact)) ?? Float(exact)
    }

    func meters(_ shown: Float) -> Float { self == .m ? shown : shown / perMeter }

    func range(_ meters: ClosedRange<Float>) -> ClosedRange<Float> {
        meters.lowerBound * perMeter...meters.upperBound * perMeter
    }

    /// Step sizes for moving things, in meters.
    var steps: [Float] {
        switch self {
        case .m, .cm, .mm: return [0.001, 0.01, 0.1, 1]
        case .inches: return [Float(0.125), 0.25, 1, 12].map(meters)
        case .ft: return [Float(0.1), 0.25, 1, 10].map(meters)
        }
    }
}

extension Binding where Value == Float {
    /// A length in meters, read and set in `unit`.
    func shown(in unit: SceneUnit) -> Binding<Float> {
        Binding(get: { unit.shown(wrappedValue) }, set: { wrappedValue = unit.meters($0) })
    }
}

extension NumberField {
    /// A length in meters, shown and typed in the scene's unit.
    init(length: Binding<Float>, in unit: SceneUnit, range: ClosedRange<Float>?, clamp: Bool = true,
         width: CGFloat? = 120, label: String? = nil, onStart: @escaping () -> Void = {}, onEnd: @escaping () -> Void = {}) {
        self.init(value: length.shown(in: unit), range: range.map(unit.range), clamp: clamp, width: width, label: label,
                  unit: unit.suffix, least: 0.01 * unit.perMeter, onStart: onStart, onEnd: onEnd)
    }
}

extension Bar {
    /// A length in meters, shown and typed in the scene's unit.
    init(length label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, limits: ClosedRange<Float>? = nil,
         in unit: SceneUnit, onStart: @escaping () -> Void = {}, onEnd: @escaping () -> Void = {}) {
        self.init(label, value.shown(in: unit), unit.range(range), limits: limits.map(unit.range), unit: unit.suffix,
                  least: 0.01 * unit.perMeter, onStart: onStart, onEnd: onEnd)
    }
}

extension PaintDocument {
    func chooseUnit(_ next: SceneUnit) {
        guard next != unit else { return }
        unit = next
        markEdited()
    }

    /// Folds an object's children away in the hierarchies, or shows them again.
    func toggleCollapsed(_ id: UUID) {
        if collapsedObjects.remove(id) == nil { collapsedObjects.insert(id) }
        markEdited()
    }
}
