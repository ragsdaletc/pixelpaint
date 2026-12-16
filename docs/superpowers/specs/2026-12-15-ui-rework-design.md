# UI rework (M7) — design

Status: draft for approval · 2026-12-15

## Intent

The app grew one milestone at a time and its UI shows it: the top bar has to be swiped
sideways to reach everything, tools hide in popovers, and the material panel mixes painting
settings with texture setup. The user paints with an Apple Pencil Pro on an iPad Pro 13" M5
and wants the most-used things under the Pencil (squeeze, double-tap, hover, barrel roll),
a top bar that fits on screen, and a layers panel closer to Substance Painter's.

Success: every control fits without horizontal scrolling; switching tool, brush and color
never needs a trip to the top of the screen; old projects open looking the same.

## Goals

1. Radial menu (Pencil squeeze or finger long press) for tools, brush panel, stencil and color.
2. A top bar that fits in one row on the 13" iPad in landscape and portrait.
3. Pencil hover preview and barrel-roll brush rotation; double-tap follows the iPadOS setting.
4. Material settings split: base values into the layers panel, texture setup into the Material menu.
5. Layers panel: drag to reorder, thumbnails, channel chips, per-channel blend mode and opacity
   with a Substance-like set of modes.

## Non-goals

- Node graphs (next projects). Leave room only: nothing here should assume the canvas is the
  only workspace.
- Fixing the tabled limits (FBX textures, mirrored line/rect, plain Save, etc.).
- Changing painting behavior other than what's listed.

## Anti-goals

- A top bar that still scrolls sideways.
- The radial menu opening by accident while painting.
- Old projects changing appearance after loading.

## Constraints

- iOS deployment target stays 17.0. Squeeze, barrel roll and `UIPencilInteraction` squeeze APIs
  need 17.5: guard with `#available` and fall back to the finger long press.
- SwiftUI + Metal as today; no new dependencies.
- Built unsigned on GitHub Actions (macOS Intel runner), installed with Sideloadly. No test
  target exists; verification is a clean build plus the on-device checklist below.

## Approaches

1. **Rework the existing SwiftUI views and extend the Metal compositor (chosen).** Keeps
   everything that works; the blend shader gains modes and per-channel parameters.
2. UIKit rewrite of the chrome: more control over gestures, but large risk for no visible gain.
3. Third-party radial menu / layer list packages: adds dependencies and still needs custom
   Pencil handling.

Only (1) fits; the user agreed to go ahead with the UI on that basis.

## Design

### 1. Radial menu

- **Opens on:** Apple Pencil Pro squeeze (`UIPencilInteraction`, iOS 17.5+), centered at the
  Pencil's hover location if hovering, otherwise at the last touch point. Or a **finger** long
  press (0.45 s, under 10 pt of movement) on the 3D or UV canvas. A Pencil held still never
  opens it.
- **If the iPadOS squeeze preference is "Off" (`.ignore`)**, squeeze does nothing; long press
  still works. *(builder's call — respects the system setting)*
- **Layout:** a ring of up to 10 slots around a center dot, about 220 pt across, clamped inside
  the screen. The center dot shows the current brush color; tapping it opens the color panel.
- **Default slots:** Brush, Eraser, Eyedropper, Fill, Island fill, Line, Rectangle,
  Brush panel, Stencil.
- **Choosing:** tap a slot with Pencil or finger. Tapping outside, or squeezing again, closes it.
  The selected tool's slot is highlighted. Line and Rectangle are dimmed in 3D-only layout,
  with the existing "UV view only" toast when chosen.
- **Panels open near the menu:** Brush panel, Stencil and Color open as floating panels anchored
  where the menu was (clamped on screen), not as top-bar popovers. Tap outside to close.
- **Customizing:** View menu → "Customize radial menu…" opens the same kind of editor the quick
  bar had (reorder, remove, add, reset). Actions available: all of the quick bar's, plus
  Brush panel, Stencil, Palette, Undo, Redo. Stored in `@AppStorage("radial.items")`.
- **The quick bar is removed.** `QuickAction` is reused and renamed `RadialAction`.

### 2. Pencil double-tap, hover, barrel roll

- **Double-tap** follows `UIPencilInteraction.preferredTapAction`:
  - Switch eraser: toggles between the current tool and the Eraser.
  - Switch previous: toggles to the previously used tool.
  - Show color palette: opens the color panel at the Pencil's position.
  - Show ink attributes: opens the brush panel there.
  - Ignore: nothing.
- **Hover** (`UIHoverGestureRecognizer`, Pencil only): draws an outline of the exact texels the
  next stamp would cover, on the model and in the UV view, including mirror copies. It hides when
  the Pencil touches down or leaves hover range.
- **Barrel roll** (iOS 17.5+, `rollAngle` on touches and the hover recognizer): when the
  top-bar Roll toggle is on, a **square** brush rotates by the roll angle, and a stencil rotates
  while "Move and resize with fingers" is on. Round brushes are unaffected. Off by default.

### 3. Top bar (one row, left to right)

| Item | Behavior |
|------|----------|
| File menu | unchanged |
| Material menu | pick material, show/hide, isolate, show all, **Texture setup…** |
| Size slider | 1–64, value shown beside it (replaces the stepper) |
| Pressure button | tap cycles Size → Opacity → Off; label shows the current mode |
| Roll toggle | on/off, lit when on; hidden before iOS 17.5 |
| Tool options | only for Fill/Island: "Connected" toggle + "Match: All / Layer"; only for Rectangle: "Filled" toggle |
| Palette button | swatch-grid icon; popover with the palettes section moved out of the color panel (choose, restrict, import, edit, swap). Shows the active palette's name when one is restricting. |
| Dither menu | the dither patterns; icon lit when not Off |
| X Y Z | mirror toggles, filled/tinted when on |
| Layout picker | unchanged |
| View menu | unchanged, plus "Customize radial menu…", minus the quick bar toggle |
| Layers button | icon only; shows/hides the layers panel |

Removed: undo/redo buttons, Fit, the gear (tool options) button, the color swatch and the brush
button (both now in the radial menu), the Layers label.

Where the gear's other contents go: outline and quick AO bake go to the layer row's long-press
menu; the stencil gets its own floating panel (radial slot).

**Fit replacement:** a one-finger double-tap on empty space (no model under the finger) reframes
the 3D view; in the UV view, a one-finger double-tap anywhere reframes the texture.

Undo/redo stay on two- and three-finger taps and keyboard shortcuts, and can be added to the
radial menu.

### 4. Material settings

- **Base row** pinned at the bottom of the layers panel. Thumbnail shows the base value of the
  current view channel. It can't be dragged, hidden or deleted. Selecting it shows the per-channel
  base values (today's MaterialPanel fill controls), normal strength and emissive strength.
  While Base is selected, painting shows the toast "Select a layer to paint." (stored as
  `PaintMaterial.baseSelected`, cleared when any layer is selected).
- **Texture setup…** (Material menu) opens a sheet: texture resize, texel density readout and
  target-density resize, make UVs automatically. Same code as today's MaterialPanel sections.
- The material panel and its top-bar button are removed.

### 5. Layers panel

- **Rows:** drag handle, eye, 28 pt thumbnail, name, tags (opacity %, lock, M). The blend tag is
  replaced by chip tags (below).
- **Drag to reorder**, including into and out of groups: dropping on the upper or lower third of
  a row places the layer above or below it; dropping on the middle of a group row puts it inside.
  One undo step per move. The up/down buttons are removed.
- **Thumbnails:** a nearest-neighbor 28×28 render of the layer's image for the channel the View
  mode shows (Lit, Normal → base color). Groups show a folder icon, fill layers a swatch of their
  material for that channel, adjustment layers their icon. Re-rendered (debounced, ~0.3 s) when
  the layer changes or the view mode changes.
- **Rename** happens in place: double-tap the name to edit it.
- **Settings for the selected layer:** opacity slider (master, multiplies every channel), then the
  **channel chips**, then mask / fill / adjustment controls as today. The layer-wide blend picker
  is removed.
- **Channel chips:** one row of seven, labeled Color, Rough, Metal, Opac, Height, Emis, AO. Lit
  means the layer uses that channel and dark means it doesn't. Tap toggles. **Long-press** opens a
  small popover: blend mode (grouped list), opacity slider for that channel, "Apply to all
  channels". A chip whose blend isn't Normal at 100% shows a short tag under it (for example
  "Mul 70").
  Groups also get chips; their blend applies to the group result, and a dark chip skips the
  whole group for that channel. *(builder's call — today groups ignore channel settings)* Adjustment layers keep their
  channel chips without blend settings.

### 6. Per-channel blending

- **Data:** `LayerNode.channelBlend: [Channel: ChannelBlend]` with
  `ChannelBlend { mode: BlendMode, opacity: Float }`; a missing entry means Normal at 100%. The
  layer-wide `blend` field is removed after migration.
- **Effective opacity** for a channel is layer opacity × channel opacity × mask.
- **Modes** (`BlendMode` raw values are new and stable):
  - Normal and replace: Normal, Replace, Passthrough (groups only)
  - Darken: Multiply, Darken, Linear burn, Color burn, Subtract, Divide
  - Lighten: Screen, Lighten, Add (linear dodge), Color dodge
  - Contrast: Overlay, Soft light, Hard light, Linear light, Vivid light, Pin light
  - Compare: Difference, Exclusion
  - Color components: Hue, Saturation, Color, Value (color channels only; on scalar channels
    they act as Normal)
  - Height: Signed add, result = below + (layer − 0.5) × 2, clamped 0–1
  - Formulas follow the standard W3C/Photoshop definitions; Replace keeps today's behavior.
    Divide and Color dodge/burn guard against division by zero.
- **Passthrough:** the group's children composite straight into the parent target (no isolated
  group texture); the group's opacity and mask multiply each child's effective opacity.
  *(builder's call — a simple, predictable approximation of Substance's behavior)*
- **GPU:** `layer_blend_fragment` takes the mode from its params as today; the compositor passes
  the channel's mode and opacity per draw. `cpuSample` mirrors every mode for the eyedropper.
- **Painting** is unaffected: blend only changes compositing.

### 7. Project files

- Format version becomes 2. `LayerRec` gains `channelBlend: [String: {mode, opacity}]`.
- **Loading version 1:** the old `blend` (0 Normal, 1 Multiply, 2 Add, 3 Overlay, 4 Replace)
  maps to the new mode, applied to every channel at 100%. The autosave migrates the same way.
- Version 1 builds can't open version-2 files (they already report "saved by a newer version").

## What's left to the builder

- Exact sizes, spacing, animations and SF Symbol choices.
- How drag and drop is built (SwiftUI `draggable`/`dropDestination` or a custom gesture), as
  long as it meets the drop rules above.
- How hover outlines are drawn (overlay pass vs. reusing the wireframe pipeline).
- Bump `CURRENT_PROJECT_VERSION` to 7.

## On-device checklist

1. Squeeze opens the radial menu at the Pencil; a finger long press does too; painting never does.
2. Every default slot works; the brush, stencil and color panels open near the menu.
3. Radial customization survives an app restart.
4. Double-tap follows the iPadOS Pencil setting.
5. The hover outline matches the texels a tap then paints, including mirror copies.
6. Roll on: a square brush rotates with the Pencil.
7. The top bar fits without scrolling in landscape and portrait.
8. Mirror buttons look different when on.
9. Base row values change only unpainted areas; Texture setup works as before.
10. Drag reorders and moves layers in and out of groups; one undo per move.
11. Thumbnails follow the View mode.
12. Per-channel blend: a layer set to Multiply on color and Signed add on height looks right, and
    the eyedropper reads the composited value.
13. An M6 project opens looking identical.
