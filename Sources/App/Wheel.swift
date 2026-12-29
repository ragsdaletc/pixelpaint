import Foundation

/// A tool that can sit on a radial menu. The raw value is the stable name saved with a layout.
protocol WheelAction: RawRepresentable, Hashable where RawValue == String {
    var title: String { get }
    var icon: String { get }
    /// Names that left the wheel, and what takes their place in a saved layout.
    static var replaced: [String: String] { get }
}

extension WheelAction {
    static var replaced: [String: String] { [:] }
}

/// Every mode's wheel has the same eight places, so tools with the same job can sit in the same
/// spot everywhere. An empty place stays empty instead of moving the others.
enum Wheel {
    static let count = 8
    static let positions = ["Top","Top right","Right","Bottom right","Bottom","Bottom left","Left","Top left"]
    static func key(_ page: String) -> String { "wheel.v2." + page }

    /// Nothing saved, or anything but eight places, gives the defaults. Unknown and repeated names leave a gap.
    static func decode<A: WheelAction>(_ raw: String, defaults: [A], choices: [A]) -> [A?] {
        let names = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard names.count == count else { return defaults }
        var seen = Set<A>()
        return names.map { name -> A? in
            var name = String(name)
            if let next = A.replaced[name] {
                // Already on this wheel: it stays where the user put it.
                if names.contains(where: { $0 == next }) { return nil }
                name = next
            }
            guard let action = A(rawValue: name), choices.contains(action), seen.insert(action).inserted else { return nil }
            return action
        }
    }

    static func encode<A: WheelAction>(_ slots: [A?]) -> String {
        slots.map { $0?.rawValue ?? "" }.joined(separator: ",")
    }

    /// Fills the first empty place; a full wheel stays as it is.
    static func adding<A: WheelAction>(_ action: A, to slots: [A?]) -> [A?] {
        var next = slots
        if !next.contains(action), let gap = next.firstIndex(where: { $0 == nil }) { next[gap] = action }
        return next
    }
}
