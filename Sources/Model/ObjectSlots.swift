import Foundation

// Slot membership is stored on the vertex group itself. Local corners let two
// faces share a vertex without inheriting each other's material across a seam.
extension PointGroup {
    func covers(_ start:Int)->Bool {
        corners.contains(start) && corners.contains(start+1) && corners.contains(start+2)
    }

    func coversFace(_ c:Int,_ partners:[Int:Int]) -> Bool {
        guard covers(c) else { return false }
        if let mate = partners[c] { return covers(mate) }
        return true
    }

    func faceCount(_ partners:[Int:Int]) -> Int {
        corners.reduce(0) { count,c in
            if c%3 != 0 || c > (partners[c] ?? c) || !coversFace(c,partners) { return count }
            return count+1
        }
    }
}

extension MeshData {
    // Neither diagonal half of a quad can be assigned on its own.
    func slotPartners(_ i:Int)->[Int:Int] {
        let range = objects[i].indices
        var result = [Int:Int]()
        for pair in quads where range.contains(3*pair.x) {
            let a = 3*pair.x-range.lowerBound, b = 3*pair.y-range.lowerBound
            result[a] = b
            result[b] = a
        }
        return result
    }

    // Adapt imported submeshes and pre-100 projects without mutating them on open.
    func objectSlots(_ i:Int)->[PointGroup] {
        guard objects.indices.contains(i) else { return [] }
        let item = objects[i]
        var list = (item.vertexGroups ?? []).filter { $0.material != nil }
        var names = Set((item.vertexGroups ?? []).map(\.name))
        let mates = slotPartners(i)
        var covered = Set<Int>()
        for group in list {
            for k in group.corners where k%3 == 0 && group.coversFace(k,mates) { covered.insert(k) }
        }
        var missing = [Int:Set<Int>]()
        for sub in submeshes where item.indices.contains(sub.indexStart) && sub.materialIndex != Submesh.unassigned {
            let start = sub.indexStart-item.indices.lowerBound
            for k in stride(from:start,to:start+sub.indexCount,by:3) where !covered.contains(k) {
                missing[sub.materialIndex,default:[]].formUnion(k..<(k+3))
            }
        }
        for m in slots(i) where missing[m] != nil || !list.contains(where:{ $0.material == m }) {
            let title = materialNames.indices.contains(m) ? materialNames[m] : "Material \(m+1)"
            var name = title, n = 2
            while !names.insert(name).inserted { name = title+" \(n)"; n += 1 }
            list.append(PointGroup(name:name,corners:missing[m] ?? [],material:m))
        }
        return list
    }

    // Rebuild only this object's runs. Never merge a run across object boundaries.
    mutating func setObjectSlots(_ i:Int,_ list:[PointGroup]) {
        let item = objects[i]
        let ordinary = (item.vertexGroups ?? []).filter { $0.material == nil }
        objects[i].vertexGroups = ordinary+list
        objects[i].materialSlots = nil
        let mates = slotPartners(i)
        var assignments = Array(repeating:Submesh.unassigned,count:item.indices.count/3)
        for slot in list {
            for c in slot.corners where c >= 0 && c%3 == 0 && c < item.indices.count && slot.coversFace(c,mates) {
                assignments[c/3] = slot.material ?? Submesh.unassigned
            }
        }
        if item.liveCurve == true {
            objects[i].curveMaterial = assignments.first ?? list.first?.material ?? Submesh.unassigned
        }
        var runs = [Submesh]()
        for (t,m) in assignments.enumerated() {
            if runs.last?.materialIndex == m { runs[runs.count-1].indexCount += 3 }
            else { runs.append(Submesh(indexStart:item.indices.lowerBound+3*t,indexCount:3,materialIndex:m)) }
        }
        submeshes.removeAll { item.indices.contains($0.indexStart) }
        let insert = submeshes.firstIndex { $0.indexStart >= item.indices.upperBound } ?? submeshes.endIndex
        submeshes.insert(contentsOf:runs,at:insert)
    }

    // A face has one owner. Incomplete corner sets remain useful vertex groups.
    mutating func updateSlot(_ i:Int,_ slot:PointGroup,replacing old:String? = nil) {
        var list = objectSlots(i)
        let key = old ?? slot.name
        if let k = list.firstIndex(where:{ $0.name == key }) { list[k] = slot }
        else { list.append(slot) }
        let mates = slotPartners(i)
        let claimed = slot.corners.filter { $0%3 == 0 && slot.coversFace($0,mates) }
        for k in list.indices where list[k].name != slot.name {
            let previous = list[k]
            for c in claimed where previous.coversFace(c,mates) {
                list[k].corners.subtract(c..<(c+3))
            }
        }
        if key != slot.name, var stack = objects[i].modifiers {
            for k in stack.indices where stack[k].groupName == key { stack[k].groupName = slot.name }
            objects[i].modifiers = stack
        }
        setObjectSlots(i,list)
    }

    mutating func deleteSlot(_ i:Int,_ name:String) {
        let list = objectSlots(i).filter { $0.name != name }
        if var stack = objects[i].modifiers {
            for k in stack.indices where stack[k].groupName == name {
                stack[k].groupName = nil
                stack[k].enabled = false
                stack[k].exportEnabled = false
            }
            objects[i].modifiers = stack
        }
        setObjectSlots(i,list)
    }
}

extension ModelEdit {
    func selectSlot(_ i:Int,_ group:PointGroup) {
        guard mode != .object,canEdit(i),!busy else { return }
        let base = doc.mesh.objects[i].indices.lowerBound
        let mates = doc.mesh.slotPartners(i)
        var hits = Set<Int>()
        visibleTriangles { t,owner,_ in
            guard owner == i else { return }
            if self.mode == .face {
                if group.coversFace(3*t-base,mates) { hits.insert(self.topology.faceID[t]) }
                return
            }
            for c in 3*t..<(3*t+3) where group.corners.contains(c-base) {
                if self.mode == .vertex { hits.insert(self.topology.points[c]) }
                else if self.topology.sides[c] >= 0 && group.corners.contains(3*t+(c+1)%3-base) {
                    hits.insert(self.topology.sides[c])
                }
            }
        }
        if let uv = uvEditor {
            if mode == .vertex {
                hits = Set(group.corners.filter { doc.mesh.objects[i].indices.contains(base+$0) }.map { uv.chart.vertex[base+$0] })
            } else if uv.mode == .island { hits = Set(hits.map { uv.chart.island[$0] }) }
            uv.choose(hits)
            return
        }
        releaseIdle()
        changingSelection { selection = hits }
        retargetIfModeling()
    }

    func materialCorners(_ i:Int)->Set<Int> {
        let item = doc.mesh.objects[i]
        if mode == .object { return Set(0..<item.indices.count) }
        var selected = selection
        if mode == .edge {
            selected = []
            for e in selection where topology.edges.indices.contains(e) {
                selected.insert(topology.edges[e].x)
                selected.insert(topology.edges[e].y)
            }
        }
        var result = Set<Int>()
        visibleTriangles { t,owner,_ in
            guard owner == i, self.topology.faceID.indices.contains(t) else { return }
            for c in 3*t..<(3*t+3) {
                let id = self.mode == .face ? self.topology.faceID[t] : self.topology.points[c]
                if selected.contains(id) { result.insert(c-item.indices.lowerBound) }
            }
        }
        return result
    }
}
