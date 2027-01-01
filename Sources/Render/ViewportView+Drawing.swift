import MetalKit
import QuartzCore
import UIKit
import os.signpost
import simd

extension ViewportView: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        pickValid = false
        setNeedsDisplay()
    }

    // MARK: Rendering

    /// Outlines the texels the hovering Pencil would paint, on top of the lit model.
    func encodeHover(_ enc: MTLRenderCommandEncoder) {
        encodeTexels(enc, hoverPipeline) { doc.hoverPreview.texture(for: $0) }
    }

    private func encodeTexels(_ enc: MTLRenderCommandEncoder, _ pipeline: MTLRenderPipelineState, _ texture: (Int) -> MTLTexture?) {
        guard let vb = evaluated?.vertices ?? editor?.buffer ?? doc.vertexBuffer, let ib = evaluated?.indices ?? doc.indexBuffer else { return }
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: .zero, params: .zero)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        let mesh = evaluated?.mesh ?? doc.mesh
        for sub in mesh.submeshes where sub.indexCount > 0 {
            let owner = mesh.owner(sub) ?? 0
            guard let tex = texture(sub.materialIndex), shown(owner) else { continue }
            enc.setRenderPipelineState(pipeline)
            if let own = moving(sub.materialIndex), let moved = own.build[pipeline === hoverPipeline ? .hover : .selection],
               let item = mesh.objects[safe: owner], let m = doc.materials[safe: sub.materialIndex] {
                enc.setRenderPipelineState(moved)
                own.bindMovement(enc, shaderUniforms(mesh, item, m, vb), MaterialUniforms(material: m, index: sub.materialIndex, viewMode: .lit), m.maps)
            }
            enc.setFragmentTexture(tex, index: 0)
            for range in doc.faceVisibility.visibleRanges(sub, in: mesh) {
                enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                          indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
            }
        }
    }

    func backToFront(_ mesh: MeshData) -> [Submesh] {
        let camera = basis.forward
        func depth(_ sub: Submesh) -> Float {
            if let c = submeshCenters[sub.indexStart] { return simd_dot(c, camera) }
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for i in mesh.indices[sub.indexStart..<(sub.indexStart + sub.indexCount)] {
                lo = simd_min(lo, mesh.vertices[Int(i)].position)
                hi = simd_max(hi, mesh.vertices[Int(i)].position)
            }
            let c = (lo + hi) * 0.5
            submeshCenters[sub.indexStart] = c
            return simd_dot(c, camera)
        }
        return mesh.submeshes.filter { $0.indexCount > 0 }.map { ($0, depth($0)) }
            .sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    // MARK: Material shaders

    /// The material's own shader, where this view shows it. `live`: some of its layers read the model.
    private func ownShader(_ slot: Int, live: Bool) -> ReadyShader? {
        showsShader(slot) ? doc.shaders.update(doc.materials[slot], live: live) : nil
    }

    /// The same, when it also moves the model. Model and UV keep it in its place, so handles sit on it.
    func moving(_ slot: Int) -> ReadyShader? {
        guard editor == nil, showsShader(slot), let own = doc.shaders.ready(doc.materials[slot]), own.code.offsets else { return nil }
        return own
    }

    private func showsShader(_ slot: Int) -> Bool {
        (doc.shaders.shown || isPreview && doc.editingShader != nil) && doc.display3D == .material && doc.viewMode == .lit && doc.materials.indices.contains(slot)
            && !(editor == nil && overrideTexture != nil && slot == overrideMaterial)
    }

    private func shaderUniforms(_ mesh: MeshData, _ item: SceneItem, _ m: PaintMaterial, _ vertices: MTLBuffer) -> ShaderUniforms {
        var u = shaderPlaces.uniforms(mesh, item, vertices)
        u.info = SIMD4(doc.shaders.clock.time, editor == nil ? 1 : 0, Float(m.width), Float(m.height))
        return u
    }

    /// Where shaders have moved the model to. Another movement needs new picks.
    struct Movement: Equatable {
        var shaders = 0, layers = 0
        var time: Float = 0
    }

    var movement: Movement? {
        var out: Movement?
        for i in doc.materials.indices {
            guard let own = moving(i), let offset = own.code.pieces[.offset] else { continue }
            var next = out ?? Movement(shaders: doc.shaders.revision)
            if offset.given.contains(.time) { next.time = doc.shaders.clock.time }
            if own.code.offsetReadsLayers { next.layers = doc.mixes }
            out = next
        }
        return out
    }

    /// `blended` draws only the partly see-through texels, over what's already there.
    func encodeMesh(_ enc: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState,
                            override: MTLTexture? = nil, blended: Bool = false) {
        let evaluated = result(picking: pipeline === pickPipeline)
        let mesh = evaluated?.mesh ?? editor?.preview ?? doc.mesh
        guard let vb = evaluated?.vertices ?? editor?.buffer ?? doc.vertexBuffer, let ib = evaluated?.indices ?? editor?.surfaceIndices ?? doc.indexBuffer else { return }
        let light = doc.lightDirection
        let typeIndex = Float(overrideType)
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: SIMD4(light, 0), params: SIMD4<Float>(typeIndex, 0, 0, 0))
        if editor?.uvEditor?.inspection == .checker && doc.viewMode == .lit { frame.params.y = 4 }
        if doc.display3D == .orientation { frame.params.y = 3 }
        if doc.display3D == .solid { frame.params.y = 1 }
        if doc.display3D == .xray || doc.display3D == .wire { frame.params.y = 2; frame.params.z = doc.xrayOpacity }
        if blended && (frame.params.y != 0 || !(doc.viewMode == .lit || doc.viewMode == .baseColor)) { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(blended ? wireDepth : (pipeline === xrayPipeline ? overlayDepth : depthState))
        enc.setCullMode(.none)
        // Imported meshes (glTF, OBJ, FBX via ufbx right-handed) wind front faces
        // counter-clockwise; Metal's default is clockwise, which made the shader treat every
        // visible face as a back face, flip its normal, and light the model from the
        // opposite side of the light.
        enc.setFrontFacing(.counterClockwise)
        let live = evaluated == nil ? editor?.uvEditor?.liveCorners : nil
        enc.setVertexBuffer(live ?? vb, offset: 0, index: 0)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        doc.lighting.bind(enc)
        if surfaceBuffer !== vb {
            surfaceFrames.removeAll()
            submeshCenters.removeAll()
            surfaceBuffer = vb
        }
        var programs = [Int:SurfaceProgram]()
        for sub in blended ? backToFront(mesh) : mesh.submeshes where sub.indexCount > 0 {
            let owner = mesh.owner(sub) ?? 0
            let bare = sub.materialIndex == Submesh.unassigned
            if blended && (bare || (override != nil && sub.materialIndex == overrideMaterial)) { continue }
            var surface = frame
            if bare && frame.params.y == 0 { surface.params.y = 1 }
            if frame.params.y == 4 {
                let squares = doc.checkerSquares(sub.materialIndex)
                (surface.params.z, surface.params.w) = (squares.x, squares.y)
            }
            enc.setFragmentBytes(&surface,length:MemoryLayout<FrameUniforms>.stride,index:1)
            if !shown(owner) { continue }
            let ranges = doc.faceVisibility.visibleRanges(sub, in: mesh)
            if pipeline !== pickPipeline {
                let slot = sub.materialIndex
                let inspecting = override != nil && slot == overrideMaterial
                if programs[slot] == nil {
                    if doc.materials.indices.contains(slot), surface.params.y == 0, !inspecting || isPreview {
                        let pin = inspecting ? doc.nodeInspect : nil
                        programs[slot] = doc.nodes.surfaceProgram(doc.materials[slot],inspect:pin) ?? noSurface
                    } else { programs[slot] = noSurface }
                }
                if let program = programs[slot], program !== noSurface, mesh.objects.indices.contains(owner) {
                    let item = mesh.objects[owner]
                    let basis = surfaceFrames[item.id] ?? SurfaceFrame(mesh,item)
                    surfaceFrames[item.id] = basis
                    var scene = doc.nodes.sceneAnalysis.buffer
                    if !program.analysisKinds.isEmpty, vb !== (doc.generated?.vertices ?? doc.vertexBuffer) {
                        _ = draftAnalysis.request(mesh,source:vb,kinds:program.analysisKinds) { [weak self] in
                            self?.doc.requestRedraw()
                        }
                        scene = draftAnalysis.buffer ?? scene
                    }
                    program.bind(enc,frame:basis,empty:Compositor.shared.transparent,scene:scene,owner:owner)
                } else { noSurface.bind(enc,frame:nil,empty:Compositor.shared.transparent) }
            }
            if pipeline !== normalPipeline, let shownNode, let m = doc.materials[safe: sub.materialIndex], m === shownNode.material, let item = mesh.objects[safe: owner],
               let nodePipeline = shownNode.shader.build[.node] {
                if blended { continue }
                enc.setRenderPipelineState(nodePipeline)
                var mu = MaterialUniforms(material: m, index: sub.materialIndex, viewMode: .lit)
                var pick = shownNode.pick
                enc.setFragmentBytes(&mu, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
                enc.setFragmentBytes(&pick, length: 16, index: 9)
                for (i, map) in m.maps.enumerated() { enc.setFragmentTexture(map, index: i) }
                shownNode.shader.bind(enc, shaderUniforms(mesh, item, m, vb))
                for range in ranges {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                              indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
                }
                drewShaders.insert(m.id)
                if shownNode.shader.code.usesTime { showsMovement = true }
                enc.setRenderPipelineState(pipeline)
                continue
            }
            if let override, sub.materialIndex == overrideMaterial {
                enc.setRenderPipelineState(overridePipeline)
                enc.setFragmentTexture(override, index: 0)
                for range in ranges {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                              indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
                }
                enc.setRenderPipelineState(pipeline)
                continue
            }
            guard let m = bare ? doc.materials.first : (doc.materials.indices.contains(sub.materialIndex) ? doc.materials[sub.materialIndex] : nil) else { continue }
            let isLive = programs[sub.materialIndex].map { $0 !== noSurface } ?? false
            let item = mesh.objects[safe: owner]
            var own: ReadyShader?
            if pipeline === pickPipeline { own = moving(sub.materialIndex) }
            else if !bare, item != nil, surface.params.y == 0 { own = ownShader(sub.materialIndex, live: isLive) }
            if blended {
                switch own?.code.pins["Opacity"] ?? .layer {
                case .layer:
                    if m.fillValue(.opacity).x >= MaterialUniforms.solidOpacity, m.existingComposite(.opacity) == nil, !isLive { continue }
                case .empty: continue
                case .changed: break
                }
            }
            var mu = MaterialUniforms(material: m, index: sub.materialIndex, viewMode: doc.viewMode, blended: blended)
            mu.view.z = Float(owner)
            enc.setFragmentBytes(&mu, length: MemoryLayout<MaterialUniforms>.stride, index: 2)
            if pipeline !== pickPipeline { // picking needs no textures
                for (i, map) in m.maps.enumerated() { enc.setFragmentTexture(map, index: i) }
            }
            if let own, let item, let ownPipeline = own.build[pipeline === pickPipeline ? .picking : pipeline === normalPipeline ? .normals : blended ? .blended : .solid] {
                let u = shaderUniforms(mesh, item, m, vb)
                enc.setRenderPipelineState(ownPipeline)
                if pipeline !== pickPipeline { own.bind(enc, u) }
                own.bindMovement(enc, u, mu, m.maps)
                drewShaders.insert(m.id)
                if own.code.usesTime { showsMovement = true }
            } else { enc.setRenderPipelineState(pipeline) }
            // The far side of a see-through object goes under its near side.
            let sides: [MTLCullMode] = blended ? [.front, .back] : [.none]
            for side in sides {
                enc.setCullMode(side)
                for range in ranges {
                    if live != nil {
                        enc.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
                    } else {
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                                                  indexBuffer: ib, indexBufferOffset: range.lowerBound * 4)
                    }
                }
            }
        }
        enc.setCullMode(.none)
    }

    func objectMask(_ commands:MTLCommandBuffer,_ target:MTLTexture)->MTLTexture? {
        guard let e = editor,e.mode == .object,!e.selection.isEmpty else {
            outlineMask = nil
            outlineDepth = nil
            return nil
        }
        let generated = evaluated
        let mesh = generated?.mesh ?? e.preview ?? doc.mesh
        guard let vb = generated?.vertices ?? e.buffer ?? doc.vertexBuffer,
              let ib = generated?.indices ?? e.surfaceIndices ?? doc.indexBuffer else { return nil }
        let w = target.width, h = target.height
        if outlineMask?.width != w || outlineMask?.height != h {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:w,height:h,mipmapped:false)
            desc.storageMode = .private
            desc.usage = [.shaderRead,.renderTarget]
            outlineMask = GPU.shared.device.makeTexture(descriptor:desc)
            outlineDepth = makeTarget(.depth32Float,w,h,shared:false)
        }
        guard let mask = outlineMask,let depth = outlineDepth else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = mask
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc = commands.makeRenderCommandEncoder(descriptor:pass) else { return nil }
        var frame = FrameUniforms(viewProj:viewProjection(),cameraPos:.zero,lightDir:.zero,params:.zero)
        enc.setRenderPipelineState(idPipeline)
        enc.setDepthStencilState(depthState)
        enc.setVertexBuffer(vb,offset:0,index:0)
        enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
        let selected = e.pickedObjects
        for sub in mesh.submeshes {
            guard let i = mesh.owner(sub),e.visible(i) else { continue }
            guard var key = outlineKey(i,selected:selected,active:e.selectionOrder.last,display:doc.display3D) else { continue }
            enc.setFragmentBytes(&key,length:4,index:0)
            for range in doc.faceVisibility.visibleRanges(sub,in:mesh) where !range.isEmpty {
                enc.drawIndexedPrimitives(type:.triangle,indexCount:range.count,indexType:.uint32,indexBuffer:ib,indexBufferOffset:4*range.lowerBound)
            }
        }
        enc.endEncoding()
        return mask
    }

    func draw(in view: MTKView) {
        let started = CACurrentMediaTime()
        defer { Timing.add("3D view", CACurrentMediaTime() - started) }
        if !isPreview { doc.viewportSize = bounds.size }
        if sampleCount != SmoothOutlines.samples {
            // Its surfaces are made again, so it draws on the next frame.
            sampleCount = SmoothOutlines.samples
            DispatchQueue.main.async { [weak self] in self?.setNeedsDisplay() }
            return
        }
        updateCamera()
        if let editor {
            if let request = editor.focusRequest {
                editor.focusRequest = nil
                frameObject(request)
            }
            editor.cameraAxis = -basis.forward
            editor.uvEditor?.projectionView = viewProjection()
            editor.uvEditor?.projectionAspect = Float(bounds.width/max(1,bounds.height))
            refreshGizmo(editor)
        } else if !isPreview { refreshProjection() }
        refreshCloneMark()
        if !isPreview || editor != nil {
            positionDial()
            dial.refresh(basis)
        }
        guard let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let commands = GPU.shared.queue.makeCommandBuffer() else { return }
        let mixing = CACurrentMediaTime()
        doc.prepareFrame(commands)
        Timing.add("Layers", CACurrentMediaTime() - mixing)
        Timing.watch("3D view, graphics chip", commands)
        let mask = objectMask(commands,drawable.texture)
        updateOverride()
        let override = editor == nil && doc.display3D == .material ? overrideTexture : nil
        showsMovement = false
        drewShaders = []
        let effect = postEffect(override: override)
        let picture = encodeScene(commands, drawable.texture, for: effect)
        guard let enc = commands.makeRenderCommandEncoder(descriptor: pass) else {
            commands.commit()
            return
        }
        if let effect, let picture {
            encodePost(enc, effect, picture)
            if doc.showGrid { encodeGrid(enc) }
        } else {
            if !isPreview || editor != nil { encodeBackdrop(enc) }
            if doc.display3D != .wire || doc.xrayOpacity > 0 {
                encodeMesh(enc, pipeline: (doc.display3D == .xray || doc.display3D == .wire) ? xrayPipeline : mainPipeline,
                           override: override)
            }
            if doc.showGrid { encodeGrid(enc) }
            // After the grid, so it shows through.
            if doc.display3D == .material { encodeMesh(enc, pipeline: xrayPipeline, override: override, blended: true) }
        }
        let drewPost = effect != nil && picture != nil
        if !isPreview && doc.display3D != .wire && !doc.hoverPreview.isEmpty { encodeHover(enc) }
        if !isPreview, editor == nil, doc.display3D != .wire, doc.paintLimit != nil {
            encodeTexels(enc, selectionPipeline) { doc.selectionTexture(for: $0) }
        }
        if let editor { encodeEdit(enc, editor) }
        else {
            if doc.show3DWire || doc.display3D == .wire { encodeWireframe(enc) }
            if !isPreview { encodeMirror(enc) }
        }
        if let mask {
            enc.setRenderPipelineState(outlinePipeline)
            enc.setDepthStencilState(overlayDepth)
            enc.setFragmentTexture(mask,index:0)
            var radius = Float(max(1,contentScaleFactor))
            enc.setFragmentBytes(&radius,length:4,index:0)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        }
        if !isPreview, doc.stencilVisible, let s = doc.stencil, let tex = s.texture { encodeStencil(enc, s, tex) }
        enc.endEncoding()
        if showsMovement { doc.shaders.clock.keepGoing() }
        if !drewShaders.isEmpty || drewPost {
            let drawn = drewShaders
            commands.addCompletedHandler { [weak doc] done in
                guard done.gaveUp else { return }
                DispatchQueue.main.async { doc?.shaders.tookTooLong(drawn, withPost: drewPost) }
            }
        }
        #if !targetEnvironment(simulator)
        if strokeActive, let sample = pencilSample, presentedPreview != doc.nodes.previewSerial {
            presentedPreview = doc.nodes.previewSerial
            pencilSample = nil
            drawable.addPresentedHandler { frame in
                os_signpost(.event, log: ViewportView.paintLog, name: "Processed stroke",
                            "Latest sample to presentation %.2f ms", (frame.presentedTime - sample) * 1000)
            }
        }
        #endif
        commands.present(drawable)
        commands.commit()
        preparePicking()
    }

    /// The preview follows the inspected node (only if it lives on this view's GPU).
    func updateOverride() {
        shownNode = isPreview && doc.display3D == .material ? doc.nodeInspect.flatMap { doc.shaders.nodes.shown($0) } : nil
        if !isPreview {
            overrideMaterial = doc.activeMaterial
            if let found = doc.bakeViewTexture(material: overrideMaterial) {
                overrideTexture = found
                overrideType = SocketType.color.gpuIndex
                return
            }
            overrideTexture = doc.maskViewTexture(material: overrideMaterial)
            overrideType = SocketType.value.gpuIndex
            return
        }
        guard let inspect = doc.inspectedNodeTexture(),
              (inspect.texture.device as AnyObject) === (GPU.shared.device as AnyObject) else {
            overrideTexture = nil
            return
        }
        overrideTexture = inspect.texture
        overrideMaterial = inspect.material
        overrideType = inspect.type.gpuIndex
    }

    /// The size of a square of the grid as it's shown now.
    var gridUnit: Float { powf(10, floorf(log10(distance/4))) }

    func encodeGrid(_ enc: MTLRenderCommandEncoder) {
        guard doc.gridOpacity > 0 else { return }
        var frame = FrameUniforms(viewProj:viewProjection(),cameraPos:SIMD4(eye,1),lightDir:.zero,params:.zero)
        var tint = SIMD4<Float>(0.53,0.56,0.6,Float(doc.gridOpacity))
        let unit = gridUnit
        let (a,b) = AxisProjection.gridAxes(forward:basis.forward,parallel:usesParallelProjection)
        let x = (target[a]/unit).rounded()*unit
        let z = (target[b]/unit).rounded()*unit
        func point(_ x:Float,_ z:Float)->SIMD4<Float> {
            var p = SIMD4<Float>(0,0,0,1)
            p[a] = x
            p[b] = z
            return p
        }
        var grid: [SIMD4<Float>] = []
        for n in -30...30 {
            let d = Float(n)*unit, width = 30*unit
            grid.append(point(x+d,z-width))
            grid.append(point(x+d,z+width))
            grid.append(point(x-width,z+d))
            grid.append(point(x+width,z+d))
        }
        let buffer = GPU.shared.device.makeBuffer(bytes: grid, length: grid.count*16, options: .storageModeShared)
        guard let buffer else { return }
        enc.setRenderPipelineState(wirePipeline)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBytes(&frame,length:MemoryLayout<FrameUniforms>.stride,index:1)
        enc.setFragmentBytes(&tint,length:MemoryLayout<SIMD4<Float>>.stride,index:1)
        enc.setVertexBuffer(buffer,offset:0,index:0)
        enc.drawPrimitives(type:.line,vertexStart:0,vertexCount:grid.count)
    }

    func encodeWireframe(_ enc: MTLRenderCommandEncoder) {
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1),
                                  lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(wirePipeline)
        var tint = doc.wireRGBA
        enc.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        enc.setDepthStencilState(wireDepth)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        for mi in Array(doc.materials.indices)+[Submesh.unassigned] {
            let w = doc.wireframe3D(for: mi)
            guard let buf = w.buffer, w.count > 0 else { continue }
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: w.count)
        }
    }

    /// The mirror planes of the object being painted, and the lines where they cut its surface.
    func encodeMirror(_ enc: MTLRenderCommandEncoder) {
        let axes = doc.mirrorAxes
        guard doc.repeatsPaint, let object = doc.mirrorTarget else { return }
        let mesh = doc.paintMesh
        let key = MirrorKey(object: mesh.objects[object].id, axes: axes, radial: doc.radialAxis,
                            turns: doc.radialCount, frame: doc.mirrorFrame(object),
                            mesh: doc.meshRevision, geometry: doc.geometryRevision)
        if key != mirrorKey {
            mirrorKey = key
            func buffer(_ points: [SIMD4<Float>]) -> MTLBuffer? {
                points.isEmpty ? nil : GPU.shared.device.makeBuffer(bytes: points, length: points.count * 16, options: .storageModeShared)
            }
            mirrorGuides = axes.map { axis in
                let guide = MirrorGuide(mesh, object: object, frame: key.frame, axis: axis)
                let lines = guide.outline + guide.contour
                return (axis, buffer(guide.plane), buffer(lines), lines.count)
            }
            if let axis = key.radial {
                let lines = RadialGuide.lines(mesh, object: object, frame: key.frame, axis: axis, turns: key.turns)
                mirrorGuides.append((axis, nil, buffer(lines), lines.count))
            }
        }
        var frame = FrameUniforms(viewProj: viewProjection(), cameraPos: SIMD4(eye, 1), lightDir: .zero, params: .zero)
        enc.setRenderPipelineState(wirePipeline)
        enc.setDepthStencilState(wireDepth)
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        // Red, green and blue like the gizmo.
        let colors = [SIMD3<Float>(1, 0.33, 0.32), SIMD3<Float>(0.4, 0.85, 0.35), SIMD3<Float>(0.35, 0.6, 1)]
        let size = SIMD2(Double(drawableSize.width), Double(drawableSize.height))
        for guide in mirrorGuides {
            guard let lines = guide.lines else { continue }
            var tint = SIMD4(colors[guide.axis], 0.1)
            if let plane = guide.plane {
                enc.setFragmentBytes(&tint, length: 16, index: 1)
                enc.setVertexBuffer(plane, offset: 0, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }
            tint.w = 0.9
            enc.setFragmentBytes(&tint, length: 16, index: 1)
            enc.setVertexBuffer(lines, offset: 0, index: 0)
            // Metal lines are one pixel wide; three passes a pixel apart make one that can be seen.
            for shift in [SIMD2(0.0, 0), SIMD2(1, 0), SIMD2(0, 1)] {
                enc.setViewport(MTLViewport(originX: shift.x, originY: shift.y, width: size.x, height: size.y, znear: 0, zfar: 1))
                enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: guide.count)
            }
            enc.setViewport(MTLViewport(originX: 0, originY: 0, width: size.x, height: size.y, znear: 0, zfar: 1))
        }
    }

    /// The reference picture, when it's behind the model.
    func encodeBackdrop(_ enc: MTLRenderCommandEncoder) {
        guard doc.referenceBehind, let picture = doc.reference, let texture = picture.texture() else { return }
        let rect = picture.look.backdrop(in: bounds.size, ratio: picture.ratio)
        let magnified: Float = rect.width > picture.image.size.width * 2 ? 1 : 0
        var u = UVUniforms(
            originSize: SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
            viewSize: SIMD4(Float(bounds.width), Float(bounds.height), Float(picture.place.opacity), 0),
            fill: SIMD4(magnified, 0, 0, 0))
        enc.setRenderPipelineState(backdropPipeline)
        enc.setDepthStencilState(overlayDepth)
        enc.setCullMode(.none)
        enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    func encodeStencil(_ enc: MTLRenderCommandEncoder, _ s: Stencil, _ tex: MTLTexture) {
        let opacity = doc.stencilEditing ? max(0.6, doc.stencilOverlayOpacity) : doc.stencilOverlayOpacity
        var u = UVUniforms(
            originSize: SIMD4(Float(s.origin.x), Float(s.origin.y), Float(s.size.width), Float(s.size.height)),
            viewSize: SIMD4(Float(bounds.width), Float(bounds.height), Float(opacity), Float(s.rotation)),
            fill: SIMD4(doc.activeMaterialObject.smooth ? 1 : 0, 0, 0, 0))
        enc.setRenderPipelineState(stencilPipeline)
        enc.setDepthStencilState(overlayDepth)
        enc.setVertexBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<UVUniforms>.stride, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
