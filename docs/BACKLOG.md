# PixelPaint backlog

## Build 85 — implementation

- [x] Prioritize live brush feedback on node-processed layers. On the M5 iPad Pro the stroke appears in delayed increments while the camera and viewport remain smooth.
  - Record processed frame presentation times and Pencil sample latency in Instruments. M5 measurements pending. Replace the fixed 250 ms throttle with adaptive scheduling that keeps up with the latest stroke samples.
  - Keep live output on the GPU, reuse unchanged node results and composite only affected channels. Restrict compatible operations to changed texture regions.
  - If needed for expensive graphs, adapt preview resolution during strokes. Preserve full-resolution paint data and verify the final result on lift, undo and redo.
- [x] Rename the Blend node’s Factor input to **Mask** and its Factor slider to **Opacity**. Preserve blending behavior and existing graph connections.
- [x] Highlight edges marked sharp in cyan in the Model viewport, as in Blender.
- [x] Add **Clear Sharp** alongside **Mark Sharp** in Edge mode → Normals. Remove the sharp marking and cyan highlight from selected edges.
- [x] Keep sharp edges and UV seams independent. Marking or clearing sharp edges must never add or remove UV seams.

## Build 109 — done

- [x] Mirror paint in the 3D view, across X, Y and/or Z in any combination.
  - Mirror around the painted object's origin or the center of its mesh, with an offset per axis.
  - Show the mirror planes on the model while mirroring is on.
  - Today's X/Y/Z buttons already mirror brush strokes in both views, but always around the center of the whole scene, so with several objects the copy usually misses. Replace that center.
  - Match the axis names to the Model view (Z up). The paint buttons currently have Y and Z the other way around.
  - The bucket, island and triangle fills mirror too. They ignore mirroring today.
- [x] Remove the Mix node from the node menus and search. Blend covers it. Graphs that already use Mix keep working.
- [x] One radial menu for every mode. A submenu replaces the ring and the center goes Back (chosen by the user).
  - Model Object, Model Edit Vertex/Edge/Face, UV Island/Vertex/Edge/Face and Paint each have their own slots, and every tool of a mode can be reached from its wheel.
  - Submenus group related tools. Missing from the wheels today: Delete, Hide/Unhide faces, Normals, curve Points and To mesh in Model; Seams and Stack in UV; Mirror Y and Z in Paint.
  - Use Paint's add, remove and reorder customizer for every mode. Model's page only offers Object today because its mode picker comes up empty, so the Edit wheels can't be customized.
  - Remove Nodes from the customizer.
  - Eight fixed positions, so tools with the same job sit in the same place in every mode. An empty position stays empty instead of moving the others. Approved defaults, clockwise from the top (▸ is a submenu):

    | Position | Object | Vertex | Edge | Face | UV | Paint |
    |---|---|---|---|---|---|---|
    | Top | Gizmo | Gizmo | Gizmo | Gizmo | Transform ▸ | Brush |
    | Top right | Add ▸ | Grow | Extrude | Extrude | Unwrap ▸ | Fill ▸ |
    | Right | Duplicate | Merge | Bevel | Inset | Align ▸ | Shape ▸ |
    | Bottom right | Combine ▸ | Slide | Slide | Separate | Pin ▸ | Mirror ▸ |
    | Bottom | Select ▸ | Select ▸ | Select ▸ | Select ▸ | Select ▸ | Eyedropper |
    | Bottom left | Isolate | Shrink | Cut & join ▸ | Cut & join ▸ | Seams ▸ | Panels ▸ |
    | Left | Origin | Linked | Sharp ▸ | Normals ▸ | Pack | Shade |
    | Top left | Delete | Delete | Delete | Delete | Fit (Clear before build 113) | Eraser |

## Build 110 — done, tested on the iPad and merged 2026-12-29

- [x] UV Island mode: Align lines up whole islands by their centers, and Distribute makes the gaps between them equal. They used to move the points inside each island, which squashed it. Straighten is off in Island mode for the same reason.
- [x] A tap on empty space deselects in Add and Subtract too, including a Pencil tap that slides a little with Box, Brush or Lasso.
- [x] The viewport lock stops rotation only. Panning, zooming and framing still work.
- [x] Paint shapes on the 3D model. The shape lies on the touched face, lined up with its texels, and is projected from the camera onto what's visible. It mirrors.
- [x] The top bars no longer scroll. Controls that don't fit become menus or move into a More button.
- [x] Isolate hides the object's children. A group keeps its contents.
- [x] Remove Rotate from the UV alignment menu and the wheel. The Rotate tool covers it.
- Sizing islands by their 3D area without repacking came in build 113 (Match 3D size).

## Build 111 — done, tested on the iPad and merged 2026-12-29

- [x] A Projection tab in Paint's lower properties panel replaces the Texture mapping settings. It covers layer images, painted pixels, one channel alone, and Image nodes in the layer's graph.
- [x] Handles while that tab is open: in the UV view for UV projection, around the model for the others. New Cylinder and Sphere projections. The 3D projections have their own position, angle and size.
- [x] A projection drag previews through the layer's graph.
- [x] The X/Y/Z view gizmo replaces the light gizmo in Paint. The light's direction is set in View → Lighting.
- [x] Remove the Unreal style / Original choice. Unreal style is always used.
- [x] One color picker everywhere, with recent colors.
- [x] Splatter follows Adobe's Tile Sampler and starts as a plain grid. Shape has 15 shapes with their own settings.
- [x] Fix Open project and image layers failing with "Pick a .glb, .gltf, .obj or .fbx file."
- [x] Hide the UV node from the node menus. Remove the descriptions under node settings.

## Build 112 — done, tested on the iPad and merged 2026-12-29

- [x] UV editor: Snap to pixels in the Alignment menu. It moves the selected points to the nearest pixel corner. In Island mode each whole island shifts so its lower corner lands on the grid, keeping its shape.
- [x] UV editor: a Pixel snap switch in the tool rail for dragging. Move keeps selected points on pixel corners. Scale lands only the outer edges of the selection on pixels, so inside points keep their proportions. Rotate keeps its degree steps.
  - Both use the material's texture width and height as the grid.
- [x] Remove the Duplicate button at the bottom of Paint's layers panel. Swipe and the context menu still have it.
- [x] Turning a layer's channel off hides that output on the layer's Paint node, with its wires. What it fed acts as if nothing is connected. Turning the channel on brings both back.
- [x] Paint's Model / Split / UV switch uses icons instead of labels.
- [x] Wider, denser brush menu in two columns:
  - One Preset dropdown (saved favorites, other saved brushes, built-in ones) and a Save button. Saved brushes have a star and a trash. A filter box appears with more than ten saved brushes.
  - Channels this brush paints on the left, with number fields instead of sliders.
  - Stroke preview on the right, then Brush & eraser and Pressure curve, both minimized at the start.
  - The side panel's Brush tab has the same sections in one column, or two when it's wide enough.
- [x] Paint's radial wheel: the center opens the brush settings. Palette replaces the Mirror submenu and Stencil replaces the Panels submenu. Previous color and Brush panel left the wheel. Customized wheels keep everything else.

## Build 113 — done, tested on the iPad and merged 2026-12-29

From the audit of 2026-12-29. Builds 113, 114 and 115 hold the whole plan, combined to need fewer Mac runs.

- [x] One look everywhere: plum panels, blue accent, stepped corners and the app's own pixel icons. The area around a model or texture stays graphite.
- [x] No tool rail. Its commands are in the top bar, the wheels and small cards over the canvas. A badge at the bottom names the tool and opens the wheel.
- [x] UV: Match 3D size (wheel, Transform submenu) resizes islands to match their size on the model without packing. Pinned islands stay and set the size for the others.
- [x] Sliders and steppers are bars: drag sideways or tap to type. A drag in a modifier is one undo step.
- [x] Undo, redo and messages work the same in Model, UV, Paint and the node view.
- [x] Objects list: swipe for Lock, Duplicate and Delete; hold a row to move it or put it inside another object.
- [x] The material picker sits above the layers. Paint's Material tab only has the texture setup.
- [x] Node lists have headings and pictures. Clamp is now an operation of Math; graphs that use the old Clamp node keep working.
- [x] View menu: a readout of how long drawing takes.
- [x] Remove hiding whole materials, which no button used any more.

## Build 114 — done, tested on the iPad and merged 2026-12-29

- [x] Large brushes no longer stall the app: a stroke stamps only as often as its shape needs, and texels that already have their final color are left alone.
- [x] Strokes keep their width on models whose faces share parts of the texture.
- [x] A panel refreshes only for what it shows, and a view redraws only when something in it changed. What's under the Pencil is worked out right after the camera stops, and the UV view's texture is copied in the background.
- [x] Every wheel grows from where it was opened, and submenus from the place that was tapped. Framing, fitting and the view dial glide; a touch stops them. Side panels slide and workspaces fade.
- [x] Pencil Pro taps: a line at 45°, a UV on the pixel grid, a layer dropped into place.
- [x] Select pixels: box, lasso or same color, with add and subtract. Move, copy, paste, flip, turn and delete them, on layers and masks. Painting stays inside the selection.
- [x] Gradients on the texture or the model: straight or round, 2 to 16 colors or smooth, dithered, into a second color or fading out.
- [x] UV: Match 3D size counts each object's texture size, so objects with different textures get pixels of the same size. The checker shows it too.
- [x] The 3D view and the document are split into smaller files.

## Build 115 — done

- [x] Start screen: recent projects with pictures, New, Open and Import. It can be switched off.
- [x] One Library with five tabs for brushes, palettes, materials, graphs and your nodes. Search, favorites, rename and delete work the same in all of them.
- [x] A floating reference picture that can be pinned, faded and used to pick colors. It's saved with the project.
- [x] Model: soft selection with four falloffs, and moves that land on points, edges or the grid.
- [x] Strokes repeat around an axis, 2 to 24 times, also together with the mirrors.
- [x] Clone, smudge and blur, on the texture and on the model.
- [x] Four nodes: Pixelate, Switch, Part mask (object, material or vertex group) and Frame.

## Build 116 — done

- [x] Undo and redo bring back what was selected before the change, in the Model and UV views.
- [x] Pack: Rotate islands and Scale islands can be switched off.
- [x] Selecting an object selects only that object, in the hierarchy and the 3D view. Its children still follow its transform, and hiding still hides them. A folder stands for what's inside it.
- [x] Isolate shows every selected object, without their children.
- [x] A squeeze opens the wheel where the Pencil last was, also after using sliders and panels.
- [x] The wheel stays open when the finger or Pencil lets go. Tap to choose.
- [x] The eraser has its own size. Both sizes are saved with the project.
- [ ] Decide whether tapping blank space in the UV view should also deselect in the hierarchy.

## Build 117 — done, merged 2026-12-30

- [x] Holding a row in the Model hierarchy picks up any unlocked object. When it can't, a message says why. Dropping one object inside another has a bigger target and a shorter wait.
- [x] The row's menu has Rename, Isolate and Parent. Duplicate and Delete are behind a swipe.
- [x] Collapsed folders stay collapsed in Model and UV, and with the project.
- [x] One unit for the scene (m, cm, mm, in, ft) on the Display page of the View menu. It changes what's shown and typed, not the sizes.
- [x] Reference picture: two fingers pan and zoom inside its window, past its edges too. Double-tapping the top bar puts the view behind the model; the Reference button brings the window back. The color picker is in its settings.
- [x] Transform node: a Coords input, and handles in the preview's UV view to move, turn and scale.
- [ ] Node ideas for later: Direction mask, Bevel, dithering in Snap to palette, Bypass, Color mask, Random per part, Outline, replacing a node, dropping a node on a wire, keeping the connection when deleting.

## Builds 118 to 120 — shader graph, done, merged 2026-12-30

Design: `docs/superpowers/specs/2026-12-30-shader-graph-design.md`

- [x] 118: a shader graph per material, new Shader nodes, an HLSL node, starred values, shaders in the Library, Share HLSL. Sent for iPad testing on 2026-12-30.
- [x] 119: a post process graph for the whole view, with Scene and Outline. Blur, Grow and shrink, Edge detect, Pixelate, Transform, Warp and Dither work in it. Five examples, starred values in the View menu, Library, Share HLSL. Sent for iPad testing on 2026-12-30.
- [x] 120: export for Unreal as HLSL, or as nodes to paste. Every example compiles and draws the same both ways in Unreal 5.4.
- [ ] Later: the same for Godot and Unity.

## Build 121 — done, tested on the iPad and merged 2026-12-31

- [x] An input on the Image node that takes a color, so anything wired into it is projected instead of a picked picture. Every projection works, Triplanar included, and so do the Projection tab and its handles. This replaces the idea of a Projection node.
  - While something is wired in, the picture picker steps aside.
  - In a layer the wired part is drawn flat at the layer's size first, then projected. What follows the model by itself (Position, Curvature, Ambient occlusion) is laid out by the UVs there, so it doesn't make a useful picture.
  - In a material shader the wired part is worked out again at the projected place, like Blur does in a post process.
- [x] Output hides the inputs of channels that are off on the layer, with their wires, the way Paint hides its outputs since build 112. Turning the channel on brings both back.
  - Mask always stays, because it isn't a channel.
  - Nodes that only fed a hidden input stay where they are, and aren't worked out while it's off.
- [x] Tapping outside a text field in the node graph keeps what was typed, with a finger or the Pencil.
  - Cause: the tap deselects the node, so its card closes before the field can save. This loses the names of groups, frames, group pins and HLSL inputs.
  - The name of a reroute and the hex color only save on Return, or with the reroute's button. They get the same rule.
  - The first tap only ends the typing, as it does in the 3D and UV views. The card stays open.
  - A new pin keeps its Add and Cancel buttons.
- [x] A wire can be drawn from an empty input to an output, the other way round from now.
  - Let go on empty space, it opens the node wheel with only the nodes that have an output that fits. The one that's picked gets connected. The wheel and adding a node can already do this.
  - Reroute and Named reroute work from there too.
  - Dragging from an input that has a wire still picks up that wire.
  - A wire that would make a loop is refused with the same message as now.
- [x] Anchors: give any node output a name and use it in the graph of another layer, like the anchor points in Substance Painter. Layer input only reads a layer's finished channels and its mask, so a shape from the middle of a graph can't be shared now.
  - Making one: hold an output and pick Add anchor, beside Preview and Split. Or let go of a wire and pick Anchor in the node wheel. It has a name and passes on what goes in, so it can sit in the middle of a wire.
  - Using one: in another layer's graph, the node wheel lists the material's anchors under From layers, by layer. The node that's added has one output of the same type as the source. In its own graph an anchor works like a Named reroute.
  - A change in the source graph shows up in every layer that uses the anchor. It keeps working while the source layer is hidden, and when nothing else in that graph uses the output.
  - Any layer of the same material can use it, above or below. One that would make a loop can't be picked, the same rule as Layer input.
  - Renaming an anchor renames it everywhere. If it's deleted, the nodes that used it are marked like a Layer input without a layer.
  - Not from another material, because its UVs and size differ. Not in material shaders and post processes, which can't read layers.
  - For building it: an anchor needs an id of its own, because copying a layer or saving a smart material gives its nodes new ids. Nodes that don't lead to Output aren't worked out while the graph is closed, so an anchor has to count as an output too. Layers that use one have to be told when it changes, even if the source layer looks the same.
  - An anchor is listed under a heading for its layer, right after From layers. Hold menu and wheel only offer it in layers.
  - Copying a layer keeps its anchors, so the copy has its own of the same name. Duplicating an anchor in its graph makes a new one.
  - Painting on a layer whose anchor is used updates the other layers a moment after the stroke, like Layer input does.

## Build 122 — list, not started

- [ ] A Tile switch on Noise, so the left and right edges match, and the top and bottom. Today only White does.
  - With Tile on, Scale and Lacunarity are whole numbers, because the noise has to repeat a whole number of times. Every octave repeats at the edge too.
  - Perlin, Value, Cells, Ridged and Billow can wrap their grid. Simplex has a slanted grid that can't be wrapped the same way: find another way, or leave Tile out for it.
  - Tile does nothing while Position is wired into Coords. That noise already has no seams on the model.
  - The exported shaders have to give the same picture.
- [ ] Bricks: a brick that's cut by the left and right edges gets one Cell value and one size. Today the two halves differ in shifted rows.
- [ ] Blur, Directional blur, Warp, Edge detect and Grow and shrink get an option to continue across the texture's edge. Today they stop there, which leaves a line in a pattern that tiles.
- [ ] Warp gets three ways to push, in the one node, like Warp, Directional Warp and Vector Warp in Substance Designer.
  - A plain value in Direction: a choice between Angle and Slope. Angle pushes along the Angle setting, with 0.5 as no shift. Slope treats the value as a height map and pushes away from the white areas, so a noise bends the picture in every direction.
  - A color or a vector in Direction works as it does now: X is sideways, Y is up and down. The choice and Angle are hidden then, because they do nothing.
  - With nothing in Direction, the picture's own brightness is the value, as now.
  - Today a plain value always pushes diagonally, and Angle stays visible while something is wired in but does nothing.
  - Layers, material shaders and post processes, and the exported shaders, all give the same picture. The Underwater example uses a noise in Warp, so it needs a new look.
- [ ] Stripes gets a Type: Sharp (as now), Sine or Zigzag, so one node can drive Warp with a wave.
  - Sine and Zigzag start at mid gray and rise to white first, so Warp doesn't shift the edge where they start. Count is the number of waves, and Angle turns them as now.
  - Width only shows for Sharp.
  - At 0° and 90° they tile, like Sharp does. The exported shaders give the same picture.
- [ ] Bug: a project keeps the name "Untitled" after it's saved under another name, in the corner of the Model view and on the start screen's Continue card.
  - Cause: the name is set when a project is made or a model is imported (`modelName`) and stored in the file. Saving never changes it, and opening reads the stored name instead of the file's.
  - The project takes the file's name after Save, Save As and Open, and when the last session comes back. Files saved as "Untitled" before then show their own name once they're opened.
  - A project that was never saved keeps "Untitled", or the name of the imported model.
  - Exported texture folders and shaders use the same name, so they follow it too.
- [ ] Bug: Gradient lets Repeat be typed up to 4096 but counts anything above 32 as 32, in the app and in the exported shaders.
- Already seamless: Hex tiles, Splatter (Random and Grid) and Shape. Checker and Bricks need even counts, and Stripes 0° or 90°.

## Deferred — map baking and graph access

- [ ] Add a per-material Bake Maps panel with selectable outputs. Group related methods under one map entry. Support the current mesh and high-poly sources projected onto a UV-mapped target.
- [ ] Cover the 15 current texture bakers in [Adobe's baker reference](https://experienceleague.adobe.com/en/docs/substance-3d/bakers/bakers-settings/bakers-settings).
  - Ambient Occlusion, Ambient Occlusion from Mesh, Bent Normals from Mesh
  - Color Map from Mesh (including material IDs and vertex colors), Opacity Mask from Mesh
  - Curvature, Curvature from Mesh, Height Map from Mesh, Thickness Map from Mesh
  - Normal Map from Mesh (tangent or world space), World Space Normals (normal, tangent or binormal), World Space Direction
  - Position, Position map from Mesh, Transferred Texture from Mesh
- [ ] Include Convert UV to SVG as a separate vector export. Omit Adobe's deprecated duplicate Curvature from Mesh algorithm.
- [ ] Expose every baked texture under Inputs → Baked Map with a map selector. Preserve existing model input nodes and saved graphs. Refresh connected nodes after rebaking, retain connections on reopen and flag stale bakes after geometry or UV edits.
