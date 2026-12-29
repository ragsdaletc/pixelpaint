import SwiftUI

/// Actions that can sit in the radial menu.
enum RadialAction: String, CaseIterable, Identifiable, WheelAction {
    case brush, eraser, eyedropper, fill, islandFill, triangleFill, line, rect, shade
    case ellipse, triangle, polygon
    // Submenus.
    case fillFamily, shapeFamily
    case stencil, palette
    case undo, redo, sizeDown, sizeUp, roundSquare, pressure
    case mirrorX, mirrorY, mirrorZ, dither, wireframe, viewCycle, layers, newLayer, shadeFlip

    var id: Self { self }

    /// Clockwise from the top.
    static let defaults: [RadialAction] = [.brush, .fillFamily, .shapeFamily, .palette,
                                           .eyedropper, .stencil, .shade, .eraser]
    /// Wheels saved before build 112 had Mirror and Panels submenus.
    static let replaced = ["mirrorFamily": "palette", "panelFamily": "stencil"]
    static let storageKey = Wheel.key("paint")

    /// What a submenu holds; empty for a plain tool.
    var children: [RadialAction] {
        switch self {
        case .fillFamily: return [.fill, .islandFill, .triangleFill]
        case .shapeFamily: return [.line, .rect, .ellipse, .triangle, .polygon]
        default: return []
        }
    }

    var title: String { label }

    var label: String {
        switch self {
        case .brush: return "Brush"
        case .eraser: return "Eraser"
        case .eyedropper: return "Eyedropper"
        case .fillFamily: return "Fill"
        case .shapeFamily: return "Shape"
        case .ellipse: return "Ellipse"
        case .triangle: return "Triangle"
        case .polygon: return "Polygon"
        case .fill: return "Color fill"
        case .islandFill: return "Island fill"
        case .triangleFill: return "Triangle fill"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .shade: return "Shade"
        case .stencil: return "Stencil"
        case .palette: return "Palette"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .sizeDown: return "Smaller brush"
        case .sizeUp: return "Larger brush"
        case .roundSquare: return "Round / square brush"
        case .pressure: return "Cycle pressure mode"
        case .mirrorX: return "Mirror X"
        case .mirrorY: return "Mirror Y"
        case .mirrorZ: return "Mirror Z"
        case .dither: return "Dither on / off"
        case .wireframe: return "Wireframe"
        case .viewCycle: return "Lit / base color view"
        case .layers: return "Panels"
        case .newLayer: return "New layer"
        case .shadeFlip: return "Lighten/Darken"
        }
    }

    var icon: String {
        switch self {
        case .brush: return "brush"
        case .eraser: return "eraser"
        case .eyedropper: return "picker"
        case .fillFamily: return "drop"
        case .shapeFamily: return "shape"
        case .ellipse: return "ellipse"
        case .triangle: return "triangle"
        case .polygon: return "polygon"
        case .fill: return "bucket"
        case .islandFill: return "islandfill"
        case .triangleFill: return "trianglefill"
        case .line: return "line"
        case .rect: return "rect"
        case .shade: return "half"
        case .stencil: return "stencil"
        case .palette: return "palette"
        case .undo: return "undo"
        case .redo: return "redo"
        case .sizeDown: return "smaller"
        case .sizeUp: return "larger"
        case .roundSquare: return "roundsquare"
        case .pressure: return "pressure"
        case .mirrorX: return "mirrorx"
        case .mirrorY: return "mirrory"
        case .mirrorZ: return "mirrorz"
        case .dither: return "dither"
        case .wireframe: return "wireframe"
        case .viewCycle: return "bulb"
        case .layers: return "layers"
        case .newLayer: return "newlayer"
        case .shadeFlip: return "halfflip"
        }
    }

    static func decode(_ raw: String) -> [RadialAction?] { Wheel.decode(raw, defaults: defaults, choices: allCases) }

    /// Opens a panel instead of acting immediately.
    var opensPanel: Bool { self == .stencil || self == .palette }

    /// Stays open, so several axes can be switched in one go.
    var keepsOpen: Bool { [.mirrorX, .mirrorY, .mirrorZ].contains(self) }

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
        case .line, .rect, .ellipse, .triangle, .polygon:
            doc.tool = Tool(rawValue: rawValue) ?? .line
        case .stencil: doc.openPanel(.stencil, at: at)
        case .palette: doc.openPanel(.palette, at: at)
        case .undo: doc.performUndo()
        case .redo: doc.performRedo()
        case .sizeDown: doc.brushSize = max(1, doc.brushSize - 1)
        case .sizeUp: doc.brushSize = min(64, doc.brushSize + 1)
        case .roundSquare: doc.brushShape = doc.brushShape == .round ? .square : .round
        case .pressure: doc.pressureMode = doc.pressureMode.next
        case .mirrorX: doc.mirrorX.toggle()
        case .mirrorY: doc.mirrorY.toggle()
        case .mirrorZ: doc.mirrorZ.toggle()
        case .fillFamily, .shapeFamily: break // the wheel opens these
        case .dither: doc.dither = doc.dither == .off ? .checker : .off
        case .wireframe: doc.show3DWire.toggle()
        case .viewCycle: doc.chooseChannel(doc.viewMode == .lit ? .baseColor : .lit)
        case .layers: doc.showLayers.toggle()
        case .newLayer: doc.addLayer()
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
        case .fillFamily, .shapeFamily: return children.contains { $0.isOn(doc) }
        case .ellipse, .triangle, .polygon: return doc.tool.rawValue == rawValue
        case .fill: return doc.tool == .fill
        case .islandFill: return doc.tool == .islandFill
        case .triangleFill: return doc.tool == .triangleFill
        case .line: return doc.tool == .line
        case .rect: return doc.tool == .rect
        case .shade: return doc.tool == .shade
        case .roundSquare: return doc.brushShape == .round
        case .mirrorX: return doc.mirrorX
        case .mirrorY: return doc.mirrorY
        case .mirrorZ: return doc.mirrorZ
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
    @AppStorage(RadialAction.storageKey) private var itemsRaw = ""
    @State private var submenu: RadialAction?

    var body: some View {
        GeometryReader { geo in
            if let at = doc.radialAt {
                // `at` is in overlay space (SwiftUI `.global`, the root view's space; see
                // `UIView.overlayPoint`), the same space as this frame.
                let local = RadialLayout.localCenter(windowPoint: at, overlayFrameInWindow: geo.frame(in: .global))
                let items: [RadialAction?] = submenu?.children ?? RadialAction.decode(itemsRaw)
                let layout = RadialLayout(center: local, count: items.count,
                                          bounds: CGRect(origin: .zero, size: geo.size), radius: 102, slot: 46)
                let buttons = items.map { $0.map(button) }
                CompactRing(input:doc.ringInput,layout:layout,offset:geo.frame(in:.global).origin,
                            items:buttons,
                            center:submenu == nil ? RingButton(title:"Brush settings",icon:"sliders") { doc.openPanel(.brush,at:at) }
                                : RingButton(title:"Back",icon:"left") { submenu = nil },
                            dismiss:doc.closeRadial)
                // Grow from the wheel's own center, not the screen's, so it never slides in
                // from somewhere else.
                .transition(.scale(scale: 0.85, anchor: Self.anchor(layout.center, in: geo.size)).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(doc.radialAt != nil)
        .animation(.easeOut(duration: 0.12), value: doc.radialAt)
        .onChange(of: doc.radialAt) { _, p in if p == nil { submenu = nil } }
    }

    private func button(_ action: RadialAction) -> RingButton {
        let nested = !action.children.isEmpty
        return RingButton(title:action.label,icon:action.icon,active:action.isOn(doc),submenu:nested) {
            if nested { submenu = action; return }
            action.perform(doc)
            if !action.opensPanel && !action.keepsOpen { doc.closeRadial() }
        }
    }

    private static func anchor(_ p: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: size.width > 0 ? p.x / size.width : 0.5, y: size.height > 0 ? p.y / size.height : 0.5)
    }
}
