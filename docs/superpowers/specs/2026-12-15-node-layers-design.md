# Node layers (M8) — design

Status: for approval · 2026-12-15

## Intent

PixelPaint is a native iPad app (Swift + Metal) for painting hard-pixel PBR textures
onto imported models, Lethal Company / Valheim style. Painting by hand is slow for things
that follow rules: wear on every edge, dirt in every crevice, moss on every upward face,
a different tint per plank. A procedural, Substance Designer-style node graph does those
in seconds and keeps them editable.

The user wants this as **a special kind of layer in the existing layer stack**. It
behaves like any other layer (visibility, opacity, mask, per-channel blend modes,
channel chips). Opening it reveals a node workspace where its content is built from
nodes instead of paint.

This is the first of the two node tools the user named. The second, a Blender-style
material/shader node tool, comes later. The user has an idea for how the two combine and
will explain it when we get there; nothing here should make that harder (see "Later").

## Goals

1. A **node layer** type that lives in a material's layer stack next to paint, fill,
   adjustment and group layers.
2. Opening it shows a **full-screen node workspace** with a floating, draggable,
   resizable, hideable live preview of the model (layout A, chosen by the user).
3. Graphs can **read layers outside the node layer** and **read the model**.
4. A useful **basic node set** (listed below) covering the common Substance-style needs,
   plus a few pixel-art helpers.
5. **Presets**: save a node layer as a reusable preset, like brush presets; built-in
   starters ship with the app.
6. **Exposed parameters**: chosen node values appear as sliders in the layer's settings,
   so a preset can be tuned without opening the graph.
7. **Live results** on the model while editing, evaluated on the GPU (user's choice).

## Non-goals (this milestone)

- Render-time material/shader nodes (lighting, emission animation, Blender-style
  shading). That is the next tool.
- Graphs inside graphs (sub-graphs / custom node authoring), scripting, or custom code
  nodes.
- Nodes that output geometry or change the mesh.
- Sharing presets between devices or users (export/import of preset files may come later).
- Animated / time-based nodes.

## Anti-goals (would make it a failure even if it works)

- **Blurry or interpolated pixels.** Every node result lives on the material's texel grid;
  sampling is always nearest.
- **Painting gets slower** when a project has node layers that aren't being edited.
- **Seams everywhere.** Noise that only uses UV coordinates breaks at every island edge;
  model-position coordinates must be easy to reach, and starters should use them.
- **Losing work.** A graph that can't evaluate (missing input layer, missing image) shows
  a clear warning and evaluates as empty; it never crashes the app or drops the layer.
- **A cluttered painter.** Node editing stays inside the workspace; the painter's top bar
  and layers panel gain only what's listed below.

## Constraints

- iOS 17.0 deployment target; Swift 5 mode; Metal. iPad Pro 13" M5 with Apple Pencil Pro is
  the target device. Pencil-specific (17.5) APIs behind `@available`, as today.
- Built on GitHub Actions (macos-15-intel); installed with Sideloadly.
- **CI's Intel iPad simulator cannot build the app's programmable-blending pipelines**, and
  the app skips GPU setup when hosting unit tests. Node kernels are compute shaders, which
  may run on the simulator; see "Testing".
- Layers are per material (`PaintMaterial.layers`), each texel is nearest-filtered, and
  channel images are `PixelImage` (CPU bytes mirrored to GPU textures).
- Texture sizes in practice: 16–2048 per side; most pixel-art work is 64–512.
- Project files are versioned JSON + images (`ProjectFile`, currently version 2). Old
  projects must keep loading.

## Approaches considered (how the graph is evaluated)

1. **CPU, node by node.** Each node computes its whole texture on the CPU, multi-threaded.
   Live at ≤512, sluggish at 1024, ~1 s at 2048. Every node testable on CI. Simplest.
2. **GPU, node by node.** Each node is a Metal compute kernel writing its own texture;
   the graph runs in dependency order. Live even at 2048, heavy nodes (splatter, blur)
   stay fast; node thumbnails come free. Node math can't be relied on to be tested on CI.
   About 1.5× the work of option 1.
3. **Whole graph compiled into one generated shader.** Fastest for simple graphs, but
   neighbor-reading nodes (blur, warp, edge detect, splatter) still need separate passes,
   thumbnails need extra work, rewiring triggers a recompile pause. Most complex. Ruled out.

**Chosen: option 2, GPU node by node** (the user's pick, over the recommendation of 1).

Shared by all options and therefore decided: **a node layer writes its result into its
own ordinary per-channel layer images**. The compositor, blend modes, eyedropper
(`cpuSample`), thumbnails, export and project saving then treat it exactly like a painted
layer. Because the eyedropper reads CPU images, the node layer's output textures are read
back into its `PixelImage`s after each evaluation that changes them.

## The design, as decided

### The node layer in the stack

- New layer type: **Node layer**. Added from the add-layer menu: "Node layer" opens a list
  — **Empty** first, then **built-in starters**, then **My presets**.
- It has everything a paint layer has: name, eye, opacity, mask (paintable, as with fill
  layers), per-channel blend modes and opacity, channel chips, lock, drag-reorder, groups.
- Its row shows its thumbnail (from its result) and a small node badge. A warning badge
  appears while any input is unassigned or missing.
- **Open** the workspace by double-tapping the thumbnail or with "Edit nodes" in the row's
  menu or settings. (Double-tapping the name still renames, as on every layer.)
- The layer's settings panel shows its **exposed parameters** as sliders/pickers, above
  the usual opacity and blending.
- You can't paint directly into a node layer's channels (only its mask). Trying shows a
  toast explaining that, like painting on the Base row does today.

### What a graph can read

**Layers**
- **Layer input node**: pick any layer in the same material from a list; its channels
  become output sockets (color, roughness, metal, opacity, height, emissive, AO), plus
  that layer's coverage.
- *(Builder's call, from review.)* It reads the layer's **own pixels**, before its mask,
  opacity and blend mode are applied; for a group, the group's combined result. It reads
  **hidden layers too**, so a hidden "guide" layer can drive a graph without showing.
  Hiding or showing a source layer doesn't change what the graph sees, so it doesn't
  trigger re-evaluation; painting on it does.
- **Everything below node**: the combined result of all layers beneath the node layer
  (within its parent group, matching how adjustment layers see "below").
- **No loops**: a node layer can't read itself, a group that contains it, or any layer
  whose result depends on it (directly or through other node layers or "everything
  below"). Those layers are greyed out in the picker.
- **Live**: when a layer a graph reads changes (painting, undo, blend change), the node
  layer re-evaluates. While a stroke is in progress it may update at a reduced rate; it
  must not slow the stroke itself.

**The model**
- **Position** and **Normal**: per texel, where it sits on the model and which way it
  faces (from the existing position map, which painting on the model already uses).
- **Position is measured in texels** (the user's decision): world position divided by
  the material's world size of one texel (`PositionMap.texelWorldSize`). So a noise scale
  of 4 means features about 4 texels across on every model, whatever its size; a bigger
  model just shows more repeats. Generator "scale" parameters are in texels for Position
  input. UV input stays 0–1 across the texture.
- **Curvature**: convex edges vs concave crevices, as one value (0.5 flat, toward 1 edge,
  toward 0 crevice). **New bake** per material.
- **Ambient occlusion**: reuses the existing quick-AO bake as a model input.
- **UV island ID**: a stable random value per UV island (islands already computed).
- Model bakes are computed once per material and redone when the mesh, UVs or texture size
  change, or when the user asks ("Re-bake model maps" in the workspace menu).

### Output

- One **Output node** per graph, with one socket per channel: Color, Roughness, Metal,
  Opacity, Height, Emissive, AO — plus a **Mask** socket. *(Builder's call, from review.)*
- **Mask is coverage; Opacity is the material channel.** Mask (0–1) says where the layer
  has content at all, for every channel; Opacity is only the material's transparency
  channel, like painting Opacity. So Edge wear can put color only on edges (Mask = edges)
  without making anything see-through.
- Unconnected channels are left untouched (the layer contributes nothing there), and the
  layer's channel chips reflect which channels are connected (connecting lights a chip;
  the chip can still be turned off by tapping, as on any layer).
- With Mask unconnected the layer covers every covered texel. The layer's painted mask
  still multiplies on top.

### The node workspace (layout A)

- Opening it covers the painter full screen. Top bar: **‹ Done**, the layer name,
  **+ Node**, **Save preset**, **Preview** toggle, and a menu (re-bake model maps, fit,
  delete selection).
- **Graph canvas**: dotted background; two fingers pan and pinch; one-finger double-tap on
  empty space fits the whole graph (same gesture as the 3D view).
- **Adding nodes**: long-press empty space, or **+ Node**, opens a searchable list grouped
  Inputs / Generators / Math / Adjust / Output. The node drops where you pressed.
- **Wiring**: drag from an output dot to an input dot, with Pencil or finger. Dragging a
  wire off an input disconnects it. An input takes one wire; an output feeds any number.
- **Nodes** show a header (name, category color), a small pixel **thumbnail of their own
  result**, and their sockets. Tap selects; drag moves; selected nodes can be deleted or
  duplicated from a context menu.
- **Settings card**: tapping a node opens a small floating card with its values (sliders,
  pickers, color wells, ramp editor). Each value has a star toggle to **expose** it.
- **Preview window**: a small floating live 3D view of the model (same camera controls as
  the main viewport, but smaller). Drag to move, corner-drag to resize, hide with the
  Preview button. A Model/UV switch inside it.
- **Inspect a step**: tapping a node's thumbnail makes the preview show that node's result
  on the model instead of the layer's final result, until tapped again. Lets you check any
  step of the graph.
- **Undo** (two-finger tap, ⌘Z) works inside the workspace for graph edits (add, delete,
  wire, move, value changes at the end of a drag).
- *(Builder's call, from review.)* The workspace keeps its own undo history while it's
  open. On **Done**, the whole editing session becomes **one** painter undo step
  ("Edit nodes"), and the workspace history is discarded. Changing an exposed parameter
  from the layer settings panel is one painter undo step per slider drag.
- **Done** returns to the painter with the layer selected.

### Node list (v1)

*Inputs*
- Coordinates: **UV**, **Position**, **Texel** (integer pixel coordinates)
- Model: **Normal**, **Curvature**, **Ambient occlusion**, **Island ID**
- Layers: **Layer input**, **Everything below**
- Constants: **Value**, **Color**
- **Image**: an imported picture, stored in the project (and embedded in presets that use
  it). Sampled nearest, by UV unless a coordinate input is connected; tiling on/off.

*Generators*
- Noise: **Noise** (smooth, with octaves), **Cells** (Voronoi: distance and cell value),
  **White noise** (one random value per texel)
- Gradients: **Linear**, **Radial**, **Angular**
- **Shape**: square, circle, polygon, star, ring
- Patterns: **Bricks / tiles**, **Checker**, **Stripes**
- **Splatter**: scatters a shape or an input many times with random position, rotation,
  scale and value

*Math*
- **Math**: add, subtract, multiply, divide, min, max, power, abs, floor, modulo, step,
  smoothstep
- **Vector math**: add, multiply, dot, length, normalize
- **Map range**, **Clamp**, **Split color**, **Combine color**
- **Blend**: two inputs mixed with the same blend modes layers already use (`BlendMode`)

*Adjust*
- **Levels**, **Color ramp** (gradient map), **Invert**, **HSV adjust**, **Threshold**
- **Transform** (offset, rotate, scale, tile), **Warp** (push one input by another),
  **Blur** (small radii), **Edge detect**
- Pixel-art helpers: **Posterize**, **Snap to palette**, **Dither** (the app's existing
  dither patterns)
- *(Builder's call, from review.)* Snap to palette has a palette picker: **Active palette**
  (default; follows whatever palette is active, live) or a specific palette, whose colors
  are copied into the node so presets look the same on any device.

*Output*
- **Output** (one per graph)

Generators that take coordinates use UV by default and accept Position (or any vector) to
avoid seams. Random nodes have a **seed**.

### Presets

- **Save as node preset…** (layer menu and workspace top bar) asks for a name.
- Presets live on the iPad, app-wide like brush presets ("My presets"), not in a project.
  Built-in starters ship with the app and can't be deleted; editing one after adding it
  only changes that layer.
- A preset stores the graph, node values, exposed parameters, and any embedded images. Not
  result pixels: it regenerates at the target material's texture size.
- **Layer inputs in presets**: a preset that reads a specific layer comes in with that input
  **unassigned** (orange outline in the graph, warning badge on the row) and evaluates as
  empty until the user picks a layer. "Everything below" and model inputs work anywhere.
- Delete from My presets with a long-press, like brush presets.
- **Starters (v1)**: Edge wear, Crevice dirt, Moss on top faces, Per-island color variation,
  Pixel noise. Each uses Position-based coordinates where noise is involved, and exposes
  its main controls (amount, scale, color).

### Saving

- Node layers, their graphs, exposed parameters and embedded images are saved in the
  project. The project format version goes to 3; version 1 and 2 projects load unchanged.
- The node layer's result images are saved too, so a project opens showing the right
  result immediately; the graph re-evaluates when something it reads changes.
- Model bakes (curvature) are not saved; they're recomputed on load when a graph needs them.

## Testing

- Unit tests cover everything that isn't GPU math: graph model (add, connect, disconnect,
  type conversion rules), loop detection, evaluation order, dirty propagation, preset
  encode/decode with unassigned inputs, project v3 round-trip and v1/v2 compatibility,
  exposed-parameter binding.
- Node kernels are Metal compute shaders. The builder tries running a small set of kernel
  tests on CI by creating a Metal device directly in the test (the host app skips GPU
  setup). If the simulator can't run them, those tests skip with `XCTSkip` and node math is
  verified on device via the checklist.
- The final message lists an on-device checklist for every node category and every starter.

## Left to the builder

- Socket types (value, color, vector) and automatic conversion between them (Blender-like
  rules are fine), and wire colors per type.
- Texture formats and precision per node (e.g. `rgba16Float` or `r32Float`), memory budget,
  and freeing intermediate textures for layers not being edited.
- Evaluation scheduling: dirty-flag propagation, debouncing slider drags, rate-limiting
  during strokes, when to read results back to the CPU.
- Thumbnail size and how often thumbnails refresh.
- Exact noise, cells and splatter algorithms and parameters, as long as results are
  deterministic for a given seed and sit on the texel grid.
- The curvature bake method.
- How the settings card lays out each node's values; the ramp editor's look.
- Node and preset file schemas.
- Whether node layers in hidden groups re-evaluate (they shouldn't need to until visible).

## Later (keep the door open)

- The material/shader node tool and the user's idea for combining it with this one. Keep
  the graph model (nodes, sockets, wires, evaluation) independent of "layer" specifics so a
  second graph kind can reuse it.
- Sub-graphs, preset file export/import, more nodes.
