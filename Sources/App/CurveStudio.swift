import SwiftUI
import simd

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
                    let box = CGRect(x:q.x-6,y:q.y-6,width:12,height:12)
                    c.fill(path.automatic(i) ? Path(ellipseIn:box) : Path(box),with:.color(selected == i ? .orange : .white))
                }
                if path.points.isEmpty {
                    c.draw(Text(axis ? "Tap right of the axis" : "Tap to add points · Drag to adjust").font(.note),at:center)
                }
            }.background(Color.black.opacity(0.6)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { g in
                var p = SIMD2<Float>(Float((g.location.x-center.x)/half),Float((center.y-g.location.y)/half))
                p.x = max(axis ? 0 : -1,min(1,p.x))
                p.y = max(-1,min(1,p.y))
                let contact = p
                if snap { p = (p*10).rounded(.toNearestOrAwayFromZero)/10 }
                if active == nil {
                    begin()
                    if let i = path.points.indices.last(where: { simd_distance(path.points[$0],contact)*Float(half)<13 }) {
                        active = i
                    } else if path.points.count < 128 {
                        if let hit = path.insertion(near:contact,tolerance:12/Float(half)) {
                            active = hit.index
                            path.shiftHandles(at:hit.index,by:1)
                            path.points.insert(hit.point,at:hit.index)
                        } else {
                            active = path.points.count
                            path.points.append(p)
                        }
                    }
                    selected = active
                } else if let i = active, hypot(g.translation.width,g.translation.height)>3 { path.points[i] = p }
            }.onEnded { _ in active = nil; end() })
            .simultaneousGesture(SpatialTapGesture(count:2).onEnded { tap in
                guard let i = path.points.indices.last(where:{ k in
                    let q = screen(path.points[k])
                    return hypot(tap.location.x-q.x,tap.location.y-q.y)<16
                }) else { return }
                path.toggleHandle(i)
            })
        }
    }
}

struct ProfileEditor: View {
    @State var path: CurvePath
    let sources: [SceneItem]
    var save: (CurvePath) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snap = false
    @State private var selected: Int?
    @State private var undo: [CurvePath] = []
    var body: some View {
        NavigationStack {
            VStack {
                CurvePad(path:$path,selected:$selected,snap:snap,axis:false) {
                    undo.append(path)
                } end: {}
                Text("Tap a line to insert a point. Custom profiles have open ends.").font(.note)
                HStack {
                    Button("Undo") { if let last = undo.popLast() { path = last; selected = nil } }.disabled(undo.isEmpty)
                    Button("Delete") {
                        if let i = selected, path.points.indices.contains(i) {
                            undo.append(path)
                            path.shiftHandles(at:i,by:-1)
                            path.points.remove(at:i)
                            selected = nil
                        }
                    }.disabled(selected == nil)
                    Button("Clear") { undo.append(path); path.points = []; path.handleOverrides = nil; selected = nil }
                    Spacer()
                    Menu("Load curve") {
                        ForEach(sources) { item in
                            if let source = item.curveSource {
                                Button(item.name) { undo.append(path); path = source; path.closed = true; selected = nil }
                            }
                        }
                    }.disabled(!sources.contains { $0.curveSource != nil })
                }.frame(minHeight:44)
                HStack {
                    Text("Double-tap a point for automatic or linear handles.").font(.note)

                    Toggle("Snap",isOn:$snap)
                }
                Divider()
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.panel)
                    Spacer()
                    Button("Done") { save(path); dismiss() }.buttonStyle(.main)
                        .disabled((try? path.samples()) == nil)
                }.controlSize(.large)
            }.padding().sheetStyle().navigationTitle("Bevel profile").navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct CurveTools: View {
    @ObservedObject var edit: ModelEdit
    let draft: CurveDraft
    @State private var profile = false
    @State private var targetCount: Float = 10
    /// Dragging a position is one undo step.
    @State private var moving = false
    private var recipe: CurveSurface { draft.recipe }
    private func field<T>(_ key: WritableKeyPath<CurveSurface,T>) -> Binding<T> {
        Binding(get:{ recipe[keyPath:key] },set:{ value in
            edit.recordCurve()
            edit.drawing?.recipe[keyPath:key] = value
        })
    }

    /// A value set by dragging: the whole drag is one undo step.
    private func dragged<T>(_ key: WritableKeyPath<CurveSurface,T>) -> Binding<T> {
        Binding(get:{ recipe[keyPath:key] },set:{ value in
            if !moving { edit.recordCurve(); moving = true }
            edit.drawing?.recipe[keyPath:key] = value
        })
    }

    private func coordinate(_ i: Int, _ axis: Int, _ name: String, _ color: Color) -> some View {
        let low: Float = recipe.lathe && axis == 0 ? 0 : -10000
        let value = Binding<Float>(get:{
            let values = edit.drawing?.position(i) ?? []
            return values.indices.contains(axis) ? values[axis] : 0
        },set:{ next in
            if !moving { edit.recordCurve(); moving = true }
            edit.drawing?.setPosition(i,axis,next)
        })
        return HStack {
            Text(name).foregroundStyle(color)
            Spacer()
            NumberField(value:value,range:low...10000,clamp:true,onEnd:{ moving = false }).frame(width:128)
        }
    }

    @ViewBuilder private var position: some View {
        if let i = edit.control, draft.points.indices.contains(i) {
            VStack(spacing:6) {
                Text("Point \(i+1) of \(draft.points.count)").font(.note).foregroundStyle(Theme.dim)
                if recipe.lathe {
                    coordinate(i,0,"Radius",.primary)
                    coordinate(i,1,"Height",.primary)
                } else {
                    coordinate(i,0,"X",Theme.color(0xff7a7a))
                    coordinate(i,1,"Y",Theme.color(0x8fdd7f))
                    coordinate(i,2,"Z",Theme.color(0x8fb0ff))
                }
            }
            Divider()
        }
    }

    var body: some View {
        VStack(spacing:0) {
            ViewThatFits(in:.vertical) {
                settings
                ScrollView { settings }
            }
            Divider()
            HStack {
                Button("Cancel") { edit.endCurve(save:false) }.buttonStyle(.panel)
                Spacer()
                Button("Done") { edit.endCurve(save:true) }.buttonStyle(.main)
                    .disabled(edit.curvePreview == nil)
            }.controlSize(.large).padding(12)
        }.font(.item).frame(width:232)
            .panelStyle()
            .onChange(of:edit.control) { _,_ in moving = false }
            .sheet(isPresented:$profile) {
                ProfileEditor(path:recipe.profile ?? CurvePath(smooth:false,closed:true),sources:edit.doc.mesh.objects) { path in
                    field(\.profile).wrappedValue = path
                }
            }
    }

    private var settings: some View {
            VStack(spacing:12) {
                position
                if draft.arraySlot != nil {
                    Text("Array path").font(.panelTitle)
                    Button("Redraw") {
                        edit.recordCurve()
                        var next = draft
                        next.recipe.path.points = []
                        next.recipe.path.handleOverrides = nil
                        next.recipe.spatial = []
                        edit.control = nil
                        edit.drawing = next
                    }
                } else if recipe.lathe {
                    Segments("Plane",selection:field(\.path.plane),[(0, "XZ"), (1, "XY"), (2, "YZ")])
                    HStack {
                        Text("Arc")
                        NumberField(value:field(\.degrees),range:1...360,clamp:true,integer:false)
                    }
                } else {
                    Toggle("Bevel", isOn: Binding(get: { !recipe.pathOnly }, set: { field(\.bevel).wrappedValue = $0 }))
                    if !recipe.pathOnly {
                    HStack {
                        Text("Radius")
                        NumberField(value:field(\.radius),range:0.001...2,clamp:true,integer:false)
                    }
                    Button(recipe.profile == nil ? "Draw profile" : "Edit profile") { profile = true }
                        .frame(minHeight:40)
                    if recipe.profile != nil {
                        Button("Round profile") { field(\.profile).wrappedValue = nil }
                    }
                    }
                }
                // Sets every point; double-tap one to change just that one.
                Toggle("Smooth",isOn:Binding(get:{ recipe.path.smooth },set:{ value in
                    edit.recordCurve()
                    edit.drawing?.recipe.path.handleOverrides = nil
                    edit.drawing?.recipe.path.smooth = value
                }))
                if recipe.path.points.indices.contains(where:recipe.path.automatic) || recipe.path.smooth { Bar("Steps",dragged(\.path.steps),1...16,onEnd:{ moving = false }) }
                if !recipe.pathOnly && draft.arraySlot == nil && recipe.profile == nil { Bar("Sides",dragged(\.sides),3...96,onEnd:{ moving = false }) }
                Toggle("Closed",isOn:field(\.path.closed))
                if !recipe.pathOnly && draft.arraySlot == nil && !recipe.path.closed && recipe.profile == nil && (!recipe.lathe || recipe.degrees == 360) {
                    Toggle("Caps",isOn:field(\.caps))
                }
                Divider()
                VStack(spacing:4) {
                    Text("Evenly spaced points").font(.note)
                    NumberField(value:$targetCount,range:(recipe.path.closed ? 3 : 2)...128,clamp:true,integer:true)
                    Button("Resample") { edit.resampleCurve(Int(targetCount)) }
                        .disabled(draft.points.count < (recipe.path.closed ? 3 : 2) || (recipe.path.closed && targetCount<3))
                        .frame(minHeight:40)
                }.onChange(of:recipe.path.closed) { _,closed in if closed { targetCount = max(3,targetCount) } }
                Button("Delete point",role:.destructive) {
                    guard let i = edit.control, var d = edit.drawing, d.recipe.path.points.indices.contains(i) else { return }
                    edit.recordCurve()
                    d.remove(i)
                    edit.control = nil
                    edit.drawing = d
                }.frame(minHeight:44).disabled(edit.control == nil)
            }.padding(12)
    }
}
