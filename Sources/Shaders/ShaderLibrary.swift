import Foundation

/// The functions generated shader code shares. They're HLSL that Metal accepts too (ShaderBridge), and sit in
/// a struct, because the code of an Unreal Custom node can't hold plain functions.
///
/// They give the same numbers as the node kernels (SurfaceMath.h, BlendCommon.h, GeneratorKernels.metal,
/// AdjustKernels.metal, Projection.h). ShaderNodeTests compares the two.
///
/// To stay valid in both languages: no single number as a vector's only argument (cast it instead),
/// no swizzle on a single number, and no names HLSL keeps for itself (point, line, linear, sample).
enum ShaderLibrary {
    struct Function {
        let name: String
        let text: String
        /// Other functions this one calls.
        let uses: [String]
    }

    /// The functions `names` need, themselves included, each after what it calls.
    static func closure(_ names: Set<String>) -> [Function] {
        var wanted = names
        for f in functions.reversed() where wanted.contains(f.name) { wanted.formUnion(f.uses) }
        return functions.filter { wanted.contains($0.name) }
    }

    /// In calling order: a function only calls ones above it.
    static let functions: [Function] = {
        var seen = [String]()
        return sources.map { text in
            let name = ShaderLibrary.name(of: text)
            let called = ShaderText.calls(in: text)
            let uses = seen.filter { called.contains($0) }
            seen.append(name)
            return Function(name: name, text: text, uses: uses)
        }
    }()

    /// The word before the first bracket.
    private static func name(of text: String) -> String {
        let head = text.prefix { $0 != "(" }
        return String(head.split(whereSeparator: { $0 == " " || $0 == "\n" }).last ?? "")
    }

    private static let sources: [String] = {
        let blends: [String] = modes.flatMap { blend($0.name, $0.channel) }
        let parts: [[String]] = [basics, noise, shapes, patterns, splatters, hueAndValue, blends, mixing, pictures, places,
                                 scene.map { sceneText($0, for: .unreal) }, outline]
        return Array(parts.joined())
    }()

    /// The shape function for each of NodeCatalog.shapes. They share one list of arguments.
    static func shape(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() + "Shape" }

    // MARK: Numbers and directions

    private static let basics: [String] = [
        """
        float Divide(float a, float b) { return b == 0.0 ? 0.0 : a / b; }
        """,
        """
        float Modulo(float a, float b) { return b == 0.0 ? 0.0 : a - b * floor(a / b); }
        """,
        """
        float SmoothTo(float a, float b)
        {
            if (b <= 0.0) { return a >= b ? 1.0 : 0.0; }
            float t = saturate(a / b);
            return t * t * (3.0 - 2.0 * t);
        }
        """,
        """
        float MapRange(float v, float fromMin, float fromMax, float toMin, float toMax)
        {
            float span = fromMax - fromMin;
            return toMin + (abs(span) < 0.00000001 ? 0.0 : (v - fromMin) / span) * (toMax - toMin);
        }
        """,
        """
        float3 DivideEach(float3 a, float3 b)
        {
            return float3(b.x == 0.0 ? 0.0 : a.x / b.x, b.y == 0.0 ? 0.0 : a.y / b.y, b.z == 0.0 ? 0.0 : a.z / b.z);
        }
        """,
        """
        float3 Normalized(float3 v)
        {
            float size = length(v);
            return size > 0.00000001 ? v / size : float3(0.0, 0.0, 0.0);
        }
        """,
        """
        float2 Turn(float2 v, float angle)
        {
            float s = sin(angle);
            float c = cos(angle);
            return float2(c * v.x - s * v.y, s * v.x + c * v.y);
        }
        """,
        """
        float2 MirrorTile(float2 c) { return 1.0 - abs(fmod(fmod(c, 2.0) + 2.0, 2.0) - 1.0); }
        """,
        """
        float2 Tile(float2 c, int count) { return count > 1 ? frac(c * float(count)) : c; }
        """,
        """
        float2 Polar(float2 c, float2 middle, float aspect, int repeats)
        {
            float2 d = c - middle;
            d.x *= aspect;
            return float2(frac((atan2(d.y, d.x) / 6.2831853 + 0.5) * float(max(repeats, 1))), length(d));
        }
        """
    ]

    // MARK: Noise

    private static let noise: [String] = [
        """
        uint3 Scramble(uint3 v)
        {
            v = v * 1664525u + 1013904223u;
            v.x += v.y * v.z;
            v.y += v.z * v.x;
            v.z += v.x * v.y;
            v ^= v >> 16u;
            v.x += v.y * v.z;
            v.y += v.z * v.x;
            v.z += v.x * v.y;
            return v;
        }
        """,
        """
        float3 Random(int3 cell, uint seed)
        {
            uint3 v = uint3(cell) ^ uint3(seed * 747796405u, seed * 2891336453u, seed * 277803737u);
            return float3(Scramble(v)) * (1.0 / 4294967295.0);
        }
        """,
        """
        int3 Wrapped(int3 cell, int period) // the pattern repeats after that many cells in x and y
        {
            int2 back = cell.xy % int2(period, period);
            return int3(back.x < 0 ? back.x + period : back.x, back.y < 0 ? back.y + period : back.y, cell.z);
        }
        """,
        valueNoise(repeats: false), valueNoise(repeats: true),
        """
        float3 RandomDirection(int3 cell, uint seed)
        {
            float3 d = Random(cell, seed) * 2.0 - 1.0;
            float size = length(d);
            return size > 0.0001 ? d / size : float3(1.0, 0.0, 0.0);
        }
        """,
        perlinNoise(repeats: false), perlinNoise(repeats: true),
        """
        float SimplexNoise(float3 q, uint seed)
        {
            int3 cell = int3(floor(q + (q.x + q.y + q.z) / 3.0));
            float3 a = q - (float3(cell) - float(cell.x + cell.y + cell.z) / 6.0);
            int3 second = a.x >= a.y ? (a.x >= a.z ? int3(1, 0, 0) : int3(0, 0, 1)) : (a.y > a.z ? int3(0, 1, 0) : int3(0, 0, 1));
            int3 third = int3(1, 1, 1) - (a.x >= a.y ? (a.y >= a.z ? int3(0, 0, 1) : int3(0, 1, 0)) : (a.x < a.z ? int3(1, 0, 0) : int3(0, 0, 1)));
            float3 at[4];
            int3 corner[4];
            at[0] = a;
            at[1] = a - float3(second) + 1.0 / 6.0;
            at[2] = a - float3(third) + 1.0 / 3.0;
            at[3] = a - 0.5;
            corner[0] = int3(0, 0, 0);
            corner[1] = second;
            corner[2] = third;
            corner[3] = int3(1, 1, 1);
            float sum = 0.0;
            for (int k = 0; k < 4; k++)
            {
                float t = max(0.6 - dot(at[k], at[k]), 0.0);
                sum += t * t * t * t * dot(RandomDirection(cell + corner[k], seed), at[k]);
            }
            return clamp(45.0 * sum, -1.0, 1.0);
        }
        """,
        """
        float TiledSimplexNoise(float3 q, int period, uint seed) // its corners only repeat along x and y in a turned grid
        {
            q.z += 0.25;
            q = float3(1.0, 1.0, 1.0) * ((q.x + q.y + q.z) * 2.0 / 3.0) - q;
            int3 cell = int3(floor(q + (q.x + q.y + q.z) / 3.0));
            float3 a = q - (float3(cell) - float(cell.x + cell.y + cell.z) / 6.0);
            int3 second = a.x >= a.y ? (a.x >= a.z ? int3(1, 0, 0) : int3(0, 0, 1)) : (a.y > a.z ? int3(0, 1, 0) : int3(0, 0, 1));
            int3 third = int3(1, 1, 1) - (a.x >= a.y ? (a.y >= a.z ? int3(0, 0, 1) : int3(0, 1, 0)) : (a.x < a.z ? int3(1, 0, 0) : int3(0, 0, 1)));
            float3 at[4];
            int3 corner[4];
            at[0] = a;
            at[1] = a - float3(second) + 1.0 / 6.0;
            at[2] = a - float3(third) + 1.0 / 3.0;
            at[3] = a - 0.5;
            corner[0] = cell;
            corner[1] = cell + second;
            corner[2] = cell + third;
            corner[3] = cell + int3(1, 1, 1);
            float sum = 0.0;
            for (int k = 0; k < 4; k++)
            {
                int across = corner[k].x + corner[k].y + corner[k].z;
                int3 back = Wrapped(int3(across, across, across) - 2 * corner[k], 2 * period);
                float t = max(0.6 - dot(at[k], at[k]), 0.0);
                sum += t * t * t * t * dot(RandomDirection(back, seed), at[k]);
            }
            return clamp(45.0 * sum, -1.0, 1.0);
        }
        """,
        fractal("Perlin", "PerlinNoise(q, seed + uint(i) * 101u) * 0.5 + 0.5"),
        fractal("Simplex", "SimplexNoise(q, seed + uint(i) * 101u) * 0.5 + 0.5"),
        fractal("Value", "ValueNoise(q, seed + uint(i) * 101u)"),
        fractal("Ridged", "1.0 - abs(PerlinNoise(q, seed + uint(i) * 101u))"),
        fractal("Billow", "abs(PerlinNoise(q, seed + uint(i) * 101u))"),
        fractal("Perlin", "TiledPerlinNoise(q, period, seed + uint(i) * 101u) * 0.5 + 0.5", repeats: true),
        fractal("Simplex", "TiledSimplexNoise(q, period, seed + uint(i) * 101u) * 0.5 + 0.5", repeats: true),
        fractal("Value", "TiledValueNoise(q, period, seed + uint(i) * 101u)", repeats: true),
        fractal("Ridged", "1.0 - abs(TiledPerlinNoise(q, period, seed + uint(i) * 101u))", repeats: true),
        fractal("Billow", "abs(TiledPerlinNoise(q, period, seed + uint(i) * 101u))", repeats: true),
        cells(repeats: false), cells(repeats: true)
    ]

    private static func cell(_ text: String, _ repeats: Bool) -> String { repeats ? "Wrapped(\(text), period)" : text }

    /// How many cells fit across, which has to be a whole number for the edges to match.
    private static let tiles = "int period = int(clamp(floor(scale + 0.5), 1.0, 4096.0));\n    "

    /// With `repeats`, the pattern starts over after `period` cells.
    private static func valueNoise(repeats: Bool) -> String {
        """
        float \(repeats ? "Tiled" : "")ValueNoise(float3 q, \(repeats ? "int period, " : "")uint seed)
        {
            int3 cell = int3(floor(q));
            float3 f = q - floor(q);
            float3 w = f * f * (3.0 - 2.0 * f);
            float v[8];
            for (int k = 0; k < 8; k++)
            {
                v[k] = Random(\(cell("cell + int3(k & 1, (k >> 1) & 1, (k >> 2) & 1)", repeats)), seed).x;
            }
            float4 x = lerp(float4(v[0], v[2], v[4], v[6]), float4(v[1], v[3], v[5], v[7]), w.x);
            float2 y = lerp(x.xz, x.yw, w.y);
            return lerp(y.x, y.y, w.z);
        }
        """
    }

    /// As above.
    private static func perlinNoise(repeats: Bool) -> String {
        """
        float \(repeats ? "Tiled" : "")PerlinNoise(float3 q, \(repeats ? "int period, " : "")uint seed)
        {
            int3 cell = int3(floor(q));
            float3 f = q - floor(q);
            float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
            float v[8];
            for (int k = 0; k < 8; k++)
            {
                int3 corner = int3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
                v[k] = dot(RandomDirection(\(cell("cell + corner", repeats)), seed), f - float3(corner));
            }
            float4 x = lerp(float4(v[0], v[2], v[4], v[6]), float4(v[1], v[3], v[5], v[7]), w.x);
            float2 y = lerp(x.xz, x.yw, w.y);
            return clamp(lerp(y.x, y.y, w.z) * 1.2, -1.0, 1.0);
        }
        """
    }

    /// As above, with the scale rounded in here.
    private static func cells(repeats: Bool) -> String {
        """
        float \(repeats ? "TiledCells(float3 at, float scale" : "Cells(float3 q"), float jitter, int show, uint seed) // show: 0 nearest, 1 second nearest, 2 their difference, 3 random per cell
        {
            \(repeats ? tiles + "float3 q = at * float(period);\n    q.z = 0.5;\n    " : "")int3 home = int3(floor(q));
            int3 owner = home;
            float nearest = 1000.0;
            float next = 1000.0;
            for (int k = 0; k < 27; k++)
            {
                int3 cell = home + int3(k % 3, (k / 3) % 3, k / 9) - 1;
                float3 middle = float3(cell) + 0.5 + (Random(\(cell("cell", repeats)), seed) - 0.5) * saturate(jitter);
                float d = distance(q, middle);
                if (d < nearest) { next = nearest; nearest = d; owner = cell; }
                else if (d < next) { next = d; }
            }
            if (show == 1) { return saturate(next); }
            if (show == 2) { return saturate(next - nearest); }
            if (show == 3) { return Random(\(cell("owner", repeats)), seed + 1u).x; }
            return saturate(nearest);
        }
        """
    }

    private static let fractalStart = "float3 q = at * float(period) + float3(0.0, 0.0, 0.5);\n"
        + "    lacunarity = floor(clamp(lacunarity, 1.0, 16.0) + 0.5);\n    "

    private static func fractal(_ name: String, _ octave: String, repeats: Bool = false) -> String {
        """
        float \(repeats ? "Tiled" : "")\(name)Octaves(\(repeats ? "float3 at, float scale" : "float3 q"), int octaves, float roughness, float lacunarity, uint seed)
        {
            \(repeats ? tiles + fractalStart : "")float sum = 0.0;
            float total = 0.0;
            float amount = 1.0;
            for (int i = 0; i < clamp(octaves, 1, 12); i++)
            {
                sum += amount * (\(octave));
                total += amount;
                amount *= saturate(roughness);
                q *= \(repeats ? "lacunarity;\n        if (period < 4000000) { period *= int(lacunarity); }" : "clamp(lacunarity, 1.0, 16.0);")
            }
            return saturate(sum / total);
        }
        """
    }

    // MARK: Shapes

    /// The height of a shape at q, which is measured from its middle. a, b and n are the shape's own settings
    /// (NodeParams.packShapes).
    private static func shape(_ name: String, _ body: String) -> String {
        "float " + name + "Shape(float2 q, float2 size, float a, float b, int n, float outline)\n{\n"
            + "    size = max(size, float2(0.0001, 0.0001));\n"
            + body.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n") + "\n}"
    }

    private static let shapes: [String] = [
        """
        float ShapeEdge(float d, float fade, float outline)
        {
            if (d < 0.0) { return 0.0; }
            if (outline > 0.0) { return d < outline ? 1.0 : 0.0; }
            return fade > 0.000001 ? saturate(d / fade) : 1.0;
        }
        """,
        """
        float BellAt(float r, float fullness)
        {
            return r < 1.0 ? pow(max(0.5 + 0.5 * cos(3.14159265 * r), 0.0), 1.0 / max(fullness, 0.05)) : 0.0;
        }
        """,
        shape("Square", """
        float m = min(size.x, size.y);
        float corner = min(a * m, min(size.x, size.y) * 0.5);
        float2 d = abs(q) - size * 0.5 + corner;
        return ShapeEdge(corner - (length(max(d, 0.0)) + min(max(d.x, d.y), 0.0)), b * 0.5 * m, outline);
        """),
        shape("Disc", """
        float m = min(size.x, size.y);
        return ShapeEdge((1.0 - length(q / size * 2.0)) * 0.5 * m, a * 0.5 * m, outline);
        """),
        shape("Dome", """
        float r = length(q / size * 2.0);
        return r < 1.0 ? pow(max(1.0 - r * r, 0.0), lerp(1.0, 0.5, saturate(a))) : 0.0;
        """),
        shape("Bell", """
        return BellAt(length(q / size * 2.0), a);
        """),
        shape("Cone", """
        return pow(saturate((1.0 - length(q / size * 2.0)) / max(1.0 - b, 0.01)), max(a, 0.1));
        """),
        shape("Pyramid", """
        float2 u = abs(q / size * 2.0);
        return saturate((1.0 - max(u.x, u.y)) / max(1.0 - b, 0.01));
        """),
        shape("Gradation", """
        float2 u = q / size * 2.0;
        if (max(abs(u.x), abs(u.y)) > 1.0) { return 0.0; }
        return pow(saturate((u.x + 1.0) * 0.5), log(0.5) / log(clamp(a, 0.01, 0.99)));
        """),
        shape("Waves", """
        float2 u = q / size * 2.0;
        if (max(abs(u.x), abs(u.y)) > 1.0) { return 0.0; }
        return 0.5 - 0.5 * cos((u.x + 1.0) * 3.14159265 * float(max(n, 1)));
        """),
        shape("HalfBell", """
        return q.x >= 0.0 ? BellAt(length(q / size * 2.0), a) : 0.0;
        """),
        shape("RidgedBell", """
        float r = length(q / size * 2.0);
        return BellAt(r, a) * (0.65 + 0.35 * cos(r * 6.2831853 * float(max(n, 1))));
        """),
        shape("Crescent", """
        float2 u = q / size * 2.0;
        float d = min(1.0 - length(u), length(u - float2(1.2 * a, 0.0)) - 0.92);
        return ShapeEdge(d * 0.5 * min(size.x, size.y), 0.0, outline);
        """),
        shape("Capsule", """
        float2 h = size * float2(0.5, 0.25);
        float r = min(h.x, h.y);
        return ShapeEdge(r - length(max(abs(q) - (h - r), 0.0)), a * r, outline);
        """),
        shape("Polygon", """
        float2 u = q / size;
        float half1 = 3.14159265 / float(clamp(n, 3, 128));
        float fold = abs(fmod(atan2(u.y, u.x) + 3.14159265 + half1, 2.0 * half1) - half1);
        float2 p = length(u) * float2(cos(fold), sin(fold));
        float side = 0.5 * cos(half1);
        float corner = min(a, side);
        float2 end = (side - corner) * float2(1.0, tan(half1));
        float d = length(p - float2(end.x, clamp(p.y, -end.y, end.y)));
        if (p.x < end.x && abs(p.y) <= end.y) { d = p.x - end.x; }
        return ShapeEdge((corner - d) * min(size.x, size.y), 0.0, outline);
        """),
        shape("Star", """
        float2 u = q / size;
        float half1 = 3.14159265 / float(clamp(n, 3, 128));
        float fold = abs(fmod(atan2(u.y, u.x) + 3.14159265 + half1, 2.0 * half1) - half1);
        float2 p = length(u) * float2(cos(fold), sin(fold));
        float corner = min(a, 0.25);
        float2 tip = float2(0.5 - corner, 0.0);
        float2 e = tip.x * 0.4 * float2(cos(half1), sin(half1)) - tip;
        float d = length(p - tip - e * saturate(dot(p - tip, e) / dot(e, e)));
        if (e.x * p.y - e.y * (p.x - tip.x) > 0.0) { d = -d; }
        return ShapeEdge((corner - d) * min(size.x, size.y), 0.0, outline);
        """),
        shape("Ring", """
        float r = length(q / size);
        return ShapeEdge(min(0.5 - r, r - 0.5 * a) * min(size.x, size.y), 0.0, outline);
        """)
    ]

    // MARK: Patterns

    private static let patterns: [String] = [
        """
        float Repeats(float t, int count, bool mirrored)
        {
            float n = float(clamp(count, 1, 4096));
            float g = saturate(t) * n;
            if (mirrored) { return 1.0 - abs(fmod(g, 2.0) - 1.0); }
            return g >= n ? 1.0 : frac(g);
        }
        """,
        """
        float2 Bricks(float2 c, int columns, int rows, float mortar, float shift, float jitter, bool repeats, uint seed) // the brick, and random per brick
        {
            float y = c.y * float(max(rows, 1));
            float x = c.x * float(max(columns, 1)) + ((int(floor(y)) & 1) != 0 ? shift : 0.0);
            int3 brick = int3(int(floor(x)), int(floor(y)), 0);
            if (repeats) // one that the edge cuts goes on at the other side
            {
                int2 count = int2(max(columns, 1), max(rows, 1));
                int2 back = brick.xy % count;
                brick = int3(back.x < 0 ? back.x + count.x : back.x, back.y < 0 ? back.y + count.y : back.y, 0);
            }
            float2 f = float2(x - floor(x), y - floor(y));
            mortar = clamp(mortar, 0.0, 0.5);
            float inset = saturate(jitter) * Random(brick, seed + 7u).x * (0.5 - mortar) * 0.9;
            bool inside = min(f.x, f.y) >= mortar + inset && max(f.x, f.y) <= 1.0 - mortar - inset;
            return float2(inside ? 1.0 : 0.0, Random(brick, seed).x);
        }
        """,
        """
        float2 HexTiles(float2 c, int columns, int pairs, float gap, float bevel, uint seed) // the tile, and random per tile
        {
            int2 count = max(int2(columns, pairs), int2(1, 1));
            float2 uv = frac(c) * float2(count);
            float2 a = (uv - floor(uv + 0.5)) * float2(1.0, 1.732050808);
            float2 b = (frac(uv) - 0.5) * float2(1.0, 1.732050808);
            bool odd = dot(b, b) < dot(a, a);
            float2 d = abs(odd ? b : a);
            float margin = 1.0 - saturate(gap) - max(2.0 * d.x, d.x + 1.732050808 * d.y);
            float tile = bevel > 0.0 ? saturate(margin / max(saturate(bevel), 0.000001)) : (margin > 0.0 ? 1.0 : 0.0);
            int2 cell = int2(floor(uv + (odd ? 0.0 : 0.5))) % count;
            return float2(tile, Random(int3(cell, odd ? 1 : 0), seed).x);
        }
        """,
        """
        float Checker(float2 c, int x, int y)
        {
            int cell = int(floor(c.x * float(max(x, 1)))) + int(floor(c.y * float(max(y, 1))));
            return (cell & 1) != 0 ? 1.0 : 0.0;
        }
        """,
        """
        float Stripes(float2 c, int count, float angle, float width)
        {
            float t = dot(c, float2(cos(angle), sin(angle))) * float(max(count, 1));
            return t - floor(t) < clamp(width, 0.01, 1.0) ? 1.0 : 0.0;
        }
        """,
        """
        float SineStripes(float2 c, int count, float angle) // starts halfway and rises
        {
            return 0.5 + 0.5 * sin(6.2831853 * frac(dot(c, float2(cos(angle), sin(angle))) * float(max(count, 1))));
        }
        """,
        """
        float ZigzagStripes(float2 c, int count, float angle)
        {
            return 1.0 - abs(frac(dot(c, float2(cos(angle), sin(angle))) * float(max(count, 1)) + 0.25) * 2.0 - 1.0);
        }
        """
    ]

    // MARK: Splatter

    private static let splatters: [String] = [
        """
        int SplatterStep(int total) // visits every cell once, in a scattered order
        {
            int stride = max(int(float(total) * 0.618), 1);
            for (int tries = 0; tries < 64; tries++)
            {
                int a = stride;
                int b = total;
                for (int k = 0; k < 32 && b != 0; k++) { int r = a % b; a = b; b = r; }
                if (a == 1) { break; }
                stride++;
            }
            return stride;
        }
        """
    ] + NodeCatalog.shapes.flatMap { splatter(shape($0)) }

    /// Splatter's functions for one shape. Rows can't be passed a function, so each shape has its own.
    private static func splatter(_ shape: String) -> [String] {
        ["""
        float \(shape)Stamp(float2 c, float2 middle, int3 key, float angle, float2 size, float2 sizeRandom, float3 random, float a, float b, int n, uint seed)
        {
            float3 h = Random(key, seed + 101u);
            size *= (1.0 - random.x * h.z) * (1.0 - sizeRandom * Random(key, seed + 202u).xy);
            if (min(size.x, size.y) < 0.000001) { return 0.0; }
            float2 q = Turn(c - middle, -(angle + h.x * 6.2831853 * random.y)) / size;
            if (abs(q.x) > 0.5 || abs(q.y) > 0.5) { return 0.0; }
            return \(shape)(q, float2(1.0, 1.0), a, b, n, 0.0) * (1.0 - random.z * h.y);
        }
        """,
        """
        float \(shape)Grid(float2 c, int2 grid, int used, float shift, int shiftKind, float spread, float angle, float2 size, float2 sizeRandom, float3 random, float a, float b, int n, uint seed)
        {
            // used: how many cells hold a shape, 0 for all. random: scale, turn, brightness.
            float2 cells = float2(grid);
            int total = grid.x * grid.y;
            int stride = used > 0 ? SplatterStep(total) : 1;
            size /= cells;
            float2 extent = angle != 0.0 || random.y > 0.0 ? 0.5 * length(size) * cells : 0.5 * size * cells;
            float fit = min(1.0, (7.5 - 0.5 * spread) / max(max(extent.x, extent.y), 0.000001));
            size *= fit;
            int2 reach = int2(min(ceil(extent * fit + 0.5 + 0.5 * spread), 8.0));
            bool down = shiftKind == 1 || shiftKind == 3;
            int2 lanes = down ? grid.yx : grid;
            int2 span = down ? reach.yx : reach;
            float2 at = down ? (c * cells).yx : c * cells;
            float result = 0.0;
            for (int j = -span.y; j <= span.y; j++)
            {
                int v = int(floor(at.y)) + j;
                int lane = ((v % lanes.y) + lanes.y) % lanes.y;
                float slide = shift * (shiftKind >= 2 ? float(lane) : float(lane & 1));
                for (int i = -span.x; i <= span.x; i++)
                {
                    int u = int(floor(at.x - slide)) + i;
                    int step1 = ((u % lanes.x) + lanes.x) % lanes.x;
                    int3 key = down ? int3(lane, step1, 0) : int3(step1, lane, 0);
                    if (used > 0 && ((key.y * grid.x + key.x) * stride) % total >= used) { continue; }
                    float2 cell = float2(float(u) + slide, float(v)) + 0.5;
                    float2 middle = ((down ? cell.yx : cell) + (Random(key, seed).xy - 0.5) * spread) / cells;
                    result = max(result, \(shape)Stamp(c, middle, key, angle, size, sizeRandom, random, a, b, n, seed));
                }
            }
            return saturate(result);
        }
        """,
        """
        float \(shape)Circle(float2 c, int count, float2 middle, float radius, bool align, float spread, float angle, float2 size, float2 sizeRandom, float3 random, float a, float b, int n, uint seed)
        {
            float arc = 6.2831853 * radius / float(count);
            size *= min(arc, 1.0);
            float result = 0.0;
            for (int i = 0; i < count; i++)
            {
                float turn = 6.2831853 * float(i) / float(count);
                int3 key = int3(i, 0, 0);
                float2 at = middle + radius * float2(cos(turn), sin(turn)) + (Random(key, seed).xy - 0.5) * arc * spread;
                result = max(result, \(shape)Stamp(c, at, key, angle + (align ? turn : 0.0), size, sizeRandom, random, a, b, n, seed));
            }
            return saturate(result);
        }
        """]
    }

    // MARK: Color

    private static func blend(_ name: String, _ channel: String) -> [String] {
        ["float \(name)One(float b, float s)\n{\n    \(channel)\n}",
         "float3 \(name)(float3 b, float3 s)\n{\n    return saturate(float3(\(name)One(b.x, s.x), \(name)One(b.y, s.y), \(name)One(b.z, s.z)));\n}"]
    }

    /// The function that mixes two colors in a blend mode, or nil for Normal.
    static func blend(_ mode: BlendMode) -> String? {
        guard mode != .normal, mode != .replace, mode != .passthrough else { return nil }
        let name = String(describing: mode)
        return "Blend" + name.prefix(1).uppercased() + name.dropFirst()
    }

    private static let hueAndValue: [String] = [
        """
        float3 ToHSV(float3 c)
        {
            float top = max(c.r, max(c.g, c.b));
            float d = top - min(c.r, min(c.g, c.b));
            float h = 0.0;
            if (d > 0.000001)
            {
                if (top == c.r) { h = (c.g - c.b) / d; }
                else if (top == c.g) { h = (c.b - c.r) / d + 2.0; }
                else { h = (c.r - c.g) / d + 4.0; }
                h = h / 6.0;
                if (h < 0.0) { h += 1.0; }
            }
            return float3(h, top > 0.0 ? d / top : 0.0, top);
        }
        """,
        """
        float3 FromHSV(float3 hsv)
        {
            float h = hsv.x * 6.0;
            float v = hsv.z;
            int side = int(floor(h)) % 6;
            float f = h - floor(h);
            float p = v * (1.0 - hsv.y);
            float q = v * (1.0 - hsv.y * f);
            float t = v * (1.0 - hsv.y * (1.0 - f));
            if (side == 0) { return float3(v, t, p); }
            if (side == 1) { return float3(q, v, p); }
            if (side == 2) { return float3(p, v, t); }
            if (side == 3) { return float3(p, q, v); }
            if (side == 4) { return float3(t, p, v); }
            return float3(v, p, q);
        }
        """
    ]

    /// What each blend mode does with one channel: b below, s on top.
    private static let modes: [(name: String, channel: String)] = [
        ("BlendMultiply", "return b * s;"),
        ("BlendDarken", "return min(b, s);"),
        ("BlendLinearBurn", "return b + s - 1.0;"),
        ("BlendColorBurn", "return b >= 1.0 ? 1.0 : (s <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - b) / max(s, 0.000001)));"),
        ("BlendSubtract", "return b - s;"),
        ("BlendDivide", "return s <= 0.0 ? 1.0 : min(1.0, b / max(s, 0.000001));"),
        ("BlendScreen", "return b + s - b * s;"),
        ("BlendLighten", "return max(b, s);"),
        ("BlendAdd", "return b + s;"),
        ("BlendColorDodge", "return b <= 0.0 ? 0.0 : (s >= 1.0 ? 1.0 : min(1.0, b / max(1.0 - s, 0.000001)));"),
        ("BlendHardLight", "return s <= 0.5 ? 2.0 * s * b : b + (2.0 * s - 1.0) - b * (2.0 * s - 1.0);"),
        ("BlendOverlay", "return BlendHardLightOne(s, b);"),
        ("BlendSoftLight", """
        if (s <= 0.5) { return b - (1.0 - 2.0 * s) * b * (1.0 - b); }
            float d = b <= 0.25 ? ((16.0 * b - 12.0) * b + 4.0) * b : sqrt(max(b, 0.0));
            return b + (2.0 * s - 1.0) * (d - b);
        """),
        ("BlendLinearLight", "return b + 2.0 * s - 1.0;"),
        ("BlendVividLight", "return s <= 0.5 ? BlendColorBurnOne(b, 2.0 * s) : BlendColorDodgeOne(b, 2.0 * (s - 0.5));"),
        ("BlendPinLight", "return s <= 0.5 ? min(b, 2.0 * s) : max(b, 2.0 * s - 1.0);"),
        ("BlendDifference", "return abs(b - s);"),
        ("BlendExclusion", "return b + s - 2.0 * b * s;"),
        ("BlendSignedAdd", "return b + (s - 0.5) * 2.0;")
    ]

    private static let mixing: [String] = [
        "float3 BlendHue(float3 b, float3 s)\n{\n    return saturate(FromHSV(float3(ToHSV(s).x, ToHSV(b).yz)));\n}",
        "float3 BlendSaturation(float3 b, float3 s)\n{\n    float3 h = ToHSV(b);\n    return saturate(FromHSV(float3(h.x, ToHSV(s).y, h.z)));\n}",
        "float3 BlendColor(float3 b, float3 s)\n{\n    return saturate(FromHSV(float3(ToHSV(s).xy, ToHSV(b).z)));\n}",
        "float3 BlendValue(float3 b, float3 s)\n{\n    return saturate(FromHSV(float3(ToHSV(b).xy, ToHSV(s).z)));\n}",
        """
        float4 Over(float4 a, float4 b, float3 mixed, float amount) // b over a, where mixed is b blended with a
        {
            float k = saturate(amount) * saturate(b.a);
            float below = saturate(a.a);
            float alpha = k + below * (1.0 - k);
            float3 top = lerp(b.rgb, mixed, below);
            return float4((top * k + a.rgb * below * (1.0 - k)) / max(alpha, 0.00001), alpha);
        }
        """,
        """
        float4 Levels(float4 c, float inLow, float inHigh, float gamma, float outLow, float outHigh)
        {
            float3 t = saturate((c.rgb - inLow) / max(inHigh - inLow, 0.00001));
            float curve = 1.0 / max(gamma, 0.01);
            return float4(outLow + pow(t, float3(curve, curve, curve)) * (outHigh - outLow), c.a);
        }
        """,
        """
        float RampStep(float v, float start, float end) { return end - start > 0.000001 ? saturate((v - start) / (end - start)) : (v > start ? 1.0 : 0.0); }
        """,
        """
        float4 AdjustHSV(float4 c, float hue, float saturation, float brightness)
        {
            float3 hsv = ToHSV(saturate(c.rgb));
            return float4(FromHSV(float3(frac(hsv.x + hue), saturate(hsv.y * saturation), saturate(hsv.z * brightness))), c.a);
        }
        """,
        """
        float4 Posterize(float4 c, int steps)
        {
            float m = float(max(steps, 2) - 1);
            return float4(floor(saturate(c.rgb) * m + 0.5) / m, c.a);
        }
        """,
        """
        float4 Nearer(float4 best, float3 color, float3 c) // best.a: how far its color is
        {
            float d = dot(color - c, color - c);
            return d < best.a ? float4(color, d) : best;
        }
        """,
        """
        float3 ToScreen(float3 c) { return pow(max(c, 0.0), float3(0.45454545, 0.45454545, 0.45454545)); }
        """,
        """
        float3 ToLinear(float3 c) { return pow(max(c, 0.0), float3(2.2, 2.2, 2.2)); }
        """
    ]

    // MARK: Pictures

    private static let pictures: [String] = [
        """
        float3 UnpackNormal(float4 t)
        {
            float2 n = t.xy * 2.0 - 1.0;
            return float3(n, sqrt(saturate(1.0 - dot(n, n))));
        }
        """,
        """
        float2 Place(float2 p, float2 tiling, float2 offset, float angle)
        {
            p -= offset;
            return float2(cos(angle) * p.x + sin(angle) * p.y, cos(angle) * p.y - sin(angle) * p.x) * tiling + 0.5;
        }
        """,
        """
        float2 Inset(Texture2D t, SamplerState s, float2 uv) // half a pixel from the edge, so rounding can't reach the other side
        {
            float w;
            float h;
            t.GetDimensions(w, h);
            float2 margin = 0.5 / float2(w, h);
            return clamp(uv, margin, 1.0 - margin);
        }
        """,
        """
        float Inside(float2 uv) { return min(uv.x, uv.y) >= 0.0 && max(uv.x, uv.y) <= 1.0 ? 1.0 : 0.0; }
        """,
        """
        float3 TurnBy(float4 q, float3 v) { return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v); }
        """,
        """
        float2 BoxPlane(float3 q, float3 n)
        {
            n = abs(n);
            if (n.z >= max(n.x, n.y)) { return float2(q.x, -q.y); }
            return n.x >= n.y ? float2(q.z, -q.y) : q.xz;
        }
        """,
        """
        float2 CylinderPlane(float3 q, float3 n)
        {
            if (abs(n.y) > 0.85) { return q.xz; }
            return float2(abs(q.x) + abs(q.z) < 0.000001 ? 0.0 : atan2(q.x, q.z) / 6.2831853, -q.y);
        }
        """,
        """
        float2 SpherePlane(float3 q)
        {
            float size = length(q);
            float u = abs(q.x) + abs(q.z) < 0.000001 ? 0.0 : atan2(q.x, q.z) / 6.2831853;
            return float2(u, size < 0.000001 ? 0.0 : acos(clamp(q.y / size, -1.0, 1.0)) / 3.14159265 - 0.5);
        }
        """,
        """
        float3 SideWeights(float3 n, float sharpness)
        {
            float s = clamp(sharpness, 0.1, 64.0);
            float3 w = pow(abs(n), float3(s, s, s));
            return w / max(w.x + w.y + w.z, 0.0000000001);
        }
        """
    ]

    // MARK: Places beside a pixel

    /// Steps are whole pixels. `most`: how many places may be read in all.
    private static let places: [String] = [
        """
        float2 Stay(float2 uv, float2 size) { return clamp(uv, 0.5 / size, 1.0 - 0.5 / size); }
        """,
        """
        int BoxReads(int r, int most) { return min((2 * r + 1) * (2 * r + 1), most); }
        """,
        """
        float2 BoxPlace(int i, int r, int most) // every pixel of a square while there are few, else some all over it
        {
            int side = 2 * r + 1;
            if (side * side <= most) { return float2(float(int(uint(i) % uint(side))), float(int(uint(i) / uint(side)))) - float(r); }
            float2 at = float2((float(i) + 0.5) / float(most), frac((float(i) + 0.5) * 0.61803399));
            return floor(at * float(side)) - float(r);
        }
        """,
        """
        float2 DiskPlace(int i, int r, int most)
        {
            int side = 2 * r + 1;
            float2 at = BoxPlace(i, r, most);
            if (side * side <= most) { return dot(at, at) <= float(r * r) ? at : float2(0.0, 0.0); }
            float turn = float(i) * 2.3999632;
            return floor(float2(cos(turn), sin(turn)) * float(r) * sqrt(float(i) / float(most - 1)) + 0.5);
        }
        """,
        """
        float2 EdgePlace(int i, int r, int most)
        {
            float2 at = BoxPlace(i, r, most);
            return min(abs(at.x), abs(at.y)) >= float(r) ? float2(0.0, 0.0) : at;
        }
        """,
        """
        float Differs(float a, float b, float2 away) // more than a soft change would over that many pixels
        {
            float steps = max(abs(away.x), abs(away.y));
            return steps > 0.0 && abs(a - b) >= steps / 255.0 - 0.0001 ? 1.0 : 0.0;
        }
        """,
        """
        int LineReads(int r, bool both, int most) { return min(both ? 2 * r + 1 : r + 1, most); }
        """,
        """
        float2 LinePlace(int i, int r, bool both, int reads, float angle)
        {
            float span = both ? float(2 * r + 1) : float(r + 1);
            float along = floor((float(i) + 0.5) * span / float(reads)) - float(r);
            return floor(float2(cos(angle), sin(angle)) * along + 0.5);
        }
        """,
        """
        float4 Averaged(float4 sum, int reads) { return float4(sum.a > 0.000001 ? sum.rgb / sum.a : float3(0.0, 0.0, 0.0), sum.a / float(reads)); }
        """,
        """
        float2 BlockMiddle(float2 uv, float2 size, int block)
        {
            float side = float(block);
            float2 at = floor(uv * size / side) * side + floor(side * 0.5);
            return (min(at, size - 1.0) + 0.5) / size;
        }
        """,
        """
        float BlockGap(int block, int most) { return ceil(float(block) / float(most)); }
        """,
        """
        int BlockReads(int block, int most) // along one side
        {
            float gap = BlockGap(block, most);
            return int(floor((float(block) - 1.0 - floor(gap * 0.5)) / gap)) + 1;
        }
        """,
        """
        float2 BlockPlace(int i, float2 uv, float2 size, int block, int most)
        {
            float side = float(block);
            float gap = BlockGap(block, most);
            uint count = uint(BlockReads(block, most));
            float2 cell = float2(float(int(uint(i) % count)), float(int(uint(i) / count)));
            return (floor(uv * size / side) * side + floor(gap * 0.5) + cell * gap + 0.5) / size;
        }
        """,
        """
        float2 Moved(float2 uv, float2 size, float2 offset, float angle, float2 stretch) // where the pixel that ends up at uv was
        {
            float2 from = Turn((uv - 0.5) * size, -1.0 * angle) / max(stretch, 0.001) + size * 0.5 - offset;
            return (floor(from) + 0.5) / size;
        }
        """,
        """
        bool Uncropped(float2 uv, float4 crop) { return uv.x >= crop.x && uv.x < 1.0 - crop.y && uv.y >= crop.z && uv.y < 1.0 - crop.w; }
        """,
        """
        bool Covers(float2 p, int pattern) // the patterns of the brush: checker, 25%, 75%, rows, columns, diagonal
        {
            float2 odd = p - 2.0 * floor(p * 0.5);
            float sum = p.x + p.y;
            if (pattern == 2) { return odd.x + odd.y < 0.5; }
            if (pattern == 3) { return odd.x + odd.y < 1.5; }
            if (pattern == 4) { return odd.y < 0.5; }
            if (pattern == 5) { return odd.x < 0.5; }
            if (pattern == 6) { return sum - 4.0 * floor(sum * 0.25) < 0.5; }
            return sum - 2.0 * floor(sum * 0.5) < 0.5;
        }
        """,
        """
        float Dither(float v, float2 p, int pattern)
        {
            float2 a = p - 2.0 * floor(p * 0.5);
            float2 b = floor(p * 0.5) - 2.0 * floor(p * 0.25);
            float order = 4.0 * (2.0 * a.x + 3.0 * a.y - 4.0 * a.x * a.y) + 2.0 * b.x + 3.0 * b.y - 4.0 * b.x * b.y;
            float level = (order + 0.5) / 16.0;
            float part = pattern == 2 || pattern == 6 ? 0.25 : (pattern == 3 ? 0.75 : 0.5);
            if (v <= 0.0) { return 0.0; }
            if (v >= 1.0) { return 1.0; }
            if (Covers(p, pattern)) { return v >= part * level ? 1.0 : 0.0; }
            return v > part + (1.0 - part) * level ? 1.0 : 0.0;
        }
        """
    ]

    // MARK: The finished picture

    enum Place { case unreal, app }

    /// Color as it's shown on screen, how far away it is in meters, and the direction it faces in the world.
    /// Typed code can use them too.
    static let scene = ["SceneColor", "SceneDepth", "SceneNormal"]

    /// Unreal's distances are in centimeters, and its Y points the other way.
    static func sceneText(_ name: String, for place: Place) -> String {
        func look(_ id: String, _ smooth: Bool) -> String {
            "SceneTextureLookup(ClampSceneTextureUV(ViewportUVToSceneTextureUV(uv, \(id)), \(id)), \(id), \(smooth))"
        }
        switch (name, place) {
        case ("SceneColor", .unreal):
            return "float4 SceneColor(float2 uv) { return float4(\(look("PPI_PostProcessInput0", true)).rgb, 1.0); }"
        case ("SceneDepth", .unreal):
            return "float SceneDepth(float2 uv) { return min(\(look("PPI_SceneDepth", false)).r / 100.0, 100000.0); }"
        case ("SceneNormal", .unreal):
            // Unreal's is three times too long where nothing was drawn. There it's zero, as in the app.
            return """
                float3 SceneNormal(float2 uv)
                {
                    float3 n = \(look("PPI_WorldNormal", false)).xyz;
                    return dot(n, n) > 2.0 ? float3(0.0, 0.0, 0.0) : n * float3(1.0, -1.0, 1.0);
                }
                """
        case ("SceneColor", .app): return "float4 SceneColor(float2 uv) { return Scene.Color(uv); }"
        case ("SceneDepth", .app): return "float SceneDepth(float2 uv) { return Scene.Depth(uv); }"
        default: return "float3 SceneNormal(float2 uv) { return Scene.Normal(uv); }"
        }
    }

    /// Depth is compared as one over the distance, which is even along anything flat. Only the nearer side of a gap
    /// is marked, so the line is as wide as asked for.
    private static let outline: [String] = [
        """
        float Outline(float2 uv, float2 size, float width, float sensitivity)
        {
            float gap = 0.5 * pow(0.001, saturate(sensitivity));
            float bend = pow(0.004, saturate(sensitivity));
            float away = SceneDepth(uv);
            if (away >= 99999.0) { return 0.0; }
            float here = 1.0 / max(away, 0.0001);
            float3 facing = SceneNormal(uv);
            float found = 0.0;
            for (int i = 0; i < 4; i++)
            {
                float2 way = i == 0 ? float2(1.0, 0.0) : (i == 1 ? float2(0.0, 1.0) : (i == 2 ? float2(0.7071, 0.7071) : float2(-0.7071, 0.7071)));
                float2 apart = floor(way * max(width, 1.0) + 0.5) / size;
                float a = 1.0 / max(SceneDepth(uv + apart), 0.0001);
                float b = 1.0 / max(SceneDepth(uv - apart), 0.0001);
                if (2.0 * here - a - b > gap * here) { found = 1.0; }
                if (i < 2 && abs(a - here) < gap * here && 1.0 - dot(facing, SceneNormal(uv + apart)) > bend) { found = 1.0; }
            }
            return found;
        }
        """
    ]
}
