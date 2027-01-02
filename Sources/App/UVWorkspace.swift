import SwiftUI
import CoreImage
import simd

struct UVWorkspace: View {
    @Bindable var doc: PaintDocument
    let ribbon: ToolbarView
    @StateObject var edit: UVEditor
    @AppStorage("properties.uv.open") private var panel = false
    private enum Card { case pack, smart, alignment, precision }
    @State private var card: Card?
    @State private var seamHint = false
    @State private var split: CGFloat = 0.46

    init(doc: PaintDocument, ribbon: ToolbarView) {
        self.doc = doc
        self.ribbon = ribbon
        _edit = StateObject(wrappedValue: UVEditor(doc))
    }

    private func selectionBar(compact: Bool) -> some View {
        HStack(spacing:4) {
            BarChoice(label:"Component",selection:Binding(get: { edit.mode }, set: { edit.changeComponents($0) }),
                      items:UVSelection.allCases.map { ($0,$0.rawValue) },width:240,compact:compact)
            selectMenu
            SelectionHeader(edit:edit.model)
            BarDivider()
            ForEach([UVTransform.move,.rotate,.scale],id:\.self) { tool in
                ToggleIcon(on:edit.transformTool == tool,systemImage:tool.icon,label:tool.rawValue) {
                    edit.transformTool = edit.transformTool == tool ? .select : tool
                }
            }
            BarDivider()
            ToggleIcon(on:showsPrecision,systemImage:"sliders",label:"Precision") {
                card = showsPrecision ? nil : .precision
            }.disabled(!transforming)
            ToggleIcon(on:edit.pixelSnap,systemImage:"magnet",label:"Pixel snap") { edit.pixelSnap.toggle() }
        }
    }

    private var transforming: Bool { [UVTransform.move,.rotate,.scale].contains(edit.transformTool) }
    private var showsPrecision: Bool { card == .precision && transforming }

    private var selectMenu: some View {
        SelectMenu(methods:[("Tap","tap"),("Box","box"),("Brush","brushselect"),("Lasso","lasso")],
                   method:transforming ? "" : edit.transformTool.title,choose:{ name in
            if let tool = UVTransform.allCases.first(where:{ $0.title == name }) { edit.transformTool = tool }
        }) {
            Section {
                Button("Select all") { edit.selectAllVisible() }
                Button("Deselect") { edit.choose([]) }.disabled(edit.selected.isEmpty)
                Button("Invert") { edit.selectAllVisible(invert:true) }
            }
            Section {
                Button("Select overlaps") { selectOverlaps() }
                Button("Select seams") { edit.choose(edit.visibleSeams,mode:.edge) }
            }
        }
    }

    private func selectOverlaps() {
        let hits = edit.chart.overlaps(edit.uv,visible:edit.visibleTriangles)
        if hits.isEmpty { doc.flash("Nothing overlaps.") }
        edit.choose(Set(hits.map { edit.chart.topo.faceID[$0] }),mode:.face)
    }

    private var selectedText: String {
        let n = edit.selected.count
        guard n > 0 else { return "Nothing selected" }
        switch edit.mode {
        case .vertex: return "\(n) " + (n == 1 ? "vertex" : "vertices")
        case .edge: return "\(n) " + (n == 1 ? "edge" : "edges")
        case .face: return "\(n) " + (n == 1 ? "face" : "faces")
        case .island: return "\(n) " + (n == 1 ? "island" : "islands")
        }
    }

    private var keys: [ToolKeys.Key] {
        func tool(_ k: KeyEquivalent,_ t: UVTransform) -> ToolKeys.Key { .init(key:k) { edit.transformTool = t } }
        func key(_ k: KeyEquivalent,_ action: RingAction,_ modifiers: EventModifiers = []) -> ToolKeys.Key {
            .init(key:k,modifiers:modifiers) { ringPerform(action) }
        }
        func mode(_ k: KeyEquivalent,_ m: UVSelection) -> ToolKeys.Key { .init(key:k) { edit.changeComponents(m) } }
        return [tool("q",.select),tool("b",.box),tool("c",.brush),tool("l",.lasso),
                tool("g",.move),tool("r",.rotate),tool("s",.scale),
                key("u",.unwrap),key("p",.pack),key("m",.mark),key("f",.fit),
                key("a",.all,.command),key("a",.deselect,[.command,.shift]),key("i",.invert,.command),
                mode("1",.vertex),mode("2",.edge),mode("3",.face),mode("4",.island)]
    }

    @ViewBuilder private var options: some View {
        switch card {
        case .pack:
            OptionCard(title:"Pack",close:{ card = nil }) {
                Bar("Margin",$edit.margin,0...128,unit:" px")
                Toggle("Rotate islands",isOn:$edit.packRotates)
                Toggle("Scale islands",isOn:$edit.packScales)
                Toggle("Same texel density",isOn:$edit.equalDensity)
                    .disabled(!edit.packScales).opacity(edit.packScales ? 1 : 0.4)
                Text(edit.packScales ? "Pinned islands stay in place." : "Every island keeps its size. Pinned islands stay in place.").font(.note).foregroundStyle(Theme.dim)
                Button("Pack islands") {
                    card = nil
                    edit.layout(unwrap:false)
                }.buttonStyle(.main)
            }
        case .smart:
            OptionCard(title:"Smart unwrap",width:330,close:{ card = nil }) { SmartUnwrapPanel(edit:edit) { card = nil } }
        case .alignment:
            OptionCard(title:"UV alignment",width:330,close:{ card = nil }) { UVAlignmentPanel(edit:edit) }
        case .precision, nil: EmptyView()
        }
    }

    var body: some View {
        let _ = doc.changes
        VStack(spacing: 0) {
            HStack(spacing:2) {
                ribbon.fixedSize(horizontal: true,vertical:false)
                ViewThatFits(in:.horizontal) {
                    selectionBar(compact:false)
                    selectionBar(compact:true)
                }.frame(maxWidth:.infinity,alignment:.leading).disabled(edit.projection != nil)
                PanelsButton(on:$panel).padding(.trailing,8)
            }.background(Theme.bar)
            Theme.line.frame(height:1)
            HStack(spacing:0) {
            GeometryReader { geo in
                let width = max(1,geo.size.width-20)
                let left = width * split
                HStack(spacing:0) {
                    UVSheet(doc:doc,edit:edit)
                        .overlay(alignment:.topLeading) {
                            ViewChip(label:"UV display",text:edit.inspection.rawValue) {
                                Picker("UV display",selection:$edit.inspection) {
                                    ForEach(UVInspection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                                }
                            }.padding(12)
                        }
                        .overlay(alignment:.bottomLeading) {
                            CanvasName(text:edit.chart.material == Submesh.unassigned ? "Unassigned" : doc.activeMaterialObject.name)
                        }
                        .frame(width:left).clipped()
                    WorkspaceDivider(fraction:$split,width:width)
                    ModelViewport(edit:edit.model).frame(width:width-left).clipped()
                }
                if edit.projection == nil {
                    ToolBadge(doc:doc,icon:edit.transformTool.icon,
                              title:edit.transformTool == .select ? "Select" : transforming ? edit.transformTool.rawValue : edit.transformTool.title + " select",
                              detail:selectedText)
                        .toolSearch(ringPage,enabled:ringEnabled,perform:ringPerform)
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                    if showsPrecision {
                        UVPrecision(edit:edit,close:{ card = nil }).id(edit.transformTool)
                            .position(x:max(138,geo.size.width-150),y:geo.size.height/2)
                    }
                    options.position(x:max(175,geo.size.width-185),y:geo.size.height/2)
                }
            }
            SidePanel(open:panel || edit.projection != nil) {
                if let shape = edit.projection { UVProjectionPanel(edit:edit,shape:shape) }
                else { UVProperties(doc:doc,edit:edit,open:$panel,paint:{ doc.showLayers = true; ribbon.modeling = .paint },
                                    model:{ ribbon.modeling = .model }) }
            }
            }
            .modifier(Arrive())
        }
        .overlay {
            EditingRing(doc:doc,page:ringPage,change:{ page in
                if let mode = UVSelection(rawValue:page.title) { edit.changeComponents(mode) }
            },enabled:ringEnabled,active:{ action in
                action.rawValue == edit.transformTool.rawValue
            },perform:ringPerform)
        }
        .background { if edit.projection == nil, doc.editingNodes == nil { ToolKeys(keys:keys) } }
        .alert("Seams are marked on edges.",isPresented:$seamHint) {
            Button("Cancel",role:.cancel) {}
            Button("Switch to Edge mode") {
                edit.changeComponents(.edge)
                edit.transformTool = .select
            }
        } message: { Text("Edge mode keeps the edges of what you have selected.") }
        .allowsHitTesting(!edit.processing)
        .overlay {
            if edit.processing { ProgressView("Updating UVs…").padding().panelStyle() }
        }
        .onAppear { doc.currentEditor = edit.model; edit.showOwnMaterial() }
        .onDisappear { edit.model.discardSelectionHistory() }
        .onChange(of:doc.faceVisibility.revision) { _,_ in edit.select(edit.selected) }
        .onChange(of:doc.isolated) { _,_ in
            let kept = edit.selected
            edit.reload()
            edit.select(kept)
        }
        .onChange(of:doc.activeMaterial) { _,m in if m != edit.chart.material, edit.usesMaterial(m) { edit.reload(preferred:m) } }
        .onChange(of:doc.inspectExportUV,initial:true) { _,on in
            if on { panel = true; edit.inspection = .overlap }
        }
        .onChange(of:doc.viewMode) { _,_ in edit.inspection = .texture }
        .onChange(of:doc.meshRevision) { _,_ in edit.reload() }
        .onChange(of:doc.geometryRevision) { _,revision in
            if edit.revision != revision { edit.reload() }
        }
    }

    private var ringPage: RingSet { RingSet(edit.mode) }

    private func ringEnabled(_ action: RingAction) -> Bool {
        if edit.projection != nil { return action == .fit }
        switch action {
        case .stitch: return edit.mode == .edge && edit.selected.count == 1
        case .mark,.unmark: return edit.mode != .edge || !edit.selected.isEmpty
        case .split: return (edit.mode == .edge || edit.mode == .face) && !edit.selected.isEmpty
        case .deselect,.pin,.unpin: return !edit.selected.isEmpty
        case .alignment: return !edit.affected.isEmpty
        case .flipU,.flipV,.spaceU,.spaceV,.square,.follow,.stack,
             .alignU,.alignV,.stretchU,.stretchV: return edit.affected.count > 1
        case .straighten: return edit.mode != .island && edit.affected.count > 1
        default: return true
        }
    }

    private func ringPerform(_ action: RingAction) {
        guard !edit.processing, ringEnabled(action) else { return }
        if let tool = UVTransform(rawValue:action.rawValue) { edit.transformTool = tool; return }
        if let method = UVProjection(rawValue:action.rawValue) { edit.project(method); return }
        switch action {
        case .all,.invert:
            edit.selectAllVisible(invert:action == .invert)
        case .deselect: edit.choose([])
        case .fit: edit.fit += 1
        case .pin: edit.commit(pins:edit.chart.pinned.union(edit.affected))
        case .unpin: edit.commit(pins:edit.chart.pinned.subtracting(edit.affected))
        case .mark where edit.mode != .edge, .unmark where edit.mode != .edge: seamHint = true
        case .mark: edit.commit(seams:edit.chart.markedEdges.union(edit.selected))
        case .unmark: edit.commit(seams:edit.chart.markedEdges.subtracting(edit.selected))
        case .seams: edit.choose(edit.visibleSeams,mode:.edge)
        case .stitch: edit.stitch()
        case .split: edit.splitUV()
        case .alignU: edit.align(0)
        case .alignV: edit.align(1)
        case .stretchU: edit.stretchToFit(0)
        case .stretchV: edit.stretchToFit(1)
        case .straighten: edit.align(nil)
        case .alignment: card = .alignment
        case .matchSize: edit.matchSize()
        case .flipU,.flipV: edit.arrange(.flip(action == .flipU ? 0 : 1))
        case .spaceU,.spaceV: edit.arrange(.distribute(action == .spaceU ? 0 : 1))
        case .square: edit.arrange(.square)
        case .stack: edit.stackMatching(mirror:false)
        case .follow: edit.arrange(.follow)
        case .unwrap: edit.layout(unwrap:true)
        case .pack: card = .pack
        case .smart: card = .smart
        default: break
        }
    }
}

private struct UVSheet: UIViewRepresentable {
    let doc: PaintDocument
    @ObservedObject var edit: UVEditor
    func makeUIView(context: Context) -> UVSheetView { UVSheetView(edit) }
    func updateUIView(_ view: UVSheetView, context: Context) { view.refresh() }
}

final class UVSheetView: UIView, UIGestureRecognizerDelegate {
    let edit: UVEditor
    private let move = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer()
    private var region:RegionStroke?
    private var brushPoint: CGPoint?
    /// Where a dragged point last landed on the pixel grid.
    private var snappedAt: UVPoint?
    private var brushBefore = Set<Int>()
    private var brushed = Set<Int>()
    private let wire = CAShapeLayer(), seams = CAShapeLayer(), dots = CAShapeLayer()
    /// The resting layout in 0...1 space. Only rebuilt when it changes, so panning, zooming and
    /// dragging stay smooth on big meshes.
    private var restingWire = CGMutablePath(), restingSeams = CGMutablePath(), restingDots = CGMutablePath()
    private var resting: Resting?
    private var movingTriangles = [Int]()
    private struct Resting: Equatable {
        let layout: Int, visibility: Int, hidden: Bool, moving: Bool
        let mode: UVSelection
        let selected: Set<Int>
    }
    private var pan = CGPoint.zero
    private var zoom: CGFloat = 1
    private var fit = 0
    private var baseColor: UIImage?
    /// What `baseColor` shows, or will once it's ready.
    private struct Snapshot: Equatable { let mode: ViewMode, material: Int, revision: Int, changes: Int }
    private var snapshot: Snapshot?
    private let ci = CIContext(mtlDevice: GPU.shared.device, options:[.workingColorSpace:NSNull()])

    private func texturePreview() {
        let doc = edit.doc
        guard edit.inspection == .texture else { baseColor = nil; snapshot = nil; return }
        let wanted = Snapshot(mode: doc.viewMode, material: doc.activeMaterial, revision: doc.geometryRevision, changes: doc.changes)
        guard wanted != snapshot, let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        // Another material's picture would only be in the way until the new one is ready.
        if wanted.material != snapshot?.material { baseColor = nil }
        snapshot = wanted
        doc.prepareFrame(commands,evaluateNodes:false)
        let m = doc.activeMaterialObject
        var texture = wanted.mode == .normal ? m.normalTexture : m.existingComposite(wanted.mode.channel)
        if wanted.mode != .normal, wanted.mode.channel.isGray { texture = texture.flatMap { Compositor.shared.plain($0, commands) } }
        commands.addCompletedHandler { [ci,texture,weak self] _ in
            var picture: UIImage?
            if let texture, let source = CIImage(mtlTexture:texture,options:[.colorSpace:NSNull()]) {
                let flipped = source.oriented(.downMirrored)
                picture = ci.createCGImage(flipped,from:flipped.extent).map { UIImage(cgImage:$0) }
            }
            DispatchQueue.main.async {
                guard let self, self.snapshot == wanted else { return }
                self.baseColor = picture
                self.setNeedsDisplay()
            }
        }
        commands.commit()
    }
    private var size: CGFloat { max(1,min(bounds.width,bounds.height)*0.92*zoom) }
    private var origin: CGPoint { CGPoint(x:bounds.midX+pan.x-size/2,y:bounds.midY+pan.y-size/2) }
    private func point(_ i: Int) -> CGPoint {
        let v = edit.uv[i]
        return CGPoint(x:origin.x+CGFloat(v.x)*size,y:origin.y+CGFloat(v.y)*size)
    }

    init(_ edit: UVEditor) {
        self.edit = edit
        super.init(frame:.zero)
        backgroundColor = UIColor(Theme.canvas)
        contentMode = .redraw
        clipsToBounds = true
        for shape in [wire,seams,dots] {
            shape.fillColor = nil
            shape.actions = ["path":NSNull(),"position":NSNull(),"strokeColor":NSNull(),"hidden":NSNull()]
            layer.addSublayer(shape)
        }
        seams.strokeColor = UIColor.systemRed.cgColor
        seams.lineWidth = 2
        dots.strokeColor = UIColor(white:1,alpha:0.85).cgColor
        dots.lineWidth = 5
        dots.lineCap = .round
        isMultipleTouchEnabled = true
        let finger = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
        move.addTarget(self,action:#selector(scrollSheet(_:)))
        move.delegate = self
        move.allowedTouchTypes = finger
        move.maximumNumberOfTouches = 2
        pinch.addTarget(self,action:#selector(scaleSheet(_:)))
        pinch.delegate = self
        pinch.allowedTouchTypes = finger
        let pencil = UIPanGestureRecognizer(target:self,action:#selector(adjust(_:)))
        pencil.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.pencil.rawValue)]
        addGestureRecognizer(pencil)
        addGestureRecognizer(pinch)
        addGestureRecognizer(move)
        let tap = UITapGestureRecognizer(target:self,action:#selector(selectAt(_:)))
        addGestureRecognizer(tap)
        let hold = UILongPressGestureRecognizer(target:self,action:#selector(sheetHold(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowedTouchTypes = finger
        addGestureRecognizer(hold)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(sheetHover(_:))))
        for count in [2,3] {
            let history = UITapGestureRecognizer(target:self,action:#selector(historyTap(_:)))
            history.allowedTouchTypes = finger
            history.numberOfTouchesRequired = count
            history.require(toFail:move)
            history.require(toFail:pinch)
            addGestureRecognizer(history)
        }
        Watch.follow(self,{ view in
            let doc = view.edit.doc
            _ = (doc.changes,doc.viewMode,doc.activeMaterial,doc.geometryRevision,doc.meshRevision)
            _ = (doc.showUVWire,doc.wireColor,doc.wireOpacity,doc.isolated,doc.faceVisibility.revision,doc.faceVisibility.showHidden)
        }) { $0.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Two fingers pan and zoom at once, like the 3D view. Nothing else overlaps.
    func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
        (first === move && second === pinch) || (first === pinch && second === move)
    }
    func refresh() {
        texturePreview()
        if fit != edit.fit {
            fit = edit.fit
            let start = SheetPlace(origin:pan,scale:zoom), goal = SheetPlace(origin:.zero,scale:1)
            glide.start { [weak self] t in
                let next = start.toward(goal,t)
                self?.pan = next.origin
                self?.zoom = next.scale
                self?.redraw()
            }
        }
        redraw()
    }
    private let glide = Glide()
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        glide.stop()
        super.touchesBegan(touches,with:event)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }

    private func redraw() {
        rebuildResting()
        var scale = CGAffineTransform(scaleX:size,y:size)
        for (shape,path) in [(wire,restingWire),(seams,restingSeams),(dots,restingDots)] {
            shape.contentsScale = traitCollection.displayScale
            shape.path = path.copy(using:&scale)
            shape.position = origin
        }
        wire.isHidden = !edit.doc.showUVWire
        wire.strokeColor = UIColor(edit.doc.wireColor).withAlphaComponent(CGFloat(edit.doc.wireOpacity)).cgColor
        setNeedsDisplay()
    }

    /// Everything shown, except what a drag is moving and what's drawn as selected.
    private func rebuildResting() {
        let moving = edit.liveCorners != nil && edit.projection == nil
        let visibility = edit.doc.faceVisibility
        let next = Resting(layout:moving ? -1 : edit.sheetRevision,visibility:visibility.revision,hidden:visibility.showHidden,
                           moving:moving,mode:edit.mode,selected:moving || edit.mode == .vertex || edit.mode == .edge ? edit.selected : [])
        guard next != resting else { return }
        resting = next
        restingWire = CGMutablePath()
        restingSeams = CGMutablePath()
        restingDots = CGMutablePath()
        movingTriangles = []
        let chart = edit.chart, uv = edit.uv, cuts = chart.markedEdges
        let triangles = edit.visibleTriangles
        let allVisible = visibility.isEmpty || visibility.showHidden
        let showDots = edit.mode == .vertex && triangles.count <= 20000
        var placed = Set<Int>()
        func at(_ i:Int) -> CGPoint { CGPoint(x:CGFloat(uv[i].x),y:CGFloat(uv[i].y)) }
        for t in triangles {
            if moving && (3*t..<3*t+3).contains(where:edit.affected.contains) { movingTriangles.append(t); continue }
            for i in 3*t..<3*t+3 {
                if showDots, !edit.selected.contains(chart.vertex[i]), placed.insert(chart.vertex[i]).inserted {
                    restingDots.move(to:at(i))
                    restingDots.addLine(to:at(i))
                }
                let side = chart.topo.sides[i]
                guard side >= 0, !(edit.mode == .edge && edit.selected.contains(side)) else { continue }
                let cut = cuts.contains(side)
                // Draw a shared edge once.
                if allVisible, !cut, let other = chart.pairs[side].first, other != i, chart.pairs[side].count == 2,
                   chart.vertex[other] == chart.vertex[EditTopology.next(i)], chart.vertex[i] == chart.vertex[EditTopology.next(other)],
                   !moving { continue }
                let path = cut ? restingSeams : restingWire
                path.move(to:at(i))
                path.addLine(to:at(EditTopology.next(i)))
            }
        }
    }
    @objc private func sheetHold(_ g:UILongPressGestureRecognizer) {
        let p = overlayPoint(g.location(in:self))
        edit.doc.ringInput.hold(g.state) { edit.doc.openRadial(at:p) }
    }
    @objc private func sheetHover(_ g:UIHoverGestureRecognizer) {
        if g.state == .changed || g.state == .began { edit.doc.lastPencilPoint = overlayPoint(g.location(in:self)) }
    }
    @objc private func historyTap(_ g: UITapGestureRecognizer) { edit.history(g.numberOfTouchesRequired == 3) }
    @objc private func adjust(_ g: UIPanGestureRecognizer) {
        guard edit.projection == nil else { return }
        if edit.transformTool == .box || edit.transformTool == .lasso || region != nil {
            let p = g.location(in:self)
            let d = g.translation(in:self)
            if g.state == .began {
                region = RegionStroke(tool:edit.model.regionTool,radius:0,points:[CGPoint(x:p.x-d.x,y:p.y-d.y)])
            }
            region?.points.append(p)
            if g.state == .ended, let region {
                let path = region.path
                let hits = Set(edit.visibleCorners.compactMap { i -> Int? in
                    let id = edit.key(i)
                    guard id >= 0 else { return nil }
                    let a = point(i), b = point(EditTopology.next(i))
                    switch edit.mode {
                    case .vertex: return path.contains(a) ? id : nil
                    case .edge: return path.contains(CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2)) ? id : nil
                    case .face,.island:
                        let c = point(EditTopology.next(EditTopology.next(i)))
                        return path.contains(CGPoint(x:(a.x+b.x+c.x)/3,y:(a.y+b.y+c.y)/3)) ? id : nil
                    }
                })
                if region.isTap && hits.isEmpty {
                    edit.model.beginSelection()
                    tap(at:region.points[0])
                    edit.model.endSelection()
                } else { edit.choose(edit.model.selectionOp.combine(edit.selected,hits)) }
            }
            if g.state == .ended || g.state == .cancelled || g.state == .failed { region = nil }
            setNeedsDisplay()
            return
        }
        if edit.transformTool == .brush || brushPoint != nil {
            let p = g.location(in:self)
            let delta = g.translation(in:self)
            if g.state == .began {
                edit.model.beginSelection()
                brushBefore = edit.selected
                brushed = []
                brushPoint = CGPoint(x:p.x-delta.x,y:p.y-delta.y)
            }
            guard let previous = brushPoint else { return }
            if g.state == .cancelled || g.state == .failed {
                edit.select(brushBefore)
            } else {
                brushed.formUnion(brushHits(from:previous,to:p))
                let ids = edit.model.selectionOp.combine(brushBefore,brushed)
                if ids != edit.selected { edit.select(ids) }
                if g.state == .ended, brushed.isEmpty, hypot(delta.x,delta.y) <= 24 { edit.select([]) }
                brushPoint = p
            }
            if g.state == .cancelled || g.state == .failed || g.state == .ended {
                edit.model.endSelection(cancelled: g.state != .ended)
                brushPoint = nil
                brushBefore = []
                brushed = []
            }
            setNeedsDisplay()
            return
        }
        guard edit.transformTool != .select, !edit.affected.isEmpty else { return }
        let delta = g.translation(in:self)
        switch edit.transformTool {
        case .move:
            edit.transform(by:UVPoint(Float(delta.x/size),Float(delta.y/size)),snapping:edit.pixelSnap)
            if edit.pixelSnap, let i = edit.affected.first {
                if let last = snappedAt, last != edit.uv[i] { PencilFeel.tap(.snapped,in:self,at:g.location(in:self)) }
                snappedAt = edit.uv[i]
            }
        case .rotate:
            let angle = Float(delta.x-delta.y)*0.5
            let snap = edit.angleStep
            edit.transform(by:UVPoint(snap > 0 ? (angle/snap).rounded()*snap : angle,0))
        case .scale: edit.transform(by:UVPoint(repeating:expf(Float(delta.x-delta.y)/180)),snapping:edit.pixelSnap)
        case .select,.box,.lasso,.brush: break
        }
        if g.state != .began && g.state != .changed { snappedAt = nil }
        if g.state == .ended { edit.commit(edit.uv) }
        if g.state == .cancelled || g.state == .failed { edit.cancelPreview() }
        redraw()
    }
    @objc private func scrollSheet(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in:self)
        pan.x += d.x
        pan.y += d.y
        g.setTranslation(.zero,in:self)
        redraw()
    }
    @objc private func scaleSheet(_ g: UIPinchGestureRecognizer) {
        let p = g.location(in:self), old = zoom
        zoom = min(64,max(0.1,zoom*g.scale))
        pan.x += (p.x-bounds.midX-pan.x)*(1-zoom/old)
        pan.y += (p.y-bounds.midY-pan.y)*(1-zoom/old)
        g.scale = 1
        redraw()
    }
    private func triangle(_ t: Int) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to:point(3*t))
        path.addLine(to:point(3*t+1))
        path.addLine(to:point(3*t+2))
        path.close()
        return path
    }
    private func brushHits(from a:CGPoint,to b:CGPoint) -> Set<Int> {
        let stroke = SelectionBrush(start:a,end:b,radius:edit.model.brushRadius)
        var hits = Set<Int>()
        for t in edit.visibleTriangles {
            let first = 3*t
            if edit.mode == .face || edit.mode == .island {
                let id = edit.key(first)
                if !hits.contains(id), stroke.hitsTriangle(point(first),point(first+1),point(first+2)) {
                    hits.insert(id)
                }
            } else {
                for i in first..<(first+3) {
                    let id = edit.key(i)
                    guard id >= 0, !hits.contains(id) else { continue }
                    if edit.mode == .vertex ? stroke.contains(point(i)) : stroke.hitsEdge(point(i),point(EditTopology.next(i))) {
                        hits.insert(id)
                    }
                }
            }
        }
        return hits
    }

    @objc private func selectAt(_ g: UITapGestureRecognizer) {
        guard edit.projection == nil else { return }
        edit.model.beginSelection()
        defer { edit.model.endSelection() }
        let p = g.location(in:self)
        if edit.transformTool == .brush {
            let hits = brushHits(from:p,to:p)
            edit.select(hits.isEmpty ? [] : edit.model.selectionOp.combine(edit.selected,hits))
            return
        }
        tap(at:p)
    }

    /// Picks what's under a point. Empty space clears the selection, whatever the selection mode.
    private func tap(at p: CGPoint) {
        if edit.mode == .face || edit.mode == .island {
            edit.tap(edit.visibleTriangles.last(where: { triangle($0).contains(p) }).map { $0*3 })
            return
        }
        var best: Int?
        var distance: CGFloat = 20
        for i in edit.visibleCorners where edit.key(i) >= 0 {
            let a = point(i), b = point(EditTopology.next(i))
            let x = b.x-a.x, y = b.y-a.y
            let u = ((p.x-a.x)*x+(p.y-a.y)*y)/max(0.001,x*x+y*y)
            let f = edit.mode == .edge ? max(0,min(1,u)) : 0
            let d = hypot(p.x-a.x-f*x,p.y-a.y-f*y)
            if d < distance { distance = d; best = i }
        }
        edit.tap(best)
    }

    override func draw(_ rect: CGRect) {
        let sheet = CGRect(origin:origin,size:CGSize(width:size,height:size))
        // Check the selection, or everything shown when nothing is selected.
        let inspected = edit.overlayTriangles.isEmpty ? edit.visibleTriangles : edit.overlayTriangles
        UIColor(Theme.grid).setFill()
        UIRectFill(sheet)
        switch edit.inspection {
        case .texture where edit.chart.material == Submesh.unassigned: break
        case .texture:
            let channel = edit.doc.viewMode.channel
            let fill = edit.doc.activeMaterialObject.fillValue(channel)
            let f: SIMD4<Float> = edit.doc.viewMode == .normal ? [0.5,0.5,1,1] :
                (!channel.isGray ? fill : SIMD4(fill.x,fill.x,fill.x,1))
            UIColor(red:CGFloat(f.x),green:CGFloat(f.y),blue:CGFloat(f.z),alpha:1).setFill()
            UIRectFill(sheet)
            UIGraphicsGetCurrentContext()?.interpolationQuality = .none
            baseColor?.draw(in:sheet)
        case .checker:
            let squares = edit.doc.checkerSquares(edit.chart.material)
            let wide = size/CGFloat(squares.x), tall = size/CGFloat(squares.y)
            UIColor(white:0.57,alpha:1).setFill()
            for y in 0..<Int(squares.y.rounded(.up)) {
                for x in 0..<Int(squares.x.rounded(.up)) where (x+y)%2 == 0 {
                    UIRectFill(CGRect(x:origin.x+CGFloat(x)*wide,y:origin.y+CGFloat(y)*tall,width:wide,height:tall).intersection(sheet))
                }
            }
        case .stretch:
            for t in inspected {
                let value = CGFloat(edit.chart.distortion(t,edit.uv))
                UIColor(hue:(1-value)*0.55,saturation:0.85,brightness:0.9,alpha:0.9).setFill()
                triangle(t).fill()
            }
        case .overlap:
            UIColor.systemRed.withAlphaComponent(0.85).setFill()
            if !inspected.isEmpty {
                let hits = edit.chart.overlaps(edit.uv, visible: edit.visibleTriangles)
                for t in inspected where hits.contains(t) { triangle(t).fill() }
            }
        case .layout: break
        }
        UIColor.gray.setStroke()
        UIBezierPath(rect:sheet).stroke()
        if edit.mode == .face || edit.mode == .island {
            UIColor.systemOrange.withAlphaComponent(0.38).setFill()
            for t in edit.overlayTriangles { triangle(t).fill() }
        }
        let plain = UIBezierPath(), active = UIBezierPath(), seam = UIBezierPath()
        let cuts = edit.chart.markedEdges
        // The resting outline is drawn by its own layers; this adds what moves or is selected.
        for t in resting?.moving == true ? movingTriangles : (edit.mode == .edge ? edit.overlayTriangles : []) {
            for i in (3*t)..<(3*t+3) where edit.chart.topo.sides[i] >= 0 {
                let selected = edit.mode == .edge && edit.selected.contains(edit.key(i))
                if resting?.moving != true && !selected { continue }
                let path = selected ? active : (cuts.contains(edit.chart.topo.sides[i]) ? seam : plain)
                path.move(to:point(i))
                path.addLine(to:point(EditTopology.next(i)))
            }
        }
        if edit.doc.showUVWire {
            UIColor(edit.doc.wireColor).withAlphaComponent(CGFloat(edit.doc.wireOpacity)).setStroke()
            plain.stroke()
        }
        UIColor.systemRed.setStroke()
        seam.lineWidth = 2
        seam.stroke()
        UIColor.systemOrange.setStroke()
        active.lineWidth = 3
        active.stroke()
        if edit.mode == .vertex {
            for i in edit.overlayVertices where edit.selected.contains(edit.chart.vertex[i]) {
                UIColor.systemOrange.setFill()
                UIBezierPath(ovalIn:CGRect(origin:point(i),size:.zero).insetBy(dx:-4,dy:-4)).fill()
            }
        }
        UIColor.systemCyan.setStroke()
        let pins = edit.chart.pinned
        for i in edit.overlayVertices where pins.contains(i) {
            let ring = UIBezierPath(ovalIn:CGRect(origin:point(i),size:.zero).insetBy(dx:-6,dy:-6))
            ring.lineWidth = 2
            ring.stroke()
        }
        if let region {
            UIColor.systemOrange.setStroke()
            UIBezierPath(cgPath:region.path).stroke()
        }
        if let p = brushPoint {
            let r = edit.model.brushRadius
            let circle = UIBezierPath(ovalIn:CGRect(origin:p,size:.zero).insetBy(dx:-r,dy:-r))
            UIColor.systemOrange.setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
        }
    }
}

private struct SmartUnwrapPanel: View {
    @ObservedObject var edit: UVEditor
    let done: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Bar("Angle limit",$edit.smartAngle,1...89,integer:true,unit:"°")
            Text("Lower makes more, flatter islands. Higher makes fewer, larger ones.")
                .font(.note).foregroundStyle(Theme.dim)
            Toggle("Keep seams I marked",isOn:$edit.keepSeams)
            Text(edit.smartFaces.isEmpty ? "Unwraps everything shown. Pinned islands stay in place."
                 : "Unwraps the selected faces across the sheet. Use Pack to fit them with the rest.")
                .font(.note).foregroundStyle(Theme.dim)
            Button("Unwrap") {
                done()
                edit.smartUnwrap()
            }.buttonStyle(.main).frame(maxWidth:.infinity)
        }
    }
}

private struct UVAlignmentPanel: View {
    @State private var mirror = false
    @ObservedObject var edit: UVEditor
    var body: some View {
        VStack(spacing: 2) {
            axis("Align") { edit.align($0) }
            axis("Stretch to fit") { edit.stretchToFit($0) }
            axis("Flip") { edit.arrange(.flip($0)) }
            axis("Distribute") { edit.arrange(.distribute($0)) }
            HStack {
                Button("Stack") { edit.stackMatching(mirror:mirror) }
                Toggle("Allow mirroring",isOn:$mirror)
            }
            HStack {
                Button("Straighten") { edit.align(nil) }.disabled(edit.mode == .island)
                Button("Square") { edit.arrange(.square) }
                Spacer(minLength:0)
            }
            HStack {
                Button("Snap to pixels") { edit.snapToPixels() }
                Button("Follow active quads") { edit.arrange(.follow) }.disabled(edit.mode != .face)
                Spacer(minLength:0)
            }
        }.buttonStyle(.panel).font(.item).disabled(edit.affected.isEmpty)
    }
    private func axis(_ title:String, action:@escaping (Int)->Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button { action(0) } label: { Text("U").frame(width:40) }
            Button { action(1) } label: { Text("V").frame(width:40) }
        }
    }
}
