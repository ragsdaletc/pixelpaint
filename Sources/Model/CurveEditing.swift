import Foundation
import simd

struct CurveDraft {
    typealias V = SIMD3<Float>
    var recipe: CurveSurface
    let index: Int?
    let transform: ObjectTransform
    var arraySlot: Int?
    var preset: CurvePreset?
    var points: [V] {
        let local = recipe.spatial ?? recipe.path.points.map { recipe.path.world($0) }
        return local.map { world($0) }
    }
    func world(_ p: V) -> V { transform.linear*p + transform.offset }
    func local(_ p: V) -> V { transform.linear.inverse*(p-transform.offset) }
    func projected(_ v: V) -> SIMD2<Float> {
        let p = local(v)
        switch recipe.path.plane {
        case 1: return [p.x,-p.z]
        case 2: return [p.y,p.z]
        default: return [p.x,p.y]
        }
    }

    mutating func place(_ world: V, at i: Int? = nil) {
        var p = projected(world)
        let localPoint = local(world)
        if recipe.lathe { p.x = abs(p.x) }
        if let i, recipe.path.points.indices.contains(i) {
            recipe.path.points[i] = p
            recipe.spatial?[i] = localPoint
        } else if recipe.path.points.count < 128 {
            recipe.path.points.append(p)
            recipe.spatial?.append(localPoint)
        }
    }

    /// The drawn line in the scene, with the control point each stretch starts from.
    func line() -> (points: [V], segments: [Int])? {
        if let spatial = recipe.spatial {
            guard let line = try? recipe.centerline(spatial) else { return nil }
            return (line.points.map(world),line.segments)
        }
        guard let line = try? recipe.path.sampled() else { return nil }
        return (line.points.map { world(recipe.path.world($0)) },line.segments)
    }

    /// Where a tap on the line adds a point. `project` gives screen x, y and view depth.
    func insertion(near tap: SIMD2<Float>, tolerance: Float, project: (V) -> V?) -> (index: Int, point: V)? {
        guard recipe.path.points.count < 128, let line = self.line() else { return nil }
        var best = tolerance
        var match: (index: Int, point: V)?
        for (i,segment) in line.segments.enumerated() {
            let a = line.points[i], b = line.points[i+1]
            guard let p = project(a), let q = project(b) else { continue }
            let start = SIMD2(p.x,p.y), v = SIMD2(q.x,q.y)-start
            let t = min(1,max(0,simd_dot(tap-start,v)/max(1e-9,simd_length_squared(v))))
            let gap = simd_distance(start+v*t,tap)
            guard gap < best else { continue }
            best = gap
            // Halfway on screen isn't halfway along a line that recedes.
            let along = t*p.z/max(1e-9,t*p.z+(1-t)*q.z)
            match = (segment+1,a+(b-a)*along)
        }
        return match
    }

    mutating func insert(_ world: V, at i: Int) {
        guard recipe.path.points.count < 128, (0...recipe.path.points.count).contains(i) else { return }
        recipe.path.shiftHandles(at:i,by:1)
        recipe.path.points.insert(.zero,at:i)
        recipe.spatial?.insert(.zero,at:i)
        place(world,at:i)
    }

    mutating func remove(_ i: Int) {
        guard recipe.path.points.indices.contains(i) else { return }
        recipe.path.shiftHandles(at:i,by:-1)
        recipe.path.points.remove(at:i)
        recipe.spatial?.remove(at:i)
    }

    /// The numbers shown for a point: X, Y and Z in the scene, or a lathe's radius and height.
    func position(_ i: Int) -> [Float] {
        guard points.indices.contains(i) else { return [] }
        if recipe.lathe {
            let size = latheScale, p = recipe.path.points[i]
            return [p.x*size.x,p.y*size.y]
        }
        return TransformGizmo.axes.map { simd_dot(points[i],$0) }
    }

    mutating func setPosition(_ i: Int, _ axis: Int, _ value: Float) {
        let now = position(i)
        guard now.indices.contains(axis), value.isFinite else { return }
        if recipe.lathe {
            let size = latheScale
            guard size[axis] > 1e-9 else { return }
            recipe.path.points[i][axis] = (axis == 0 ? max(0,value) : value)/size[axis]
        } else {
            place(points[i]+TransformGizmo.axes[axis]*(value-now[axis]),at:i)
        }
    }

    private var latheScale: SIMD2<Float> {
        [simd_length(transform.linear*recipe.path.world([1,0])),simd_length(transform.linear*recipe.path.world([0,1]))]
    }

    func scene(_ base: MeshData, material: Int) throws -> MeshData {
        var part = try recipe.mesh()
        let normalMatrix = transform.linear.inverse.transpose
        for i in part.vertices.indices {
            let v = part.vertices[i]
            part.vertices[i].position = world(v.position)
            part.vertices[i].normal = simd_normalize(normalMatrix*v.normal)
        }
        part.computeTangents()
        var result = base
        var item = part.objects[0]
        item.origin = .zero
        if let preset { item.name = preset.rawValue }
        if let index {
            let old = base.objects[index]
            item.id = old.id
            item.name = old.name
            item.materialSlots = old.materialSlots
            item.vertexGroups = old.vertexGroups?.map { group in
                var copy = group
                if group.material != nil && group.corners.count == old.indices.count && !old.indices.isEmpty {
                    copy.corners = Set(0..<item.indices.count)
                } else { copy.corners = group.corners.filter { $0 < item.indices.count } }
                return copy
            }
            item.excludeFromExport = old.excludeFromExport
            item.selectionLocked = old.selectionLocked
            item.axisLocks = old.axisLocks
            item.transform = old.transform
            item.parent = old.parent
            item.orientation = old.orientation
            item.origin = old.origin
            item.modifiers = old.modifiers
            item.curveMaterial = base.submeshes.first(where: { old.indices.contains($0.indexStart) })?.materialIndex ?? old.curveMaterial
        }
        item.liveCurve = true
        if let index {
            result.objects = []
            result.vertices = []
            result.indices = []
            result.submeshes = []
            result.quads = []
            for (i,original) in base.objects.enumerated() {
                if i == index { result.appendItem(item,from:part,material:material) }
                else { result.appendItem(original,from:base) }
            }
        } else {
            result.appendItem(item,from:part,material:material)
        }
        return result
    }
}

extension ModelEdit {
    var selectedCurve: Int? {
        guard mode == .object, selection.count == 1, let i = selection.first,
              doc.mesh.objects.indices.contains(i), doc.mesh.objects[i].liveCurve == true else { return nil }
        return i
    }

    func beginCurve(lathe: Bool = false, index: Int? = nil, preset: CurvePreset? = nil) {
        guard !busy else { return }
        releaseIdle()
        let item = index.map { doc.mesh.objects[$0] }
        beforeCurve = SelectionState(self)
        let recipe = item?.curveRecipe ?? (lathe ? CurveSurface(path:CurvePath(),lathe:true) : CurveDefaults.load().recipe(preset))
        armed = false
        knife = false
        regionTool = .tap
        mode = .object
        isolated = nil
        selection = []
        control = nil
        curveUndo = []
        curveRedo = []
        drawing = CurveDraft(recipe:recipe,index:index,transform:item?.transform ?? ObjectTransform(matrix_identity_float3x3,.zero),preset:preset)
    }

    func beginArrayPath(_ index: Int, _ modifier: MeshModifier) {
        let obj = doc.mesh.objects[index]
        guard let path = modifier.arrayPath, let k = obj.modifiers?.firstIndex(where:{ $0.id == modifier.id }),
              !busy, let first = obj.vertices.first else { return }
        var lo = doc.mesh.vertices[first].position, hi = lo
        for v in doc.mesh.vertices[obj.vertices] {
            lo = simd_min(lo,v.position)
            hi = simd_max(hi,v.position)
        }
        let center = obj.origin ?? (lo+hi)/2
        let controls = modifier.arrayControls ?? path.points.map { path.world($0) }
        guard let start = controls.first else { return }
        let linear = simd_float3x3(obj.rotation)*max(modifier.distance,0.001)
        let transform = ObjectTransform(linear,center-linear*start)
        let recipe = CurveSurface(path:path,spatial:controls)
        releaseIdle()
        selection = []
        armed = false
        control = nil
        curveUndo = []
        curveRedo = []
        drawing = CurveDraft(recipe:recipe,index:index,transform:transform,arraySlot:k)
    }

    private func slot(_ draft: CurveDraft) -> Int {
        if let index = draft.index, let sub = doc.mesh.submeshes.first(where:{ doc.mesh.objects[index].indices.contains($0.indexStart) }) {
            return sub.materialIndex
        }
        if let i = draft.index, let slot = doc.mesh.objects[i].curveMaterial { return slot }
        return Submesh.unassigned
    }

    func refreshCurve() {
        curveBase = nil
        curvePreview = nil
        curveIssue = nil
        guard let d = drawing else { return }
        do {
            if let k = d.arraySlot, let i = d.index {
                var scene = doc.mesh
                _ = try d.recipe.path.spatialLocations(2,controls:d.recipe.spatial)
                scene.objects[i].modifiers?[k].arrayPath = d.recipe.path
                scene.objects[i].modifiers?[k].arrayControls = d.recipe.spatial
                curvePreview = try GeneratedMesh(scene.evaluated())
                return
            }
            let scene = try d.scene(doc.mesh,material:slot(d))
            // A linked array follows point edits immediately, but Done must save
            // the source geometry rather than baking the evaluated modifier stack.
            curvePreview = try GeneratedMesh(scene.evaluated())
            curveBase = scene
        } catch ModelingError.invalid(let reason) { curveIssue = reason }
        catch { curveIssue = "Cannot preview this shape." }
    }

    func recordCurve() {
        if let d = drawing {
            curveUndo.append((d.recipe, control))
            curveRedo.removeAll()
        }
    }

    func curveHistory(_ redo: Bool) {
        guard let recipe = drawing?.recipe else { return }
        let current: CurveStep = (recipe, control)
        let step: CurveStep
        if redo {
            guard let next = curveRedo.popLast() else { return }
            curveUndo.append(current)
            step = next
        } else {
            guard let previous = curveUndo.popLast() else { return }
            curveRedo.append(current)
            step = previous
        }
        if recipe != step.recipe { drawing?.recipe = step.recipe }
        control = step.control
    }

    func endCurve(save: Bool) {
        guard let d = drawing else { return }
        if save {
            guard curvePreview != nil else { return }
            heldSelection = beforeCurve
            defer { heldSelection = nil }
            if let k = d.arraySlot, let i = d.index {
                changeModifiers(i) { list in
                    list[k].arrayPath = d.recipe.path
                    list[k].arrayControls = d.recipe.spatial
                }
            } else if var mesh = curveBase {
                let owner = d.index ?? mesh.objects.count - 1
                sceneChange { state in
                    if !d.recipe.pathOnly {
                        let material: Int
                        if let saved = mesh.objects[owner].curveMaterial, state.materials.indices.contains(saved) {
                            material = saved
                        } else {
                            material = Submesh.unassigned
                        }
                        if material != Submesh.unassigned { state.active = material }
                        mesh.materialNames = state.mesh.materialNames
                        let range = mesh.objects[owner].indices
                        for j in mesh.submeshes.indices where range.contains(mesh.submeshes[j].indexStart) {
                            mesh.submeshes[j].materialIndex = material
                        }
                    }
                    state.mesh = mesh
                }
                selection = [owner]
            }
        } else if let i = d.index { selection = [i] }
        drawing = nil
        control = nil
        curveUndo = []
        curveRedo = []
    }

    func convertCurve(_ chosen: Int? = nil) {
        guard let index = chosen ?? selectedCurve, doc.mesh.objects[index].liveCurve == true else { return }
        releaseIdle()
        let object = doc.mesh.objects[index]
        var converted: MeshData?
        if object.isPath, var recipe = object.curveRecipe {
            // This mesh editor supports faces, not loose edges. Sweep only on explicit conversion.
            recipe.bevel = true
            let draft = CurveDraft(recipe: recipe, index: index,
                                   transform: object.transform ?? ObjectTransform(matrix_identity_float3x3,.zero))
            guard let mesh = try? draft.scene(doc.mesh, material:slot(draft)) else {
                doc.flash("Check the bevel settings before converting.")
                return
            }
            converted = mesh
        }
        func convert(_ state: inout SceneState) {
            if let converted { state.mesh = converted }
            state.mesh.objects[index].liveCurve = nil
            state.mesh.objects[index].curveRecipe = nil
            state.mesh.objects[index].curveMaterial = nil
        }
        if let uvEditor { uvEditor.changeObjects(convert); return }
        sceneChange(convert)
        selection = [index]
    }
}

extension CurveDraft {
    // Measure the rendered centerline in world space so a nonuniform object
    // scale cannot change the spacing. Closed paths omit the repeated endpoint.
    func resampled(_ count: Int) throws -> CurveSurface {
        guard count >= (recipe.path.closed ? 3 : 2), count <= 128 else {
            throw ModelingError.invalid("Use up to 128 points and at least three for a closed curve.")
        }
        let line: [V]
        if let points = recipe.spatial {
            line = try recipe.rings(points).map { world($0.center) }
        } else {
            line = try recipe.path.samples().map { world(recipe.path.world($0)) }
        }
        var lengths: [Float] = [0]
        for i in 1..<line.count { lengths.append(lengths.last! + simd_distance(line[i-1],line[i])) }
        guard let total = lengths.last, total.isFinite, total>0 else {
            throw ModelingError.invalid("Separate the curve points.")
        }
        var result = self
        result.recipe.path.points = []
        result.recipe.path.handleOverrides = nil
        if recipe.spatial != nil { result.recipe.spatial = [] }
        var j = 1
        for k in 0..<count {
            let distance = total*Float(k)/Float(recipe.path.closed ? count : count-1)
            while j<line.count-1 && lengths[j]<distance { j += 1 }
            let t = (distance-lengths[j-1])/max(1e-12,lengths[j]-lengths[j-1])
            let point = !recipe.path.closed && k == count-1 ? line[j] : line[j-1]+(line[j]-line[j-1])*t
            result.place(point)
        }
        return result.recipe
    }
}

extension ModelEdit {
    func resampleCurve(_ count: Int) {
        guard let draft = drawing else { return }
        do {
            let next = try draft.resampled(count)
            if draft.arraySlot == nil { _ = try next.mesh() }
            else { _ = try next.path.spatialLocations(2,controls:next.spatial) }
            recordCurve()
            control = nil
            drawing?.recipe = next
        } catch ModelingError.invalid(let reason) { doc.errorMessage = reason }
        catch { doc.errorMessage = "Cannot resample this curve." }
    }
}
