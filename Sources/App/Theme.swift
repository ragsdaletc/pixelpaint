import SwiftUI
import UIKit

/// The app's colors, in one place. The area around a model or texture stays gray, so it doesn't
/// change how painted colors look.
enum Theme {
    static let bar = color(0x221730)
    static let panel = color(0x2d1f3d)
    /// Fields, groups and buttons on a panel.
    static let well = color(0x3b2a50)
    static let line = color(0x4b3a62)
    static let ink = color(0xf1ecf8)
    static let dim = color(0xb6a8ca)
    /// What is on, selected or can be pressed.
    static let accent = color(0x7fc2e8)
    /// Text on the accent.
    static let onAccent = color(0x110d1c)
    static let selected = color(0x7fc2e8).opacity(0.28)
    /// How far along its range a value is.
    static let fill = color(0x3f4a98)
    static let wheel = color(0x1a1124)
    static let canvas = color(0x1b1b1d)
    static let grid = color(0x303034)
    static let warning = color(0xf2b25c)
    static let danger = color(0xe0566f)

    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// The four text styles.
extension Font {
    static let panelTitle = Font.headline
    static let section = Font.subheadline.bold()
    static let item = Font.subheadline
    static let note = Font.caption
}

/// A rectangle with its corners cut in two steps, like pixels.
struct Stepped: InsettableShape {
    enum Corner: CGFloat { case small = 2, medium = 3, large = 4 }
    var step: CGFloat
    var inset: CGFloat = 0

    init(_ corner: Corner = .medium) { step = corner.rawValue }

    func inset(by amount: CGFloat) -> Stepped {
        var copy = self
        copy.inset += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        let s = min(step, r.width / 4, r.height / 4)
        let t = 2 * s
        let left = r.minX, right = r.maxX, top = r.minY, bottom = r.maxY
        var p = Path()
        func to(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: CGPoint(x: x, y: y)) }
        p.move(to: CGPoint(x: left + t, y: top))
        to(right - t, top); to(right - t, top + s); to(right - s, top + s); to(right - s, top + t)
        to(right, top + t)
        to(right, bottom - t); to(right - s, bottom - t); to(right - s, bottom - s); to(right - t, bottom - s)
        to(right - t, bottom)
        to(left + t, bottom); to(left + t, bottom - s); to(left + s, bottom - s); to(left + s, bottom - t)
        to(left, bottom - t)
        to(left, top + t); to(left + s, top + t); to(left + s, top + s); to(left + t, top + s)
        p.closeSubpath()
        return p
    }
}

extension View {
    /// A card floating over the canvas.
    func panelStyle() -> some View {
        background(Theme.panel, in: Stepped(.large))
            .overlay(Stepped(.large).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
    }

    /// A label or button floating on the canvas.
    func chipStyle(on: Bool = false) -> some View {
        background(on ? Theme.accent : Theme.bar.opacity(0.92), in: Stepped(.small))
            .overlay(Stepped(.small).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
    }

    /// A field, or one of several choices.
    func wellStyle(on: Bool = false) -> some View {
        background(on ? Theme.accent : Theme.well, in: Stepped(.small))
    }

    /// The content of a popover.
    func popoverStyle() -> some View {
        buttonStyle(.words)
            .foregroundStyle(Theme.ink, Theme.dim, Theme.dim.opacity(0.6))
            .presentationBackground(Theme.panel).presentationCompactAdaptation(.popover)
    }

    /// A Form or List in a sheet. Its rows get their color from `listRowBackground`.
    func sheetStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.panel)
            .toolbarBackground(Theme.bar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

/// The two kinds of button on a panel.
struct PanelButtonStyle: ButtonStyle {
    let main: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        let danger = configuration.role == .destructive
        configuration.label
            .font(.item)
            .foregroundStyle(main ? Theme.onAccent : danger ? Theme.danger : Theme.accent)
            .padding(.horizontal, size == .small ? 8 : 12)
            .frame(minHeight: size == .small ? 30 : 36)
            .background(main ? (danger ? Theme.danger : Theme.accent) : Theme.well, in: Stepped(.small))
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// A button that is only words or an icon.
struct WordButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Theme.danger : Theme.accent)
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == WordButtonStyle {
    static var words: WordButtonStyle { WordButtonStyle() }
}

extension ButtonStyle where Self == PanelButtonStyle {
    static var panel: PanelButtonStyle { PanelButtonStyle(main: false) }
    static var main: PanelButtonStyle { PanelButtonStyle(main: true) }
}

/// A row of choices with one lit.
struct Segments<Value: Hashable>: View {
    struct Item {
        let value: Value
        let title: String
        var icon: String?
    }
    let label: String
    @Binding var selection: Value
    let items: [Item]
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, selection: Binding<Value>, _ items: [(Value, String)]) {
        self.label = label
        _selection = selection
        self.items = items.map { Item(value: $0.0, title: $0.1) }
    }

    init(_ label: String, selection: Binding<Value>, icons: [(Value, String, String)]) {
        self.label = label
        _selection = selection
        items = icons.map { Item(value: $0.0, title: $0.1, icon: $0.2) }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button { selection = item.value } label: {
                    Group {
                        if let icon = item.icon { Icon(icon) } else {
                            Text(item.title).font(.item).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(on ? Theme.accent : Color.clear, in: Stepped(.small))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(Theme.well.frame(height: 36).clipShape(Stepped(.small)))
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A named value shown as a bar: drag sideways to change it, tap to type it.
struct Bar: View {
    let label: String
    let value: Binding<Float>
    let range: ClosedRange<Float>
    var limits: ClosedRange<Float>?
    var integer = false
    var unit = ""
    var least: Float = 0.01
    var onStart: () -> Void = {}
    var onEnd: () -> Void = {}

    init(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, limits: ClosedRange<Float>? = nil,
         integer: Bool = false, unit: String = "", least: Float = 0.01, onStart: @escaping () -> Void = {}, onEnd: @escaping () -> Void = {}) {
        self.label = label
        self.value = value
        self.range = range
        self.limits = limits
        self.integer = integer
        self.unit = unit
        self.least = least
        self.onStart = onStart
        self.onEnd = onEnd
    }

    /// Whole numbers, optionally only every `step`.
    init(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, step: Int = 1, unit: String = "",
         onEnd: @escaping () -> Void = {}) {
        self.init(label, Binding(get: { Float(value.wrappedValue) }, set: { v in
            let n = Int((v / Float(step)).rounded()) * step
            let next = min(range.upperBound, max(range.lowerBound, n))
            if next != value.wrappedValue { value.wrappedValue = next }
        }), Float(range.lowerBound)...Float(range.upperBound), integer: true, unit: unit, onEnd: onEnd)
    }

    /// A share from 0 to 1, shown as a percentage.
    init(percent label: String, _ value: Binding<Double>, from low: Double = 0,
         onStart: @escaping () -> Void = {}, onEnd: @escaping () -> Void = {}) {
        self.init(label, Binding(get: { Float(value.wrappedValue * 100) }, set: { value.wrappedValue = Double($0) / 100 }),
                  Float(low * 100)...100, integer: true, unit: "%", onStart: onStart, onEnd: onEnd)
    }

    var body: some View {
        NumberField(value: value, range: range, clamp: true, limits: limits, integer: integer, width: nil,
                    label: label, unit: unit, least: least, onStart: onStart, onEnd: onEnd)
    }
}
