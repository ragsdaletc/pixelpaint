import SwiftUI

/// Actions that can live on the quick bar.
enum QuickAction: String, CaseIterable, Identifiable {
    case brush, eraser, eyedropper, fill, islandFill, line, rect
    case undo, redo, sizeDown, sizeUp, roundSquare, pressure
    case mirrorX, dither, wireframe, viewCycle, layers, newLayer, lastColor

    var id: Self { self }

    var label: String {
        switch self {
        case .brush: return "Brush"
        case .eraser: return "Eraser"
        case .eyedropper: return "Eyedropper"
        case .fill: return "Fill"
        case .islandFill: return "Island fill"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .sizeDown: return "Smaller brush"
        case .sizeUp: return "Larger brush"
        case .roundSquare: return "Round / square brush"
        case .pressure: return "Cycle pressure mode"
        case .mirrorX: return "Mirror X"
        case .dither: return "Dither on / off"
        case .wireframe: return "Wireframe"
        case .viewCycle: return "Lit / base color view"
        case .layers: return "Layers panel"
        case .newLayer: return "New layer"
        case .lastColor: return "Previous color"
        }
    }

    var icon: String {
        switch self {
        case .brush: return "paintbrush.pointed"
        case .eraser: return "eraser"
        case .eyedropper: return "eyedropper"
        case .fill: return "drop.fill"
        case .islandFill: return "puzzlepiece"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .sizeDown: return "minus.circle"
        case .sizeUp: return "plus.circle"
        case .roundSquare: return "circle.square"
        case .pressure: return "hand.draw"
        case .mirrorX: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .dither: return "checkerboard.rectangle"
        case .wireframe: return "cube.transparent"
        case .viewCycle: return "eye"
        case .layers: return "square.3.stack.3d"
        case .newLayer: return "plus.square"
        case .lastColor: return "arrow.left.arrow.right.circle"
        }
    }

    static let defaults: [QuickAction] = [.brush, .eraser, .eyedropper, .fill, .undo, .redo, .sizeDown, .sizeUp]

    static func decode(_ s: String) -> [QuickAction] {
        s.split(separator: ",").compactMap { QuickAction(rawValue: String($0)) }
    }

    static func encode(_ list: [QuickAction]) -> String {
        list.map(\.rawValue).joined(separator: ",")
    }

    func perform(_ doc: PaintDocument) {
        switch self {
        case .brush: doc.tool = .brush
        case .eraser: doc.tool = .eraser
        case .eyedropper: doc.tool = .eyedropper
        case .fill: doc.tool = .fill
        case .islandFill: doc.tool = .islandFill
        case .line: doc.tool = .line
        case .rect: doc.tool = .rect
        case .undo: doc.performUndo()
        case .redo: doc.performRedo()
        case .sizeDown: doc.brushSize = max(1, doc.brushSize - 1)
        case .sizeUp: doc.brushSize = min(64, doc.brushSize + 1)
        case .roundSquare: doc.brushShape = doc.brushShape == .round ? .square : .round
        case .pressure:
            let all = PressureMode.allCases
            doc.pressureMode = all[((all.firstIndex(of: doc.pressureMode) ?? 0) + 1) % all.count]
        case .mirrorX: doc.mirrorX.toggle()
        case .dither: doc.dither = doc.dither == .off ? .checker : .off
        case .wireframe: doc.show3DWire.toggle()
        case .viewCycle: doc.viewMode = doc.viewMode == .lit ? .baseColor : .lit
        case .layers: doc.showLayers.toggle()
        case .newLayer: doc.addLayer()
        case .lastColor:
            if doc.recentColors.count > 1 { doc.pickPaletteColor(doc.recentColors[1]) }
        }
    }

    func isOn(_ doc: PaintDocument) -> Bool {
        switch self {
        case .brush: return doc.tool == .brush
        case .eraser: return doc.tool == .eraser
        case .eyedropper: return doc.tool == .eyedropper
        case .fill: return doc.tool == .fill
        case .islandFill: return doc.tool == .islandFill
        case .line: return doc.tool == .line
        case .rect: return doc.tool == .rect
        case .roundSquare: return doc.brushShape == .round
        case .mirrorX: return doc.mirrorX
        case .dither: return doc.dither != .off
        case .wireframe: return doc.show3DWire
        case .viewCycle: return doc.viewMode != .lit
        case .layers: return doc.showLayers
        default: return false
        }
    }
}

/// A floating column of your chosen actions, on the left or right edge of the canvas.
struct QuickBar: View {
    @ObservedObject var doc: PaintDocument
    @AppStorage("quickbar.items") private var itemsRaw = QuickAction.encode(QuickAction.defaults)
    @State private var editing = false

    var body: some View {
        VStack(spacing: 6) {
            ForEach(QuickAction.decode(itemsRaw)) { action in
                Button {
                    action.perform(doc)
                } label: {
                    Image(systemName: action.icon)
                        .font(.system(size: 18))
                        .frame(width: 40, height: 40)
                        .background(action.isOn(doc) ? Color.accentColor.opacity(0.3) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled((action == .undo && !doc.canUndo) || (action == .redo && !doc.canRedo))
                .accessibilityLabel(action.label)
            }
            if has(.sizeDown) || has(.sizeUp) {
                Text("\(doc.brushSize)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Divider().frame(width: 30)
            Button { editing = true } label: {
                Image(systemName: "slider.horizontal.below.square.filled.and.square")
                    .font(.system(size: 14))
                    .frame(width: 40, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Customize quick bar")
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $editing) {
            QuickBarEditor(itemsRaw: $itemsRaw)
        }
    }

    private func has(_ a: QuickAction) -> Bool {
        QuickAction.decode(itemsRaw).contains(a)
    }
}

struct QuickBarEditor: View {
    @Binding var itemsRaw: String
    @AppStorage("quickbar.trailing") private var trailing = false
    @AppStorage("quickbar.visible") private var visible = true
    @Environment(\.dismiss) private var dismiss

    private var items: [QuickAction] { QuickAction.decode(itemsRaw) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show quick bar", isOn: $visible)
                    Picker("Side", selection: $trailing) {
                        Text("Left").tag(false)
                        Text("Right").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    ForEach(items) { a in
                        Label(a.label, systemImage: a.icon)
                    }
                    .onMove { from, to in
                        var list = items
                        list.move(fromOffsets: from, toOffset: to)
                        itemsRaw = QuickAction.encode(list)
                    }
                    .onDelete { offsets in
                        var list = items
                        list.remove(atOffsets: offsets)
                        itemsRaw = QuickAction.encode(list)
                    }
                } header: {
                    Text("In the bar")
                } footer: {
                    Text("Drag to reorder; swipe to remove.")
                }
                Section("Add") {
                    ForEach(QuickAction.allCases.filter { !items.contains($0) }) { a in
                        Button {
                            itemsRaw = QuickAction.encode(items + [a])
                        } label: {
                            Label(a.label, systemImage: a.icon)
                        }
                    }
                }
                Section {
                    Button("Reset to defaults") { itemsRaw = QuickAction.encode(QuickAction.defaults) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Quick bar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
