import SwiftUI
import UIKit

/// A number you can scrub (drag sideways) or tap to type. Shows 2 decimals, or none when
/// `integer`. Typed or scrubbed values stay as given unless `clamp` is on and a range is set.
struct NumberField: View {
    @Binding var value: Float
    let range: ClosedRange<Float>?
    let clamp: Bool
    let integer: Bool
    /// Called when a scrub ends or a typed value is committed (one undo step).
    let onEnd: () -> Void

    @State private var editing = false
    @State private var text = ""
    @State private var scrubStart: Float?
    @FocusState private var focused: Bool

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

    /// Value change per point of horizontal drag.
    static func scrubStep(range: ClosedRange<Float>?, integer: Bool) -> Float {
        var step: Float = 0.01
        if let r = range { step = (r.upperBound - r.lowerBound) / 200 }
        if integer { step = max(step, 0.1) }
        return step
    }

    static func display(_ v: Float, integer: Bool) -> String {
        integer ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    // MARK: View

    var body: some View {
        Group {
            if editing {
                field
            } else {
                label
            }
        }
        .frame(minWidth: 64, minHeight: 44)
    }

    private var field: some View {
        TextField("", text: $text)
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .focused($focused)
            .onSubmit { finishEditing() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused && editing { finishEditing() }
            }
            .frame(width: 84)
    }

    private var label: some View {
        Text(Self.display(value, integer: integer))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(minWidth: 64, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
            .onTapGesture { beginEditing() }
            .gesture(scrub)
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                let start = scrubStart ?? value
                scrubStart = start
                let step = Self.scrubStep(range: range, integer: integer)
                let raw = start + Float(g.translation.width) * step
                value = Self.limit(raw, range: range, clamp: clamp, integer: integer)
            }
            .onEnded { _ in
                scrubStart = nil
                onEnd()
            }
    }

    private func beginEditing() {
        text = Self.display(value, integer: integer)
        editing = true
        focused = true
    }

    private func finishEditing() {
        guard editing else { return }
        editing = false
        focused = false
        if let v = Self.commit(text, range: range, clamp: clamp, integer: integer), v != value {
            value = v
            onEnd()
        }
    }
}
