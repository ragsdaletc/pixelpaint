import SwiftUI

extension GraphNode {
    var helpText: String {
        switch kind {
        case .paint, .paintMask: return "" // These sources have dedicated instructions.
        case .materialFill: return "Set constant channel values. Roughness softens reflections, Metallic changes how the surface reflects light, and AO darkens sheltered areas."
        case .uv: return "Connect to Coords to place a pattern using the mesh’s UV layout."
        case .position: return isSurfaceInput ? "Local X, Y and Z run from 0 to 1 across each object. Model preview separates overlapping UVs. UV preview and texture export share pixels." : "Use the surface’s 3D coordinates to place patterns across UV seams."
        case .texel: return "X and Y count texture pixels. Use these coordinates for patterns with an exact pixel size."
        case .normal: return isSurfaceInput ? "Object-space direction, −1 to 1. Z points up. Preview maps zero to middle gray. Overlapping UVs share pixels in texture exports." : "The vector points away from the surface. Split its components to mask faces by direction."
        case .curvature: return isSurfaceInput ? "Flat surfaces are gray. Ridges are light and recesses dark. Convex and Concave isolate each as a white mask. Radius is a percentage of the object’s longest dimension. Intensity scales the mask and contrast shapes the falloff." : "Use changes in surface direction to isolate ridges or recesses with Levels."
        case .ambientOcclusion: return isSurfaceInput ? "White means open sky and black means enclosed. Nearby objects also cast occlusion. Strength deepens shadows and contrast adjusts the midtones." : "Sheltered areas are darker. Invert the result to mask dirt in crevices."
        case .islandID: return "Each UV island gets a constant value. Use it to vary a pattern between islands."
        case .layerInput: return "Choose a layer to read its channels and mask. A layer cannot depend on itself."
        case .everythingBelow: return "Reads the combined layers below this one, including the base. Reordering layers changes the result."
        case .value: return "Sends one number to every connected input. Use it to control several settings together."
        case .color: return "Sends the same color and alpha to every connected input."
        case .image: return "Projection places the image. Tiling sets repeats, Offset moves it and Wrap handles the edges. Connect Coords for custom placement."
        case .noise: return "Scale controls pattern density. Octaves add finer detail, Roughness sets its strength and Lacunarity sets the frequency change. Seed changes the pattern."
        case .gradient: return "Angle turns a linear fade. Center moves the origin of other fades. Repeat adds cycles and Mirror reverses alternate cycles."
        case .shape: return "Width and Height size the shape. Rotation turns it. Enable Outline to control the border with Thickness."
        case .bricks: return "Columns and Rows set the brick count. Offset staggers rows, Mortar sets the gaps and Size jitter varies the bricks."
        case .hexTiles: return "Columns and Row pairs control density. Gap separates tiles and Bevel softens their edges."
        case .checker: return "Count X and Count Y set the number of squares along each axis. Connect Coords to move or rotate the grid."
        case .stripes: return "Count sets the number of bands, Width sets the bright fraction of each band and Angle turns the pattern."
        case .splatter: return "Connect a mask to Pattern to scatter copies. Layout controls placement, Scale sets stamp size and Jitter adds variation."
        case .uvMapping: return "Scale, rotate or offset Coords before sampling a texture. Polar wraps the pattern around a center."
        case .math:
            switch value("op") {
            case .option("lerp"): return "Mixes numbers. Factor 0 gives A, 1 gives B and 0.5 gives their average. Use Mix in Color mode (formerly Color Lerp) to preserve color."
            case .option("sin"), .option("cos"): return "A is an angle in radians. One full cycle spans 2π. The result ranges from −1 to 1."
            case .option("step"): return "Returns 1 where A reaches or exceeds B and 0 elsewhere."
            case .option("smoothstep"): return "Fades smoothly from 0 to 1 as A goes from 0 to B."
            case .option("power"): return "Raises A to the power B. Higher powers darken values between 0 and 1."
            case .option("modulo"): return "Returns the remainder after dividing A by B."
            case .option("fraction"): return "Keeps the fractional part of A so each whole number starts a new ramp."
            case .option("floor"): return "Rounds A down to the nearest whole number."
            case .option("abs"): return "Returns the magnitude of A, turning negative values positive."
            case .option("sign"): return "Returns −1, 0 or 1 depending on the sign of A."
            case .option("negate"): return "Reverses the sign of A."
            default: return "Applies the operation to A and B at each pixel. A wire replaces the number entered for that input."
            }
        case .vectorMath:
            switch value("op") {
            case .option("rotate"): return "Amount rotates vector A around Z in degrees."
            case .option("scale"): return "Amount multiplies each component of A."
            case .option("length"), .option("normalize"): return "Length measures A. Normalize gives its direction with unit length."
            default: return "A and B are vectors. Read Dot and Distance from Value or use Vector for a direction or position."
            }
        case .colorLerp: return "Mixes A and B including alpha. Factor 0 gives A, 0.5 mixes equally and 1 gives B. Connect a mask to vary the mix across the surface."
        case .mapRange: return "From min and max define the input range. To min and max set the corresponding outputs. Values beyond the range continue past those limits."
        case .clamp: return "Limits Value to the range between Min and Max."
        case .splitColor, .combineColor: return "R, G and B control color. A controls opacity."
        case .splitVector, .combineVector: return "X, Y and Z are the three components of a vector."
        case .blend: return "Mode blends B over A. Opacity sets the overall strength. A black Mask keeps A and white applies the full effect."
        case .levels: return "In low and high set black and white points. Gamma adjusts midtones. Out low and high limit the result."
        case .colorRamp: return "Value picks a color along the ramp, from 0 on the left to 1 on the right. Move stops to change the transitions."
        case .invert: return "Reverses the color channels, exchanging light and dark."
        case .hsvAdjust: return "Hue shifts colors around the wheel. Saturation changes their intensity and Value adjusts brightness."
        case .threshold: return "Turns Value into a black and white mask. Raise Threshold to keep only brighter areas."
        case .transform: return "Offset moves the image. Scale X and Y stretch it independently. Tile wraps sampling at the edges. Crop clears the edges of the source before it moves, scales or repeats."
        case .warp: return "Direction varies displacement across the image. Amount sets the distance and Angle turns the displacement."
        case .blur: return "Radius increases the area averaged around each pixel, softening detail."
        case .directionalBlur: return "Angle sets the direction of the streaks. Radius sets their length. Tile wraps the blur at the edges."
        case .growShrink: return "Positive radius expands bright areas and negative radius shrinks them. Tile joins opposite edges."
        case .edgeDetect: return "Highlights changes in Value. Width controls how far apart samples are compared."
        case .posterize: return "Steps limits the number of tones in each color channel. Fewer steps make broader bands."
        case .snapToPalette: return "Replaces each input color with its closest match in the chosen palette."
        case .dither: return "Pattern arranges light and dark pixels to suggest the input brightness."
        case .output: return "Connect each channel you want to write. Adjust existing pixels preserves the layer’s original coverage."
        case .group: return "Inputs feed the nodes inside this group. Open the group to edit its connections and pins."
        case .groupInputs: return "Add pins here to bring values from the parent graph into this group."
        case .groupOutputs: return "Connect internal results here to make them available outside the group."
        }
    }
}

/// A single glossary after all controls. Only describe settings used by
/// the current operation, including sockets whose values come from wires.
struct NodeHelpList: View {
    let node: GraphNode

    var body: some View {
        let entries = node.helpEntries
        VStack(alignment: .leading, spacing: 8) {
            Text("About \(node.spec.label)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.white)
            if entries.isEmpty || node.kind == .math || node.kind == .vectorMath || node.kind == .group {
                Text(node.helpText)
            }
            ForEach(entries.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entries[i].label).bold().foregroundStyle(Color.white)
                    Text(entries[i].detail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.callout)
        .foregroundStyle(Color(white: 0.87))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}

extension GraphNode {
    var helpEntries: [(label: String, detail: String)] {
        let params = spec.params.filter { $0.isVisible(in: self) }.map { ($0.name, $0.label) }
        let sockets = spec.inputs.filter { $0.isVisible(in: self) }.map { ($0.name, $0.label) }
        return (params + sockets).compactMap { key, label in
            guard let detail = helpDetail(key) else { return nil }
            return (label, detail)
        }
    }

    private func helpDetail(_ key: String) -> String? {
        if kind == .colorLerp && mixType == .color {
            if key == "A" { return "Starting color at Factor 0." }
            if key == "B" { return "Ending color at Factor 1." }
        }
        switch key {
        case "A": return kind == .blend ? "Base color beneath the blend." : "Starting input for the operation."
        case "B": return kind == .blend ? "Color blended over A." : "Second input for the operation."
        case "Factor": return kind == .blend ? "Black keeps A. White applies the full blend." : "0 gives A, 1 gives B and 0.5 mixes equally. Connect a mask to vary the mix."
        case "Amount": return value("op") == .option("rotate") ? "Angle around Z in degrees." : "Multiplies every component of A."
        case "Color": return kind == .output ? "Writes the layer’s base color." : "Color to process at each pixel."
        case "Value": return kind == .colorRamp ? "Samples the ramp from left (0) to right (1)." : "Number or grayscale map to process."
        case "Coords": return "Sets sampling positions. Leave open to use mesh UVs."
        case "Direction": return "Controls displacement at each pixel."
        case "Pattern": return "Mask used for each stamp."
        case "op": return nil // The operation is explained by the dynamic summary.
        case "clampFactor": return "Limit Factor to 0–1. Turn off to extrapolate past A or B."
        case "oneSided": return "Extend the blur only along the angle. 0° goes right, 90° down. Add 180° to reverse."
        case "factor": return "Overall blend strength before masking."
        case "mode": return "Chooses how B combines with A."
        case "color": return "Sets the output color and alpha."
        case "roughness": return kind == .noise ? "Strength of finer noise layers." : "Higher values soften reflections."
        case "metal": return "Blends from a nonmetal to a metal surface."
        case "opacity": return "Controls how much of the layer is visible."
        case "emissive": return "Color the surface adds independently of lighting."
        case "ao": return "Lower values darken ambient light."
        case "height": return kind == .materialFill ? "Surface relief for height shading." : "Vertical size of the shape."
        case "layer": return "Layer supplying the input channels."
        case "source": return "Raw reads original data. Processed includes the layer’s graph."
        case "value": return kind == .hsvAdjust ? "Multiplies brightness." : "Number sent to all connected inputs."
        case "integer": return "Restricts the value to whole numbers."
        case "image": return "Texture to sample."
        case "projection": return "How the image maps onto the surface."
        case "wrap": return "How the image continues beyond its edges."
        case "sharpness": return "Higher values narrow the blend between projections."
        case "tileU", "tileV": return "Image repeats along this axis."
        case "offsetU", "offsetV": return "Shifts the image along this axis."
        case "type": return kind == .noise ? "Chooses the noise algorithm." : "Chooses the shape of the fade."
        case "scale": return kind == .noise ? "Higher values make smaller features." : kind == .splatter ? "Size of each stamp." : "Multiplies the incoming coordinates."
        case "offset": return kind == .bricks ? "Staggers alternate rows." : "Shifts the sampling position."
        case "seed": return "Changes the random pattern without changing its settings."
        case "octaves": return "Number of noise layers."
        case "lacunarity": return "Frequency multiplier between noise layers."
        case "jitter": return "Randomness of cell positions."
        case "cellOutput": return "Chooses the value each cell produces."
        case "center", "polarCenter": return "Origin in UV coordinates."
        case "repeat", "polarRepeat": return "Number of cycles."
        case "mirror": return "Reverses alternating cycles."
        case "angle", "rotation": return "Turns the pattern or direction in degrees."
        case "shape": return "Outline used to generate the mask."
        case "width": return kind == .edgeDetect ? "Distance between compared pixels." : kind == .stripes ? "Bright fraction of each band." : "Horizontal size of the shape."
        case "sides": return "Number of sides or star points."
        case "corner": return "Rounds sharp corners."
        case "outline": return "Draws only the border."
        case "thickness": return "Width of the outline."
        case "columns", "countX": return "Number of repeats across the texture."
        case "rows", "countY": return "Number of repeats down the texture."
        case "pairs": return "Number of staggered row pairs."
        case "gap", "mortar": return "Space between adjacent tiles."
        case "bevel": return "Softens tile edges."
        case "count": return kind == .stripes ? "Number of bands." : "Number of stamps."
        case "layout": return "Arrangement of the stamps."
        case "alignToCircle": return "Turns stamps to follow the circle."
        case "sizeJitter", "scaleJitter": return "Varies size randomly."
        case "rotationJitter": return "Varies orientation randomly."
        case "positionJitter": return "Varies placement randomly."
        case "valueJitter": return "Varies stamp brightness randomly."
        case "edge": return "How coordinates outside the mapped area are handled."
        case "cropLeft", "cropRight", "cropTop", "cropBottom": return "Amount trimmed from this edge."
        case "polar": return "Wraps coordinates around a center."
        case "fromMin", "fromMax": return "Input endpoint mapped to the corresponding output endpoint."
        case "toMin": return "Result when Value equals From min."
        case "toMax": return "Result when Value equals From max."
        case "min": return "Lower limit of the result."
        case "max": return "Upper limit of the result."
        case "inLow": return "Input treated as black."
        case "inHigh": return "Input treated as white."
        case "outLow": return "Output level for black."
        case "outHigh": return "Output level for white."
        case "gamma": return "Adjusts midtones between the endpoints."
        case "ramp": return "Move color stops to change where colors transition."
        case "hue": return "Shifts colors around the color wheel."
        case "saturation": return "Changes color intensity. Zero gives grayscale."
        case "threshold": return "Cutoff between black and white."
        case "scaleX", "scaleY": return "Stretches the image on this axis."
        case "tile": return "Wraps sampling across opposite edges."
        case "amount": return "Distance to displace the image."
        case "radius":
            if kind == .growShrink { return "Positive expands bright areas. Negative shrinks them." }
            return kind == .splatter ? "Distance of stamps from the center." : "How far the blur samples neighboring pixels."
        case "steps": return "Number of tones kept per color channel."
        case "palette": return "Each color snaps to the nearest match in this palette."
        case "pattern": return "Arrangement of light and dark pixels."
        case "preserveAlpha": return "Limits the adjustment to existing coverage."
        default: return nil
        }
    }
}
