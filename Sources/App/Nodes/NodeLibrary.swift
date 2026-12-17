import SwiftUI

/// Searchable add-node list, grouped by category.
struct NodeLibrary: View {
    /// The graph already has an Output node (there's only ever one).
    let hasOutput: Bool
    /// Kinds shown greyed out (Everything below when it would make a loop).
    var blocked: Set<NodeKind> = []
    let onPick: (NodeKind) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(NodeCategory.allCases, id: \.self) { cat in
                    let kinds = Self.kinds(in: cat, matching: query, hasOutput: hasOutput)
                    if !kinds.isEmpty {
                        Section(Self.title(cat)) {
                            ForEach(kinds, id: \.self) { kind in
                                Button {
                                    onPick(kind)
                                    dismiss()
                                } label: {
                                    Label {
                                        Text(kind.spec.label).foregroundStyle(Color.primary)
                                    } icon: {
                                        Circle().fill(SocketStyle.header(cat)).frame(width: 12, height: 12)
                                    }
                                    .frame(minHeight: 44)
                                }
                                .disabled(blocked.contains(kind))
                                .opacity(blocked.contains(kind) ? 0.4 : 1)
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search nodes")
            .navigationTitle("Add node")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    static func title(_ cat: NodeCategory) -> String {
        switch cat {
        case .inputs: return "Inputs"
        case .generators: return "Generators"
        case .math: return "Math"
        case .adjust: return "Adjust"
        case .output: return "Output"
        case .group: return "Group"
        }
    }

    /// Kinds in a category whose label contains the query (any case); Output only when the
    /// graph has none.
    static func kinds(in cat: NodeCategory, matching query: String, hasOutput: Bool) -> [NodeKind] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return NodeKind.allCases.filter { kind in
            let spec = kind.spec
            if spec.category != cat || !spec.listed { return false }
            if kind == .output && hasOutput { return false }
            return q.isEmpty || spec.label.localizedCaseInsensitiveContains(q)
        }
    }
}
