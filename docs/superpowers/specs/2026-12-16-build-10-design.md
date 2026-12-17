# Build 10 (M10): Node content and fill by triangle

## Intent

PixelPaint's node layers (M8) can't yet make textures the user reaches for. On their iPad they tried and failed to:

- crop an input from one side;
- stretch noise in one direction for wood grain without "far too many nodes";
- turn Splatter into a regular grid of shapes by reducing its randomness;
- make a radial pattern of shapes.

Build 10 gives the node graph the building blocks for those, plus the per-node changes the user listed, so ordinary stylized textures take few nodes. It also adds a fill-by-triangle tool to the main view, like Substance Painter's polygon fill, for masks and simple geometry painting.

Build 11, after this, covers the node workspace UI: a category wheel, the wheel opening on a wire dropped in empty space, Pencil box-select with Duplicate / Delete / Group, and group nodes. That is out of scope here, except slider numbers, which move into build 10.

## Goals

1. **Merged Gradient node.** It replaces Linear, Radial and Angular gradient.
   - A **Type** picker: linear, radial, angular, diamond, square.
   - The details panel shows only the controls for the chosen type.
   - Controls: angle (linear), center (radial, angular, diamond, square), repeat count, and mirrored repeats (ping-pong instead of a saw).
2. **Merged Noise node.** It replaces Noise, Cells and White noise.
   - A **Type** picker: Perlin, Simplex, Value, Cells, White, Ridged, Billow. Only the chosen type's controls show.
   - Shared controls: scale, seed, and an offset that slides the pattern.
   - Fractal types (Perlin, Simplex, Value, Ridged, Billow): octaves (detail layers), roughness, and lacunarity (how fast each detail layer shrinks).
   - Cells: jitter, plus a choice of what it outputs: distance to the nearest point, distance to the second point, edge (second minus first), or the cell's own random value.
   - White noise is per texel.
   - Noise has **no** X/Y scale. Stretching comes from the UV mapping node (user's decision: per-node X/Y scale would duplicate it).
3. **New UV mapping node.** It takes Coords in and puts Coords out. It reshapes the coordinates any pattern is drawn with:
   - separate X and Y scale, offset, and rotation;
   - edge mode: repeat, clamp or mirror;
   - crop from the left, right, top and bottom, with a "Cropped" output value (1 inside, 0 outside) so the cropped area can be blanked or masked;
   - a **polar** mode: Coords become (angle around a center, distance from it), with a repeat count around the circle. Feeding that into Shape or Stripes gives a ring of shapes.
4. **Splatter layouts.**
   - **Layout** picker: Random, Grid, Circle.
     - Grid uses columns and rows.
     - Circle uses a count, a radius and a center, with shapes evenly spaced around the ring.
   - Position, rotation, scale and value randomness each go independently from 0 to full. All at 0 in Grid gives a perfect grid.
5. **Value node: any number.**
   - It can hold any float. An **Integer** toggle rounds it to whole numbers.
   - It uses a number field with drag-to-scrub instead of a 0–1 slider.
6. **Typed-in values for unconnected inputs.**
   - Every input socket that isn't wired gets an editable value in the node's details panel: a number for value sockets, X/Y/Z fields for vectors, a color for colors.
   - The kernel sees that value where today it sees the type default.
   - This replaces Math's separate "B" param.
   - Math and Vector math have no 0–1 limit on these values.
7. **Breakable pins, like Unreal (user chose this over separate Split/Combine nodes).**
   - **Splitting a pin.** Long-press any vector or color pin, input or output, on any node, and choose **Split**. The pin is replaced on the node by component pins: X, Y, Z for vectors; R, G, B, A for colors. Each component pin is a value socket and can be wired on its own.
   - **Combining it back.** Long-press a component pin and choose **Combine** to fold it back. Wires on the components are removed, or reconnected to the whole pin where that keeps the meaning.
   - **Split outputs** give each component as a value.
   - **Split inputs** build the vector or color from the component wires. A component that isn't wired uses its typed-in value (Goal 6).
   - The split state is saved with the node.
8. **Color fields: HSV, RGB, hex and palette.** Node color params and Color ramp stop colors open the app's own picker instead of Apple's system picker.
   - **HSV tab:** sliders, reusing the brush color panel's HSV approach.
   - **RGB tab:** 0–255 sliders.
   - **Hex** entry.
   - **Palette tab:** swatches from the active palette, with the other palettes selectable.
9. **More options on existing nodes** (user approved this list):
   - **Shape:** separate width and height, corner rounding, rotation, and an outline mode with a thickness. Width and height are kept even though UV mapping exists, because coordinate stretching distorts corners and outline thickness.
   - **Bricks:** row offset, size randomness, a random value per brick.
   - **Checker:** separate X and Y counts.
   - **Stripes:** count and stripe width.
   - **Math:** no 0–1 limits. Adds sin, cos, fraction, lerp (third input), sign and negate.
   - **Vector math:** adds subtract, divide, cross, distance, scale (by a value) and rotate (about Z, by degrees).
   - **Transform:** separate X and Y scale. It stretches a finished image, not coordinates, so it stays useful for images and layer inputs.
   - **Warp:** when Direction is unconnected, a direction angle and strength set the warp.
10. **Slider numbers.** Every slider in node details shows its current value. Tapping the number lets you type an exact value; typing outside the slider's range is allowed where the param has no hard limit.
11. **Fill by triangle** (main view).
    - A new tool next to Fill and Island fill.
    - Tapping the model fills the triangle under the Pencil or finger on the active layer with the current brush material.
    - Dragging fills every triangle the stroke crosses, as one undo step.
    - It fills the texels whose centers fall inside the triangle's UV footprint (hard pixels, no antialiasing).
    - It follows the same rules as Fill: lock, layer mask editing, node and fill layers, mirror, and the palette restriction.
    - It fills mesh triangles, not the polygons in the model file. The user's decision: the importer need not remember original faces.

## Non-goals

- Loading projects or node presets made before build 10. User's decision: the new build may ignore compatibility. Node graphs from older files may be dropped or emptied on load, but must not crash.
- Node workspace UI beyond slider numbers (that is build 11).
- Per-node X/Y scale on Noise or Gradient.
- Remembering imported polygon faces.

## Anti-goals

- Graphs getting bigger to do simple things. If a common texture takes more nodes after build 10 than before, the design has failed.
- Soft or antialiased output where the app promises hard pixels. All new generators, and fill by triangle, keep the existing hard-pixel conventions.
- Merged nodes showing irrelevant controls. Controls for types other than the chosen one stay hidden.

## Constraints from the existing code

- **Catalog.** Nodes are defined in `Sources/Nodes/NodeCatalog.swift` (`NodeKind`, `NodeSpec`, `ParamSpec`) and evaluated on the GPU, one Metal kernel per kind named `node_<rawValue>` (`NodeCommon.h`).
- **Kernel arguments.** In: up to 4 input textures. Out: 2 output textures per dispatch, with kinds that have more outputs dispatched once per output pair. Params: `NodeParams`, which is 8 float4s plus 6 int slots and a seed.
  - Merged Noise and Gradient, UV mapping and Splatter will need more param room than that. The builder decides how: grow `NodeParams`, or move the extras into the per-kind `extra` buffer.
  - Merged nodes should still be one kernel each, switching on the type.
- **Wires.** All socket types travel as float4. Value is in `.x`; vector in `.xyz`; color is straight-alpha rgba. `SocketConvert` and `node_convert` change types between sockets.
  - Pin components map cleanly onto this.
  - The evaluator inserts the conversion passes needed for split pins, the way it already inserts type conversions.
- **Unconnected inputs.** Today these are 1x1 textures with the type default. Goal 6 makes that 1x1 texture hold the typed-in value.
- **Saving.** `GraphNode` (kind, position, params, exposed) and `NodeLink` (socket names) are saved as JSON in projects and presets.
  - Split state and typed-in input values become part of `GraphNode`.
  - Links address component pins.
  - The builder picks the encoding, for example a socket name like `Vector.x`.
- **Coordinate tracking.** `NodeEvaluator.coordsAreTexels` follows Coords links back to Position or Texel, through Transform, Warp and Vector math. UV mapping must join that set so texel-unit coordinates keep working through it.
- **Presets and starters.** `NodePresets.swift` and `NodeStarters.swift` use the old kinds and must be rewritten to the new ones. They are the user's first impression of the new nodes, so presets should show off UV mapping, Splatter grid and circle, and merged Noise.
- **Tests.** CI is GPU-less on an Intel simulator. Kernels can't be pixel-tested there, so the logic around them needs pure Swift tests:
  - param packing, pin split and combine, link rewriting, evaluation order with split pins, typed-in defaults;
  - UV mapping and polar math, if mirrored in Swift;
  - the triangle-to-texel rasterizer.
- **Exposed params.** Exposed params (`ExposedParams.swift`) must keep working for the new params, including type-dependent ones. Hidden params of an unchosen type are not shown as exposed.
- **Build and versioning.** Build number 10 (`CURRENT_PROJECT_VERSION`). The project format may bump its version, since compatibility is dropped.

## Settled after the builder check (designer's calls, marked so the user can overrule)

1. **Typed-in input values can be exposed** on the layer, the same as params. This includes each component of a split input. Presets keep their tweakable knobs (for example, Math's old "B" becomes an exposable typed-in input).
2. **Polar mode units.** UV mapping's polar output is in UV units, not texels, and doesn't count as texel coordinates for `coordsAreTexels`.
   - X = angle around the center as 0–1 within each repeat segment, so with repeat N each 1/N of the circle reuses the 0–1 range. A Shape centred at 0.5 then appears N times around the ring.
   - Y = distance from the center, in UV units, corrected for aspect so rings are round.
   - Default Shape and Stripes settings should then give a visible ring.
3. **Unconnected Coords means mesh UV (0–1)**, as today (`nodeCoords` in `NodeCommon.h`).
   - UV mapping's scale, offset and crop work in the units of whatever Coords it receives: UV 0–1 by default, texels when fed from Position or Texel.
   - Crop edges are 0–1 fractions of the incoming range.
   - Splatter's Grid and Circle layouts are laid out in 0–1 of their Coords.
4. **Wires and split pins.**
   - Component pins are value sockets, and the usual conversions apply. A vector or color wired into a component pin converts to a value as it already does: vector by mean, color by luminance.
   - Unwired components use their typed-in value. Alpha defaults to 1, the others to 0.
   - Splitting an input keeps its typed-in value as per-component numbers.
   - **Combine** drops the wires on the components, with no reconnection; it's one undo step.
5. **Pins can be split on any node, including Output**, and component pins can connect to other nodes' component pins.
6. **Fill by triangle picks like Island fill.**
   - It uses the viewport's existing hit test, so only the triangle visible under the touch is filled.
   - A drag fills each triangle hit along the stroke; nothing behind the surface is filled.

## Approaches considered (pin splitting)

- **A. Split vector and Combine vector nodes**, like the existing Split color and Combine color. Simple, but every split costs a node and wires, which works against the anti-goal.
- **B. Breakable pins on every node (chosen).** No extra nodes, and it works for inputs and outputs, at the cost of evaluator support for component links and a long-press pin menu. The user picked B because it matches Unreal and keeps graphs small.

The existing Split color and Combine color nodes may stay or be removed. That is the builder's call; B makes them redundant.

## Left to the builder

- Kernel math for each noise type, as long as it matches the user's expectation of the named type.
- Exact ranges and defaults for new params.
- How split pins are drawn, and the long-press menu's look. It should match the existing node card style.
- How the HSV / RGB / Palette picker is presented (popover or sheet) on node cards and ramp stops.
- Whether the Splatter, Shape and Noise kernels share helpers.
