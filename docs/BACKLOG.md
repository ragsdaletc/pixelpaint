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

## Build 109 — planned

- [ ] Mirror paint in the 3D view, across X, Y and/or Z in any combination.
  - Mirror around the painted object's origin or the center of its mesh, with an offset per axis.
  - Show the mirror planes on the model while mirroring is on.
  - Today's X/Y/Z buttons already mirror brush strokes in both views, but always around the center of the whole scene, so with several objects the copy usually misses. Replace that center.
  - Match the axis names to the Model view (Z up). The paint buttons currently have Y and Z the other way around.
  - The bucket, island and triangle fills mirror too. They ignore mirroring today.
- [ ] Remove the Mix node from the node menus and search. Blend covers it. Graphs that already use Mix keep working.
- [ ] One radial menu for every mode (design not approved yet).
  - Model Object, Model Edit Vertex/Edge/Face, UV Island/Vertex/Edge/Face and Paint each have their own slots, and every tool of a mode can be reached from its wheel.
  - Submenus group related tools. Missing from the wheels today: Delete, Hide/Unhide faces, Normals, curve Points and To mesh in Model; Seams and Stack in UV; Mirror Y and Z in Paint.
  - Use Paint's add, remove and reorder customizer for every mode. Model's page only offers Object today because its mode picker comes up empty, so the Edit wheels can't be customized.
  - Remove Nodes from the customizer.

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
