import SwiftUI

enum RingAction: String, CaseIterable, WheelAction {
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
    case delete = "Delete"
    case points = "Points", toMesh = "To mesh"
    case hideFaces = "Hide faces", unhide = "Unhide all"
    case recalculate = "Recalculate outside", flip = "Flip normals", flat3D = "Shade flat", smooth = "Shade smooth"
    case stack = "Stack"
    case deselect = "Select none"
    // Submenus.
    case combine = "Combine", cutJoin = "Cut & join", sharpness = "Sharp", normals = "Normals"
    case selectMore = "More selection"
    case transform = "Transform", unwrapping = "Unwrapping", aligning = "Aligning", alignMore = "More alignment"
    case pinning = "Pinning", seaming = "Seam tools"

    /// The name on the wheel; some raw values also name commands elsewhere and read too long here.
    var title: String {
        switch self {
        case .selection: return "Select"
        case .all: return "All"
        case .deselect: return "None"
        case .linked: return "Linked"
        case .loop: return "Edge loop"
        case .ring: return "Edge ring"
        case .selectMore, .alignMore: return "More"
        case .unwrapping: return "Unwrap"
        case .aligning: return "Align"
        case .pinning: return "Pin"
        case .seaming: return "Seams"
        case .seamEdges: return "Seam edges"
        case .byMaterial: return "Same material"
        case .byNormal: return "Same direction"
        case .sharp: return "Mark sharp"
        case .soften: return "Clear sharp"
        default: return rawValue
        }
    }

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
        case .delete: return "trash"
        case .points: return "point.topleft.down.to.point.bottomright.curvepath"
        case .toMesh: return "cube"
        case .hideFaces: return "eye.slash"
        case .unhide: return "eye"
        case .recalculate: return "arrow.up.right.circle"
        case .flip: return "arrow.up.arrow.down"
        case .flat3D: return "cube"
        case .smooth: return "circle.fill"
        case .stack: return "square.stack"
        case .deselect: return "xmark"
        case .combine: return "square.stack.3d.up"
        case .cutJoin: return "scissors"
        case .sharpness: return "triangle"
        case .normals: return "circle.lefthalf.filled"
        case .selectMore, .alignMore: return "ellipsis"
        case .transform: return "move.3d"
        case .unwrapping: return "map"
        case .aligning: return "align.horizontal.center"
        case .pinning: return "pin"
        case .seaming: return "scissors"
        }
    }
}

enum RingSet: String, CaseIterable {
    case object, vertex, edge, face, island, uvVertex, uvEdge, uvFace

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

    /// Clockwise from the top. The same job keeps the same place from mode to mode.
    var defaults: [RingAction] {
        switch self {
        case .object: return [.gizmo,.add,.duplicate,.combine,.selection,.isolate,.origin,.delete]
        case .vertex: return [.gizmo,.grow,.merge,.slide,.selection,.shrink,.linked,.delete]
        case .edge: return [.gizmo,.extrude,.bevel,.slide,.selection,.cutJoin,.sharpness,.delete]
        case .face: return [.gizmo,.extrude,.inset,.separate,.selection,.cutJoin,.normals,.delete]
        case .island,.uvVertex,.uvEdge,.uvFace:
            return [.transform,.unwrapping,.aligning,.pinning,.selection,.seaming,.pack,.clear]
        }
    }

    /// What a submenu holds on this page; empty for a plain tool.
    func children(_ action: RingAction) -> [RingAction] {
        switch action {
        case .selection:
            if isUV { return [.select,.box,.brush,.lasso,.all,.deselect,.invert,.fit] }
            let common: [RingAction] = [.tap,.box,.brush,.lasso,.all,.deselect,.invert]
            switch self {
            case .edge: return common + [.loop,.ring,.selectMore]
            case .face: return common + [.hideFaces,.unhide,.selectMore]
            default: return common + [.byMaterial]
            }
        case .selectMore:
            switch self {
            case .edge: return [.linked,.grow,.shrink,.sharpEdges,.seamEdges,.boundary,.byMaterial]
            case .face: return [.linked,.grow,.shrink,.byNormal,.byMaterial]
            default: return []
            }
        case .add: return [.cube,.plane,.cylinder,.cone,.sphere,.torus,.curve,.lathe]
        case .combine: return [.join,.group,.toMesh]
        case .cutJoin: return self == .edge ? [.cut,.subdivide,.bridge,.fill,.dissolve] : [.knife,.subdivide,.triangulate,.quad]
        case .sharpness: return [.sharp,.soften]
        case .normals: return [.recalculate,.flip,.flat3D,.smooth]
        case .transform: return [.move,.rotate,.scale]
        case .unwrapping: return [.unwrap,.smart,.project]
        case .project: return [.view,.flat,.cube,.cylinder,.sphere]
        case .aligning: return [.alignU,.alignV,.straighten,.flipU,.flipV,.stack,.alignMore]
        case .alignMore:
            let tools: [RingAction] = [.stretchU,.stretchV,.left90,.right90,.spaceU,.spaceV,.square,.follow,.alignment]
            return tools.filter { $0 != .follow || self == .uvFace }
        case .pinning: return [.pin,.unpin]
        case .seaming: return [.mark,.unmark,.seams,.stitch,.split]
        default: return []
        }
    }

    /// Every tool of this mode: the default wheel, and everything inside its submenus.
    var choices: [RingAction] {
        var found = [RingAction]()
        func visit(_ action: RingAction) {
            guard !found.contains(action) else { return }
            found.append(action)
            children(action).forEach(visit)
        }
        defaults.forEach(visit)
        if self == .object { visit(.points) }
        return found
    }

    var key: String { Wheel.key(rawValue) }
    func decode(_ raw: String) -> [RingAction?] { Wheel.decode(raw,defaults:defaults,choices:choices) }

    init(_ mode: MeshMode) {
        switch mode {
        case .object: self = .object
        case .vertex: self = .vertex
        case .edge: self = .edge
        case .face: self = .face
        }
    }
    init(_ mode: UVSelection) {
        switch mode {
        case .island: self = .island
        case .vertex: self = .uvVertex
        case .edge: self = .uvEdge
        case .face: self = .uvFace
        }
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
    /// The open submenu, and the ones it was opened from.
    @State private var path: [RingAction] = []

    private func button(_ action: RingAction) -> RingButton {
        let nested = !page.children(action).isEmpty
        return RingButton(title:action.title,icon:action.icon,active:active(action),
                          enabled:nested || enabled(action),submenu:nested) {
            if nested { path.append(action) }
            else { doc.closeRadial(); perform(action) }
        }
    }

    var body: some View {
        GeometryReader { geo in
            if let at = doc.radialAt {
                let frame = geo.frame(in:.global)
                let actions: [RingAction?] = path.last.map { page.children($0) } ?? page.decode(UserDefaults.standard.string(forKey:page.key) ?? "")
                let layout = RadialLayout(center:RadialLayout.localCenter(windowPoint:at,overlayFrameInWindow:frame),
                                          count:actions.count,bounds:CGRect(origin:.zero,size:geo.size),radius:102,slot:46)
                let modes = page.modes.map { mode in
                    RingButton(title:mode.title,icon:mode.icon,active:mode == page) {
                        path = []
                        if mode != page { change(mode) }
                    }
                }
                CompactRing(input:doc.ringInput,layout:layout,offset:frame.origin,items:actions.map { $0.map(button) },modes:modes,
                            center:RingButton(title:!path.isEmpty ? "Back" : page.isUV ? "Close" : page == .object ? "Edit Mode" : "Object Mode",
                                              icon:!path.isEmpty ? "chevron.left" : page.isUV ? "xmark" : page == .object ? "pencil" : "cube",
                                              enabled:!path.isEmpty || canSwitch) {
                    if !path.isEmpty { path.removeLast() }
                    else { doc.closeRadial(); switchMode?() }
                },dismiss:doc.closeRadial)
            }
        }
        .allowsHitTesting(doc.radialAt != nil)
        .onChange(of:doc.radialAt) { _,p in if p == nil { path = [] } }
    }
}
