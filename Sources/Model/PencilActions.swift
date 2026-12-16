import Foundation

/// The iPadOS Pencil double-tap setting, as far as this app cares.
enum PencilTapPreference {
    case switchEraser, switchPrevious, showColor, showInk, ignore
}

enum PencilTapResult: Equatable {
    case setTool(Tool), openColor, openBrush, none
}

enum PencilActions {
    static func resolveTap(_ p: PencilTapPreference, current: Tool, previous: Tool) -> PencilTapResult {
        switch p {
        case .switchEraser:
            if current == .eraser { return .setTool(previous == .eraser ? .brush : previous) }
            return .setTool(.eraser)
        case .switchPrevious:
            return previous == current ? .none : .setTool(previous)
        case .showColor: return .openColor
        case .showInk: return .openBrush
        case .ignore: return .none
        }
    }
}
