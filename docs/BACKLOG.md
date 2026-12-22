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
