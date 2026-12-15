# Pixel PBR Painter — Spec (v1)

A native iPad app for painting hard-pixel PBR textures onto 3D models, for a
retro/early-3D art style (think Lethal Company, Valheim). Working title only.

## Platform and tech

| Area | Choice |
|---|---|
| Language / UI | Swift, SwiftUI for panels; Metal views for 3D and UV canvases |
| Rendering and painting | Metal (render + compute shaders) |
| glTF/GLB import | cgltf (single-file C library) |
| OBJ import | tinyobjloader (handles .mtl) |
| FBX import | ufbx (single-file C library) |
| Input | Apple Pencil (pressure, tilt, hover where supported); fingers for camera |
| Build | GitHub Actions macOS runner produces an unsigned .ipa |
| Install | Sideloadly on Windows signs with your Apple ID. Free ID: re-sign every 7 days. Paid ($99/yr): 1 year |

## Features

Numbers match the reviewed list. Every item below is in scope.

### Importing models
1. glTF/GLB import
2. OBJ import (+ .mtl)
3. FBX import
4. Multiple materials per model, each with its own texture set and layers
5. Import existing textures as starting layers
6. Auto-UV fallback (box projection) for models without UVs

### Texture setup
7. Per-material texture size, 16 to 2048 px, non-square allowed
8. Nearest filtering everywhere, no mipmap blending
9. Texel density readout (px per meter)
10. Nearest-neighbor resize of existing textures

### 3D viewport
11. Touch orbit / pan / zoom (Pencil reserved for painting)
12. Live PBR preview with a light and an environment map
13. *(removed: retro render preview)*
14. View modes: lit, base color only, each channel on its own
15. Wireframe overlay; hide or isolate mesh parts

### Painting
16. Paint directly on the 3D model, whole pixels, no anti-aliasing
17. Paint in the 2D UV view with a UV wireframe overlay; both views update live
18. Strokes continue across UV seams
19. Pixel brush (square/round, integer size); pressure maps to size or opacity
20. Eraser, multi-channel eyedropper, fill bucket
21. Fill a UV island with one tap
22. Mirror painting along X / Y / Z
23. Line and rectangle tools in the UV view
24. Dithering brush and patterns
25. Stencil / decal projection
26. Auto-shading helpers (outline color, quick AO pass)

### Color and palettes
27. Color picker (HSV + hex)
28. Palettes: restrict painting to a palette; import .gpl / .hex / Lospec
29. Palette swap for a layer or material

### PBR channels
30. Base color, roughness, metallic, opacity, normal
31. Paint height and convert it to the normal map automatically
32. Emissive
33. Specular/glossiness export; paintable AO channel
34. One stroke paints several channels at once
35. Saved material presets (wood, iron, rust, cloth, stone, ...)

### Layers
36. Add, delete, duplicate, reorder, rename, show/hide, opacity
37. Per-layer channel toggles
38. Blend modes: normal, multiply, add, overlay, replace
39. Layer masks; lock transparent pixels
40. Layer groups
41. Fill layers (a material everywhere, shaped by a mask)
42. Adjustment layers (hue/saturation, levels)
43. Deep undo/redo

### Saving and exporting
44. Project file saved through the Files app (model + layers + settings)
45. Export one PNG per channel
46. Export presets: Unity, Unreal, Godot, glTF (packed maps)
47. Export glTF/GLB with textures applied
48. Autosave and crash recovery

### Interface
49. Split view: 3D + UV side by side, either one full screen
50. Gestures: two-finger tap undo, three-finger tap redo; hardware keyboard shortcuts
51. Customizable quick-access toolbar

### Later, not in v1
- **Procedural node graph** (wanted later; the architecture leaves room for it, see below)
- Not planned: sculpting or editing the model, animation/rigging preview, collaboration or cloud sync

## Architecture

### Data model
```
Project
 ├─ Mesh (positions, normals, UVs, submeshes → material index)
 └─ Material[]
     ├─ TextureSet: width × height
     ├─ Layer tree (layers and groups)
     │   └─ Layer: name, visible, opacity, blend mode,
     │             enabled channels, per-channel pixel data, mask
     └─ Composited output, one texture per channel (GPU cache)
```

### Compositing
- Each channel is composited bottom to top on the GPU with a compute shader,
  only for the tiles that changed. Output textures are sampled with nearest
  filtering by the viewport.
- The compositor is built as a small graph: each layer is a node that outputs
  per-channel images, and blend steps are nodes too. A layer stack is just a
  straight line in that graph. **This is what lets the procedural node graph be
  added later** as a new kind of layer source (e.g. a "procedural fill layer")
  without rewriting the engine.

### Painting on the model
1. **Hit test:** render the mesh into an offscreen buffer that stores UV,
   triangle ID and world position, then read the pixel under the Pencil.
2. **UV-space position map:** once per material, rasterize the mesh in UV space
   and store each texel's world position and normal.
3. **Brush:** a stroke paints every texel whose world position is inside the
   brush radius (and facing the camera). This is what makes strokes continue
   across UV seams, and it keeps pixels hard because whole texels are filled.
4. In the UV view, the brush works directly in texel coordinates.

### Undo
- Textures are split into 32×32 tiles. Before a stroke changes a tile, the old
  tile is saved. Undo restores the saved tiles. Memory stays small even with
  deep history.

### Project file
- A package folder (`.pxpaint`) containing `project.json`, the original model
  file, and lossless PNGs per layer and channel. It can be opened from or saved
  to anywhere in Files, including iCloud Drive.

## Milestones

| # | Goal | Features |
|---|---|---|
| M0 | **Build pipeline works**: an empty Metal app built on GitHub Actions and installed on your iPad with Sideloadly | — |
| M1 | **First paintable model** | 1–3, 7, 8, 11, 12, 16–19, 20 (eraser, eyedropper), 43 (basic), 49 |
| M2 | Layers | 36–40, 43 (tile undo), 50 |
| M3 | Full PBR | 30–35, 14 |
| M4 | Tools and palettes | 20 (fill), 21–29, 15 |
| M5 | Files and export | 44–48, 4, 5 |
| M6 | Remaining and polish | 6, 9, 10, 41, 42, 51 |

M0 comes first because if the build and install path doesn't work, nothing
else matters.
