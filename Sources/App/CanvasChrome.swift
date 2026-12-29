import SwiftUI

/// What floats over a canvas: messages, a chip naming what it shows, and a badge naming the tool.

/// The message at the top of the screen, in every workspace.
struct MessageOverlay: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        VStack {
            if let message = doc.toast {
                Text(message)
                    .font(.item).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .panelStyle()
                    .padding(.top, 72)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.2), value: doc.toast)
        .allowsHitTesting(false)
    }
}

/// Names what a canvas shows; a tap lists the other choices.
struct ViewChip<Choices: View>: View {
    let label: String
    let text: String
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        Menu { choices() } label: {
            HStack(spacing: 4) {
                Text(text).font(.item).lineLimit(1).fixedSize()
                Icon("down", size: 16).foregroundStyle(Theme.dim)
            }
            .foregroundStyle(Theme.ink)
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 36)
            .chipStyle()
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }
}

/// How the 3D view draws the model, in Model and UV.
struct DisplayChip: View {
    @ObservedObject var doc: PaintDocument

    static func name(_ mode: ModelEdit.Display) -> String {
        switch mode {
        case .material: return "Material"
        case .solid: return "Solid"
        case .wire: return "Wire"
        case .xray: return "X-ray"
        case .orientation: return "Orientation"
        }
    }

    var body: some View {
        let shown = doc.display3D
        ViewChip(label: "3D display", text: shown == .material && doc.viewMode != .lit ? doc.viewMode.label : Self.name(shown)) {
            Picker("3D display", selection: Binding(get: { shown }, set: { mode in
                doc.display3D = mode
                if mode == .material { doc.viewMode = .lit }
            })) {
                ForEach([ModelEdit.Display.material, .solid, .wire], id: \.self) { Text(Self.name($0)).tag($0) }
            }
        }
    }
}

/// The channel Paint shows.
struct ChannelChip: View {
    @ObservedObject var doc: PaintDocument

    var body: some View {
        let shown = doc.display3D == .material ? doc.viewMode : nil
        ViewChip(label: "Channel", text: shown?.label ?? DisplayChip.name(doc.display3D)) {
            Picker("Channel", selection: Binding(get: { shown }, set: { if let next = $0 { doc.chooseChannel(next) } })) {
                ForEach(ViewMode.allCases) { Text($0.label).tag(ViewMode?.some($0)) }
            }
        }
    }
}

/// Names the tool in use, and what's selected. A tap opens the wheel.
struct ToolBadge: View {
    let doc: PaintDocument
    let icon: String
    let title: String
    var detail: String?
    var swatch: Color?
    var warning = false
    var enabled = true

    var body: some View {
        HStack(spacing: 8) {
            if let swatch {
                Stepped(.small).fill(swatch).overlay(Stepped(.small).strokeBorder(Theme.ink.opacity(0.8), lineWidth: 1))
                    .frame(width: 18, height: 18)
            }
            Icon(icon)
            Text(title).font(.section).lineLimit(1)
            if let detail { Text(detail).font(.item.monospacedDigit()).opacity(0.8).lineLimit(1) }
        }
        .foregroundStyle(warning ? Theme.onAccent : Theme.ink)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(warning ? Theme.danger : Theme.bar.opacity(0.92), in: Stepped(.small))
        .overlay(Stepped(.small).strokeBorder(Theme.line, lineWidth: 1))
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onTapGesture { open(geo.frame(in: .global)) }
                    .accessibilityElement()
                    .accessibilityLabel(detail.map { title + ", " + $0 } ?? title)
                    .accessibilityHint("Opens the wheel")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(geo.frame(in: .global)) }
            }
        }
        .allowsHitTesting(enabled)
        .padding(16)
    }

    private func open(_ frame: CGRect) {
        doc.openRadial(at: CGPoint(x: frame.midX, y: frame.minY - 150))
    }
}

/// The name in a canvas's bottom left corner.
struct CanvasName: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.item).lineLimit(1)
            .foregroundStyle(Theme.ink).shadow(color: .black, radius: 2)
            .padding(.leading, 16).padding(.bottom, 26)
            .allowsHitTesting(false)
    }
}

/// A small window of options: drag it by its title, close it with the button.
struct OptionCard<Content: View>: View {
    let title: String
    var width: CGFloat = 300
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(title).font(.panelTitle).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($drag) { g, d, _ in d = g.translation }
                        .onEnded { g in offset.width += g.translation.width; offset.height += g.translation.height })
                Button(action: close) { Icon("close", size: 16).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
            content()
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 14).padding(.trailing, 14).padding(.bottom, 14).padding(.top, 4)
        .frame(width: width)
        .panelStyle()
        .offset(x: offset.width + drag.width, y: offset.height + drag.height)
    }
}

/// Unlabelled keys for the tools of a workspace. Hidden, so only a keyboard sees them.
struct ToolKeys: View {
    struct Key {
        let key: KeyEquivalent
        var modifiers: EventModifiers = []
        let run: () -> Void
    }
    let keys: [Key]

    var body: some View {
        ZStack {
            ForEach(keys.indices, id: \.self) { i in
                Button("") { keys[i].run() }.keyboardShortcut(keys[i].key, modifiers: keys[i].modifiers)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
