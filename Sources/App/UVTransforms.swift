import SwiftUI
import simd

enum UVTransform: String, CaseIterable {
    case select = "Select", box = "Box", lasso = "Lasso", brush = "Brush", move = "Move", rotate = "Rotate", scale = "Scale"
    /// Picking by tapping is called the same as in Model.
    var title: String { self == .select ? "Tap" : rawValue }
    var icon: String {
        switch self {
        case .select: return "tap"
        case .box: return "box"
        case .lasso: return "lasso"
        case .brush: return "brushselect"
        case .move: return "move"
        case .rotate: return "rotate"
        case .scale: return "scale"
        }
    }
}

extension UVEditor {
    /// The texture size of the material being laid out: one step of the pixel grid is 1 / this.
    var pixelGrid: UVPoint {
        let m = doc.materials.indices.contains(chart.material) ? doc.materials[chart.material] : doc.activeMaterialObject
        return UVPoint(Float(max(1,m.width)),Float(max(1,m.height)))
    }

    private func nearestPixel(_ p: UVPoint) -> UVPoint {
        let grid = pixelGrid
        return UVPoint((p.x*grid.x).rounded()/grid.x,(p.y*grid.y).rounded()/grid.y)
    }

    /// Selected points go to the nearest pixel corner. In Island mode each whole island shifts
    /// so its lower corner lands on one, and keeps its shape.
    private func onPixels(_ values: [UVPoint], moving corners: Set<Int>) -> [UVPoint] {
        var result = values
        guard mode == .island else {
            for i in corners { result[i] = nearestPixel(values[i]) }
            return result
        }
        for island in Dictionary(grouping:corners,by:{ chart.island[$0/3] }).values {
            let low = island.reduce(UVPoint(repeating:.infinity)) { simd_min($0,values[$1]) }
            let shift = nearestPixel(low)-low
            for i in island { result[i] += shift }
        }
        return result
    }

    /// Puts only the outer edges of the scaled selection on pixels. Points inside keep their proportions.
    private func edgesOnPixels(_ values: [UVPoint], from source: [UVPoint]) -> [UVPoint] {
        var result = values
        for axis in 0...1 {
            let before = affected.map { source[$0][axis] }, after = affected.map { values[$0][axis] }
            guard let low = before.min(), let high = before.max(), let a = after.min(), let b = after.max() else { continue }
            let grid = pixelGrid[axis]
            let start = (a*grid).rounded()
            // Something with a size never closes up completely.
            let end = high > low ? max((b*grid).rounded(),start+1) : start
            for i in affected {
                let t = high > low ? (source[i][axis]-low)/(high-low) : 0
                result[i][axis] = (start+(end-start)*t)/grid
            }
        }
        return result
    }

    /// Moves what's selected onto the pixel grid. Pinned points and islands stay.
    func snapToPixels() {
        var movable = affected
        if mode == .island {
            for island in Dictionary(grouping:affected,by:{ chart.island[$0/3] }).values
            where !chart.pinned.isDisjoint(with:island) { movable.subtract(island) }
        } else { movable.subtract(chart.pinned) }
        let values = onPixels(uv,moving:movable)
        if values != uv { commit(values) }
    }

    /// `snapping` keeps a drag on the pixel grid. Rotating has its own degree steps.
    func transform(by amount: UVPoint, snapping: Bool = false) {
        let source = chart.coordinates
        guard !affected.isEmpty else { return }
        let roots = Set(affected.map { chart.vertex[$0] })
        let center = roots.reduce(UVPoint.zero) { $0+source[$1] }/Float(roots.count)
        var result = source
        let a = amount.x * Float.pi/180
        for i in affected {
            let v = source[i]-center
            switch transformTool {
            case .select,.box,.lasso,.brush: return
            case .move: result[i] += amount
            case .scale: result[i] = center + v*amount
            case .rotate:
                result[i] = center + UVPoint(v.x*cos(a)-v.y*sin(a),v.x*sin(a)+v.y*cos(a))
            }
        }
        if snapping {
            if transformTool == .move { result = onPixels(result,moving:affected) }
            if transformTool == .scale { result = edgesOnPixels(result,from:source) }
        }
        preview(result)
    }
}

struct UVPrecision:View {
    @ObservedObject var edit:UVEditor
    let close:()->Void
    @State private var pixels = false
    @State private var linked = true
    @State private var delta = UVPoint.zero
    private var scale:Bool { edit.transformTool == .scale }
    private var move:Bool { edit.transformTool == .move }
    private var resolution:UVPoint { edit.pixelGrid }
    private func field(_ axis:Int)->some View {
        let unit:Float = move && pixels ? resolution[axis] : 1
        let binding = Binding<Float>(get:{ delta[axis]*unit+(scale ? 1 : 0) },set:{ value in
            delta[axis] = (value-(scale ? 1 : 0))/unit
            if scale && linked { delta = UVPoint(repeating:delta[axis]) }
            edit.transform(by:scale ? delta+UVPoint(repeating:1) : delta)
        })
        return HStack {
            Text(edit.transformTool == .rotate ? "Degrees" : (axis == 0 ? "U" : "V"))
            Spacer()
            NumberField(value:binding,range:scale ? 0.0001...10000 : -10000...10000,clamp:true,onEnd:{
                if edit.liveCorners != nil && edit.uv != edit.chart.coordinates { edit.commit(edit.uv) }
                else { edit.cancelPreview() }
                delta = .zero
            })
        }.disabled(edit.affected.isEmpty)
    }
    var body:some View {
        OptionCard(title:edit.transformTool.rawValue,width:260,close:close) {
            if move {
                Segments("Units",selection:$pixels,[(false,"UV"),(true,"Pixels")])
            }
            if scale { Toggle("Proportional",isOn:$linked) }
            field(0)
            if move || (scale && !linked) { field(1) }
            if edit.transformTool == .rotate {
                Segments("Snap",selection:$edit.angleStep,[(Float(0),"Free"),(Float(5),"5°"),(Float(15),"15°"),(Float(45),"45°"),(Float(90),"90°")])
            }
        }
    }
}
