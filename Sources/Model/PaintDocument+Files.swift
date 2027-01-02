import Foundation
import Metal
import QuartzCore
import SwiftUI
import simd

extension PaintDocument {
    // MARK: Project files and autosave

    /// Schedules an autosave a few seconds after the last change.
    func markEdited() {
        editSerial &+= 1
        if !unsaved { unsaved = true }
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.autosaveNow() }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func autosaveNow() {
        autosaveWork?.cancel()
        autosaveWork = nil
        guard !materials.isEmpty else { return }
        let started = CACurrentMediaTime()
        defer { Timing.add("Autosave, holding up", CACurrentMediaTime() - started) }
        var snapshot = ProjectFile.snapshot(self)
        snapshot.manifest.session = ProjectFile.SessionRec(project: projectID, unsaved: unsaved)
        AutosaveStore.shared.save(snapshot)
    }

    /// The whole project as a .pxpaint file.
    func projectData() throws -> Data {
        try ProjectFile.encode(ProjectFile.snapshot(self))
    }

    func openProject(url: URL) {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let decoded = try ProjectFile.decode(try Data(contentsOf: url))
                let entry = RecentProjects.note(url)
                DispatchQueue.main.async {
                    self.apply(decoded)
                    self.projectSettled(at: url, id: entry)
                    self.autosaveNow()
                    self.isLoading = false
                    self.flash("Opened \(self.modelName).")
                }
            } catch {
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func apply(_ d: ProjectFile.Decoded) {
        load(mesh: d.mesh, name: d.modelName, width: 64, height: 64, materials: d.materials)
        let st = d.settings
        brush = st.brush
        paintSize = max(1, min(Self.largestBrush, st.brushSize))
        eraserSize = max(1, min(Self.largestBrush, st.eraserSize ?? st.brushSize))
        dynamics = st.dynamics ?? BrushDynamics()
        brushShape = st.roundBrush ? .round : .square
        pressureMode = PressureMode(rawValue: st.pressureMode) ?? .size
        activeMaterial = min(max(0, st.activeMaterial), max(0, materials.count - 1))
        viewMode = ViewMode(rawValue: st.viewMode) ?? .lit
        lightDirection = d.lightDirection
        reference = d.reference
        referenceShown = d.referenceShown
        unit = d.settings.unit.flatMap(SceneUnit.init(rawValue:)) ?? .m
        collapsedObjects = d.collapsed
        postProcess = d.postProcess
    }

    /// Adds an image file as a new layer on one channel of the active material.
    /// Scalar channels use the image's brightness.
    func importImageLayer(data: Data, name: String, channel: Channel) {
        guard !materials.isEmpty, let src = PixelImage.decode(data, for: channel) else {
            errorMessage = "That image couldn't be read."
            return
        }
        let m = activeMaterialObject
        let original = Self.sourceImage(src, channel: channel, greenUp: normalsGreenUp)
        let img = (m.isDeep(channel) ? original.with(deep: true) : original).resized(width: m.width, height: m.height, smooth: m.smooth)
        editLayers { mat in
            var node = LayerNode.paint(name: name, width: mat.width, height: mat.height)
            node.images = [channel: img]
            node.sources = [channel: original]
            mat.insertAboveActive(node)
            mat.activeLayerID = node.id
            mat.editingMask = false
        }
        if src.width != m.width || src.height != m.height {
            flash("Source preserved. Preview scaled from \(src.width)×\(src.height) to \(m.width)×\(m.height).")
        }
    }
}
