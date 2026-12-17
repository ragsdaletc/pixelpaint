# Build 11 (M11): Node workspace, groups, Painter-style masks

## Intent

Build 10 gave node layers the building blocks for real textures. On the iPad, the user now hits friction in *working* with them:

- Adding nodes means scrolling a library list.
- Graphs can't be organised: there's no multi-select and no way to fold a sub-graph into a reusable node.
- The preview can only show a whole node, not one output (for example, just the red channel of a split image color).

Layer masks also don't behave like Adobe Substance Painter, the tool the user knows:

- A mask only comes from "Add mask", which is always white.
- Painting the mask needs a toggle buried in layer settings.
- There's no way to see the mask.

Finally, renaming a layer with the Apple Pencil leaves the name field open when the Pencil taps elsewhere.

Build 11 makes the node workspace quick to build in and organise, brings masks in line with Painter, and fixes the rename.

## Goals

### Node workspace

1. **Add-node wheel.**
   - A plain **+** button (no label) on the node canvas opens a radial wheel with five slices: **Inputs, Generators, Math, Adjust, My nodes**. These match the library's categories, plus the user's saved custom nodes.
   - Tapping a slice shows its nodes. Generators (10) and Adjust (13) open as a short scrolling list beside the wheel rather than a ring. Tapping a node places it at the centre of the visible canvas.
   - The wheel replaces the current library list as the way to add nodes.
2. **Wire-drop wheel.**
   - Dropping a wire on empty canvas opens the same wheel at the drop point.
   - It lists only nodes that have a socket the wire can connect to. Socket types convert as they do today, so "can connect" uses the existing connect rules.
   - The chosen node is placed at the drop point and connected:
     - A wire dragged from an output connects to the new node's first compatible input.
     - A wire dragged from an input connects from the new node's first compatible output.
   - Dismissing the wheel cancels the wire.
3. **Pencil box-select.**
   - A Pencil drag that starts on empty canvas draws a selection box. A finger drag on empty canvas still pans.
   - Nodes touching the box are selected and highlighted.
   - A floating bar shows **Duplicate, Delete, Group**.
   - Dragging any selected node moves all of them.
   - Tapping empty canvas clears the selection.
   - The Output node can't be deleted, duplicated or grouped. It's skipped if it's in the box.
   - Duplicate copies the selected nodes and the wires between them, offset slightly. Wires from outside the selection into it are not copied.
   - Each action is one undo step.
4. **Group nodes.**
   - **Group** collapses the selected nodes into one **Group** node, named "Group" by default and renamed from the node's details panel.
   - Wires that crossed the selection edge become the group's inputs and outputs automatically, so the graph's result doesn't change.
     - Each pin takes the socket name and type of the inner socket it feeds or comes from.
     - Duplicate names get a number ("Color 2").
     - One outside output feeding several inner inputs becomes one group input.
   - **Open** the group from its details panel, or by double-tapping it. The canvas then shows the inside, with a breadcrumb at the top ("Layer name › Group name") to step back out.
   - The inside has a **Group inputs** node (outputs = the group's inputs) and a **Group outputs** node (inputs = the group's outputs). The user can:
     - add a pin (choose a name and a type: value, vector or color);
     - rename a pin;
     - remove a pin. Removing a pin drops its wires inside and outside.
   - **Ungroup** puts the inner nodes back in place of the group node, with the wires restored.
   - Groups can sit inside groups.
   - Unwired group inputs are typed-in values like any other input, in the Inputs section of the details panel, and can be exposed to layer settings.
   - **Save as custom node** saves the group to a node library on the iPad. It shows under **My nodes** in the wheel, and can be renamed or deleted there.
     - Dropping it in makes an independent copy. Editing a copy never changes other copies or the saved version (user's decision: separate copies, not linked).
     - Saved custom nodes work in any node layer of any project.
5. **Preview from any output.**
   - Long-pressing any output pin, including a split component such as "Color.r", shows the pin menu with **Preview** beside Split / Combine.
   - Preview shows just that output in the preview window. A value or a single component shows as grayscale; a vector shows its X/Y/Z as RGB.
   - Choosing Preview on the same pin again, tapping any node thumbnail, or deleting that node ends the output preview. Only one preview at a time, as today.
   - Tapping a node thumbnail still previews the whole node as today.
   - The previewed pin is marked on the canvas.
6. **Hide inputs an operation doesn't use.**
   - Math's **Factor** shows only for lerp.
   - Vector math's **Amount** shows only for scale and rotate.
   - "Shows" covers the card, the canvas pins and the Inputs section.
   - A wire already on a hidden input stays connected (it does nothing) but isn't drawn. It comes back when the operation changes back.

### Layers

7. **Painter-style masks.**
   - The row's "…" menu shows **Add white mask** and **Add black mask** when the layer has no mask, and **Invert mask** and **Remove mask** when it has one. Each is one undo step.
   - A layer with a mask shows a **mask thumbnail** next to its layer thumbnail, replacing the "M" badge.
     - **Single tap** on the layer thumbnail: paint the layer.
     - **Single tap** on the mask thumbnail: paint the mask in the normal view.
     - Whichever is being painted gets a highlight outline.
     - **Double-tap** on the mask thumbnail: **mask view**. The 3D view (and the UV view) shows only that layer's mask, in black and white, and painting goes to the mask. Double-tap again, or select another layer, to leave mask view.
   - **Painting a mask is grayscale.**
     - The brush paints the *brightness* of the current colour: white shows the layer, black hides it, gray partly shows it.
     - While painting a mask, the colour swatch shows that gray.
     - The eraser paints white (reveals).
     - Fill and fill by triangle also work on masks with the same gray.
     - This replaces today's rule (brush hides, eraser reveals).
   - The "Paint on mask" toggle in layer settings is removed. Remove mask stays available in the "…" menu.
   - Fill layers keep their black mask and adjustment layers their white mask; both get the thumbnail and these behaviours.
8. **Pencil rename.**
   - While a layer name is being edited, any tap outside the name field confirms the rename. That includes Pencil or finger taps on the 3D view, the UV view, the panels or other rows.
   - The tap that confirms doesn't also paint.

## Non-goals

- Linked (shared) node groups. Copies are independent, by the user's decision.
- A search field in the wheel.
- Copy and paste of nodes between node layers or projects. Duplicate only works within one graph; saved custom nodes cover reuse.
- Mask from selection, mask by colour, or other Painter mask generators.
- Group colours, frames or comments on the canvas.

## Anti-goals

- Groups that change the result. Grouping and ungrouping must leave the layer's pixels identical.
- More taps for common actions than today. Adding a node must stay at two taps from the canvas (+, then category and node).
- Losing work silently. Remove mask, remove group pin, and ungroup are all undoable.
- Mask painting that isn't hard-pixel. Gray values are painted per texel, nearest-filtered, like everything else.

## Constraints

- Native iPad app, Swift + SwiftUI + Metal. Builds on GitHub Actions (macos-15-intel), installed with Sideloadly. The device is an iPad Pro 13" M5 with Apple Pencil Pro.
- CI has no GPU; tests must not touch `Compositor.shared`. Kernels are verified by Swift mirrors where possible.
- Projects and node presets from before build 11 don't need to load (user's standing decision for new builds). They must not crash.
- Overlay positions use `UIView.overlayPoint` (root view space), never `location(in: nil)` (landscape lesson).
- Every edit is one undo step.

## Approaches

**How groups run.**

1. **Flatten when evaluating (chosen).** A group node stores its inner graph. Before the graph runs, groups are unpacked into ordinary nodes, the same way split pins are unpacked today (`expandedForEvaluation`). Kernels, scheduling, change detection and previews are untouched, and nested groups come free. Grouping gives no speed-up, but no loss either.
2. Run each group as its own mini-graph that hands textures to the outer graph. This could allow caching later, but it means a second evaluation path, with more code and more bugs and no visible gain today.

The user chose flattening.

The other parts each have one sensible way to build them:
- **Mask view:** a display mode in which the compositor shows the mask channel as grayscale.
- **Output preview:** the existing node preview extended to a specific socket.
- **Rename:** end editing on any outside touch.
- **Wheel and box-select:** new canvas UI over the existing graph edits.

## Decided by the user

- Groups condense to one named node, can be opened to edit inside, and can have inputs and outputs added to the sub-graph. They can be saved as custom node presets.
- Saved custom nodes are separate copies, not linked.
- Wheel slices: Inputs, Generators, Math, Adjust, My nodes. The add button is a plain + with no label.
- Output preview works on split component pins (for example the red channel of a split Image color).
- Mask menu items: Add white mask / Add black mask when there is no mask; Invert mask / Remove mask when there is one.
- A double-tap on the mask thumbnail enters mask view and paints the mask in grayscale.
- The Pencil tapping outside the rename field confirms the rename.

## Calls made in the design (Claude's, for the user to check)

1. **Exposed settings survive grouping.** Params or inputs already exposed to layer settings on nodes that get grouped stay exposed, keyed by the inner node, so the layer's sliders don't change. Ungroup restores them unchanged.
2. **Group nodes carry their own pins.** A `group` node kind stores its inner graph. Its inputs and outputs come from that graph's Group inputs and Group outputs nodes, not from the fixed catalog. Saving, socket listing, connecting and typed-in defaults all read the per-node pins.
3. **Preview through groups.** Preview works on a group node's output pin, showing what feeds that pin inside. Inside an open group, thumbnails and output previews work with the group's inputs coming from the outer graph. Inner node ids map to their flattened ids for this, as split pins already do.
4. **Saved custom nodes keep their images.** A group containing an Image node saves its image data with the custom node, like node presets do today.
5. **Which layers get masks.**
   - Group layers get no mask UI in this build, as today.
   - Fill and adjustment layers follow the same menu rules as paint layers (Invert / Remove, then Add white / Add black after removal).
   - On a node layer, tapping the layer thumbnail selects the layer. Its pixels come from nodes, so painting there still shows today's "paint its mask" message.
6. **Grayscale painting blends.** The brush keeps its normal opacity, flow and pressure, blending toward the gray of the current colour, with no colour jitter on masks. The eraser blends toward white at its own opacity.

## Left to the builder

- Wheel geometry, animation and the list layout for large slices.
- How the floating selection bar is placed.
- The storage format for saved custom nodes, a sibling of the node preset store.
- How pin-type choice for added group pins is presented.
- How a group node draws on the canvas (a distinct header colour is enough).
