import SwiftUI
import UIKit

/// A number in a small box. Drag sideways to change it (left lowers, right raises), or tap
/// for a digits keypad. A slow drag makes finer changes. Shows 2 decimals (more for tiny
/// values), or none when `integer`. Values stay as given unless `clamp` is on and a range is
/// set; `limits` replaces the range as the furthest a value can go.
struct NumberField: View {
    @Binding var value: Float
    let range: ClosedRange<Float>?
    let clamp: Bool
    let limits: ClosedRange<Float>?
    let integer: Bool
    /// Nil fills the space there is.
    let width: CGFloat?
    /// Shown inside the box, on the left.
    let label: String?
    let unit: String
    /// The smallest change for each point of a drag without a useful range (0.01, or as much in another unit).
    let least: Float
    /// Called before the first change of a drag, or before a keypad value.
    let onStart: () -> Void
    /// Called when a drag ends or a keypad value is committed (one undo step).
    let onEnd: () -> Void
    @Environment(\.isEnabled) private var enabled

    @State private var pad: KeypadEntry?
    @State private var showPad = false
    @State private var drag: Scrub?

    init(value: Binding<Float>, range: ClosedRange<Float>?, clamp: Bool,
         limits: ClosedRange<Float>? = nil, integer: Bool = false, width: CGFloat? = 120,
         label: String? = nil, unit: String = "", least: Float = 0.01, onStart: @escaping () -> Void = {},
         onEnd: @escaping () -> Void = {}) {
        self._value = value
        self.range = range
        self.clamp = clamp
        self.limits = limits
        self.integer = integer
        self.width = width
        self.label = label
        self.unit = unit
        self.least = least
        self.onStart = onStart
        self.onEnd = onEnd
    }

    // MARK: Pure helpers

    /// The value a typed string means, or nil if it isn't a number. Integer rounds to the
    /// nearest whole number; a range limits the result only when `clamp` is on.
    static func commit(_ text: String, range: ClosedRange<Float>?, clamp: Bool, integer: Bool) -> Float? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let parsed = Float(t), parsed.isFinite else { return nil }
        return limit(parsed, range: range, clamp: clamp, integer: integer)
    }

    static func limit(_ v: Float, range: ClosedRange<Float>?, clamp: Bool, integer: Bool) -> Float {
        var out = integer ? v.rounded() : v
        if clamp, let r = range { out = min(max(out, r.lowerBound), r.upperBound) }
        return out
    }

    /// A range so wide that its span says nothing about a sensible speed (sizes in meters).
    static func isWide(_ r: ClosedRange<Float>, least: Float = 0.01) -> Bool { r.upperBound - r.lowerBound > 150_000 * least }

    /// Positive ranges covering very different sizes move by a percentage instead of a step.
    static func isProportional(_ r: ClosedRange<Float>) -> Bool {
        r.lowerBound > 0 && r.upperBound / r.lowerBound >= 1000
    }

    /// The value after dragging `travel` points from `start`.
    static func scrubbed(_ start: Float, travel: Float, range: ClosedRange<Float>?, integer: Bool, least: Float = 0.01) -> Float {
        if let r = range, !integer, isProportional(r) {
            return max(start, r.lowerBound) * exp(min(max(travel * 0.01, -40), 40))
        }
        return start + travel * scrubStep(range: range, integer: integer, start: start, least: least)
    }

    /// A drag in progress. Points covered slowly count for less.
    struct Scrub {
        let start: Float
        private(set) var travel: Float = 0
        private var x: CGFloat
        private var time: Date

        init(start: Float, x: CGFloat, time: Date) {
            self.start = start
            self.x = x
            self.time = time
        }

        mutating func move(to next: CGFloat, at now: Date) {
            let dx = Float(next - x)
            let speed = abs(dx) / Float(max(now.timeIntervalSince(time), 1.0 / 240))
            travel += dx * min(max(speed / 200, 0.2), 1)
            x = next
            time = now
        }
    }

    /// Value change per point of horizontal drag. A range moves 1/400 of its span per point, at most 0.5;
    /// an unbounded or very wide one moves in proportion to the value (0.5% of the value at drag
    /// start, at least 0.01), so large numbers don't take forever to drag.
    static func scrubStep(range: ClosedRange<Float>?, integer: Bool, start: Float, least: Float = 0.01) -> Float {
        var step: Float
        if let r = range, !isWide(r, least: least) {
            step = min((r.upperBound - r.lowerBound) / 400, 50 * least)
        } else {
            step = max(least, abs(start) * 0.005)
        }
        if integer { step = max(step, 0.1) }
        return step
    }

    /// How much of the box the fill bar covers: the value's place in its range, 0...1, or nil
    /// when there is no (non-empty) range. Values outside the range show empty or full.
    static func fillFraction(_ v: Float, range: ClosedRange<Float>?, least: Float = 0.01) -> Float? {
        guard let r = range, r.upperBound > r.lowerBound, !isWide(r, least: least), !isProportional(r) else { return nil }
        return min(max((v - r.lowerBound) / (r.upperBound - r.lowerBound), 0), 1)
    }

    static func display(_ v: Float, integer: Bool) -> String {
        if integer { return String(format: "%.0f", v) }
        let size = abs(v)
        return String(format: size == 0 || size >= 0.1 ? "%.2f" : (size >= 0.01 ? "%.3f" : "%.5f"), v)
    }

    // MARK: View

    var body: some View {
        HStack(spacing: 8) {
            if let label {
                Text(label).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            Text(Self.display(value, integer: integer) + unit).monospacedDigit().lineLimit(1).layoutPriority(1)
        }
            .font(.item)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(width: width, height: 34, alignment: .trailing)
            .background(fillBar)
            .clipShape(Stepped(.small))
            .opacity(enabled ? 1 : 0.4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { openPad() }
            .gesture(scrub)
            .popover(isPresented: $showPad) {
                NumberKeypad(entry: Binding(get: { pad ?? KeypadEntry(value: value, integer: integer) },
                                            set: { pad = $0 }),
                             integer: integer,
                             done: { applyPad(); showPad = false })
            }
            // Tapping outside the pad dismisses it; that also commits.
            .onChange(of: showPad) { _, isShown in
                if !isShown { applyPad() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAdjustableAction { direction in
                let step = max(Self.scrubStep(range: range, integer: integer, start: value, least: least) * 4, integer ? 1 : 0)
                let raw = value + (direction == .increment ? step : -step)
                onStart()
                value = Self.limit(raw, range: limits ?? range, clamp: clamp || limits != nil, integer: integer)
                onEnd()
            }
            .accessibilityValue(Self.display(value, integer: integer) + unit)
    }

    /// Box background, with a bar from the left showing the value's place in its range.
    private var fillBar: some View {
        let fraction = CGFloat(Self.fillFraction(value, range: range, least: least) ?? 0)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Theme.well
                Theme.fill
                    .frame(width: geo.size.width * fraction)
            }
        }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                guard var move = drag else {
                    onStart()
                    drag = Scrub(start: value, x: g.translation.width, time: g.time)
                    return
                }
                move.move(to: g.translation.width, at: g.time)
                drag = move
                let raw = Self.scrubbed(move.start, travel: move.travel, range: range, integer: integer, least: least)
                value = Self.limit(raw, range: limits ?? range, clamp: clamp || limits != nil, integer: integer)
            }
            .onEnded { _ in
                let moved = drag?.travel ?? 0
                drag = nil
                if moved != 0 { onEnd() }
            }
    }

    private func openPad() {
        pad = KeypadEntry(value: value, integer: integer)
        showPad = true
    }

    /// Commits the keypad entry once (Done, or tapping outside the pad).
    private func applyPad() {
        guard let entry = pad else { return }
        pad = nil
        if let v = entry.result(range: limits ?? range, clamp: clamp || limits != nil), v != value {
            onStart()
            value = v
            onEnd()
        }
    }
}

/// What the keypad has typed so far. The current value starts "fresh": the first digit or
/// dot replaces it; sign and backspace edit it.
struct KeypadEntry: Equatable {
    enum Key: Equatable {
        case digit(Int), dot, sign, backspace, clear
    }

    private(set) var text: String
    private(set) var fresh = true
    let integer: Bool

    init(value: Float, integer: Bool, precise: Bool = false) {
        self.text = precise ? value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...8))) : NumberField.display(value, integer: integer)
        self.integer = integer
    }

    mutating func press(_ key: Key) {
        switch key {
        case .digit(let d):
            if fresh { text = "" }
            if text == "0" { text = "" } else if text == "-0" { text = "-" }
            text += String(d)
        case .dot:
            guard !integer else { return }
            if fresh { text = "" }
            guard !text.contains(".") else { break }
            if text.isEmpty || text == "-" { text += "0" }
            text += "."
        case .sign:
            text = text.hasPrefix("-") ? String(text.dropFirst()) : "-" + text
        case .backspace:
            if !text.isEmpty { text.removeLast() }
        case .clear:
            text = ""
        }
        fresh = false
    }

    /// The value to set, or nil when the entry isn't a number (empty, or a lone minus).
    func result(range: ClosedRange<Float>?, clamp: Bool) -> Float? {
        NumberField.commit(text, range: range, clamp: clamp, integer: integer)
    }
}

/// Digits keypad shown in a popover by `NumberField`.
struct NumberKeypad: View {
    @Binding var entry: KeypadEntry
    let integer: Bool
    let done: () -> Void

    private static let rows: [[KeypadEntry.Key]] = [
        [.digit(7), .digit(8), .digit(9)],
        [.digit(4), .digit(5), .digit(6)],
        [.digit(1), .digit(2), .digit(3)],
        [.sign, .digit(0), .dot],
    ]

    var body: some View {
        VStack(spacing: 8) {
            Text(entry.text.isEmpty ? " " : entry.text)
                .font(.title2.monospacedDigit())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 12)
                .frame(height: 48)
                .background(Theme.well, in: Stepped(.small))
            ForEach(0..<Self.rows.count, id: \.self) { r in
                HStack(spacing: 8) {
                    ForEach(0..<Self.rows[r].count, id: \.self) { c in
                        key(Self.rows[r][c])
                    }
                }
            }
            HStack(spacing: 8) {
                key(.clear)
                key(.backspace)
                Button(action: done) {
                    Text("Done").font(.panelTitle).foregroundStyle(Theme.onAccent)
                        .frame(width: 64, height: 48)
                        .background(Theme.accent, in: Stepped(.small))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(12)
        .frame(width: 232)
        .popoverStyle()
    }

    @ViewBuilder
    private func key(_ k: KeypadEntry.Key) -> some View {
        if k == .dot && integer {
            Color.clear.frame(width: 64, height: 48)
        } else {
            Button { entry.press(k) } label: {
                Text(Self.label(k)).font(.title3)
                    .frame(width: 64, height: 48)
                    .background(Theme.well, in: Stepped(.small))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.accessibility(k))
        }
    }

    private static func label(_ k: KeypadEntry.Key) -> String {
        switch k {
        case .digit(let d): return String(d)
        case .dot: return "."
        case .sign: return "±"
        case .backspace: return "⌫"
        case .clear: return "C"
        }
    }

    private static func accessibility(_ k: KeypadEntry.Key) -> String {
        switch k {
        case .digit(let d): return String(d)
        case .dot: return "Decimal point"
        case .sign: return "Change sign"
        case .backspace: return "Delete"
        case .clear: return "Clear"
        }
    }
}
