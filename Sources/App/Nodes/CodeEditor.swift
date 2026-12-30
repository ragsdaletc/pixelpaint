import SwiftUI
import UIKit

/// The code of an HLSL node: line numbers, the keys that are hard to reach on the iPad's keyboard, and what's wrong with it.
struct CodeEditor: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let problems: [ShaderCode.Problem]
    let isWorking: Bool
    @State private var field = CodeField.Handle()

    private static let keys = ["{", "}", "(", ")", ";", ",", ".", "=", "+", "-", "*", "/", "<", ">"]

    var body: some View {
        let own = problems.first { $0.node == model.flatID(node.id) }
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Icon("code").foregroundStyle(Theme.accent)
                Text(node.spec.label).font(.panelTitle).lineLimit(1)
                Spacer()
                ToggleIcon(on: false, systemImage: "undo", label: "Undo typing") { field.undo() }
                ToggleIcon(on: false, systemImage: "redo", label: "Redo typing") { field.redo() }
                ToggleIcon(on: false, systemImage: "paste", label: "Paste") { field.paste() }
                ToggleIcon(on: false, systemImage: "close", label: "Close the code") {
                    field.finish()
                    model.codeNode = nil
                }
            }
            .padding(.leading, 12)
            CodeField(code: node.code, names: Set(node.codeInputs.map(\.name)), mistake: own?.line, handle: field) {
                model.setCode(node.id, $0)
            }
            .id(node.id)
            .background(Theme.canvas)
            status(own)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.keys, id: \.self) { key in
                        Button { field.type(key) } label: {
                            Text(key).font(.system(size: 18, design: .monospaced)).foregroundStyle(Theme.ink)
                                .frame(width: 42, height: 44).wellStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 8)
        }
        .panelStyle()
        .shadow(radius: 10)
    }

    private func status(_ own: ShaderCode.Problem?) -> some View {
        let shown = own ?? problems.first
        let text: String
        if let own {
            text = own.line.map { "Line \($0): " + own.message } ?? own.message
        } else if let shown {
            text = "Somewhere else in the graph: " + shown.message
        } else {
            text = isWorking ? "Checking\u{2026}" : "Works. The preview is up to date."
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(shown != nil ? "warning" : isWorking ? "clock" : "check", size: 16)
                .foregroundStyle(shown != nil ? Theme.warning : Theme.accent)
            Text(text).font(.item).foregroundStyle(shown != nil ? Theme.warning : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }
}

/// The text itself. SwiftUI's own editor would turn straight quotes into curly ones and can't show line numbers.
struct CodeField: UIViewRepresentable {
    let code: String
    let names: Set<String>
    let mistake: Int?
    let handle: Handle
    let changed: (String) -> Void

    /// What the buttons around the text do with it.
    final class Handle {
        fileprivate weak var view: CodeView?
        fileprivate var send: () -> Void = {}

        func type(_ text: String) {
            guard let view else { return }
            view.becomeFirstResponder()
            view.insertText(text)
        }
        func paste() {
            guard let text = UIPasteboard.general.string else { return }
            type(text)
        }
        func undo() { view?.undoManager?.undo() }
        func redo() { view?.undoManager?.redo() }
        func finish() { send() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(code, changed) }

    func makeUIView(context: Context) -> CodeView {
        let view = CodeView()
        view.delegate = context.coordinator
        view.text = code
        view.names = names
        view.recolor()
        handle.view = view
        handle.send = { [weak view, weak coordinator = context.coordinator] in
            if let view, let coordinator { coordinator.flush(view) }
        }
        return view
    }

    func updateUIView(_ view: CodeView, context: Context) {
        let c = context.coordinator
        c.changed = changed
        // Changed from outside: undo in the workspace, or an input got another name.
        if code != c.sent {
            c.pending?.cancel()
            c.sent = code
            let at = view.selectedRange
            view.text = code
            view.undoManager?.removeAllActions()
            view.selectedRange = NSRange(location: min(at.location, (code as NSString).length), length: 0)
            view.recolor()
        }
        if names != view.names { view.names = names; view.recolor() }
        if mistake != view.mistake { view.mistake = mistake }
    }

    /// The editor closed: what was typed in the last moment counts too.
    static func dismantleUIView(_ view: CodeView, coordinator: Coordinator) {
        DispatchQueue.main.async { coordinator.flush(view) }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        /// What the node has.
        var sent: String
        var changed: (String) -> Void
        var pending: DispatchWorkItem?

        init(_ code: String, _ changed: @escaping (String) -> Void) {
            sent = code
            self.changed = changed
        }

        func flush(_ view: UITextView) {
            pending?.cancel()
            pending = nil
            guard view.text != sent else { return }
            sent = view.text
            changed(sent)
        }

        func textViewDidChange(_ view: UITextView) {
            (view as? CodeView)?.recolor()
            pending?.cancel()
            let work = DispatchWorkItem { [weak self, weak view] in
                if let self, let view { self.flush(view) }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        func textViewDidEndEditing(_ view: UITextView) { flush(view) }

        /// A new line starts where the last one did, or further in after a bracket.
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n" else { return true }
            let before = (view.text as NSString).substring(to: range.location)
            let line = before.components(separatedBy: "\n").last ?? ""
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            let deeper = line.trimmingCharacters(in: .whitespaces).hasSuffix("{") ? "    " : ""
            guard !(indent + deeper).isEmpty else { return true }
            view.insertText("\n" + indent + deeper)
            return false
        }
    }
}

/// Code with colors, line numbers and a mark on the line with a mistake.
final class CodeView: UITextView {
    var names: Set<String> = []
    var mistake: Int? { didSet { gutter.setNeedsDisplay(); placeMark() } }
    private let gutter = Gutter()
    private let mark = UIView()
    fileprivate static let margin: CGFloat = 44
    fileprivate static let code = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)

    init() {
        // The older text system, which can say where each line is.
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        textColor = UIColor(Theme.ink)
        tintColor = UIColor(Theme.accent)
        font = Self.code
        textContainerInset = UIEdgeInsets(top: 12, left: Self.margin, bottom: 12, right: 8)
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .asciiCapable
        alwaysBounceVertical = true
        mark.backgroundColor = UIColor(Theme.warning).withAlphaComponent(0.18)
        mark.isUserInteractionEnabled = false
        mark.isHidden = true
        insertSubview(mark, at: 0)
        gutter.owner = self
        gutter.backgroundColor = .clear
        gutter.isUserInteractionEnabled = false
        gutter.contentMode = .redraw
        addSubview(gutter)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // It stays beside what's on screen, so long code doesn't need one huge picture of numbers.
        let place = CGRect(x: 0, y: contentOffset.y, width: Self.margin - 8, height: bounds.height)
        if gutter.frame != place {
            gutter.frame = place
            gutter.setNeedsDisplay()
        }
        placeMark()
    }

    /// Calls `body` with the number of each line that was typed and where it's drawn.
    fileprivate func eachLine(_ body: (Int, CGRect) -> Void) {
        let text = self.text as NSString
        var start = 0, number = 1
        while true {
            let range = text.length > start ? text.lineRange(for: NSRange(location: start, length: 0)) : NSRange(location: start, length: 0)
            var rect: CGRect
            if range.length > 0 {
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                rect = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                if glyphs.length > 1 {
                    rect = rect.union(layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil))
                }
            } else {
                rect = layoutManager.extraLineFragmentRect
                if rect.height == 0 { rect.size.height = Self.code.lineHeight }
            }
            body(number, rect.offsetBy(dx: 0, dy: textContainerInset.top))
            guard range.length > 0, text.character(at: NSMaxRange(range) - 1) == 10 else { return }
            start = NSMaxRange(range)
            number += 1
        }
    }

    private func placeMark() {
        mark.isHidden = true
        guard let mistake else { return }
        eachLine { number, rect in
            guard number == mistake else { return }
            mark.isHidden = false
            mark.frame = CGRect(x: 0, y: rect.minY, width: bounds.width, height: rect.height)
        }
    }

    // MARK: Colors

    private static let words = try? NSRegularExpression(
        pattern: #"(//[^\n]*|/\*[\s\S]*?\*/)|(\b[0-9][0-9a-zA-Z.]*)|\b([A-Za-z_][A-Za-z0-9_]*)\b(\s*\()?"#)
    private static let keywords = Set("return if else for while do break continue const static struct switch case default discard true false void".split(separator: " ").map(String.init))
    private static let given = Set(ShaderCode.Given.allCases.map(\.rawValue))

    func recolor() {
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let source = text as NSString
        textStorage.beginEditing()
        textStorage.setAttributes([.font: Self.code, .foregroundColor: UIColor(Theme.ink)], range: whole)
        Self.words?.enumerateMatches(in: text, range: whole) { found, _, _ in
            guard let found else { return }
            if found.range(at: 1).location != NSNotFound { color(found.range(at: 1), Theme.dim); return }
            if found.range(at: 2).location != NSNotFound { color(found.range(at: 2), Theme.color(0xf2b25c)); return }
            let range = found.range(at: 3), word = source.substring(with: range)
            if Self.keywords.contains(word) { color(range, Theme.color(0xe58fc0)) }
            else if names.contains(word) || Self.given.contains(word)
                        || word.hasSuffix("Sampler") && names.contains(String(word.dropLast(7))) { color(range, Theme.color(0x9ddc8f)) }
            else if ShaderText.isType(word) { color(range, Theme.color(0xb9a2f0)) }
            else if found.range(at: 4).location != NSNotFound { color(range, Theme.accent) }
        }
        textStorage.endEditing()
        typingAttributes = [.font: Self.code, .foregroundColor: UIColor(Theme.ink)]
        gutter.setNeedsDisplay()
        setNeedsLayout()
    }

    private func color(_ range: NSRange, _ color: Color) {
        textStorage.addAttribute(.foregroundColor, value: UIColor(color), range: range)
    }
}

/// The line numbers.
private final class Gutter: UIView {
    weak var owner: CodeView?

    override func draw(_ rect: CGRect) {
        guard let owner else { return }
        let font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        owner.eachLine { number, place in
            let line = place.offsetBy(dx: 0, dy: -frame.minY)
            guard line.maxY >= rect.minY, line.minY <= rect.maxY else { return }
            let color = number == owner.mistake ? Theme.warning : Theme.dim
            let text = NSAttributedString(string: String(number), attributes: [.font: font, .foregroundColor: UIColor(color)])
            let size = text.size()
            text.draw(at: CGPoint(x: bounds.width - size.width, y: line.minY + (CodeView.code.lineHeight - size.height) / 2))
        }
    }
}
