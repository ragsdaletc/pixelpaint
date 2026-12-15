import Combine
import Metal
import SwiftUI
import UIKit

enum Tool: Hashable { case brush, eraser, eyedropper }
enum BrushShape: Hashable { case square, round }
enum ViewLayout: Hashable { case model, split, uv }

enum PressureMode: String, CaseIterable, Identifiable {
    case size, opacity, off
    var id: Self { self }
    var label: String {
        switch self {
        case .size: return "Size"
        case .opacity: return "Opacity"
        case .off: return "Off"
        }
    }
}

/// Shared state for the open model: mesh, materials, tool settings, undo.
final class PaintDocument: ObservableObject {
    @Published private(set) var mesh = MeshData()
    @Published private(set) var materials: [PaintMaterial] = []
    @Published var activeMaterial = 0
    @Published var tool: Tool = .brush
    @Published var brushSize = 1
    @Published var brushShape: BrushShape = .square
    @Published var pressureMode: PressureMode = .size
    @Published var brushColor = SIMD4<UInt8>(139, 46, 46, 255)
    @Published var layout: ViewLayout = .split
    @Published var importTextureSize = 256
    @Published private(set) var modelName = ""
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var isLoading = false
    @Published var errorMessage: String?

    let undo = UndoStack()
    private(set) lazy var painter = Painter(doc: self)
    private(set) var vertexBuffer: MTLBuffer?
    private(set) var indexBuffer: MTLBuffer?
    private(set) var meshRevision = 0
    private(set) var frameRequest = 0
    private(set) var uvFitRequest = 0

    private let redrawTargets = NSHashTable<UIView>.weakObjects()
    private var cancellables = Set<AnyCancellable>()

    init() {
        load(mesh: .sampleCube(), name: "Sample Cube", width: 32, height: 32)
        objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.requestRedraw() } }
            .store(in: &cancellables)
    }

    var activeMaterialObject: PaintMaterial {
        materials[min(max(activeMaterial, 0), materials.count - 1)]
    }

    // MARK: Loading

    func load(mesh: MeshData, name: String, width: Int, height: Int) {
        self.mesh = mesh
        var mats = mesh.materialNames.map { PaintMaterial(name: $0, width: width, height: height) }
        if mats.isEmpty { mats = [PaintMaterial(name: "Default", width: width, height: height)] }
        materials = mats
        activeMaterial = 0
        modelName = name

        let device = GPU.shared.device
        vertexBuffer = mesh.vertices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride,
            options: .storageModeShared)
        indexBuffer = mesh.indices.isEmpty ? nil : device.makeBuffer(
            bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride,
            options: .storageModeShared)

        undo.clear()
        refreshUndoState()
        meshRevision += 1
        uvFitRequest += 1
        requestRedraw()
    }

    func importFiles(_ urls: [URL]) {
        isLoading = true
        let size = importTextureSize
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (mesh, name) = try ModelImporter.load(urls: urls)
                DispatchQueue.main.async {
                    self.load(mesh: mesh, name: name, width: size, height: size)
                    self.isLoading = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    // MARK: Painting support

    func positionMap(for index: Int) -> PositionMap {
        let m = materials[index]
        if let pm = m.positionMap { return pm }
        let pm = PositionMap(mesh: mesh, materialIndex: index, width: m.width, height: m.height)
        m.positionMap = pm
        return pm
    }

    /// UV wireframe as a line list (pairs of UV points) for a material.
    func wireframe(for index: Int) -> (buffer: MTLBuffer?, count: Int) {
        let m = materials[index]
        if let w = m.wireframe { return w }
        var seen = Set<UInt64>()
        var points: [SIMD2<Float>] = []
        for sub in mesh.submeshes where sub.materialIndex == index {
            var t = sub.indexStart
            while t + 2 < sub.indexStart + sub.indexCount {
                let tri = [mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]]
                t += 3
                for e in 0..<3 {
                    let a = tri[e], b = tri[(e + 1) % 3]
                    let key = (UInt64(min(a, b)) << 32) | UInt64(max(a, b))
                    if seen.insert(key).inserted {
                        points.append(mesh.vertices[Int(a)].uv)
                        points.append(mesh.vertices[Int(b)].uv)
                    }
                }
            }
        }
        let buffer = points.isEmpty ? nil : GPU.shared.device.makeBuffer(
            bytes: points, length: points.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared)
        let result = (buffer: buffer, count: points.count)
        m.wireframe = result
        return result
    }

    func uploadDirtyTextures() {
        for m in materials { m.uploadIfDirty() }
    }

    func sampleColor(material: Int, x: Int, y: Int) {
        guard material < materials.count, materials[material].image.contains(x, y) else { return }
        brushColor = materials[material].compositeColor(x, y)
    }

    func strokeEnded() {
        refreshUndoState()
    }

    // MARK: Undo

    func performUndo() {
        if undo.undo(materials) {
            uploadDirtyTextures()
            requestRedraw()
        }
        refreshUndoState()
    }

    func performRedo() {
        if undo.redo(materials) {
            uploadDirtyTextures()
            requestRedraw()
        }
        refreshUndoState()
    }

    private func refreshUndoState() {
        canUndo = undo.canUndo
        canRedo = undo.canRedo
    }

    // MARK: Materials

    func resizeActive(width: Int, height: Int) {
        activeMaterialObject.resize(width: width, height: height)
        undo.clear()
        refreshUndoState()
        uvFitRequest += 1
        objectWillChange.send()
    }

    func materialChanged() {
        objectWillChange.send()
    }

    // MARK: Views

    func requestFrame() {
        frameRequest += 1
        requestRedraw()
    }

    func requestUVFit() {
        uvFitRequest += 1
        requestRedraw()
    }

    func register(_ view: UIView) {
        redrawTargets.add(view)
    }

    func requestRedraw() {
        for v in redrawTargets.allObjects { v.setNeedsDisplay() }
    }

    var brushColorBinding: Binding<Color> {
        Binding(
            get: {
                let c = self.brushColor
                return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
            },
            set: { self.brushColor = Self.rgba8(from: $0) }
        )
    }

    static func rgba8(from color: Color) -> SIMD4<UInt8> {
        let f = rgbaFloat(from: color)
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return SIMD4(byte(f.x), byte(f.y), byte(f.z), 255)
    }

    static func rgbaFloat(from color: Color) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Float { Float(max(0, min(1, v))) }
        return SIMD4(clamp(r), clamp(g), clamp(b), 1)
    }
}
