# All styles: smooth and realistic textures beside pixel art

Status: approved. Build 123 is being built.

This was five builds at first. They were combined into three, because every build needs a Mac on GitHub to compile and test it.

## Why

The app was made for pixel textures. It should also serve smooth, hand-painted work and realistic PBR work, and keep the pixel style exactly as it is. Once both work, the focus moves to speed and memory.

## Goals

- A material is either Pixel or Smooth. One project can hold both.
- A Pixel material looks, paints and exports as it does in build 122.
- Smooth, hand-painted work is complete after build 123, realistic work after build 125.
- 4096 textures that stay fluid on an iPad Pro.

## Not goals

- Sculpting, or a second app mode.
- UDIMs (several texture tiles for one material).

## Approaches

1. **A setting per material: Pixel or Smooth (chosen).** One switch sets filtering, padding, resizing and the brush's edges. It changes how stored pixels are read and how new ones are made, never the ones that are there, so it can be switched back and forth.
2. **A setting for the whole project.** Simpler, but a crisp sign on a smooth wall needs two projects.
3. **A separate choice for each thing** (filter, padding, resizing, brush). The most control, but easy to end up with a mix that looks wrong in the engine.

For the order, doing 4096 first was considered. Filtering and soft brushes don't depend on how pixels are stored, so they come first and can be used sooner. 16-bit channels and 4096 do depend on it, so they come after the storage is rebuilt, and nothing is built twice.

## Today, from the code

- Every texture is read with nearest filtering and has no smaller copies (mipmaps): 3D view, UV view, layers, pictures, GLB and the Unreal instructions.
- Round and square brushes either cover a pixel or don't. Size stops at 64. Imported tips can be soft, but are kept at 64 × 64.
- Paint reaches one pixel past an island. Automatic UVs leave two pixels between islands.
- Normals come from Height alone. A model's own normal map is skipped on import.
- Paint is stored with 8 bits for each of red, green, blue and alpha, for single-value channels too, in full-size images.
- Each image exists twice, once for painting and once for drawing. At 2048 that's 16 MB each, at 4096 it's 64 MB each.
- The place of every pixel on the model takes at least 42 bytes per pixel: about 170 MB at 2048 and 670 MB at 4096.
- Strokes are worked out on the processor, one pixel at a time.
- The autosave copies every image in the project while the screen waits.

## Build 123: smooth look and smooth painting

### Look

- **Texture style: Pixel / Smooth** in Texture setup and on the Base row. New materials take the style of the one that was selected, and the first one is Pixel.
- **Filtering** for Smooth: linear, with mipmaps and anisotropy, in the 3D view and in the UV view when zoomed out. Zoomed in close, the UV view shows the real pixels.
- **Edge padding:** the finished channels are continued past every island, on the graphics chip, for display and export. Painted pixels aren't touched. Pixel keeps its one pixel.
- **Normals from Height** with a softer filter for Smooth.
- **Resizing** averages when shrinking and interpolates when growing, for Smooth.
- **Automatic UVs** leave more room between islands for Smooth, depending on the texture size.
- **Smooth model outlines** in the 3D view (multisampling), for both styles, in the View menu.
- **Export:** the GLB's sampler and the Unreal instructions follow the style. Upscaling stays for Pixel only.
- Imported models whose textures ask for linear filtering start as Smooth.

### Painting

- **Hardness** for round and square brushes, 0 to 100%. At 100% the edge is still smoothed over one pixel. On Pixel materials it's hidden, and the edge stays hard.
- **Brush size** up to 256, with a slider that is finer at small sizes. 1024 follows in build 125, when strokes run on the graphics chip.
- **Flow,** how fast a stroke builds up, beside the opacity by pressure that exists.
- **Brush tips** are kept at up to 256 × 256 and read smoothly.
- **Lines, shapes and curves** get smooth edges. The color fill and the selection get a soft edge option.
- **Stencil, projection and picture layers** read smoothly.
- **Transform, Warp and UV mapping nodes** move by parts of a pixel, and the Image node reads smoothly. Exported materials do the same. A post process keeps moving by whole dots of the screen, because it isn't part of a material.
- Dither, snap to palette and the shading brush stay available on both, and keep working on whole pixels.

## Build 124: detail and baking

- **A Normal channel** for layers: a normal map as a picture, from a node graph, or from a stencil. Layers combine as detail normals, over the normals from Height.
- **Normal maps come along** when a model is imported, with a choice of green up or down.
- **AO** with more rays and no steps, and with a distance setting. The 5-step version stays for Pixel.
- **Curvature** with a width setting. Today it always looks 2.5 pixels around.
- **High-poly baking** copies the detail of a dense model onto the simpler one being painted.
  - The dense model is another object in the scene, or a file that's opened only for baking and isn't stored in the project.
  - It bakes Normal, AO, Height and Curvature, and a color for each of the dense model's materials, to make masks from. Each one can be switched off.
  - A Reach setting says how far from the surface to look. A preview marks places where nothing was found.
  - With several objects, matching by name keeps neighbors from leaving marks on each other.
  - The result is a layer called Baked maps. Baking again updates it, and the layers above stay as they are. The layer shows when the model or its UVs have changed since.
  - It works for both styles. It's in this build because it needs the Normal channel, and because AO and baking trace the same rays.
  - The wider list of bakers and the Baked Map node stay in the backlog under "Deferred".
- **Inspecting:** the normal view and single channels work for the new channel, and every export preset includes it.

## Build 125: optimization, then 4096

### Memory and saving

Measure first: a heavy test project made by the app itself, and new rows in the timing readout for strokes, saving and memory.

- **Tiles:** images are stored in blocks, and empty blocks take no memory.
- **One copy** that painting and drawing share.
- **Single-value channels** store one value and its coverage, half of today.
- **Autosave** writes only the blocks that changed, and doesn't hold up the screen.
- **Undo** keeps blocks that weren't changed shared with the picture.
- **The place of every pixel** is kept in a smaller form, and only for the materials in use.

### Strokes and nodes

- **Strokes on the graphics chip,** for the brush, eraser, smudge, blur and clone. Brush size goes up to 1024.
- **Layers** are mixed again only where something changed.
- **Node graphs** recompute only the changed area where the nodes allow it, and pause while they can't be seen.
- **4096 × 4096** textures, for both styles.
- **16-bit channels** as a choice for Height and Normal, and 16-bit PNG for those two.

Build 125 can be split if it gets too big. Each build has to be usable by itself.

## Targets for the optimization

On an iPad Pro with an M5, with five painted layers of three channels each:

| | 2048 | 4096 |
|---|---|---|
| Time per frame while orbiting and painting | under 8 ms | under 8 ms |
| Longest wait during a stroke | under 16 ms | under 16 ms |
| Memory for the textures | under 300 MB (about 750 MB today) | about 1 GB (would be about 3 GB today) |

Today's memory is worked out from the code, not measured. The first step of build 125 measures it. In build 113, orbiting and drawing took about 1 to 3 ms per frame, with longer waits for big brushes.

## Risks

- **Strokes on the graphics chip** have to give the same pixels as today for Pixel materials. Tests compare the two, stroke by stroke, before the old way goes.
- **The simulator on GitHub can't blend layers.** The new parts are written as compute kernels, which it can run.
- **Dense models** can have millions of triangles. Baking reads them without drawing or editing them, shows its progress and can be cancelled. The simulator on GitHub may not be able to trace rays on the graphics chip, so the tests use a slower way that gives the same result.
- **Mipmaps cost time** after each change. They're made only for the changed material, once per frame.
