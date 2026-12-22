import Foundation
import Metal
import simd

extension NodeKind {
    var requiresAnalysis:Bool { self == .curvature || self == .ambientOcclusion }
}

// World-space data shared across materials, independent of UV layout. Each
// object owns an edge tree. All visible objects share the visibility field.
enum SurfaceAnalysis {
    typealias P = SIMD3<Float>
    typealias V = SIMD4<Float>
    private struct Side:Hashable {
        let a,b:P
    }
    private struct Edge {
        let a,b:P
        let bend:Float
    }

    // Match opposite directed sides by position so splits in UVs or shading
    // don't split the topology. Open boundaries have no adjoining face.
    private static func bends(_ mesh:MeshData,_ item:SceneItem) -> [Edge] {
        var open = [Side:P]()
        var result = [Edge]()
        for t in stride(from:item.indices.lowerBound,to:item.indices.upperBound-2,by:3) {
            let a = mesh.vertices[Int(mesh.indices[t])].position
            let b = mesh.vertices[Int(mesh.indices[t+1])].position
            let c = mesh.vertices[Int(mesh.indices[t+2])].position
            let cross = simd_cross(b-a,c-a)
            let length = simd_length(cross)
            guard length.isFinite, length > 1e-16 else { continue }
            let n = cross/length
            for (p,q) in [(a,b),(b,c),(c,a)] {
                guard let other = open.removeValue(forKey:Side(a:q,b:p)) else {
                    open[Side(a:p,b:q)] = n
                    continue
                }
                let sine = simd_dot(simd_normalize(q-p),simd_cross(n,other))
                let cosine = simd_dot(n,other)
                guard abs(sine) > 0.00001 else { continue }
                let angle = atan2(sine,cosine) * (2 / Float.pi)
                result.append(Edge(a:p,b:q,bend:angle))
            }
        }
        return result
    }

    // Depth-first binary tree. An internal node stores a bounding box and
    // the first word after its subtree, allowing stackless GPU traversal.
    private static func tree(_ edges:inout [Edge],_ range:Range<Int>,_ data:inout [V]) {
        if range.isEmpty { return }
        if range.count == 1 {
            let e = edges[range.lowerBound]
            data.append(V(e.a,e.bend))
            data.append(V(e.b,0))
            return
        }
        var lo = P(repeating:.infinity), hi = -lo
        for i in range {
            let e = edges[i]
            lo = simd_min(lo,simd_min(e.a,e.b))
            hi = simd_max(hi,simd_max(e.a,e.b))
        }
        let extent = hi-lo
        let axis = extent.x >= max(extent.y,extent.z) ? 0 : (extent.y >= extent.z ? 1 : 2)
        let center = (lo[axis]+hi[axis])
        // Partition in place without copying an ArraySlice at every branch.
        var mid = range.lowerBound
        for i in range where edges[i].a[axis]+edges[i].b[axis] < center {
            if i != mid { edges.swapAt(i,mid) }
            mid += 1
        }
        if min(mid-range.lowerBound,range.upperBound-mid) < max(1,range.count/8) {
            mid = range.lowerBound+range.count/2
        }
        let start = data.count
        data.append(V(lo,0))
        data.append(V(hi,0))
        tree(&edges,range.lowerBound..<mid,&data)
        tree(&edges,mid..<range.upperBound,&data)
        data[start+1].w = Float(data.count)
    }

    static func words(_ mesh:MeshData,curvature:Bool,ao:Bool,directions:Int = 48,resolution:Int = 192)->[V] {
        var data = [V](repeating:.zero,count:1+mesh.objects.count)
        data[0].x = Float(mesh.objects.count)
        if curvature {
            for (i,item) in mesh.objects.enumerated() where !item.indices.isEmpty {
                var edges = bends(mesh,item)
                var lo = P(repeating:.infinity), hi = -lo
                for v in item.vertices {
                    lo = simd_min(lo,mesh.vertices[v].position)
                    hi = simd_max(hi,mesh.vertices[v].position)
                }
                let extent = hi-lo
                let start = data.count
                let range = edges.indices
                tree(&edges,range,&data)
                data[i+1] = V(Float(start),Float(data.count),max(extent.x,extent.y,extent.z),0)
            }
        }
        guard ao, !mesh.indices.isEmpty else { return data }
        var scene = mesh
        scene.indices = []
        for (i,item) in mesh.objects.enumerated() where !item.hidden && !mesh.ancestors(i).contains(where:{ mesh.objects[$0].hidden }) {
            scene.indices.append(contentsOf:mesh.indices[item.indices])
        }
        guard !scene.indices.isEmpty else { return data }
        let res = max(8,min(512,resolution))/4*4
        data[0].y = Float(data.count)
        data[0].z = Float(directions)
        data[0].w = Float(res)
        data.reserveCapacity(data.count+directions*(4+res*res/4))
        AOBaker.depthViews(mesh:scene,count:directions,res:res) { view,depth in
            data.append(V(view.center,view.pixel))
            data.append(V(view.u,0))
            data.append(V(view.v,0))
            data.append(V(view.d,0))
            for i in stride(from:0,to:depth.count,by:4) {
                data.append(V(depth[i],depth[i+1],depth[i+2],depth[i+3]))
            }
        }
        return data
    }

    static func buffer(_ words:[V],device:MTLDevice)->MTLBuffer? {
        words.withUnsafeBytes { device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared) }
    }
}

// One worker and one pending request per cache. Continuous edits replace
// the pending request rather than queueing a bake for every Pencil sample.
final class AnalysisCache {
    private struct Request {
        let mesh:MeshData
        let source:MTLBuffer
        let kinds:Set<NodeKind>
        let redraw:()->Void
    }
    private var pending:Request?
    private var running:Request?
    private weak var ready:MTLBuffer?
    private var built = Set<NodeKind>()
    private(set) var buffer:MTLBuffer?
    private(set) var failed = false

    func request(_ mesh:MeshData,source:MTLBuffer,kinds:Set<NodeKind>,redraw:@escaping ()->Void)->Bool {
        if ready === source, built.isSuperset(of:kinds) { return true }
        if let job = running, job.source === source, job.kinds.isSuperset(of:kinds) { return false }
        var needed = kinds
        if ready === source { needed.formUnion(built) }
        if let job = running, job.source === source { needed.formUnion(job.kinds) }
        if let job = pending, job.source === source { needed.formUnion(job.kinds) }
        pending = Request(mesh:mesh,source:source,kinds:needed,redraw:redraw)
        start()
        return false
    }

    private func start() {
        guard running == nil, let job = pending else { return }
        pending = nil
        running = job
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let words = SurfaceAnalysis.words(job.mesh,curvature:job.kinds.contains(.curvature),ao:job.kinds.contains(.ambientOcclusion))
            let result = SurfaceAnalysis.buffer(words,device:job.source.device)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.buffer = result
                self.failed = result == nil
                self.ready = job.source
                self.built = job.kinds
                self.running = nil
                job.redraw()
                self.start()
            }
        }
    }
}
