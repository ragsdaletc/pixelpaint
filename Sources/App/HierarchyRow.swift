import SwiftUI

/// One object in a hierarchy. The Model and UV views share it so they look the same.
struct HierarchyRow<Actions: View>: View {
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
    var lift: (() -> NSItemProvider)?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 2) {
            if hasChildren {
                Button(action: collapse) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").frame(width: 28,height: 44)
                }.accessibilityLabel(collapsed ? "Expand" : "Collapse")
            }
            if let lift { name.onDrag(lift) } else { name }
            Button(action: hide) {
                Image(systemName: visible ? "eye" : "eye.slash").frame(width: 40,height: 44)
            }.disabled(!canHide).accessibilityLabel("Toggle visibility")
            Menu { actions() } label: {
                Image(systemName: "ellipsis").frame(width: 40,height: 44).contentShape(Rectangle())
            }.disabled(!showsActions)
        }
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(min(4,depth))*12)
        .background(selected ? Color.orange.opacity(active ? 0.65 : 0.27) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private var name: some View {
        Button(action: select) {
            Label(item.name, systemImage: item.group ? "folder" : (item.liveCurve == true ? "scribble" : "cube"))
                .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }.disabled(!canSelect)
            .simultaneousGesture(TapGesture(count:2).onEnded { focus() })
    }
}
