import SwiftUI

/// Uses the same actions and availability checks as the current wheel.
struct ToolDirectory<A: WheelAction>: View {
    let choices: [A]
    let key: String
    let decode: (String) -> [A?]
    let enabled: (A) -> Bool
    let perform: (A) -> Void
    @State private var open = false
    @State private var query = ""
    @State private var revision = 0

    private var results: [A] {
        choices.filter { action in
            let aliases = ["Merge":"weld vertices","Clone":"retouch","Blur":"retouch","Smudge":"retouch",
                           "Origin":"pivot","Gizmo":"transform move rotate scale","Mark seam":"unwrap"]
            let words = action.title + " " + action.rawValue + " " + (aliases[action.title] ?? "")
            return query.isEmpty || words.localizedCaseInsensitiveContains(query)
        }
    }

    private var slots: [A?] {
        _ = revision
        return decode(UserDefaults.standard.string(forKey:key) ?? "")
    }

    private func place(_ action:A, at position:Int?) {
        var next = slots.map { $0 == action ? nil : $0 }
        if let position { next[position] = action }
        UserDefaults.standard.set(Wheel.encode(next),forKey:key)
        revision += 1
    }

    var body: some View {
        Button { query = ""; open = true } label: {
            Icon("search").frame(width:44,height:44).background(Theme.bar,in:Stepped(.small))
        }
        .accessibilityLabel("Find a tool")
        .foregroundStyle(Theme.ink)
        .popover(isPresented:$open) {
            VStack(alignment:.leading) {
                TextField("Find a tool in this mode", text:$query)
                    .padding(12).background(Theme.well,in:Stepped(.small))
                ScrollView {
                    LazyVStack {
                        if results.isEmpty { Text("No matches in this mode.").foregroundStyle(Theme.dim) }
                        ForEach(results,id:\.self) { action in
                            HStack {
                                Button {
                                    open = false
                                    perform(action)
                                } label: {
                                    HStack { Icon(action.icon); Text(action.title); Spacer() }
                                        .frame(minHeight:44).contentShape(Rectangle())
                                }.disabled(!enabled(action))
                                Menu {
                                    if slots.contains(action) {
                                        Button("Remove from wheel") { place(action,at:nil) }
                                    }
                                    ForEach(Wheel.positions.indices,id:\.self) { i in
                                        Button(Wheel.positions[i] + " · " + (slots[i]?.title ?? "Empty")) {
                                            place(action,at:i)
                                        }
                                    }
                                } label: {
                                    Icon(slots.contains(action) ? "starfull":"star")
                                        .foregroundStyle(Theme.warning).frame(width:44,height:44)
                                }.accessibilityLabel("Place on wheel")
                            }
                        }
                    }
                }
            }
            .foregroundStyle(Theme.ink).padding().frame(width:330,height:410)
            .background(Theme.panel)
        }
    }
}

extension View {
    func toolSearch(_ mode: RingSet, enabled: @escaping (RingAction)->Bool,
                    perform: @escaping (RingAction)->Void) -> some View {
        HStack(spacing:0) {
            self
            ToolDirectory(choices:mode.choices.filter { mode.children($0).isEmpty },
                          key:mode.key,decode:mode.decode,enabled:enabled,perform:perform)
                .padding(.trailing,12)
        }
    }
    func paintSearch(_ doc:PaintDocument) -> some View {
        HStack(spacing:0) {
            self
            ToolDirectory(choices:RadialAction.allCases.filter { $0.children.isEmpty },
                          key:RadialAction.storageKey,decode:RadialAction.decode,
                          enabled:{ _ in !doc.strokeInProgress },perform:{ $0.perform(doc) })
                .padding(.trailing,12)
        }
    }
}
