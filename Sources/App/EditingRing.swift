import SwiftUI

enum RingAction: String, CaseIterable {
    case gizmo = "Gizmo"
    case add = "Add"
    case duplicate = "Duplicate"
    case join = "Join"
    case origin = "Origin"
    case isolate = "Isolate"
    case group = "Group"
    case selection = "Selection"
    case all = "Select all"
    case clear = "Clear"
    case grow = "Grow"
    case shrink = "Shrink"
    case linked = "Select linked"
    case invert = "Invert"
    case box = "Box"
    case brush = "Brush"
    case lasso = "Lasso"
    case tap = "Tap"
    case merge = "Merge"
    case slide = "Slide"
    case extrude = "Extrude"
    case bevel = "Bevel"
    case loop = "Loop"
    case cut = "Loop cut"
    case sharp = "Mark Sharp"
    case soften = "Clear Sharp"
    case ring = "Ring"
    case dissolve = "Dissolve"
    case bridge = "Bridge"
    case fill = "Fill"
    case inset = "Inset"
    case knife = "Knife"
    case subdivide = "Subdivide"
    case separate = "Separate"
    case triangulate = "Triangulate"
    case quad = "Join quad"
    case move = "Move"
    case rotate = "Rotate"
    case scale = "Scale"
    case select = "Select"
    case pack = "Pack"
    case unwrap = "Unwrap"
    case smart = "Smart unwrap"
    case pin = "Pin"
    case unpin = "Unpin"
    case alignU = "Align U"
    case alignV = "Align V"
    case stretchU = "Stretch to Fit U"
    case stretchV = "Stretch to Fit V"
    case straighten = "Straighten"
    case alignment = "UV Alignment"
    case flipU = "Flip U", flipV = "Flip V"
    case left90 = "Rotate −90°", right90 = "Rotate +90°"
    case spaceU = "Distribute U", spaceV = "Distribute V"
    case square = "Square Selection", follow = "Follow Active Quads"
    case sharpEdges = "Sharp edges", seamEdges = "Seams", boundary = "Boundary edges"
    case byMaterial = "Active material", byNormal = "By normal direction (5°)"
    case mark = "Mark seam"
    case unmark = "Clear seam"
    case seams = "Select seams"
    case stitch = "Stitch"
    case split = "Split"
    case project = "Project"
    case fit = "Fit"
    case cube = "Cube"
    case plane = "Plane"
    case cylinder = "Cylinder"
    case cone = "Cone"
    case sphere = "Sphere"
    case torus = "Torus"
    case curve = "Draw curve"
    case lathe = "Lathe"
    case view = "From view"
    case flat = "Flat"

    var icon: String {
        switch self {
        case .gizmo: return "move.3d"
        case .add: return "plus"
        case .duplicate: return "plus.square.on.square"
        case .join: return "square.stack.3d.up"
        case .origin: return "scope"
        case .isolate: return "viewfinder"
        case .group: return "folder.badge.plus"
        case .selection: return "rectangle.dashed"
        case .all: return "square.dashed"
        case .clear: return "xmark"
        case .grow: return "plus.magnifyingglass"
        case .shrink: return "minus.magnifyingglass"
        case .linked: return "link"
        case .invert: return "circle.lefthalf.filled"
        case .box: return "rectangle"
        case .brush: return "paintbrush"
        case .lasso: return "lasso"
        case .tap: return "hand.tap"
        case .merge: return "arrow.triangle.merge"
        case .slide: return "arrow.left.and.right"
        case .extrude: return "cube"
        case .bevel: return "square.dashed"
        case .loop: return "oval"
        case .cut: return "scissors"
        case .sharp: return "triangle"
        case .soften: return "water.waves"
        case .ring: return "circle.circle"
        case .dissolve: return "eraser"
        case .bridge: return "rectangle.split.3x1"
        case .fill: return "square.fill"
        case .inset: return "square.inset.filled"
        case .knife: return "pencil.tip"
        case .subdivide: return "square.grid.2x2"
        case .separate: return "square.on.square"
        case .triangulate: return "triangle"
        case .quad: return "square"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: return "rotate.right"
        case .scale: return "arrow.up.left.and.arrow.down.right"
        case .select: return "cursorarrow"
        case .pack: return "square.grid.2x2"
        case .unwrap: return "map"
        case .smart: return "wand.and.stars"
        case .pin: return "pin"
        case .unpin: return "pin.slash"
        case .alignU: return "arrow.left.and.right"
        case .alignV: return "arrow.up.and.down"
        case .stretchU: return "arrow.left.and.right.square"
        case .stretchV: return "arrow.up.and.down.square"
        case .straighten: return "ruler"
        case .alignment: return "align.horizontal.center"
        case .flipU: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .flipV: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        case .left90: return "rotate.left"
        case .right90: return "rotate.right"
        case .spaceU: return "distribute.horizontal.center"
        case .spaceV: return "distribute.vertical.center"
        case .square: return "square"
        case .follow: return "square.grid.2x2"
        case .sharpEdges: return "triangle"
        case .seamEdges: return "scissors"
        case .boundary: return "square.dashed"
        case .byMaterial: return "paintpalette"
        case .byNormal: return "arrow.up.forward"
        case .mark: return "scissors"
        case .unmark: return "xmark.circle"
        case .seams: return "point.topleft.down.to.point.bottomright.curvepath"
        case .stitch: return "link"
        case .split: return "arrow.triangle.branch"
        case .project: return "cube"
        case .fit: return "viewfinder"
        case .cube: return "cube"
        case .plane: return "square"
        case .cylinder: return "cylinder"
        case .cone: return "cone"
        case .sphere: return "globe"
        case .torus: return "circle.circle"
        case .curve: return "scribble"
        case .lathe: return "rotate.3d"
        case .view: return "eye"
        case .flat: return "rectangle.on.rectangle"
        }
    }
}

enum RingSet: String, CaseIterable {
    case object, vertex, edge, face, island, uvVertex, uvEdge, uvFace

    static let model: [Self] = [.object,.vertex,.edge,.face]
    static let uv: [Self] = [.island,.uvVertex,.uvEdge,.uvFace]
    var isUV: Bool { Self.uv.contains(self) }
    var modes: [Self] { isUV ? Self.uv : (self == .object ? [] : [.vertex,.edge,.face]) }
    var title: String {
        switch self {
        case .object: return "Object"
        case .island: return "Island"
        case .vertex,.uvVertex: return "Vertex"
        case .edge,.uvEdge: return "Edge"
        case .face,.uvFace: return "Face"
        }
    }
    var icon: String {
        switch self {
        case .object: return "cube"
        case .island: return "square.on.square"
        case .vertex,.uvVertex: return "smallcircle.filled.circle"
        case .edge,.uvEdge: return "line.diagonal"
        case .face,.uvFace: return "square.fill"
        }
    }

    var defaults: [RingAction] {
        switch self {
        case .object: return [.gizmo,.add,.duplicate,.join,.origin,.isolate,.group,.selection]
        case .vertex: return [.gizmo,.merge,.slide,.grow,.shrink,.linked,.box,.selection]
        case .edge: return [.gizmo,.extrude,.bevel,.loop,.cut,.slide,.sharp,.selection]
        case .face: return [.gizmo,.extrude,.inset,.knife,.subdivide,.separate,.linked,.selection]
        case .island: return [.move,.rotate,.scale,.pack,.unwrap,.pin,.unpin,.selection]
        case .uvVertex: return [.move,.rotate,.scale,.alignU,.alignV,.straighten,.pin,.selection]
        case .uvEdge: return [.move,.rotate,.scale,.mark,.unmark,.stitch,.split,.selection]
        case .uvFace: return [.move,.rotate,.scale,.project,.unwrap,.split,.pin,.selection]
        }
    }

    func children(_ action: RingAction) -> [RingAction] {
        switch action {
        case .selection:
            if isUV { return [.select,.box,.brush,.lasso,.all,.clear,.invert,self == .uvEdge ? .seams : .fit] }
            if self == .object { return [.tap,.box,.brush,.lasso,.all,.clear,.invert] }
            return [.tap,.box,.lasso,.brush,.all,.clear,.invert,.linked]
        case .add: return [.cube,.plane,.cylinder,.cone,.sphere,.torus,.curve,.lathe]
        case .project: return [.view,.flat,.cube,.cylinder,.sphere]
        default: return []
        }
    }

    var choices: [RingAction] {
        var extras: [RingAction] = [.selection,.all,.clear,.invert]
        if isUV {
            extras += [.select,.box,.brush,.lasso,.fit,.pack,.unwrap,.smart,.pin,.unpin,.alignU,.alignV,.stretchU,.stretchV,.straighten,.project]
            extras += [.alignment,.flipU,.flipV,.left90,.right90,.spaceU,.spaceV,.square]
            if self == .uvFace { extras += [.follow] }
            if self == .uvEdge { extras += [.seams] }
        } else {
            extras += [.tap,.box,.brush,.lasso,.byMaterial]
            if self != .object { extras += [.grow,.shrink,.linked] }
            if self == .edge { extras += [.ring,.sharpEdges,.seamEdges,.boundary,.soften,.dissolve,.bridge,.fill,.subdivide] }
            if self == .face { extras += [.triangulate,.quad,.byNormal] }
        }
        return RingAction.allCases.filter { defaults.contains($0) || extras.contains($0) }
    }

    var key: String { "ring." + rawValue }
    func decode(_ raw: String) -> [RingAction] {
        let items = raw.split(separator:",").compactMap { RingAction(rawValue: $0 == "Smooth edges" ? "Clear Sharp" : $0 == "Mark sharp" ? "Mark Sharp" : String($0)) }
        guard items.count == 8, Set(items).count == 8, items.allSatisfy(choices.contains) else { return defaults }
        return items
    }
    func replacing(_ items:[RingAction], at index:Int, with action:RingAction) -> String {
        var list = items
        if let old = list.firstIndex(of:action) { list.swapAt(index,old) }
        else { list[index] = action }
        return list.map(\.rawValue).joined(separator:",")
    }
}

struct EditingRing: View {
    @ObservedObject var doc: PaintDocument
    let page: RingSet
    let change: (RingSet) -> Void
    let enabled: (RingAction) -> Bool
    let active: (RingAction) -> Bool
    let perform: (RingAction) -> Void
    var switchMode: (() -> Void)? = nil
    var canSwitch = true
    @State private var submenu: RingAction?

    private func button(_ action: RingAction) -> RingButton {
        let nested = !page.children(action).isEmpty
        return RingButton(title:action.rawValue,icon:action.icon,active:active(action),
                          enabled:nested || enabled(action),submenu:nested) {
            if nested { submenu = action }
            else { doc.closeRadial(); perform(action) }
        }
    }

    var body: some View {
        GeometryReader { geo in
            if let at = doc.radialAt {
                let frame = geo.frame(in:.global)
                let actions = submenu.map(page.children) ?? page.decode(UserDefaults.standard.string(forKey:page.key) ?? "")
                let layout = RadialLayout(center:RadialLayout.localCenter(windowPoint:at,overlayFrameInWindow:frame),
                                          count:actions.count,bounds:CGRect(origin:.zero,size:geo.size),radius:102,slot:46)
                let modes = page.modes.map { mode in
                    RingButton(title:mode.title,icon:mode.icon,active:mode == page) {
                        submenu = nil
                        if mode != page { change(mode) }
                    }
                }
                CompactRing(input:doc.ringInput,layout:layout,offset:frame.origin,items:actions.map(button),modes:modes,
                            center:RingButton(title:submenu != nil ? "Back" : page.isUV ? "Close" : page == .object ? "Edit Mode" : "Object Mode",
                                              icon:submenu != nil ? "chevron.left" : page.isUV ? "xmark" : page == .object ? "pencil" : "cube",
                                              enabled:submenu != nil || canSwitch) {
                    if submenu != nil { submenu = nil }
                    else { doc.closeRadial(); switchMode?() }
                },dismiss:doc.closeRadial)
            }
        }
        .allowsHitTesting(doc.radialAt != nil)
        .onChange(of:doc.radialAt) { _,p in if p == nil { submenu = nil } }
    }
}
