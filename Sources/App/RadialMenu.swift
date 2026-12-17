import SwiftUI

/// Actions that can sit in the radial menu.
enum RadialAction: String, CaseIterable, Identifiable {
    case brush, eraser, eyedropper, fill, islandFill, triangleFill, line, rect, shade
    case brushPanel, stencil, palette
    case undo, redo, sizeDown, sizeUp, roundSquare, pressure
    case mirrorX, dither, wireframe, viewCycle, layers, newLayer, lastColor, shadeFlip

    var id: Self { self }

    static let defaults: [RadialAction] = [.brush, .eraser, .eyedropper, .fill, .islandFill, .triangleFill,
                                           .line, .rect, .brushPanel, .stencil]
    static let maxSlots = 10
    static let storageKey = "radial.items"

    var label: String {
        switch self {
        case .brush: return "Brush"
        case .eraser: return "Eraser"
        case .eyedropper: return "Eyedropper"
        case .fill: return "Fill"
        case .islandFill: return "Island fill"
        case .triangleFill: return "Triangle fill"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .shade: return "Shade"
        case .brushPanel: return "Brush panel"
        case .stencil: return "Stencil"
        case .palette: return "Palette"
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
        case .shadeFlip: return "Lighten/Darken"
        }
    }

    var icon: String {
        switch self {
        case .brush: return "paintbrush.pointed"
        case .eraser: return "eraser"
        case .eyedropper: return "eyedropper"
        case .fill: return "drop.fill"
        case .islandFill: return "puzzlepiece"
        case .triangleFill: return "triangle"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .shade: return "circle.lefthalf.filled"
        case .brushPanel: return "paintpalette"
        case .stencil: return "photo.on.rectangle"
        case .palette: return "swatchpalette"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .sizeDown: return "minus.circle"
        case .sizeUp: return "plus.circle"
        case .roundSquare: return "circle.square"
        case .pressure: return "hand.draw"
        case .mirrorX: return "arrow.left.and.right"
        case .dither: return "checkerboard.rectangle"
        case .wireframe: return "cube.transparent"
        case .viewCycle: return "eye"
        case .layers: return "square.3.stack.3d"
        case .newLayer: return "plus.square"
        case .lastColor: return "arrow.left.arrow.right.circle"
        case .shadeFlip: return "circle.righthalf.filled"
        }
    }

    /// Keeps known names in order, drops unknown ones and duplicates, caps at `maxSlots`.
    static func decode(_ s: String) -> [RadialAction] {
        var out: [RadialAction] = []
        for part in s.split(separator: ",") {
            guard let a = RadialAction(rawValue: String(part)), !out.contains(a) else { continue }
            out.append(a)
            if out.count == maxSlots { break }
        }
        return out
    }

    static func encode(_ list: [RadialAction]) -> String {
        list.map(\.rawValue).joined(separator: ",")
    }

    /// Opens a panel instead of acting immediately.
    var opensPanel: Bool { self == .brushPanel || self == .stencil || self == .palette }

    func isDimmed(_ doc: PaintDocument) -> Bool {
        (self == .line || self == .rect) && doc.layout == .model
    }

    func perform(_ doc: PaintDocument) {
        let at = doc.radialAt ?? doc.lastPencilPoint
        switch self {
        case .brush: doc.tool = .brush
        case .eraser: doc.tool = .eraser
        case .eyedropper: doc.tool = .eyedropper
        case .fill: doc.tool = .fill
        case .islandFill: doc.tool = .islandFill
        case .triangleFill: doc.tool = .triangleFill
        case .shade: doc.tool = .shade
        case .line, .rect:
            doc.tool = self == .line ? .line : .rect
            if doc.layout == .model { doc.flash("Line and rectangle work in the UV view.") }
        case .brushPanel: doc.openPanel(.brush, at: at)
        case .stencil: doc.openPanel(.stencil, at: at)
        case .palette: doc.openPanel(.palette, at: at)
        case .undo: doc.performUndo()
        case .redo: doc.performRedo()
        case .sizeDown: doc.brushSize = max(1, doc.brushSize - 1)
        case .sizeUp: doc.brushSize = min(64, doc.brushSize + 1)
        case .roundSquare: doc.brushShape = doc.brushShape == .round ? .square : .round
        case .pressure: doc.pressureMode = doc.pressureMode.next
        case .mirrorX: doc.mirrorX.toggle()
        case .dither: doc.dither = doc.dither == .off ? .checker : .off
        case .wireframe: doc.show3DWire.toggle()
        case .viewCycle: doc.viewMode = doc.viewMode == .lit ? .baseColor : .lit
        case .layers: doc.showLayers.toggle()
        case .newLayer: doc.addLayer()
        case .lastColor:
            if doc.recentColors.count > 1 { doc.pickPaletteColor(doc.recentColors[1]) }
        case .shadeFlip:
            doc.shadeDirection = doc.shadeDirection.toggled
            doc.flash(doc.shadeDirection.label)
        }
    }

    func isOn(_ doc: PaintDocument) -> Bool {
        switch self {
        case .brush: return doc.tool == .brush
        case .eraser: return doc.tool == .eraser
        case .eyedropper: return doc.tool == .eyedropper
        case .fill: return doc.tool == .fill
        case .islandFill: return doc.tool == .islandFill
        case .triangleFill: return doc.tool == .triangleFill
        case .line: return doc.tool == .line
        case .rect: return doc.tool == .rect
        case .shade: return doc.tool == .shade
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

/// Full-screen overlay showing the radial menu where it was opened.
struct RadialMenuOverlay: View {
    @ObservedObject var doc: PaintDocument
    @AppStorage(RadialAction.storageKey) private var itemsRaw = RadialAction.encode(RadialAction.defaults)

    var body: some View {
        GeometryReader { geo in
            if let at = doc.radialAt {
                // `at` is in overlay space (SwiftUI `.global`, the root view's space; see
                // `UIView.overlayPoint`), the same space as this frame.
                let local = RadialLayout.localCenter(windowPoint: at, overlayFrameInWindow: geo.frame(in: .global))
                let items = RadialAction.decode(itemsRaw)
                let layout = RadialLayout(center: local, count: items.count,
                                          bounds: CGRect(origin: .zero, size: geo.size))
                let ring = (layout.radius + layout.slot / 2 + 8) * 2
                ZStack {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { doc.closeRadial() }
                    Circle()
                        .fill(.regularMaterial)
                        .frame(width: ring, height: ring)
                        .shadow(radius: 8)
                        .position(layout.center)
                    ForEach(Array(items.enumerated()), id: \.element) { i, action in
                        Button {
                            action.perform(doc)
                            if !action.opensPanel { doc.closeRadial() }
                        } label: {
                            Image(systemName: action.icon)
                                .font(.system(size: 20))
                                .frame(width: layout.slot, height: layout.slot)
                                .background(action.isOn(doc) ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.12),
                                            in: Circle())
                                .opacity(action.isDimmed(doc) ? 0.35 : 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(action.label)
                        .position(layout.slotCenters[i])
                    }
                    Button {
                        doc.openPanel(.color, at: at)
                    } label: {
                        Circle()
                            .fill(doc.brushColorBinding.wrappedValue)
                            .frame(width: RadialLayout.centerRadius * 1.6, height: RadialLayout.centerRadius * 1.6)
                            .overlay(Circle().stroke(Color.primary.opacity(0.5), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Brush color")
                    .position(layout.center)
                }
                // Grow from the wheel's own center, not the screen's, so it never slides in
                // from somewhere else.
                .transition(.scale(scale: 0.85, anchor: Self.anchor(layout.center, in: geo.size)).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(doc.radialAt != nil)
        .animation(.easeOut(duration: 0.12), value: doc.radialAt)
    }

    private static func anchor(_ p: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: size.width > 0 ? p.x / size.width : 0.5, y: size.height > 0 ? p.y / size.height : 0.5)
    }
}
