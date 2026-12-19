import SwiftUI
import UIKit

/// A number in a small box. Drag sideways to change it (left lowers, right raises), or tap
/// for a digits keypad. Shows 2 decimals, or none when `integer`. Values stay as given unless
/// `clamp` is on and a range is set.
struct NumberField: View {
    @Binding var value: Float
    let range: ClosedRange<Float>?
    let clamp: Bool
    let integer: Bool
    /// Called when a drag ends or a keypad value is committed (one undo step).
    let onEnd: () -> Void

    @State private var pad: KeypadEntry?
    @State private var showPad = false
    @State private var scrubStart: Float?

    init(value: Binding<Float>, range: ClosedRange<Float>?, clamp: Bool, integer: Bool = false,
         onEnd: @escaping () -> Void = {}) {
        self._value = value
        self.range = range
        self.clamp = clamp
        self.integer = integer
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

    /// Value change per point of horizontal drag. A range moves 1/200 of its span per point;
    /// an unbounded value moves in proportion to its size (0.5% of the value at drag start,
    /// at least 0.01), so large numbers don't take forever to drag.
    static func scrubStep(range: ClosedRange<Float>?, integer: Bool, start: Float) -> Float {
        var step: Float
        if let r = range {
            step = (r.upperBound - r.lowerBound) / 200
        } else {
            step = max(0.01, abs(start) * 0.005)
        }
        if integer { step = max(step, 0.1) }
        return step
    }

    /// How much of the box the fill bar covers: the value's place in its range, 0...1, or nil
    /// when there is no (non-empty) range. Values outside the range show empty or full.
    static func fillFraction(_ v: Float, range: ClosedRange<Float>?) -> Float? {
        guard let r = range, r.upperBound > r.lowerBound else { return nil }
        return min(max((v - r.lowerBound) / (r.upperBound - r.lowerBound), 0), 1)
    }

    static func display(_ v: Float, integer: Bool) -> String {
        integer ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    // MARK: View

    var body: some View {
        Text(Self.display(value, integer: integer))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(width: 120, height: 34, alignment: .trailing)
            .background(fillBar)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.35)))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { openPad() }
            .gesture(scrub)
            .popover(isPresented: $showPad) {
                NumberKeypad(entry: Binding(get: { pad ?? KeypadEntry(value: value, integer: integer) },
                                            set: { pad = $0 }),
                             integer: integer,
                             done: { applyPad(); showPad = false })
                    .presentationCompactAdaptation(.popover)
            }
            // Tapping outside the pad dismisses it; that also commits.
            .onChange(of: showPad) { _, isShown in
                if !isShown { applyPad() }
            }
            .accessibilityValue(Self.display(value, integer: integer))
    }

    /// Box background, with an accent tint from the left showing the value's place in its range.
    private var fillBar: some View {
        let fraction = CGFloat(Self.fillFraction(value, range: range) ?? 0)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color(.tertiarySystemFill)
                Color.accentColor.opacity(0.3)
                    .frame(width: geo.size.width * fraction)
            }
        }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                let start = scrubStart ?? value
                scrubStart = start
                let step = Self.scrubStep(range: range, integer: integer, start: start)
                let raw = start + Float(g.translation.width) * step
                value = Self.limit(raw, range: range, clamp: clamp, integer: integer)
            }
            .onEnded { _ in
                scrubStart = nil
                onEnd()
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
        if let v = entry.result(range: range, clamp: clamp), v != value {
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
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill)))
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
                    Text("Done").font(.headline).foregroundStyle(.white)
                        .frame(width: 64, height: 48)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 232)
    }

    @ViewBuilder
    private func key(_ k: KeypadEntry.Key) -> some View {
        if k == .dot && integer {
            Color.clear.frame(width: 64, height: 48)
        } else {
            Button { entry.press(k) } label: {
                Text(Self.label(k)).font(.title3)
                    .frame(width: 64, height: 48)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill)))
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
