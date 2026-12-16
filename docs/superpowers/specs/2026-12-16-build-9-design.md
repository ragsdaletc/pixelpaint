# Build 9 (M9) — shading tools, pressure curve, sun, layer gestures, polish

## Intent

PixelPaint is the user's own iPad app for painting hard-pixel PBR textures (Lethal Company / Valheim style) on 3D models with Apple Pencil Pro. After M8 (node layers) the user collected what they want next from daily use: faster pixel-art-native shading, better pressure feel, control over the 3D light, Procreate-like layer handling, and fixes for things that got in the way. The node overhaul from the same list is a separate milestone (M10) with its own design discussion; it is out of scope here.

Success: shading a model with a hand-built ramp feels like Aseprite's shading ink; layer handling feels like Procreate; none of the listed annoyances remain.

## Goals

1. **Gradient palette** — build an n-step ramp between two chosen colors and save it as a palette.
2. **Shading brush** — paints by stepping pixels along a ramp (user's choice: "step along the ramp").
3. **Pressure curve** — shape how pressure maps to the existing pressure modes.
4. **Sun gizmo** — move the 3D view's light direction.
5. **Layer gestures** — swipe right-to-left on a layer row reveals Lock, Duplicate, Delete; press-and-hold lifts a layer to move it between layers or into a group.
6. **App icon.**
7. **GUI fixes** (all from the user's list):
   - color picker menu doesn't scroll;
   - menus/panels only scroll when their content is taller than the space available;
   - layer channel chips laid out as two rows of rounded-square buttons (less cramped);
   - the shortcut wheel sometimes appears in the wrong place after moving between the 3D and 2D views — it must appear where it was summoned;
   - the long-finger-press shortcut must show the wheel where the finger was held;
   - in the node workspace preview window, tapping the Model/UV switch sometimes moves the window instead — taps on the switch must always switch.

## Non-goals

- Node overhaul, Shape width/height, Transform X/Y scale (M10).
- Auto-shading from light/curvature as a brush (that is node-layer territory).
- Changing how existing tools behave beyond the listed fixes.

## Anti-goals

- The shading brush must never produce a color that isn't on the ramp.
- Layer gestures must not make it easy to delete or reorder by accident (a slow scroll of the layer list must stay a scroll).

## Constraints

- Swift 5, SwiftUI + UIKit where gestures need it, Metal; iOS 17.0 target (17.5 Pencil APIs behind `@available`); iPad Pro 13" M5 + Pencil Pro.
- Built on GitHub Actions (macos-15-intel); tests can't touch `Compositor.shared` or render pipelines; pure logic must be unit-tested.
- Hard pixels everywhere; existing undo model (one step per stroke / per action).
- Project files: add new data as optional fields so v3 files keep loading and the version stays 3 unless a field can't be optional.

## Approaches considered

**Shading brush behavior** (user picked 1):
1. *Step along the ramp* — each stroke moves a pixel one step lighter or darker on the ramp. Builds shading by layering passes; stays on-palette. **Chosen.**
2. *Pressure picks the step* — fast but hard to hit exact steps.
3. *Model picks the step* — light/curvature decide; closer to a node layer.

**Build order / packaging**: everything except the node overhaul ships together as build 9; the node overhaul becomes M10 after a separate discussion. (Alternative of one giant build was rejected: the node work needs its own design and would hold up the quick wins.)

## Design

### 1. Gradient palette
- New "Gradient…" action in the palette panel opens a small sheet: start color, end color (wells, default to current primary/secondary), steps 3–16 (default 6), blend: **Straight** (interpolate in OKLab, perceptually even) or **Hue-shifted** (shadows drift cooler, highlights warmer; one "Hue shift" amount slider, default moderate), live preview strip.
- Save creates an ordinary user palette named "Ramp" (editable name), colors ordered dark→light by perceived lightness, and makes it the active palette. Built-in palettes are untouched.
- **User's decision:** any palette acts as a ramp, in the order its colors are listed (first = dark end, last = light end). A generated ramp is just a well-ordered palette. Duplicate colors: the first occurrence is the pixel's position.
- Because order now matters, swatches in a user palette can be **reordered** (press-and-hold a swatch and drag it to a new slot; one palette edit). Editing a built-in makes a user copy first, as today.

### 2. Shading brush
- A new tool next to the brush (top bar and radial menu option), using the current brush shape, size, dither, pressure and stencil/mask rules like the normal brush, on the base color channel only.
- Mode toggle in its options: **Lighten** (toward the end of the list) / **Darken** (toward the start) (default Lighten); a temporary flip gesture is the builder's choice, must be discoverable in the tool's options.
- Pressure affects only brush size (curve applied); opacity pressure does not apply to shading. Dither-pattern gaps are skipped. Mirrored stamps and every stamp path (3D, UV, line fills) share one per-stroke touched-pixel set so each pixel steps at most once per stroke.
- Per stroke, each pixel steps at most once (a pixel touched many times in one stroke still moves one step). A new stroke can step it again.
- Pixel on the ramp: moves one step toward the light or dark end; at the end it stays.
- Pixel not on the ramp (exact match): first snapped to the nearest ramp color (OKLab distance); that snap is the pixel's change for this stroke.
- Transparent pixels are left alone. Alpha is preserved.
- Respects layer lock-transparency, masks, node-layer blocking (same block reasons as the brush).
- Works in both the 3D and UV views; one undo step per stroke.
- No active palette or a palette with fewer than 2 colors: the tool shows the standard toast "Pick a palette with at least two colors to shade with."

### 3. Pressure curve
- In the brush panel under the pressure mode: a small curve editor (input pressure → output 0–1) with 2 draggable control points (cubic), plus presets Soft, Linear, Firm. Applies to whatever pressure mode is active (size or opacity) and to the shading brush.
- One app-wide curve saved in UserDefaults (on the iPad, not in projects), not per brush.
- The curve's input is raw Pencil pressure. The default preset ("Default") reproduces today's response exactly (`min(1, pressure × 1.6)`), so nothing changes until the user picks Soft, Linear or Firm.

### 4. Sun gizmo
- A small sun disc in the top-right corner of the 3D view, inside a faint circle (a virtual trackball). Dragging it rotates the light direction; double-tap resets to the default direction. The lit model updates live.
- Light direction is saved with the project (optional field) and defaults to today's fixed direction for older files.
- Only in the 3D view (in split layout, in the 3D pane's top-right corner); the node preview's model mode uses the same light. Display only — it never affects textures, bakes or exports.
- The direction is stored model/world-relative (it doesn't swing as the camera orbits).

### 5. Layer gestures
- **Swipe right-to-left** on a layer row reveals three buttons behind it: Lock, Duplicate, Delete (red). Swiping far triggers nothing destructive automatically; a tap on a button is required. Tapping elsewhere, swiping back, or scrolling the list closes it. Groups get the same row actions. Finger and Pencil both work.
- **Lock (user's decision: a new full lock):** a locked layer or group can't be painted (new block reason with its own toast, e.g. "This layer is locked."), moved, reordered, grouped/ungrouped, or deleted until unlocked; its settings are read-only; the row shows a padlock. Locking a group locks its contents' position too (children can't be dragged out). Saved as an optional `locked` field (older files load as unlocked). Existing "lock transparent pixels" stays as it is.
- **Press-and-hold** (~0.35 s) lifts the layer: the row scales up slightly and follows the finger/Pencil; other rows animate apart to show the drop slot; holding over a group row for ~0.5 s highlights it and dropping inserts the layer into that group (top of the group); dragging near the list's top/bottom edge auto-scrolls. Release drops; dragging out of the panel cancels. One undo step.
- Replaces the current system drag-and-drop on rows. Moves must still respect the node-layer loop refusal from M8.
- The layer list may be rebuilt on UIKit (collection/table view hosted in SwiftUI) so scroll, swipe and lift don't conflict; a slow vertical drag stays a scroll. No multi-select.

### 6. App icon
- A 1024 px app icon in an asset catalog wired into the project. Style: pixel-art, readable at small sizes. The builder produces two or three candidates as PNG previews; the controller shows them to the user mid-build and commits the chosen one. A placeholder icon is committed first so CI stays green.

### 7. GUI fixes — behavior required
- Panels size to their content; a ScrollView only engages when content exceeds the available height (the color picker never needs it on a 13" iPad).
- Channel chips: two rows of rounded-square buttons with clear labels/icons, consistent spacing, in the layer settings and wherever chips appear.
- Shortcut wheel: always centered at the touch/pen location that summoned it, in whichever view it was summoned (3D or UV), after any view switch. Long finger press shows the wheel at the held finger's location.
- Node preview window: the Model/UV control gets priority over the window-drag gesture; only drags starting on the title area outside the control move the window.

## Testing

- Unit tests (pure Swift): palette swatch reorder, lock rules (block reasons, move/delete refusal), ramp generation (step count, endpoints exact, ordering, straight vs hue-shifted bounds), shading step logic (on-ramp step, end clamp, off-ramp snap, once-per-stroke, transparency untouched), pressure curve evaluation (presets, monotonic, endpoints), sun direction math (drag → direction, reset, encode/decode in project), layer drop-target logic (slot index, group insertion, loop refusal), wheel placement math, scroll-needed decision.
- Device checklist for the gesture/visual items.

## Left to the builder

Exact visuals (sizes, colors, animations), the shading-mode quick-flip gesture, curve editor control-point style, sun trackball mapping details, icon candidates.
