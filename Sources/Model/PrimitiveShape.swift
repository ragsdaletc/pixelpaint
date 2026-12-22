import Foundation
import simd

struct ShapeOptions {
    var height: Float?
    var rings: Int?
    var tube: Float = 0.28
    var caps = true
    var divisions = 1
}

enum PrimitiveShape: String, CaseIterable, Identifiable {
    case cube = "Cube", plane = "Plane", cylinder = "Cylinder", cone = "Cone", sphere = "Sphere", torus = "Torus"
    var id: String { rawValue }
    var round: Bool { self != .cube && self != .plane }

    func mesh(size: Float, segments: Int, options: ShapeOptions = ShapeOptions()) -> MeshData {
        if self == .cube {
            var cube = MeshData.sampleCube()
            for i in cube.vertices.indices { cube.vertices[i].position *= SIMD3(size, options.height ?? size, size) }
            return cube
        }
        typealias V = SIMD3<Float>
        var vertices: [Vertex] = [], indices: [UInt32] = []
        var quads: [Int] = []
        let n = round ? min(128,max(3,segments)) : (self == .plane ? options.divisions : 1)
        let rows = self == .sphere || self == .torus ? (options.rings ?? max(3,n/(self == .sphere ? 2 : 3))) : (self == .plane ? n : 1)
        let capped = options.caps && (self == .cone || self == .cylinder)
        func add(_ p: V, _ normal: V, _ u: Float, _ v: Float) {
            let scale = V(size,options.height ?? size,size)
            vertices.append(Vertex(position: p * scale / 2, normal: simd_normalize(normal / scale), uv: SIMD2(u,v)))
        }
        func radial(_ i: Int) -> V {
            let a = 2 * Float.pi * Float(i % n) / Float(n)
            return V(cos(a),0,-sin(a))
        }
        let up = V(0,1,0)
        for j in 0...rows {
            let v = Float(j)/Float(rows)
            for i in 0...n {
                let u = Float(i)/Float(n), r = radial(i)
                switch self {
                case .plane: add(V(2*u-1,0,1-2*v),up,u,1-v)
                case .sphere:
                    let a = Float.pi * (v-0.5)
                    let p = j == 0 ? -up : j == rows ? up : r * cos(a) + up * sin(a)
                    add(p,p,u,1-v)
                case .torus:
                    let a: Float = j == rows ? 0 : 2 * .pi * v
                    let normal = r * cos(a) + up * sin(a)
                    add(r * (1-options.tube) + normal * options.tube,normal,u,1-v)
                default:
                    let cone = self == .cone
                    let p = r * (cone ? 1-v : 1) + up * (2*v-1)
                    add(p, cone ? simd_normalize(r+up*0.5) : r,u,(1-v)*0.5)
                }
                if i > 0 && j > 0 {
                    let d = UInt32(vertices.count-1), c = d-1, b = d-UInt32(n+1), a = b-1
                    if self != .cone && (self != .sphere || (j > 1 && j < rows)) {
                        quads.append(indices.count/3)
                    }
                    if self != .sphere || j > 1 { indices += [a,b,d] }
                    if !(j == rows && (self == .cone || self == .sphere)) { indices += [a,d,c] }
                }
            }
        }
        if capped {
            for top in [false,true] {
                if top && self == .cone { continue }
                let normal = top ? up : -up
                let base = UInt32(vertices.count)
                let x: Float = top ? 0.75 : 0.25
                add(normal,normal,x,0.75)
                for i in 0...n {
                    let r = radial(i)
                    add(normal+r,normal,x+0.24*r.x,0.75+0.24*r.z)
                    let k = base + UInt32(i)
                    if i > 0 { indices += top ? [base,k,k+1] : [base,k+1,k] }
                }
            }
        }
        return MeshData.assemble(vertices: vertices, perMaterial: [indices], names: [rawValue], hasUVs: true, quadStarts: [0: quads])
    }
}
