import SwiftUI
import simd

struct CurveStudio: View {
    let sources: [SceneItem]
    var create: (MeshData) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CurveSurface(path:CurvePath())
    @State private var snap = false
    @State private var selected: Int?
    @State private var preview: MeshData?
    @State private var message = ""
    @State private var yaw: Double = 25
    @State private var history: [CurveSurface] = []
    @State private var profileSheet = false
    @State private var start: CurveSurface?
    private var drawing: Binding<CurvePath> { $draft.path }

    var body: some View {
        NavigationStack {
            VStack {
                HStack {
                    Picker("Shape",selection:$draft.lathe) {
                        Text("Sweep").tag(false)
                        Text("Lathe").tag(true)
                    }.pickerStyle(.segmented).frame(width:180)
                    Picker("Plane",selection:$draft.path.plane) {
                        Text("XY").tag(0)
                        Text("XZ").tag(1)
                        Text("YZ").tag(2)
                    }.pickerStyle(.segmented).frame(width:150)
                    Spacer()
                    library
                }
                HStack {
                    CurvePad(path:drawing,selected:$selected,snap:snap,axis:draft.lathe) {
                        start = draft
                    } end: {
                        if let start { history.append(start) }
                        start = nil
                    }
                    VStack {
                        CurvePreview(mesh:preview,yaw:yaw)
                        Slider(value:$yaw,in:-180...180)
                        Text(message.isEmpty ? "Rotate preview" : message).font(.caption).frame(minHeight:42)
                    }.frame(maxWidth:210)
                }.frame(maxHeight:420)
                HStack {
                    Button("Undo point") { if let last = history.popLast() { draft = last; selected = nil } }.disabled(history.isEmpty)
                    Button("Delete") {
                        if let i = selected, drawing.wrappedValue.points.indices.contains(i) {
                            history.append(draft)
                            drawing.wrappedValue.points.remove(at:i)
                            selected = nil
                        }
                    }.disabled(selected == nil)
                    Button("Clear") {
                        history.append(draft)
                        drawing.wrappedValue.points = []
                        selected = nil
                    }
                    Spacer()
                    Toggle("Snap",isOn:$snap).fixedSize()
                }.frame(minHeight:44)
                if !draft.lathe {
                    HStack {
                        Text("Bevel profile")
                        Spacer()
                        Button("Round") { history.append(draft); draft.profile = nil }
                            .disabled(draft.profile == nil)
                        Button(draft.profile == nil ? "Draw profile" : "Edit profile") { profileSheet = true }
                            .sheet(isPresented:$profileSheet) {
                                ArrayPathEditor(path:draft.profile ?? CurvePath(smooth:false,closed:true),
                                                sources:sources,isProfile:true) { path in
                                    history.append(draft)
                                    draft.profile = path
                                }
                            }
                    }
                }
                settings
            }.padding().navigationTitle("Draw curve").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Create mesh") {
                        if let preview { create(preview); dismiss() }
                    }.disabled(preview == nil)
                }
            }
            .onChange(of:draft,initial:true) { _,_ in
                do { preview = try draft.mesh(); message = "" }
                catch ModelingError.invalid(let reason) { preview = nil; message = reason }
                catch { preview = nil; message = "Check the curve." }
            }
        }.preferredColorScheme(.dark)
    }

    private var library: some View {
        Menu("Load") {
            Button("Arch") {
                history.append(draft)
                draft.path.points = [[-0.8,-0.5],[-0.6,0.4],[0,0.7],[0.6,0.4],[0.8,-0.5]]
                draft.lathe = false
                selected = nil
            }
            Button("Vase") {
                history.append(draft)
                draft.path.points = [[0.38,-0.8],[0.65,-0.3],[0.26,0.5],[0.34,0.8]]
                draft.lathe = true
                draft.caps = false
                draft.path.closed = false
                selected = nil
            }
            ForEach(sources) { object in
                if let recipe = object.curveRecipe {
                    Button(object.name) { history.append(draft); draft = recipe; selected = nil }
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        HStack {
            Toggle("Smooth",isOn:drawing.smooth)
            Toggle("Closed",isOn:drawing.closed)
            Toggle("Caps",isOn:$draft.caps).disabled(draft.path.closed || (draft.lathe ? draft.degrees != 360 : draft.profile != nil))
        }
        HStack {
            Stepper("Sides  \(draft.sides)",value:$draft.sides,in:3...96).disabled(!draft.lathe && draft.profile != nil)
            Stepper("Steps  \(drawing.wrappedValue.steps)",value:drawing.steps,in:1...16).disabled(!drawing.wrappedValue.smooth)
        }
        HStack {
            if draft.lathe {
                Text("Arc  \(Int(draft.degrees))°")
                Slider(value:$draft.degrees,in:1...360,step:1)
            } else {
                Text("Radius  \(draft.radius,specifier:"%.2f")")
                Slider(value:$draft.radius,in:0.01...0.5,step:0.01)
            }
        }
    }
}

private struct CurvePad: View {
    @Binding var path: CurvePath
    @Binding var selected: Int?
    let snap: Bool
    let axis: Bool
    let begin: () -> Void
    let end: () -> Void
    @State private var active: Int?
    var body: some View {
        GeometryReader { geo in
            let half = max(1,min(geo.size.width,geo.size.height)/2)
            let center = CGPoint(x:geo.size.width/2,y:geo.size.height/2)
            let screen: (SIMD2<Float>) -> CGPoint = { p in
                CGPoint(x:center.x+CGFloat(p.x)*half,y:center.y-CGFloat(p.y)*half)
            }
            Canvas { c,size in
                for i in -10...10 {
                    let v = Float(i)/10
                    var grid = Path()
                    grid.move(to:screen([v,-1]))
                    grid.addLine(to:screen([v,1]))
                    grid.move(to:screen([-1,v]))
                    grid.addLine(to:screen([1,v]))
                    c.stroke(grid,with:.color(.white.opacity(i == 0 ? 0.5 : 0.12)))
                }
                if let samples = try? path.samples() {
                    var stroke = Path()
                    stroke.addLines(samples.map(screen))
                    c.stroke(stroke,with:.color(.cyan),lineWidth:3)
                }
                for (i,p) in path.points.enumerated() {
                    let q = screen(p)
                    c.fill(Path(ellipseIn:CGRect(x:q.x-6,y:q.y-6,width:12,height:12)),with:.color(selected == i ? .orange : .white))
                }
                if path.points.isEmpty {
                    c.draw(Text(axis ? "Tap right of the axis" : "Tap to add points · Drag to adjust").font(.caption),at:center)
                }
            }.background(Color.black.opacity(0.6)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { g in
                var p = SIMD2<Float>(Float((g.location.x-center.x)/half),Float((center.y-g.location.y)/half))
                p.x = max(axis ? 0 : -1,min(1,p.x))
                p.y = max(-1,min(1,p.y))
                if snap { p = (p*10).rounded(.toNearestOrAwayFromZero)/10 }
                if active == nil {
                    begin()
                    if let i = path.points.indices.last(where: { simd_distance(path.points[$0],p)*Float(half)<16 }) {
                        active = i
                    } else if path.points.count < 128 {
                        active = path.points.count
                        path.points.append(p)
                    }
                    selected = active
                } else if let i = active { path.points[i] = p }
            }.onEnded { _ in active = nil; end() })
        }
    }
}

private struct CurvePreview: View {
    let mesh: MeshData?
    let yaw: Double
    var body: some View {
        Canvas { c,size in
            guard let mesh else { return }
            let rot = simd_quatf(angle:0.35,axis:[1,0,0]) * simd_quatf(angle:Float(yaw)*Float.pi/180,axis:[0,1,0])
            let scale = min(size.width,size.height)*0.36
            func point(_ i: Int) -> CGPoint {
                let v = rot.act(mesh.vertices[Int(mesh.indices[i])].position)
                return CGPoint(x:size.width/2+CGFloat(v.x)*scale,y:size.height/2-CGFloat(v.y)*scale)
            }
            var lines = Path()
            let skip = max(1,mesh.indices.count/12000)
            for i in stride(from:0,to:mesh.indices.count,by:3*skip) {
                lines.move(to:point(i))
                lines.addLine(to:point(i+1))
                lines.addLine(to:point(i+2))
            }
            c.stroke(lines,with:.color(.cyan.opacity(0.65)),lineWidth:0.6)
        }
    }
}

struct ArrayPathEditor: View {
    @State var path: CurvePath
    let sources: [SceneItem]
    var isProfile = false
    var save: (CurvePath) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snap = false
    @State private var selected: Int?
    @State private var undo: [CurvePath] = []
    var body: some View {
        NavigationStack {
            VStack {
                if !isProfile {
                Picker("Plane",selection:$path.plane) {
                    Text("XY").tag(0)
                    Text("XZ").tag(1)
                    Text("YZ").tag(2)
                }.pickerStyle(.segmented)
                }
                CurvePad(path:$path,selected:$selected,snap:snap,axis:false) {
                    undo.append(path)
                } end: {}
                Text(isProfile ? "Draw a closed section around the center. Custom profiles have open ends." : "The first point anchors the array at the object origin.").font(.caption)
                HStack {
                    Button("Undo") { if let last = undo.popLast() { path = last; selected = nil } }.disabled(undo.isEmpty)
                    Button("Delete") {
                        if let i = selected, path.points.indices.contains(i) {
                            undo.append(path)
                            path.points.remove(at:i)
                            selected = nil
                        }
                    }.disabled(selected == nil)
                    Button("Clear") { undo.append(path); path.points = []; selected = nil }
                    Spacer()
                    Menu("Load curve") {
                        ForEach(sources) { item in
                            if let source = item.curveSource {
                                Button(item.name) { undo.append(path); path = source; if isProfile { path.closed = true }; selected = nil }
                            }
                        }
                    }.disabled(!sources.contains { $0.curveSource != nil })
                }.frame(minHeight:44)
                HStack {
                    Toggle("Smooth",isOn:$path.smooth)
                    if !isProfile { Toggle("Closed",isOn:$path.closed) }
                    Toggle("Snap",isOn:$snap)
                }
            }.padding().navigationTitle(isProfile ? "Bevel profile" : "Array path").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Done") { save(path); dismiss() }.disabled((try? path.samples()) == nil)
                }
            }
        }.preferredColorScheme(.dark)
    }
}
