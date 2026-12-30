import SwiftUI

/// One object in a hierarchy. The Model and UV views share it so they look the same.
struct HierarchyRow<Actions: View>: View {
    static var height: CGFloat { 46 }
    let item: SceneItem
    let depth: Int
    let hasChildren: Bool
    let collapsed: Bool
    let selected: Bool
    /// The most recently selected object is brighter.
    let active: Bool
    let visible: Bool
    let canSelect: Bool
    let canHide: Bool
    let showsActions: Bool
    let collapse: () -> Void
    let select: () -> Void
    let focus: () -> Void
    let hide: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            if hasChildren {
                Button(action: collapse) {
                    Icon(collapsed ? "right" : "down", size: 16).frame(width: 36, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(collapsed ? "Expand" : "Collapse")
            }
            name
            Button(action: hide) {
                Icon(visible ? "eye" : "eyeoff").foregroundStyle(visible ? Theme.ink : Theme.dim)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(!canHide).accessibilityLabel(visible ? "Hide object" : "Show object")
            Menu { actions() } label: {
                Icon("more").foregroundStyle(Theme.dim).frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(!showsActions).accessibilityLabel("Object actions")
        }
        .font(.item)
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(min(4, depth)) * 12)
        .frame(height: Self.height)
        .background(selected ? Theme.accent.opacity(active ? 0.42 : 0.2) : Color.clear, in: Stepped(.small))
    }

    /// Taps rather than a button: a button keeps the touch, so holding the row wouldn't pick it up.
    private var name: some View {
        HStack(spacing: 8) {
            Icon(item.group ? "folder" : (item.liveCurve == true ? "curve" : "cube"))
            Text(item.name).lineLimit(1)
            Spacer(minLength: 0)
            if item.selectionLocked == true {
                Icon("lock", size: 16).foregroundStyle(Theme.dim).accessibilityHidden(false).accessibilityLabel("Locked")
            }
        }
        .padding(.leading, hasChildren ? 0 : 8)
        .opacity(visible ? (canSelect ? 1 : 0.6) : 0.4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if canSelect { select() } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { focus() })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if canSelect { select() } }
    }
}
