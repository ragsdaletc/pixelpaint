# Node Layers (M8) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Substance Designer-style node layer: a layer in the stack whose pixels come from a GPU-evaluated node graph, edited in a full-screen workspace, with presets and exposed parameters.

**Architecture:** The graph is a pure-Swift value (`NodeGraph`) stored on `LayerNode`. A per-layer `NodeEvaluator` runs one Metal compute kernel per node into per-node textures, packs the Output node into rgba8 channel textures, and reads them back into the layer's ordinary `PixelImage`s — so the compositor, blend modes, eyedropper, export and save treat a node layer like a painted one. A `NodeLayerManager` on `PaintDocument` decides when each node layer re-evaluates. The workspace is a SwiftUI full-screen overlay.

**Tech Stack:** Swift 5, SwiftUI, UIKit, Metal compute, XCTest; XcodeGen; GitHub Actions (macos-15-intel).

**Spec:** `docs/superpowers/specs/2026-12-15-node-layers-design.md`

## Global Constraints

- iOS 17.0 deployment target, Swift 5 mode; 17.5-only APIs behind `@available`.
- Every node result lives on the material's texel grid; all sampling is nearest (`filter::nearest`, `address::clamp_to_edge` unless a node tiles).
- **Position is measured in texels**: world position ÷ `PositionMap.texelWorldSize`. Generator scales are in texels for Position input; UV input is 0–1.
- Output node sockets, in this order: Color, Roughness, Metal, Opacity, Height, Emissive, AO, Mask. Mask is coverage (all channels); Opacity is only the material channel.
- Unconnected Output channels leave the layer contributing nothing in that channel; Mask unconnected = full coverage on covered texels; the layer's painted mask multiplies on top (compositor already does this).
- A node layer can't read itself, a group containing it, or any layer whose result depends on it; those are greyed out.
- Layer input reads the layer's own pixels (before its mask/opacity/blend); a group gives its composited result; hidden layers are readable; hiding/showing a source doesn't re-evaluate.
- Workspace undo is its own history; on Done the session becomes one painter undo step "Edit nodes"; exposed-parameter slider drags are one painter undo step each.
- Presets: app-wide, not in a project; built-ins can't be deleted; presets store graph, values, exposed params, embedded images — never result pixels; layer inputs arrive unassigned.
- Project format version 3; versions 1 and 2 load unchanged. Node result images are saved; curvature is not.
- Painting into a node layer's channels is blocked (mask painting allowed), toast: "This is a node layer. Paint its mask, or open it to edit nodes."
- Files UTF-8, LF line endings; `import Foundation` wherever `Data` is used; avoid long closure arithmetic (Swift type-checker timeouts).
- Tests run only on CI. Push the branch and run `gh workflow run build.yml --repo ragsdaletc/pixelpaint --ref m8-node-layers`, then read the Test step. GPU kernel tests use `try XCTSkipUnless(NodeGPU.isAvailable)`.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. A preset whose Layer input points at a layer that doesn't exist (other project, deleted layer): warning badge, input evaluates empty, no crash. → `testMissingLayerInputIsUnresolved` (Task 2), `testEvaluatorTreatsMissingLayerAsEmpty` (Task 6).
2. Wiring that would make a loop inside the graph, or a node layer whose "Everything below" contains another node layer that reads it back: refused / greyed out. → `testConnectRejectsCycle` (Task 1), `testEverythingBelowCountsAsDependency` (Task 2).
3. Changing the material's texture size, or a model with no UVs on part of it, while a node layer exists: re-evaluates at the new size; uncovered texels stay transparent. → `testOutputPackLeavesUncoveredTransparent` (Task 6), `testResizeMarksNodeLayersDirty` (Task 9).
4. Old projects (v1/v2) and v3 projects with node graphs, including an unknown node kind from a future version: load; unknown nodes are dropped with their links, not a failed load. → `testUnknownNodeKindIsDropped` (Task 3).
5. Deleting a node that has wires, or the Output node: wires go with it; with no Output the layer contributes nothing (but keeps its old pixels until the next evaluation clears them). → `testRemoveNodeRemovesLinks`, `testGraphWithoutOutputEvaluatesEmpty` (Task 1).

---

## File Structure

```
Sources/Nodes/                 (new folder; add to project.yml sources if not globbed)
  NodeGraph.swift              graph value types, editing operations, evaluation order
  NodeCatalog.swift            NodeKind, socket/param specs, categories, labels
  NodeValue.swift              NodeValue, RampStop, SocketType, conversions
  NodeDependencies.swift       which layers a node layer reads / may read; unresolved inputs
  NodePresets.swift            NodePreset, NodePresetStore, applying a preset
  NodeStarters.swift           the five built-in starter graphs
  ModelMaps.swift              per-material position(texels)/normal/curvature/AO/island maps
  CurvatureBaker.swift         curvature bake
  NodeGPU.swift                compute pipeline cache, NodeParams packing
  NodeEvaluator.swift          per-layer GPU evaluation, output pack, readback
  NodeLayerManager.swift       when node layers re-evaluate; inputs for evaluators
  NodeKernels.metal            one kernel per node kind + pack/thumbnail kernels
Sources/App/Nodes/
  NodeWorkspace.swift          full-screen overlay, top bar, undo, Done
  GraphCanvas.swift            pan/zoom canvas, wires, node views, wiring gestures
  NodeCard.swift               floating settings card, expose stars, ramp editor
  NodeLibrary.swift            searchable add-node list
  NodePreviewWindow.swift      floating draggable/resizable model preview
  NodePresetPicker.swift       add-layer list: Empty / starters / My presets
  ExposedParams.swift          exposed-parameter controls for the layer settings panel
Tests/
  NodeGraphTests.swift, NodeDependencyTests.swift, NodeProjectTests.swift,
  NodePresetTests.swift, ModelMapsTests.swift, NodeGPUTests.swift, NodeSchedulingTests.swift
```

---

### Task 1: Graph model, catalog, sockets

**Files:**
- Create: `Sources/Nodes/NodeValue.swift`, `Sources/Nodes/NodeCatalog.swift`, `Sources/Nodes/NodeGraph.swift`
- Modify: `project.yml` (add `Sources/Nodes` if sources are listed explicitly)
- Test: `Tests/NodeGraphTests.swift`

**Interfaces:**
- Produces:
  - `enum SocketType: String, Codable { case value, vector, color }`
  - `struct RampStop: Codable, Equatable { var position: Float; var color: SIMD4<Float> }`
  - `enum NodeValue: Codable, Equatable { case float(Float), int(Int), bool(Bool), color(SIMD4<Float>), vector(SIMD3<Float>), option(String), ramp([RampStop]), layer(UUID?), palette(name: String, colors: [SIMD4<Float>])?, image(UUID?) }` — written `case palette(PaletteCopy?)` with `struct PaletteCopy: Codable, Equatable { var name: String; var colors: [SIMD4<Float>] }`; `nil` means "Active palette" (live); a chosen palette's colors are copied in so presets look the same on any device.
  - `enum SocketConvert { static func convert(_ v: SIMD4<Float>, from: SocketType, to: SocketType) -> SIMD4<Float> }` — value→color/vector: (v,v,v,1); color→value: Rec.709 luminance; vector→value: mean of xyz; color↔vector: rgb↔xyz. Values travel as float4 everywhere (value in .x).
  - `enum NodeCategory: String, CaseIterable { case inputs, generators, math, adjust, output }`
  - `enum NodeKind: String, Codable, CaseIterable` — raw values are the stable names saved to disk: `uv, position, texel, normal, curvature, ambientOcclusion, islandID, layerInput, everythingBelow, value, color, image, noise, cells, whiteNoise, linearGradient, radialGradient, angularGradient, shape, bricks, checker, stripes, splatter, math, vectorMath, mapRange, clamp, splitColor, combineColor, blend, levels, colorRamp, invert, hsvAdjust, threshold, transform, warp, blur, edgeDetect, posterize, snapToPalette, dither, output`
  - `struct SocketSpec { let name: String; let type: SocketType }`, `struct ParamSpec { let name: String; let label: String; let defaultValue: NodeValue; let range: ClosedRange<Float>?; let options: [String] }`
  - `struct NodeSpec { let kind: NodeKind; let label: String; let category: NodeCategory; let inputs: [SocketSpec]; let outputs: [SocketSpec]; let params: [ParamSpec] }`, `extension NodeKind { var spec: NodeSpec }`
  - `struct GraphNode: Codable, Identifiable, Equatable { var id: UUID; var kind: NodeKind; var position: SIMD2<Float>; var params: [String: NodeValue]; var exposed: Set<String> }` with `func value(_ name: String) -> NodeValue` (param or spec default)
  - `struct NodeLink: Codable, Equatable, Hashable { var from: UUID; var fromSocket: String; var to: UUID; var toSocket: String }`
  - `struct NodeGraph: Codable, Equatable { var nodes: [GraphNode]; var links: [NodeLink]; var images: [UUID: Data] }` with `static func empty() -> NodeGraph` (one Output node at (0,0)), `mutating func add(_ kind: NodeKind, at: SIMD2<Float>) -> UUID`, `mutating func connect(_ link: NodeLink) throws` (`NodeGraphError.cycle`, `.unknownSocket`, `.sameNode`; replaces any existing link into `to/toSocket`), `mutating func disconnect(to: UUID, socket: String)`, `mutating func remove(_ id: UUID)`, `var outputNode: GraphNode?`, `func evaluationOrder() -> [UUID]` (only nodes that reach Output, dependencies first; empty if no Output), `func link(into: UUID, socket: String) -> NodeLink?`, `func downstream(of: UUID) -> Set<UUID>` (includes itself).
  - Output node: only one per graph — `add(.output, …)` when one exists returns the existing id.

Socket names per kind (from the spec's node list; the implementer writes `spec` from this table):

| Kind | Inputs | Outputs | Params (default) |
|---|---|---|---|
| uv, position, texel, normal | — | Vector | — |
| curvature, ambientOcclusion, islandID | — | Value | — |
| layerInput | — | Color, Roughness, Metal, Opacity, Height, Emissive, AO, Coverage | layer `.layer(nil)` |
| everythingBelow | — | same 7 channels + Coverage | — |
| value / color | — | Value / Color | value 0.5 / color (0.5,0.5,0.5,1) |
| image | Vector "Coords" | Color, Alpha | image `.image(nil)`, tile `true` |
| noise | Coords | Value | scale 8, octaves 3, roughness 0.5, seed 0 |
| cells | Coords | Distance, Cell | scale 8, jitter 1, seed 0 |
| whiteNoise | — | Value | seed 0 |
| linear/radial/angularGradient | Coords | Value | angle 0 (linear), center (0.5,0.5,0) (radial/angular) |
| shape | Coords | Value | shape option `square/circle/polygon/star/ring`, size 0.5, sides 5, rotation 0 |
| bricks | Coords | Value, Cell | columns 4, rows 8, mortar 0.05, offset 0.5, seed 0 |
| checker / stripes | Coords | Value | count 8 / count 8, angle 0 |
| splatter | Coords, Value "Pattern" | Value | count 32, scale 0.1, scaleJitter 0.5, rotationJitter 1, valueJitter 0.5, shape option, seed 0 |
| math | Value A, Value B | Value | op option `add…smoothstep` (12, spec order), b 0.5 |
| vectorMath | Vector A, Vector B | Vector, Value | op option `add/multiply/dot/length/normalize` |
| mapRange | Value | Value | fromMin 0, fromMax 1, toMin 0, toMax 1 |
| clamp | Value | Value | min 0, max 1 |
| splitColor | Color | R, G, B, A | — |
| combineColor | R, G, B, A | Color | — |
| blend | Color A, Color B, Value "Factor" | Color | mode `BlendMode` raw as option, factor 1 |
| levels | Color | Color | inLow 0, inHigh 1, gamma 1, outLow 0, outHigh 1 |
| colorRamp | Value | Color | ramp: black@0 → white@1 |
| invert | Color | Color | — |
| hsvAdjust | Color | Color | hue 0, saturation 1, value 1 |
| threshold | Value | Value | threshold 0.5 |
| transform | Color | Color | offset (0,0,0), rotation 0, scale 1, tile true |
| warp | Color, Vector "Direction" | Color | amount 4 (texels) |
| blur | Color | Color | radius 1 (range 1…4) |
| edgeDetect | Value | Value | width 1 |
| posterize | Color | Color | steps 4 |
| snapToPalette | Color | Color | palette `.palette(nil)` (Active palette) |
| dither | Value | Value | pattern option = `DitherPattern` raw values |
| output | Color, Roughness, Metal, Opacity, Height, Emissive, AO, Mask | — | — |

- [ ] **Step 1: Write the failing tests** in `Tests/NodeGraphTests.swift`:

```swift
func testEmptyGraphHasOneOutput() { XCTAssertEqual(NodeGraph.empty().nodes.map(\.kind), [.output]) }
func testConnectReplacesExistingInput() {
    var g = NodeGraph.empty(); let out = g.outputNode!.id
    let a = g.add(.value, at: .zero), b = g.add(.value, at: .zero)
    try g.connect(NodeLink(from: a, fromSocket: "Value", to: out, toSocket: "Roughness"))
    try g.connect(NodeLink(from: b, fromSocket: "Value", to: out, toSocket: "Roughness"))
    XCTAssertEqual(g.links.count, 1); XCTAssertEqual(g.links[0].from, b)
}
func testConnectRejectsCycle() {
    var g = NodeGraph.empty()
    let m1 = g.add(.math, at: .zero), m2 = g.add(.math, at: .zero)
    try g.connect(NodeLink(from: m1, fromSocket: "Value", to: m2, toSocket: "A"))
    XCTAssertThrowsError(try g.connect(NodeLink(from: m2, fromSocket: "Value", to: m1, toSocket: "A")))
    XCTAssertThrowsError(try g.connect(NodeLink(from: m1, fromSocket: "Value", to: m1, toSocket: "B")))
}
func testUnknownSocketRejected() // connect to "Nope" throws .unknownSocket
func testEvaluationOrderDependenciesFirstAndOnlyReachable() // noise→colorRamp→Output.Color plus an unconnected value node: order == [noise, ramp, output]
func testRemoveNodeRemovesLinks() // remove ramp: links touching it gone, order == [output]
func testGraphWithoutOutputEvaluatesEmpty() // remove output → evaluationOrder().isEmpty
func testSecondOutputReturnsExisting() // add(.output) returns outputNode!.id, nodes.count unchanged
func testConversions() {
    XCTAssertEqual(SocketConvert.convert(SIMD4(0.5,0,0,0), from: .value, to: .color), SIMD4(0.5,0.5,0.5,1))
    XCTAssertEqual(SocketConvert.convert(SIMD4(1,1,1,1), from: .color, to: .value).x, 1, accuracy: 1e-4)
    XCTAssertEqual(SocketConvert.convert(SIMD4(0.3,0.6,0.9,0), from: .vector, to: .value).x, 0.6, accuracy: 1e-4)
}
func testEveryKindHasSpecAndStableRawValue() // every case: spec.kind == kind; NodeKind(rawValue: k.rawValue) == k; output has 8 inputs in the Global Constraints order
func testGraphCodableRoundTrip() // graph with params, exposed, links, one image Data → encode/decode equal
func testDownstream() // downstream(of: noise) == [noise, ramp, output]
```

- [ ] **Step 2: Push and run CI**; Expected: Test step fails to compile (types missing).
- [ ] **Step 3: Implement** the three files per Interfaces. Cycle check: DFS from `link.from` upstream; reject if it reaches `link.to`.
- [ ] **Step 4: Push and run CI**; Expected: NodeGraphTests all pass, existing 54 still pass.
- [ ] **Step 5: Commit** `M8: node graph model, catalog and socket conversion`.

---

### Task 2: Node layers in the layer tree; dependencies and loops

**Files:**
- Create: `Sources/Nodes/NodeDependencies.swift`
- Modify: `Sources/Model/Layer.swift` (LayerNode), `Sources/Model/PaintDocument.swift` (paintBlockReason)
- Test: `Tests/NodeDependencyTests.swift`

**Interfaces:**
- Consumes: `NodeGraph`, `NodeKind.layerInput`, `.everythingBelow`, `.image`.
- Produces:
  - `LayerNode.nodeGraph: NodeGraph?` (memberwise position: **last stored property**, after `adjustment`), `var isNodeLayer: Bool`, `static func nodeLayer(name: String, graph: NodeGraph, width: Int, height: Int) -> LayerNode` (images: empty `PixelImage` for all 7 channels, `enabledChannels` = channels connected to Output, no mask). `duplicated` copies the graph with fresh node ids remapped in links and exposed keys.
  - `enum NodeDependencies`:
    - `static func directReads(of layerID: UUID, in layers: [LayerNode]) -> Set<UUID>` — layer ids its Layer input nodes name, plus (if it has an Everything below node) every layer below it within its parent; groups include their descendants.
    - `static func readable(for layerID: UUID, in layers: [LayerNode]) -> Set<UUID>` — all layers except: itself, its ancestor groups, and any layer whose transitive reads include `layerID`.
    - `static func unresolvedInputs(_ graph: NodeGraph, in layers: [LayerNode]) -> [UUID]` — node ids of Layer input nodes with nil or missing layer, and Image nodes with nil or missing image data.
  - `LayerNode.isNodeLayer` makes `paintBlockReason()` return `"This is a node layer. Paint its mask, or open it to edit nodes."` when not editing the mask (and the mask-less case returns the existing "Add a mask…" text).

- [ ] **Step 1: Failing tests:**

```swift
func testReadableExcludesSelfAndAncestors()        // group G{ N(node layer), P }: readable(N) excludes N and G, includes P
func testReadableExcludesLayersThatReadUs()        // A (node) reads B (node) via layer input; readable(B) excludes A
func testEverythingBelowCountsAsDependency()       // stack [A(node, everythingBelow), B(node)] (A on top): readable(B) excludes A
func testMissingLayerInputIsUnresolved()           // layer input naming a random UUID → unresolvedInputs contains that node
func testUnassignedLayerInputIsUnresolved()        // .layer(nil) → unresolved
func testImageNodeWithoutDataIsUnresolved()
func testDuplicateRemapsNodeIDs()                  // duplicated graph: no node id shared with original; links count equal and valid
func testNodeLayerBlocksPaintingButNotMask()       // PaintDocument with a node layer active: block reason text exact; editingMask with mask → nil
```

- [ ] **Step 2: CI**; Expected: compile failure.
- [ ] **Step 3: Implement.** Every existing `LayerNode(...)` memberwise call keeps compiling because `nodeGraph` is last and defaulted to nil.
- [ ] **Step 4: CI**; Expected: pass.
- [ ] **Step 5: Commit** `M8: node layers in the layer tree, dependency and loop rules`.

---

### Task 3: Project format v3

**Files:**
- Modify: `Sources/Model/ProjectFile.swift`, `Sources/Model/PixelImage.swift`
- Test: `Tests/NodeProjectTests.swift`

**Interfaces:**
- Consumes: `LayerNode.nodeGraph`.
- Produces:
  - `ProjectFile.version = 3`; `LayerRec.nodeGraph: NodeGraph?` (optional, absent in v1/v2).
  - Decoding a graph drops nodes whose `kind` raw value is unknown, and every link touching them (custom `init(from:)` on `GraphNode` container: decode nodes as `[FailableNode]`). This lives in `NodeGraph`'s decoder so presets get it too.
  - `PixelImage.replacePixels(_ bytes: [UInt8])` — same size required (precondition), marks the whole image dirty, bumps `revision`.

- [ ] **Step 1: Failing tests:**

```swift
func testV3RoundTripKeepsGraphAndResultPixels()  // LayerRec JSON level, like the v2 test: nodeGraph equal after encode/decode
func testV2ProjectStillLoads()                   // existing v2 JSON fixture string (copy from ProjectMigrationTests style) decodes, nodeGraph nil
func testUnknownNodeKindIsDropped()              // JSON graph with a node kind "futureThing" linked to Output → decodes; that node and its link gone
func testReplacePixelsBumpsRevision()            // revision increases, get(0,0) returns new bytes
```

- [ ] **Step 2: CI**; Expected: fail.
- [ ] **Step 3: Implement.** Encoder writes `nodeGraph` only for node layers.
- [ ] **Step 4: CI**; Expected: pass.
- [ ] **Step 5: Commit** `M8: project format v3 with node graphs`.

---

### Task 4: Presets and starters

**Files:**
- Create: `Sources/Nodes/NodePresets.swift`, `Sources/Nodes/NodeStarters.swift`
- Test: `Tests/NodePresetTests.swift`

**Interfaces:**
- Consumes: `NodeGraph`, `NodeKind`.
- Produces:
  - `struct NodePreset: Codable, Identifiable, Equatable { var id: UUID; var name: String; var graph: NodeGraph; var builtIn: Bool }`
  - `enum NodePresetStore { static var directory: URL; static func load() -> [NodePreset]; static func save(_ p: NodePreset) throws; static func delete(_ id: UUID) }` — one JSON file per preset in `Application Support/NodePresets/`; built-ins are never written or deleted (`delete` ignores them).
  - `extension NodePreset { func graphForNewLayer() -> NodeGraph }` — copy with fresh node ids and every `.layer(_)` param set to `.layer(nil)` (unassigned). Images kept.
  - `enum NodeStarters { static let all: [NodePreset] }` — five `builtIn` presets with fixed UUIDs: "Edge wear", "Crevice dirt", "Moss on top faces", "Per-island color variation", "Pixel noise". Wiring (each exposes the params in brackets):
    - Edge wear: Curvature → Levels(inLow 0.55, inHigh 0.7) ⊗ Noise(Position, scale 6) via Math multiply → Threshold → Output.Mask; Color constant (light steel) → Output.Color; Value 0.35 → Roughness. [threshold, noise scale, color]
    - Crevice dirt: Curvature → Invert → Levels(0.55…0.75) ⊗ AO-inverted → Output.Mask; dark brown Color → Color; 0.9 → Roughness. [levels inLow, color]
    - Moss on top faces: Normal → Split (vector→color) G channel → Map range(0.5…0.9 → 0…1) ⊗ Noise(Position, scale 10) → Threshold → Mask; Color ramp (two greens) on noise → Color; 0.95 → Roughness. [threshold, scale, ramp]
    - Per-island color variation: Island ID → Color ramp (narrow tan range) → Color; Mask unconnected. [ramp]
    - Pixel noise: White noise → Posterize(4) → Color ramp → Color. [steps, ramp]

- [ ] **Step 1: Failing tests:**

```swift
func testSaveLoadDelete()                 // temp directory override; save → load contains; delete → gone
func testBuiltInsCannotBeDeleted()         // delete(starter.id) → still in NodeStarters.all, nothing on disk
func testGraphForNewLayerUnassignsLayers() // preset with layer input .layer(X) → .layer(nil); node ids differ from preset's
func testStartersAreValidGraphs()          // each starter: has Output, evaluationOrder non-empty, every exposed key names an existing node+param
```

- [ ] **Step 2: CI**; Expected: fail. **Step 3: Implement** (`directory` overridable for tests: `static var directoryOverride: URL?`). **Step 4: CI**; Expected: pass.
- [ ] **Step 5: Commit** `M8: node presets and built-in starters`.

---

### Task 5: Model maps and curvature bake

**Files:**
- Create: `Sources/Nodes/ModelMaps.swift`, `Sources/Nodes/CurvatureBaker.swift`
- Modify: `Sources/Model/PaintDocument.swift` (cache), `Sources/Paint/AOBaker.swift` only if a values-only entry is needed
- Test: `Tests/ModelMapsTests.swift`

**Interfaces:**
- Consumes: `PositionMap(mesh:materialIndex:width:height)`, `positions`, `normals`, `covered`, `islands`, `texelWorldSize`, `forEachCandidate(near:radius:_:)`; `AOBaker.bake(mesh:positionMap:levels:)`.
- Produces:
  - `struct ModelMapData { let width, height: Int; var positionTexels: [SIMD3<Float>]; var normals: [SIMD3<Float>]; var curvature: [Float]; var ao: [Float]; var island: [Float]; var covered: [Bool] }` with `static func build(mesh: MeshData, positionMap: PositionMap) -> ModelMapData` (CPU, background-safe).
  - `ModelMapData.islandValue(_ id: Int32) -> Float` — deterministic hash of the island id to 0…1 (−1 → 0).
  - `enum CurvatureBaker { static func bake(_ pm: PositionMap) -> [Float] }` — for each covered texel: over neighbors within `2.5 × texelWorldSize` (spatial search, so it crosses UV seams), average `dot(n_j − n_i, normalize(p_j − p_i))`; curvature = clamp(0.5 + 0.5 × avg × 2, 0, 1); uncovered = 0.5. Convex edges > 0.5, concave < 0.5, flat = 0.5.
  - `final class ModelMaps` (GPU side, built by Task 6's `NodeGPU`): textures `position` (rgba32Float), `normal` (rgba16Float), `scalar` (rgba16Float: r curvature, g AO, b island, a covered).
  - `PaintDocument.modelMaps(for material: Int, completion: @escaping (ModelMapData) -> Void)` — cached per material; invalidated when mesh, UVs or texture size change (same places that drop the position map cache), and by `rebakeModelMaps()`.

- [ ] **Step 1: Failing tests** (build a unit cube `MeshData` with a simple 6-island UV layout in the test helper):

```swift
func testPositionIsInTexels()            // for one covered texel: positionTexels == positions / texelWorldSize
func testCurvatureFlatFaceIsHalf()       // a texel at a face center: |c − 0.5| < 0.05
func testCurvatureCubeEdgeIsConvex()     // a texel touching a cube edge: c > 0.6
func testIslandValueDeterministic()      // same id → same value; ids 0 and 1 differ; −1 → 0
func testUncoveredTexelsAreNeutral()     // covered == false → curvature 0.5
```

- [ ] **Step 2: CI** fail → **Step 3: Implement** → **Step 4: CI** pass.
- [ ] **Step 5: Commit** `M8: model maps and curvature bake for node inputs`.

---

### Task 6: GPU evaluator core, inputs, math and output

**Files:**
- Create: `Sources/Nodes/NodeGPU.swift`, `Sources/Nodes/NodeEvaluator.swift`, `Sources/Nodes/NodeKernels.metal`
- Test: `Tests/NodeGPUTests.swift`

**Interfaces:**
- Consumes: `NodeGraph.evaluationOrder()`, `link(into:socket:)`, `GraphNode.value(_:)`, `ModelMapData`, `SocketConvert` rules (mirrored in Metal).
- Produces:
  - `final class NodeGPU { static let shared: NodeGPU?; static var isAvailable: Bool; func pipeline(_ kind: NodeKind) -> MTLComputePipelineState?; let device: MTLDevice; let queue: MTLCommandQueue }` — creates its own device/queue/library (`makeDefaultLibrary(bundle: Bundle(for: NodeGPU.self))`), so it works while the app skips GPU setup in tests. Kernel name = `"node_" + kind.rawValue`.
  - `struct NodeParams` (Swift + Metal, identical layout): `float4 f[8]; int4 i[2]; uint4 info` (`info.x` width, `info.y` height, `info.z` input mask bits, `info.w` seed). `static func pack(_ node: GraphNode) -> NodeParams` — each kind's params map to fixed slots in spec order (floats/vectors/colors to `f`, ints/bools/options to `i` as indices into `ParamSpec.options`). Unit-tested on CPU.
  - Every kernel signature: `kernel void node_<kind>(texture2d<float, access::read> in0 [[texture(0)]] … in3 [[texture(3)]], texture2d<float, access::write> out0 [[texture(4)]], out1 [[texture(5)]], texture2d<float, access::read> position [[texture(6)]], normal [[texture(7)]], scalar [[texture(8)]], constant NodeParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]])`. Unconnected inputs bind a 1×1 texture holding the socket's default; `info.z` bit k = input k connected. Values are float4 (value in .x); conversion happens on the CPU side by choosing a tiny conversion kernel `node_convert` (params: from/to type) inserted when socket types differ.
  - `final class NodeEvaluator` (one per node layer): `init(width: Int, height: Int)`; `func evaluate(graph: NodeGraph, inputs: NodeInputs, dirty: Set<UUID>, commands: MTLCommandBuffer) -> Bool` (false when nothing to do); per-node output textures `rgba16Float` (Position uses rgba32Float), reused while size/graph structure is unchanged; `func outputBytes(completion: @escaping ([Channel: [UInt8]], [UInt8]) -> Void)` — after `node_output_pack` writes 7 rgba8 channel textures, blits them to shared buffers and returns bytes on the main queue (second array = coverage, for the layer row badge/thumbnail).
  - `struct NodeInputs { var maps: ModelMaps?; var layer: (UUID) -> [Channel: MTLTexture]?; var below: [Channel: MTLTexture]; var images: [UUID: MTLTexture]; var palette: [SIMD4<Float>] }`.
  - `node_output_pack`: for each channel c connected: rgb = input value (color for Color/Emissive, value broadcast for the rest), alpha = Mask (or 1) × covered; channels not connected: not written (Task 9 leaves those images transparent and drops them from `enabledChannels`). Uncovered texels: alpha 0.
  - Kernels in this task: `uv, position, texel, normal, curvature, ambientOcclusion, islandID, layerInput, everythingBelow, value, color, math, vectorMath, mapRange, clamp, splitColor, combineColor, blend, convert, output_pack, thumbnail` (thumbnail: nearest downsample to 48×48 rgba8). `blend` uses the existing Metal `blendColor(mode, cb, cs, isColor)` — move it to a shared header `Sources/Render/BlendCommon.h` included by both `.metal` files.
  - Missing layer / unassigned / missing image: input treated as unconnected (transparent black for layer channels, coverage 0).

- [ ] **Step 1: Failing tests** (`NodeGPUTests`):

```swift
func testPackMathParams()                         // math op "multiply" → i[0].x == index of "multiply"; b → f[0].x
func testPackOutputHasNoParams()
func testMathMultiplyOnGPU() throws {             // XCTSkipUnless(NodeGPU.isAvailable); 4×4: Value 0.5 × Value 0.5 → Output.Roughness; outputBytes roughness r ≈ 64 (±1)
}
func testOutputPackLeavesUncoveredTransparent()   // maps with covered false at (0,0): alpha 0 there, 255 elsewhere
func testEvaluatorTreatsMissingLayerAsEmpty()     // layer input naming an unknown id → Color channel alpha 0 everywhere, no crash
func testMaskSocketSetsCoverageNotOpacityChannel() // Mask 0.5, Opacity unconnected → Color alpha ≈128; Opacity channel not in result
```

- [ ] **Step 2: CI** fail → **Step 3: Implement** → **Step 4: CI**: CPU tests pass; GPU tests pass or report skipped (record which in the ledger).
- [ ] **Step 5: Commit** `M8: GPU node evaluator, inputs, math and output kernels`.

---

### Task 7: Generator kernels

**Files:** Modify `Sources/Nodes/NodeKernels.metal`, `Sources/Nodes/NodeGPU.swift` (pack slots); Test `Tests/NodeGPUTests.swift`

**Interfaces:**
- Consumes: Task 6 kernel signature and `NodeParams`.
- Produces kernels `noise, cells, whiteNoise, linearGradient, radialGradient, angularGradient, shape, bricks, checker, stripes, splatter`.
  - Coordinates: if Coords connected, read it; else UV (`(gid + 0.5) / size`). Scale semantics: with UV coords, `scale` = repeats across the texture; with Position coords (texels), `scale` = feature size in texels — the kernel divides by scale. The CPU side sets `info`/`i[1].w = 1` when the Coords link comes from a Position node (directly or through Transform) so the kernel knows which.
  - Randomness: integer hash `pcg3d(uint3)` seeded by `info.w`; white noise hashes the texel coordinate; deterministic per seed.
  - Noise: value-gradient noise in 3D (works for Position) with octaves/roughness; output 0…1.
  - Cells: 3D Voronoi, Distance (to nearest point, normalized) and Cell (hash of cell id 0…1); jitter 0…1.
  - Splatter: on a jittered grid of ⌈√count⌉² cells in UV space, each cell places one instance with random offset/rotation/scale/value; draws the built-in shape or samples Pattern input in instance space; output = max over the 3×3 neighbor cells.
  - Shape: SDF in −0.5…0.5 local space, hard edge (≥ 0 → 1) — no anti-aliasing.

- [ ] **Step 1: Failing tests:**

```swift
func testPackNoiseParams()             // scale/octaves/roughness/seed slots
func testWhiteNoiseDeterministic() throws   // GPU: same seed twice → identical bytes; different seed → differs
func testCheckerAlternates() throws         // 8×8, count 8: texel (0,0) and (1,0) differ, (0,0) and (2,0) equal
func testShapeHasHardEdges() throws         // circle: every output byte is 0 or 255
```

- [ ] **Step 2–4:** CI fail → implement → CI pass/skip.
- [ ] **Step 5: Commit** `M8: generator node kernels`.

---

### Task 8: Adjust kernels and image node

**Files:** Modify `Sources/Nodes/NodeKernels.metal`, `Sources/Nodes/NodeGPU.swift`; Test `Tests/NodeGPUTests.swift`

**Interfaces:**
- Produces kernels `levels, colorRamp, invert, hsvAdjust, threshold, transform, warp, blur, edgeDetect, posterize, snapToPalette, dither, image`.
  - colorRamp: up to 16 stops passed as interleaved pairs in `constant float4* stops [[buffer(1)]]` (`stops[2k] = color`, `stops[2k+1].x = position`), sorted by position; linear interpolation between stops, clamped outside.
  - snapToPalette: palette colors in `buffer(1)` (count in `i[0].x`), nearest by RGB distance; `palette(nil)` → active palette at evaluation time (`NodeInputs.palette`; no active palette → pass-through), else the colors stored in the node.
  - dither: reproduce `DitherPattern.covers(x, y, amount:)` exactly (port its table to Metal; values ≥ threshold → 1).
  - blur: box blur radius 1…4, clamp-to-edge; edgeDetect: max abs difference to 4-neighbors ≥ 1/255 → 1, width = dilation steps.
  - transform/warp: integer texel offsets after rotation/scale, sampled nearest; `tile` wraps, else clamp.
  - image: texture from `NodeInputs.images[id]`, nearest, Coords or UV, tile/clamp.
  - HSV math matches `Adjustment.rgbToHsv/hsvToRgb`.

- [ ] **Step 1: Failing tests:**

```swift
func testPackRampStops()                  // 3-stop ramp → buffer bytes contain the 3 colors in position order
func testDitherMatchesCPU() throws        // GPU dither of a 0.5 field vs DitherPattern.checker.covers for each texel of 8×8
func testPosterizeSteps() throws          // gradient through posterize(4) → ≤ 4 distinct values
func testSnapToPaletteUsesOnlyPaletteColors() throws
```

- [ ] **Step 2–4:** CI fail → implement → CI pass/skip.
- [ ] **Step 5: Commit** `M8: adjust node kernels and image node`.

---

### Task 9: Node layer manager (when and with what node layers evaluate)

**Files:**
- Create: `Sources/Nodes/NodeLayerManager.swift`
- Modify: `Sources/Model/PaintDocument.swift`, `Sources/Model/PaintDocument+Tools.swift`, `Sources/Render/Compositor.swift` (layer/group/below textures for inputs)
- Test: `Tests/NodeSchedulingTests.swift`

**Interfaces:**
- Consumes: `NodeEvaluator`, `NodeInputs`, `NodeDependencies.directReads`, `PaintDocument.modelMaps(for:completion:)`, `PixelImage.replacePixels`, `revision`.
- Produces:
  - `final class NodeLayerManager` owned by `PaintDocument` as `let nodes = NodeLayerManager()`:
    - `func markGraphChanged(layer: UUID, nodes changed: Set<UUID>)` — that layer re-evaluates `downstream(of:)` the changed nodes.
    - `func sourcesChanged(material: Int, layers: Set<UUID>)` — every node layer whose `directReads` intersect (transitively) re-evaluates fully.
    - `func sizeChanged(material: Int)` — drop evaluators of that material, re-evaluate all its node layers.
    - `func pending(material: Int) -> [UUID]` (testable) and `func tick(_ doc: PaintDocument, commands: MTLCommandBuffer)` called from `prepareFrame` — evaluates pending layers in dependency order (a node layer that reads another runs after it), at most every 0.25 s while `doc.strokeInProgress` is true (new `@Published private(set) var strokeInProgress: Bool` on `PaintDocument`, set by both canvases at stroke begin and cleared in `strokeEnded()`), immediately otherwise; skips layers inside hidden groups (they stay pending until visible); on readback, `replacePixels` each channel image, sets `enabledChannels` to connected channels ∪ already-on chips the user hasn't turned off, `compositeDirty = true`, redraw.
    - Pure dirty logic split into `struct NodeSchedule` (no GPU) for tests.
  - Inputs: Layer input of a paint layer → its `images[ch].gpuTexture()`; of a group → `Compositor.shared.composeLayer(_ group: LayerNode, channel:, commands:) -> MTLTexture` (new, uses existing `compose`); Everything below → `Compositor.shared.composeBelow(_ layerID: UUID, in: PaintMaterial, channel:, commands:) -> MTLTexture` (layers beneath within its parent, composited like the parent would).
  - Hooks: `strokeEnded`/live stroke ticks and `editLayers` → `sourcesChanged` with the active layer; undo/redo → `sourcesChanged` with all layers of the material; texture resize/auto-UV/model import → `sizeChanged`; opening a project → node layers are **not** re-evaluated until a source changes (saved pixels are shown).
  - `PaintDocument.addNodeLayer(from preset: NodePreset?)` — `nil` = empty graph; inserts above the active layer, selects it, warns via the row badge if `unresolvedInputs` non-empty.
  - `PaintDocument.setNodeGraph(_ graph: NodeGraph, layer: UUID, changed: Set<UUID>, undoable: Bool)`.

- [ ] **Step 1: Failing tests** (pure `NodeSchedule`):

```swift
func testEditingSourceMarksReaders()           // N reads P; sourcesChanged([P]) → pending == [N]
func testChainedNodeLayersRunInOrder()         // N2 reads N1 reads P; sourcesChanged([P]) → order [N1, N2]
func testHidingSourceDoesNotMarkReaders()      // visibility change produces no pending
func testHiddenGroupLayerStaysPending()        // N in hidden group: tick evaluates nothing, still pending; after unhide → evaluated
func testResizeMarksNodeLayersDirty()          // sizeChanged → all node layers of material pending, evaluators dropped
func testStrokeThrottle()                      // two ticks 0.1 s apart during a stroke → one evaluation
```

- [ ] **Step 2–4:** CI fail → implement → CI pass.
- [ ] **Step 5: Commit** `M8: node layer scheduling and inputs`.

---

### Task 10: Node workspace UI

**Files:**
- Create: `Sources/App/Nodes/NodeWorkspace.swift`, `GraphCanvas.swift`, `NodeCard.swift`, `NodeLibrary.swift`
- Modify: `Sources/App/PixelPaintApp.swift` (overlay), `Sources/Model/PaintDocument.swift` (`@Published var editingNodeLayer: UUID?`, open/close)
- Test: `Tests/NodeGraphTests.swift` (workspace undo model)

**Interfaces:**
- Consumes: `NodeGraph` ops, `NodeKind.spec`, `PaintDocument.setNodeGraph`, evaluator per-node thumbnails (`NodeEvaluator.thumbnail(for: UUID) -> CGImage?`, refreshed after each evaluation).
- Produces:
  - `PaintDocument.openNodeWorkspace(_ layer: UUID)` (stores `nodeOpenSnapshot = LayerSnapshot(...)`), `closeNodeWorkspace()` — if the graph differs from the snapshot's, pushes `nodeOpenSnapshot` onto the painter undo stack (one step) and refreshes undo state.
  - `struct GraphHistory { mutating func record(_ g: NodeGraph); mutating func undo() -> NodeGraph?; mutating func redo() -> NodeGraph?; var canUndo: Bool; var canRedo: Bool }` — workspace-only, discarded on close; capped at 100.
  - Layout per spec: top bar `‹ Done`, layer name, `+ Node`, `Save preset`, `Preview` toggle, `⋯` (Re-bake model maps, Fit, Delete selection). Canvas: dotted background, two-finger pan/pinch (scale 0.25…3), one-finger double-tap on empty space fits; long-press empty space or `+ Node` opens `NodeLibrary` (searchable, sections = `NodeCategory`) and drops the node at the press point (or canvas center). Node view: header colored by category, 48 pt pixel thumbnail (`.interpolation(.none)`), input dots left, output dots right, orange outline when in `unresolvedInputs`. Drag from an output dot draws a live wire; release over an input dot connects (errors → toast "That would make a loop."); drag starting on a connected input dot detaches that wire. Tap node selects and opens `NodeCard`; drag node moves (records history at drag end). Context menu: Duplicate, Delete (Output has no Delete).
  - `NodeCard`: one control per `ParamSpec` (slider with range, stepper for ints, toggle, picker for options, color well, ramp editor with tap-to-add / drag / long-press-delete stops, layer picker listing `NodeDependencies.readable` and greying the rest, palette picker "Active palette" + palettes, image picker via `.fileImporter` storing PNG data in `graph.images`). A star button per param toggles `exposed` (key `"<nodeUUID>/<param>"`).
  - Two-finger tap / ⌘Z / ⇧⌘Z inside the workspace act on `GraphHistory`, not the painter.

- [ ] **Step 1: Failing tests:**

```swift
func testGraphHistoryUndoRedo()        // record g0,g1,g2 → undo → g1, undo → g0, redo → g1
func testGraphHistoryCap()             // 150 records → only 100 undoable
func testCloseWithoutChangesAddsNoUndoStep() // PaintDocument: open, close → canUndo unchanged
func testCloseWithChangesAddsOneUndoStep()   // open, setNodeGraph(undoable:false) twice, close → one painter undo restores original graph
```

- [ ] **Step 2–4:** CI fail → implement → CI pass.
- [ ] **Step 5: Commit** `M8: node workspace`.

---

### Task 11: Preview window, inspect-a-step, layers panel integration

**Files:**
- Create: `Sources/App/Nodes/NodePreviewWindow.swift`, `NodePresetPicker.swift`, `ExposedParams.swift`
- Modify: `Sources/Render/ViewportView.swift` (override texture), `Sources/App/LayersPanel.swift`, `Sources/App/LayerThumbnail.swift`, `Sources/App/PixelPaintApp.swift`

**Interfaces:**
- Consumes: Task 9 `addNodeLayer(from:)`, Task 10 `openNodeWorkspace`, `NodePresetStore`, `NodeStarters.all`, `NodeEvaluator` per-node textures.
- Produces:
  - Preview: a second `ViewportView` instance (`ViewportRepresentable`) inside a floating, draggable, corner-resizable rounded window (default 30 % width, bottom-right), with a Model/UV segmented switch; hidden by the `Preview` toggle; position/size remembered in `@AppStorage("nodes.preview")`.
  - Inspect a step: `PaintDocument.nodeInspect: (layer: UUID, node: UUID)?`; tapping a node's thumbnail toggles it; the preview (only) draws the model unlit with that node's texture (`ViewportView.overrideTexture: MTLTexture?` → `mesh_override_fragment`, nearest, value broadcast to gray).
  - Layers panel: add-layer menu gets "Node layer…" → `NodePresetPicker` sheet (Empty, Starters, My presets; long-press My preset → Delete). Node layer row: node badge (`point.3.connected.trianglepath.dotted`), orange warning badge when `unresolvedInputs` non-empty, double-tap thumbnail opens the workspace (name double-tap still renames). Context menu: "Edit nodes", "Save as node preset…" (alert with name field → `NodePresetStore.save`).
  - Layer settings for a node layer: an "Edit nodes" button, then `ExposedParams` above opacity — one control per exposed key, labeled "<node label> · <param label>"; a drag records one painter undo step at drag start (`setNodeGraph(…, undoable: true)` once, then `undoable: false` while dragging) and calls `markGraphChanged`.

- [ ] **Step 1: Failing test:**

```swift
func testExposedParamDragIsOneUndoStep() // PaintDocument: change exposed value 3× within one drag (begin/end API) → one undo restores the original value
```

- [ ] **Step 2–4:** CI fail → implement → CI pass.
- [ ] **Step 5: Commit** `M8: node preview, inspect, presets in the layers panel`.

---

### Task 12: Build number, checks, artifact

**Files:** Modify `project.yml`

- [ ] **Step 1:** `CURRENT_PROJECT_VERSION: "8"`.
- [ ] **Step 2:** `git grep -n "TODO\|FIXME" -- Sources/Nodes Sources/App/Nodes`; Expected: no output.
- [ ] **Step 3:** Push; `gh workflow run build.yml --repo ragsdaletc/pixelpaint --ref m8-node-layers`; Expected: Test, Build, Package IPA all success; note how many GPU tests ran vs skipped.
- [ ] **Step 4:** `gh run download <id> --repo ragsdaletc/pixelpaint --name PixelPaint-ipa --dir "$env:USERPROFILE\Downloads\PixelPaint-M8"`; Expected: `PixelPaint.ipa` present.
- [ ] **Step 5: Commit** `M8: bump build number`.

## On-device checklist (for the final message)

1. Add an empty node layer; open it; Output alone → layer shows nothing.
2. Value → Output.Roughness: roughness view changes; Color constant → Color; Mask wiring limits where it shows; Opacity socket changes only transparency.
3. Each generator with UV and with Position coordinates: hard pixels, Position version flows across UV seams; scale 4 ≈ 4-texel features on two different-sized models.
4. Each adjust node, incl. Snap to palette following the active palette, Dither matching the painter's dither, Image node with an imported PNG.
5. Layer input from a painted layer and from a hidden guide layer; paint on the source → node layer updates (throttled during the stroke, final at stroke end).
6. Everything below; loop cases greyed out in the picker.
7. Model inputs: Curvature (edges light, crevices dark), AO, Island ID per island; Re-bake after Texture setup resize.
8. Every starter, and its exposed sliders in layer settings; undo of a slider drag is one step.
9. Save as node preset; add it in another project → layer input unassigned with warning badge; assign it → warning clears.
10. Workspace: pan/pinch/double-tap fit, long-press add, wire/unwire, loop refused with toast, workspace undo; Done → one painter undo reverts the whole session.
11. Preview window drag/resize/hide, Model/UV; tap a thumbnail to inspect that step on the model.
12. Painting on a node layer shows the node-layer toast; painting its mask works.
13. Save, reopen: node layer shows its result immediately; v2 projects still open.
