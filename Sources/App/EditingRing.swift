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
    case scale = "Scale", matchSize = "Match 3D size"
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

    /// Clear left the UV wheel in build 113; it did the same as Deselect.
    static let replaced = ["Clear": "Fit"]

    /// The name on the wheel; some raw values also name commands elsewhere and read too long here.
    var title: String {
        switch self {
        case .selection: return "Select"
        case .all: return "All"
        case .deselect: return "Deselect"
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
        case .soften: return "Unmark sharp"
        case .unmark: return "Unmark seam"
        case .select: return "Tap"
        default: return rawValue
        }
    }

    var icon: String {
        switch self {
        case .gizmo: return "gizmo"
        case .add: return "plus"
        case .duplicate: return "duplicate"
        case .join: return "join"
        case .origin: return "origin"
        case .isolate: return "isolate"
        case .group: return "foldernew"
        case .selection: return "select"
        case .all: return "all"
        case .grow: return "grow"
        case .shrink: return "shrink"
        case .linked: return "linked"
        case .invert: return "invert"
        case .box: return "box"
        case .brush: return "brushselect"
        case .lasso: return "lasso"
        case .tap,.select: return "tap"
        case .merge: return "merge"
        case .slide: return "slide"
        case .extrude: return "extrude"
        case .bevel: return "bevel"
        case .loop: return "edgeloop"
        case .cut: return "loopcut"
        case .sharp: return "marksharp"
        case .soften: return "unmarksharp"
        case .ring: return "edgering"
        case .dissolve: return "dissolve"
        case .bridge: return "bridge"
        case .fill: return "fillface"
        case .inset: return "inset"
        case .knife: return "knife"
        case .subdivide: return "subdivide"
        case .separate: return "separate"
        case .triangulate: return "triangulate"
        case .quad: return "joinquad"
        case .move: return "move"
        case .rotate: return "rotate"
        case .scale: return "scale"
        case .matchSize: return "sizematch"
        case .pack: return "pack"
        case .unwrap,.unwrapping: return "unwrap"
        case .smart: return "smart"
        case .pin,.pinning: return "pin"
        case .unpin: return "unpin"
        case .alignU: return "alignu"
        case .alignV: return "alignv"
        case .stretchU: return "stretchu"
        case .stretchV: return "stretchv"
        case .straighten: return "straighten"
        case .alignment: return "sliders"
        case .flipU: return "flipu"
        case .flipV: return "flipv"
        case .spaceU: return "spaceu"
        case .spaceV: return "spacev"
        case .square: return "square"
        case .follow: return "follow"
        case .sharpEdges: return "sharpedges"
        case .seamEdges,.seams: return "selectseams"
        case .boundary: return "boundary"
        case .byMaterial: return "palette"
        case .byNormal: return "samenormal"
        case .mark: return "markseam"
        case .unmark: return "unmarkseam"
        case .stitch: return "stitch"
        case .split: return "splitisland"
        case .project: return "project"
        case .fit: return "fit"
        case .cube: return "cube"
        case .plane: return "plane"
        case .cylinder: return "cylinder"
        case .cone: return "cone"
        case .sphere: return "sphere"
        case .torus: return "torus"
        case .curve: return "curve"
        case .lathe: return "lathe"
        case .view: return "fromview"
        case .flat: return "flat"
        case .delete: return "trash"
        case .points: return "points"
        case .toMesh: return "mesh"
        case .hideFaces: return "eyeoff"
        case .unhide: return "eye"
        case .recalculate: return "recalculate"
        case .flip: return "flipnormals"
        case .flat3D: return "shadeflat"
        case .smooth: return "shadesmooth"
        case .stack: return "stack"
        case .deselect: return "none"
        case .combine: return "combine"
        case .cutJoin: return "cutjoin"
        case .sharpness: return "sharpness"
        case .normals: return "normals"
        case .selectMore,.alignMore: return "more"
        case .transform: return "transform"
        case .aligning: return "aligning"
        case .seaming: return "seam"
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
        case .island: return "island"
        case .vertex,.uvVertex: return "vertex"
        case .edge,.uvEdge: return "edge"
        case .face,.uvFace: return "face"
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
            return [.transform,.unwrapping,.aligning,.pinning,.selection,.seaming,.pack,.fit]
        }
    }

    /// What a submenu holds on this page; empty for a plain tool.
    func children(_ action: RingAction) -> [RingAction] {
        switch action {
        case .selection:
            if isUV { return [.select,.box,.brush,.lasso,.all,.deselect,.invert] }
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
        case .transform: return [.move,.rotate,.scale,.matchSize]
        case .unwrapping: return [.unwrap,.smart,.project]
        case .project: return [.view,.flat,.cube,.cylinder,.sphere]
        case .aligning: return [.alignU,.alignV,.straighten,.flipU,.flipV,.stack,.alignMore]
        case .alignMore:
            let tools: [RingAction] = [.stretchU,.stretchV,.spaceU,.spaceV,.square,.follow,.alignment]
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
    @Bindable var doc: PaintDocument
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
                let local = RadialLayout.localCenter(windowPoint:at,overlayFrameInWindow:frame)
                let layout = RadialLayout(center:local,
                                          count:actions.count,bounds:CGRect(origin:.zero,size:geo.size),radius:102,slot:46)
                let modes = page.modes.map { mode in
                    RingButton(title:mode.title,icon:mode.icon,active:mode == page) {
                        path = []
                        if mode != page { change(mode) }
                    }
                }
                CompactRing(input:doc.ringInput,layout:layout,offset:frame.origin,items:actions.map { $0.map(button) },modes:modes,
                            center:RingButton(title:!path.isEmpty ? "Back" : page.isUV ? "Close" : page == .object ? "Edit Mode" : "Object Mode",
                                              icon:!path.isEmpty ? "left" : page.isUV ? "close" : page == .object ? "pencil" : "cube",
                                              enabled:!path.isEmpty || canSwitch,back:!path.isEmpty) {
                    if !path.isEmpty { path.removeLast() }
                    else { doc.closeRadial(); switchMode?() }
                },dismiss:doc.closeRadial,opened:local)
                .transition(.asymmetric(insertion:.identity,removal:.opacity))
            }
        }
        .allowsHitTesting(doc.radialAt != nil)
        .animation(.easeOut(duration:0.12),value:doc.radialAt == nil)
        .onChange(of:doc.radialAt) { _,p in if p == nil { path = [] } }
    }
}
