import SwiftUI
import CoreImage
import simd

struct UVWorkspace: View {
    @ObservedObject var doc: PaintDocument
    let ribbon: ToolbarView
    @StateObject var edit: UVEditor
    @State private var packing = false
    @State private var precision = false
    @State private var split: CGFloat = 0.46
    @GestureState private var drag: CGFloat = 0

    init(doc: PaintDocument, ribbon: ToolbarView) {
        self.doc = doc
        self.ribbon = ribbon
        _edit = StateObject(wrappedValue: UVEditor(doc))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ribbon.fixedSize(horizontal: true,vertical:false)
                Picker("Selection",selection:$edit.mode) {
                    ForEach(UVSelection.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth:360)
                Spacer()
                Button { edit.additive.toggle() } label: {
                    Image(systemName:edit.additive ? "plus.square.fill" : "plus.square").frame(width:44,height:44)
                }.accessibilityLabel("Toggle multiple selection")
            }
            Divider()
            HStack(spacing:0) {
            ScrollView(.vertical, showsIndicators:false) {
                VStack(spacing:4) {
                    Menu {
                        ForEach(UVTransform.allCases,id: \.self) { tool in
                            Button(tool.rawValue,systemImage:tool.icon) { edit.transformTool = tool }
                        }
                    } label: { VStack { Image(systemName:edit.transformTool.icon); Text(edit.transformTool.rawValue) }.frame(width:96,height:52) }
                    if edit.transformTool != .select {
                        Button("Precision") { precision = true }.disabled(edit.affected.isEmpty)
                            .popover(isPresented:$precision) { UVPrecision(edit:edit) }
                    }
                    Menu(edit.inspection.rawValue) {
                        Picker("Display",selection:$edit.inspection) {
                            ForEach(UVInspection.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if edit.inspection == .overlap {
                            Button("Select overlaps") {
                                edit.mode = .face
                                edit.select(Set(edit.chart.overlaps(edit.uv).map { edit.chart.topo.faceID[$0] }))
                            }
                        }
                    }
                    Button("Fit") { edit.fit += 1 }
                    Button("All") { edit.select(Set(edit.chart.corners.map(edit.key)).subtracting([-1])) }
                    Button("Clear") { edit.select([]) }
                    Text("\(edit.selected.count) selected").foregroundStyle(.secondary)
                    editingTools
                }.frame(width:104).font(.callout)
                 .buttonStyle(UVRailButton())
                 .padding(.vertical,8)
            }.frame(width:108)
            Divider()
            GeometryReader { geo in
                let width = max(1,geo.size.width-20)
                let left = min(width*0.8,max(width*0.2,width*split+drag))
                HStack(spacing:0) {
                    UVSheet(doc:doc,edit:edit).frame(width:left).clipped()
                    Image(systemName:"line.3.vertical").font(.caption).frame(width:20)
                        .frame(maxHeight:.infinity).contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace:.global)
                            .updating($drag) { v,s,_ in s = v.translation.width }
                            .onEnded { v in split = min(0.8,max(0.2,split+v.translation.width/width)) })
                    ModelViewport(edit:edit.model).frame(width:width-left).clipped()
                }
            }
            }
        }
        .allowsHitTesting(!edit.processing)
        .overlay {
            if edit.processing { ProgressView("Updating UVs…").padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) }
        }
        .preferredColorScheme(.dark)
        .onChange(of:doc.activeMaterial) { _,m in if m != edit.chart.material { edit.reload() } }
        .onChange(of:doc.viewMode) { _,_ in edit.inspection = .texture }
        .onChange(of:doc.meshRevision) { _,_ in edit.reload() }
    }

    @ViewBuilder var editingTools: some View {
        if edit.mode == .edge {
            Button("Mark seam") { edit.commit(seams:edit.chart.markedEdges.union(edit.selected)) }.disabled(edit.selected.isEmpty)
            Button("Clear seam") { edit.commit(seams:edit.chart.markedEdges.subtracting(edit.selected)) }.disabled(edit.selected.isEmpty)
            Button("Select seams") { edit.select(edit.chart.markedEdges) }
        }
        Menu("Edit UVs") {
            Button("Pin selection") { edit.commit(pins:edit.chart.pinned.union(edit.affected)) }
            Button("Unpin selection") { edit.commit(pins:edit.chart.pinned.subtracting(edit.affected)) }
            if edit.mode == .edge { Button("Stitch edge") { edit.stitch() } }
            if edit.mode == .edge || edit.mode == .face { Button("Split") { edit.splitUV() } }
            Button("Align U") { edit.align(0) }
            Button("Align V") { edit.align(1) }
            Button("Straighten") { edit.align(nil) }
        }.disabled(edit.selected.isEmpty)
        Button("Unwrap") { edit.layout(unwrap:true) }
        Button("Pack") { packing = true }.popover(isPresented:$packing) {
            VStack(spacing:16) {
                Stepper("Margin  \(edit.margin) px",value:$edit.margin,in:0...128)
                Toggle("Equalize texel density",isOn:$edit.equalDensity)
                Text("Pinned islands stay in place.").font(.caption)
                Button("Pack islands") {
                    packing = false
                    edit.layout(unwrap:false)
                }.buttonStyle(.borderedProminent)
            }.padding().frame(width:290)
        }
        Menu("Project") {
            Section(edit.mode == .face && !edit.selected.isEmpty ? "Selected faces" : "Active material") {
                ForEach(UVProjection.allCases,id: \.self) { method in
                    Button(method.rawValue) { edit.project(method) }
                }
            }
        }
        Text(doc.activeMaterialObject.name).foregroundStyle(.secondary)
    }
}

private struct UVRailButton: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.frame(maxWidth:.infinity,minHeight:44)
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.25 : 0),in:RoundedRectangle(cornerRadius:8))
            .contentShape(Rectangle())
    }
}

private struct UVSheet: UIViewRepresentable {
    @ObservedObject var doc: PaintDocument
    @ObservedObject var edit: UVEditor
    func makeUIView(context: Context) -> UVSheetView { UVSheetView(edit) }
    func updateUIView(_ view: UVSheetView, context: Context) { view.refresh() }
}

final class UVSheetView: UIView {
    let edit: UVEditor
    private var pan = CGPoint.zero
    private var zoom: CGFloat = 1
    private var fit = 0
    private var baseColor: UIImage?
    private var snapshotMode: ViewMode?
    private var snapshotID = -1
    private var snapshotRevision = -1
    private lazy var ci = CIContext(mtlDevice: GPU.shared.device, options:[.workingColorSpace:NSNull()])

    private func texturePreview() {
        let doc = edit.doc
        guard edit.inspection == .texture else { baseColor = nil; return }
        if baseColor != nil && snapshotMode == doc.viewMode && snapshotID == doc.activeMaterial && snapshotRevision == doc.geometryRevision { return }
        baseColor = nil
        snapshotMode = doc.viewMode
        snapshotID = doc.activeMaterial
        snapshotRevision = doc.geometryRevision
        guard let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        doc.prepareFrame(commands,evaluateNodes:false)
        commands.commit()
        commands.waitUntilCompleted()
        let m = doc.activeMaterialObject
        let sourceTexture = doc.viewMode == .normal ? m.normalTexture : m.existingComposite(doc.viewMode.channel)
        guard let texture = sourceTexture,
              let source = CIImage(mtlTexture:texture,options:[.colorSpace:NSNull()]) else { return }
        let flipped = source.oriented(.downMirrored)
        if let image = ci.createCGImage(flipped,from:flipped.extent) { baseColor = UIImage(cgImage:image) }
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
        backgroundColor = UIColor(white:0.09,alpha:1)
        contentMode = .redraw
        isMultipleTouchEnabled = true
        let finger = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
        let move = UIPanGestureRecognizer(target:self,action:#selector(scrollSheet(_:)))
        move.allowedTouchTypes = finger
        move.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target:self,action:#selector(scaleSheet(_:)))
        pinch.allowedTouchTypes = finger
        let pencil = UIPanGestureRecognizer(target:self,action:#selector(adjust(_:)))
        pencil.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.pencil.rawValue)]
        addGestureRecognizer(pencil)
        addGestureRecognizer(pinch)
        addGestureRecognizer(move)
        let tap = UITapGestureRecognizer(target:self,action:#selector(selectAt(_:)))
        addGestureRecognizer(tap)
        for count in [2,3] {
            let history = UITapGestureRecognizer(target:self,action:#selector(historyTap(_:)))
            history.allowedTouchTypes = finger
            history.numberOfTouchesRequired = count
            history.require(toFail:move)
            history.require(toFail:pinch)
            addGestureRecognizer(history)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh() {
        texturePreview()
        if fit != edit.fit { fit = edit.fit; zoom = 1; pan = .zero }
        setNeedsDisplay()
    }
    @objc private func historyTap(_ g: UITapGestureRecognizer) { edit.history(g.numberOfTouchesRequired == 3) }
    @objc private func adjust(_ g: UIPanGestureRecognizer) {
        guard edit.transformTool != .select, !edit.affected.isEmpty else { return }
        let delta = g.translation(in:self)
        switch edit.transformTool {
        case .move: edit.transform(by:UVPoint(Float(delta.x/size),Float(delta.y/size)))
        case .rotate: edit.transform(by:UVPoint(Float(delta.x-delta.y)*0.5,0))
        case .scale: edit.transform(by:UVPoint(repeating:expf(Float(delta.x-delta.y)/180)))
        case .select: break
        }
        if g.state == .ended { edit.commit(edit.uv) }
        if g.state == .cancelled || g.state == .failed { edit.cancelPreview() }
        setNeedsDisplay()
    }
    @objc private func scrollSheet(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in:self)
        pan.x += d.x
        pan.y += d.y
        g.setTranslation(.zero,in:self)
        setNeedsDisplay()
    }
    @objc private func scaleSheet(_ g: UIPinchGestureRecognizer) {
        let p = g.location(in:self), old = zoom
        zoom = min(64,max(0.1,zoom*g.scale))
        pan.x += (p.x-bounds.midX-pan.x)*(1-zoom/old)
        pan.y += (p.y-bounds.midY-pan.y)*(1-zoom/old)
        g.scale = 1
        setNeedsDisplay()
    }
    private func triangle(_ t: Int) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to:point(3*t))
        path.addLine(to:point(3*t+1))
        path.addLine(to:point(3*t+2))
        path.close()
        return path
    }
    @objc private func selectAt(_ g: UITapGestureRecognizer) {
        let p = g.location(in:self)
        if edit.mode == .face || edit.mode == .island {
            edit.tap(edit.chart.triangles.last(where: { triangle($0).contains(p) }).map { $0*3 })
            return
        }
        var best: Int?
        var distance: CGFloat = 20
        for i in edit.chart.corners where edit.key(i) >= 0 {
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
        UIColor(white:0.18,alpha:1).setFill()
        UIRectFill(sheet)
        switch edit.inspection {
        case .texture:
            let channel = edit.doc.viewMode.channel
            let fill = edit.doc.activeMaterialObject.fillValue(channel)
            let f: SIMD4<Float> = edit.doc.viewMode == .normal ? [0.5,0.5,1,1] :
                (channel.isColor ? fill : SIMD4(fill.x,fill.x,fill.x,1))
            UIColor(red:CGFloat(f.x),green:CGFloat(f.y),blue:CGFloat(f.z),alpha:1).setFill()
            UIRectFill(sheet)
            UIGraphicsGetCurrentContext()?.interpolationQuality = .none
            baseColor?.draw(in:sheet)
        case .checker:
            let cell = size/16
            UIColor(white:0.57,alpha:1).setFill()
            for y in 0..<16 {
                for x in 0..<16 where (x+y)%2 == 0 {
                    UIRectFill(CGRect(x:origin.x+CGFloat(x)*cell,y:origin.y+CGFloat(y)*cell,width:cell,height:cell))
                }
            }
        case .stretch:
            for t in edit.chart.triangles {
                let value = CGFloat(edit.chart.distortion(t,edit.uv))
                UIColor(hue:(1-value)*0.55,saturation:0.85,brightness:0.9,alpha:0.9).setFill()
                triangle(t).fill()
            }
        case .overlap:
            UIColor.systemRed.withAlphaComponent(0.85).setFill()
            for t in edit.chart.overlaps(edit.uv) { triangle(t).fill() }
        case .layout: break
        }
        UIColor.gray.setStroke()
        UIBezierPath(rect:sheet).stroke()
        if edit.mode == .face || edit.mode == .island {
            UIColor.systemOrange.withAlphaComponent(0.38).setFill()
            for t in edit.chart.triangles where edit.selected.contains(edit.key(t*3)) { triangle(t).fill() }
        }
        let plain = UIBezierPath(), active = UIBezierPath(), seam = UIBezierPath()
        let cuts = edit.chart.markedEdges
        for i in edit.chart.corners where edit.chart.topo.sides[i] >= 0 {
            let path = edit.mode == .edge && edit.selected.contains(edit.key(i)) ? active : (cuts.contains(edit.chart.topo.sides[i]) ? seam : plain)
            path.move(to:point(i))
            path.addLine(to:point(EditTopology.next(i)))
        }
        if edit.doc.showUVWire {
            UIColor(edit.doc.uvWireColor).withAlphaComponent(CGFloat(edit.doc.uvWireOpacity)).setStroke()
            plain.stroke()
        }
        UIColor.systemRed.setStroke()
        seam.lineWidth = 2
        seam.stroke()
        UIColor.systemOrange.setStroke()
        active.lineWidth = 3
        active.stroke()
        if edit.mode == .vertex {
            for i in edit.chart.corners where edit.chart.vertex[i] == i {
                (edit.selected.contains(i) ? UIColor.systemOrange : .white).setFill()
                UIBezierPath(ovalIn:CGRect(origin:point(i),size:.zero).insetBy(dx:-4,dy:-4)).fill()
            }
        }
        UIColor.systemCyan.setStroke()
        for i in edit.chart.pinned where edit.chart.vertex[i] == i {
            let ring = UIBezierPath(ovalIn:CGRect(origin:point(i),size:.zero).insetBy(dx:-6,dy:-6))
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}
