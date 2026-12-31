# Shader graph: builds 118, 119 and 120

Status: approved on 2026-12-30. Builds 118 and 119 work on the iPad and are in main. Build 120 is on branch `build120/unreal-export`.

## Intent

PixelPaint paints textures in layers, and one built-in shader draws every material the same way. The user wants each material to have a shader of its own, like Unreal's material graph, and a post process that works on the whole view. Both should leave the app as HLSL, or in a form that moves into Unreal, Godot or Unity. **Unreal comes first.**

The order of things, which answers how this fits with layers:

> layers → the material's textures → **its shader graph** → the lit 3D view → **the post process graph** → the screen

Layers still make the textures. The shader graph starts from those textures and adds what a texture can't hold: glow at the edges, movement, anything that depends on the camera or on time.

## Decided by the user

- Unreal is the first engine.
- **HLSL is the main export. Nodes to paste is an option.** No Python script.
- There's an **HLSL node** for typing code in.
- The mockup's layout: the Shader section in the Material tab, a Shaders page in the View menu, a Shader slice in the node wheel, a Shaders section in the Export sheet.

## Goals

1. A new material looks exactly as it does today until its graph is changed.
2. What the view shows is the same code that gets exported.
3. The code reads well enough to change by hand.
4. Dragging a starred value updates the view at once, with no wait.

## Not included

- A Python script, or anything else that has to be run inside Unreal
- Godot and Unity files (a later build)
- Changing how light works inside a material. Unreal's normal materials don't allow it. Toon steps belong in the post process.
- Shadows, custom surroundings and turntables, which are postponed

## Approaches

**A. Extend the small interpreter that already runs live node layers.** Quick to start. It stops at 64 steps, can't run typed code, and produces nothing to export. The export would be a second version that could drift from the first.

**B. Write Metal for the view and HLSL for the export.** Each node is written twice, and nothing proves the two match.

**C. Write HLSL once, and translate it to Metal for the view.** *Chosen.* A graph becomes one piece of HLSL. A thin layer of matching names lets the iPad's Metal compiler accept it. The HLSL node works by itself, and the export is the code that was already running. It costs a short compile when the graph changes shape, and care with the few places where the two languages differ.

## How it works

### From graph to code

- `ShaderGraph` holds a `NodeGraph`, which of its values are starred, and whether it's on. A material has at most one. The project has at most one post process.
- `ShaderCode` turns a graph into HLSL in dependency order. It gives each used node one variable, named after the node, and leaves out nodes that lead nowhere.
- Shared functions (noise, shapes, blending) sit in a struct at the top. An Unreal Custom node is the inside of a function, where plain functions aren't allowed but a struct with functions is.
- Every typed value, starred or not, is read from a buffer. **Only a change of wires, nodes, options or typed code compiles again.**
- Starred values keep their names in the code. Two with the same name get a number.

### From HLSL to the view

- The compile runs in the background with `makeLibrary(source:)`. The last working version stays on screen until the new one is ready, and compiled versions are kept by their text.
- A fixed prelude makes the languages agree: `lerp`, `frac`, `fmod`, `atan2`, `ddx`, `ddy`, `mul`, `Texture2DSample`, `inout`, and versions of `pow`, `min`, `max`, `clamp`, `step` and `smoothstep` that mix a vector with a single number.
- Lighting stays in one file. The normal app build compiles it, and it's also shipped as text so a shader can be compiled around it.
- With no graph, the graph switched off, or the first compile unfinished, the material uses today's shader.

### Colors, directions and sizes

| | In the graph | Why |
|---|---|---|
| Colors in a material shader | Linear. Layers converts them with the same curve the view uses today. | Unreal's textures arrive linear, so blending gives the same answer there. |
| Colors in the post process | As shown on screen | Palettes and pixel steps are about final colors. In Unreal the material's Blendable Location is set to after tone mapping. |
| Normal | −1 to 1, with the green direction Unreal uses | The same numbers on both sides |
| Position | The object's box, 0 to 1, as in layers. World is a choice on the node. | The export converts from Unreal's axes and centimeters inside the code. |
| Time | Seconds | The same as Unreal's |

The same Blend node can therefore look slightly different in a shader than in a layer, because layers blend screen colors. The node's description says so.

## Build 118: material shaders

### Where it's found

- **Material tab → Shader**: a switch, **Edit shader**, the starred values, **Library** and **Reset**.
- **Edit shader** opens the node workspace with "Planet › Shader" at the top. Undo, groups, frames, copy, the wheel and the preview work as they do for layers.
- The first graph has **Layers** wired straight into **Material output**.

### The two fixed nodes

- **Layers**: Base color, Metallic, Roughness, Normal, Opacity, AO, Emissive, Height
- **Material output**: Base color, Metallic, Roughness, Normal, Opacity, AO, Specular, Emissive, Position offset

An empty pin on Material output uses Unreal's default for it. Height isn't on the output because the painted height already becomes the Normal.

### New nodes, in the wheel's Shader slice

| Group | Nodes |
|---|---|
| Surface | **Layers**; **Fresnel** (width, optional Normal); **Texture** (a picture or one of the material's maps, read at Coords); **Surface direction** (the normal including painted height) |
| Camera and time | **Time** (speed); **Camera direction**; **Camera distance** |
| Movement | **Pan** and **Spin** for Coords; **Position offset** (push along the surface or in a direction) |
| Code | **HLSL** |
| Post process only | **Scene**, **Outline** (dimmed until 119) |

### Nodes that already exist

- **Work:** UV, Position, Normal, Value, Color, Image, all Math nodes, Blend, Levels, Color ramp, Invert, HSV, Threshold, Posterize, Snap to palette, Switch, Noise, Gradient, Shape, Bricks, Hex tiles, Checker, Stripes, Splatter, UV mapping, groups and frames.
- **Dimmed in a material shader:** Blur, Directional blur, Grow and shrink, Edge detect, Pixelate, Transform, Warp and Dither work on a finished picture, and a material shader only knows one point at a time. For moving a pattern, Pan and Spin go into its Coords. Curvature, Ambient occlusion, Part mask and Island ID are measured from the model in the app, which an engine can't repeat. The layer nodes (Paint, Layer input, Everything below, Material fill) belong to layers. All of these still reach the shader through the painted layers.
- A dimmed node says why when it's tapped. A pasted or library group that contains one is refused with the same message.

### The HLSL node

- Tapping it opens the code editor from the mockup: code with line numbers, a row of symbol keys, Paste and Undo, the inputs, and the preview.
- **Inputs** have a name, a type (Value, Vector, Color or Texture) and a typed value when nothing is wired in. The name is the name in the code. Names that aren't valid in HLSL are corrected as they're typed.
- **Result** is Value, Vector or Color. The code ends in `return`. A single expression without `return` is accepted, as in Unreal.
- A texture named `Tex` is read with `Texture2DSample(Tex, TexSampler, UV)`, which is how Unreal does it.
- It compiles 0.4 seconds after the last key. A mistake marks its line and shows the message, and the view keeps the last version that worked.
- Code can't use Unreal's own functions, apart from `Texture2DSample`, because the app doesn't have them. The error says that when a name is unknown.
- The code is saved in the project and in the Library. Opening a project with code compiles it for the graphics chip only: it can draw, and it can't reach files or the network. A loop that never ends is stopped by iPadOS; the shader is then switched off and a message says which one.

### In the view

- Material shaders show in the normal lit view, while painting too. The single-channel views, X-ray and wireframe keep showing the layers.
- **View menu → Shaders** has the switches **Material shaders** and **Play time**.
- The view redraws by itself only while a visible shader uses Time, at up to 60 frames a second. It stops in the background, behind a full-screen panel, and with Play time off.
- **Position offset** moves what's drawn. The model, its UVs and the saved shape don't change. The brush finds the moved surface, and movement holds still while a stroke is being painted.
- Node pictures and the preview are drawn by the same compiled code, on a ball or on the UV square.
- Objects that share a material share its shader. Duplicating a material copies it.

### Library and saving

- A sixth Library tab, **Shaders**, has material shaders and post processes, each marked with its kind. Adding one replaces the current graph, as one undo step.
- Shaders are optional fields in the project file, so projects without them open as before.
- The workspace's "…" menu has **Share HLSL**, so real graphs can be tried in Unreal before build 120.

### Limits

- Six extra textures per shader, beside the material's own maps. Unreal allows 16 in one material and keeps some for itself. Sharing a sampler would allow more, but it ignores a texture's Nearest setting and blurs the pixels.
- A graph that's too large to compile says so and keeps the last version that worked.

## Build 119: post process

- **View menu → Shaders** adds the **Post process** switch, **Edit post process**, its starred values, **Library** and **Reset**.
- **Scene** has Color, Depth and Normal, and takes Coords. **Outline** makes a mask from depth and normal, with a width and a sensitivity. **Post output** takes Color.
- Nodes that need neighbors work here: Blur, Grow and shrink, Edge detect, Pixelate, Transform and Warp. Each one reads what's wired into it at other places on screen. Two can be chained. A third says it's too heavy.
- Blur uses a fixed number of reads, so a very wide blur looks coarser than it does in a layer.
- Material nodes (Layers, Fresnel, Position offset) are dimmed. Dither works here too, because it only needs to know which pixel it's on.
- The effect covers the background and the reference picture as well as the model. Where there's nothing, Depth is 100,000 meters and Normal is zero, in Unreal too.
- It shows while 3D display is Material. Views that show one step of the work, such as the UV checker or a node preview, leave it out.
- While it's on, the grid is drawn over see-through surfaces instead of behind them.
- Order on screen: reference picture, model with post process, then the grid, handles, wireframe, selection and stencil, which the post process never touches. They still hide behind the model.
- The eyedropper picks painted colors, not the color after the post process.
- The Shader workspace preview shows the model without the post process.

## Build 120: export

The Export sheet gets a **Shaders** section when the Unreal preset is chosen: **HLSL** or **Nodes to paste**, and a switch for each shader. Materials without a changed shader aren't listed.

### HLSL (main)

For each shader:

- `Planet.hlsl`: the code. Its first lines list the output type, the pins, the extra outputs and the starred values with their numbers. A changed Normal or Position offset has a file of its own, because Unreal works those out separately.
- `Planet node.txt`: the same code as a finished Unreal Custom node, with its pins, a texture sample for each map, and a parameter for each starred value, already wired. It's copied and pasted into an empty material.

Unreal can't open an `.hlsl` file as a material. The code has to sit in a Custom node, and the second file saves making that node by hand.

- Only outputs that the graph changes are in the code. Other maps come as texture samples to connect straight to the material.
- AO, Roughness and Metallic are read from the one packed texture that the Unreal preset already makes.
- The first changed output is the node's result, and the others are extra outputs with the pin's name.
- **Position offset is always a Custom node of its own**, because Unreal runs it at a different stage and there's a known fault with extra outputs there.
- A post process node comes with the Scene Texture nodes it needs, since Unreal only includes the reading functions when one is present.

### Nodes to paste (option)

- `Planet nodes.txt`: the whole graph as separate Unreal nodes, in the same arrangement.
- Math, Time, Fresnel, Pan, textures and starred values become Unreal's own nodes. Anything Unreal doesn't have becomes a small Custom node with its HLSL. So do the operations where Unreal gives other numbers: divide, modulo, smoothstep, normalize, rotate, and power with an exponent that can go below 0.

Both paste files start with numbered lines that say what to do in Unreal. Unreal skips those lines, so the whole file can be copied. A shader with a mistake in its code stops the export with a message that names it.

### What's left for the user in Unreal

1. Import the textures and set Filter to Nearest.
2. Paste into a new material.
3. Pick the textures, and connect the outputs that have a comment to the material pin it names. Pasting can't make those last wires.
4. Set what the first lines name, such as the blend mode, or the domain of a post process. Pasting can't change a material's settings.

The lighting is Unreal's own, so the result is close and not identical.

## Checks

- **On every GitHub run:** graphs with known HLSL are compared with saved files, every node and every example compiles for Metal, and each node gives the same numbers as its layer version when both get the same input.
- **On the PC, before a run:** the saved HLSL files compile with Microsoft's DXC, the compiler Unreal uses, inside a stand-in for Unreal's wrapper.
- **In Unreal:** paste the example shaders into a test project, compile them, and compare pictures. This starts in 118, so a wrong assumption shows up before the export is built on it.
- **On the iPad:** compile time, frame time with a shader and with a post process, painting with both on, and the Pencil on a surface with Position offset.

### What's known and what isn't

Read in Unreal 5.4's source: how a Custom node's pins become names, how textures and samplers arrive, extra outputs, and that a paste brings nodes and not the wires to the material. Compiled on the PC: a Custom node with shared functions in a struct, a texture and extra outputs, and the two code samples in the mockup.

Drawn in Unreal 5.4 for build 119: every post process node and example, as a post process material after tone mapping. Color, distance, direction, pixel blocks and typed code gave the numbers worked out for the same scene.

Pasted into Unreal 5.4 for build 120: every node, every example, every math and vector operation, stars, groups and pictures, both as one finished Custom node and as separate nodes. All of them compile, every wire arrives, and both ways draw the same picture. In a post process a few pixels along the edges of the model differ, and just as many differ when Unreal draws the same material twice.

Not tried yet: newer Unreal versions.

## My calls, easy to change

- Colors in material shaders are linear, to match Unreal.
- The brush follows the moved surface, and movement pauses during a stroke.
- Shaders get their own Library tab.
- Channel views show the layers and not the shader's result.
- Time runs in the view by default.
- One post process per project.
