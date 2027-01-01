import Foundation

/// Makes Metal accept the HLSL a shader graph writes, typed code included. The languages mostly share their
/// syntax: what differs is a handful of names, and that HLSL lets a number stand in for a vector.
enum ShaderBridge {
    /// Goes in front of generated code. Everything it defines for `min`, `pow` and the like is taken away
    /// again by `ending`, so the lighting around it isn't affected.
    static let prelude = """
        // MARK: HLSL's names
        template <typename T> struct HLType;
        #define HL_TYPE(T, RANK, SIZE) template <> struct HLType<T> { enum { rank = RANK, size = SIZE }; };
        #define HL_TYPES(T, RANK) HL_TYPE(T, RANK, 1) HL_TYPE(T##2, RANK, 2) HL_TYPE(T##3, RANK, 3) HL_TYPE(T##4, RANK, 4)
        HL_TYPES(bool, 1)
        HL_TYPES(int, 1)
        HL_TYPES(uint, 2)
        HL_TYPES(half, 3)
        HL_TYPES(float, 3)
        template <int RANK, int SIZE> struct HLVector;
        #define HL_VECTOR(T, RANK, SIZE) template <> struct HLVector<RANK, SIZE> { typedef T type; };
        #define HL_VECTORS(T, RANK) HL_VECTOR(T, RANK, 1) HL_VECTOR(T##2, RANK, 2) HL_VECTOR(T##3, RANK, 3) HL_VECTOR(T##4, RANK, 4)
        HL_VECTORS(int, 1)
        HL_VECTORS(uint, 2)
        HL_VECTORS(float, 3)
        #define HL_LARGER(A, B) (int(A) > int(B) ? int(A) : int(B))
        /// What a function works in when it's given an A and a B: the longer vector, and float if either is.
        template <typename A, typename B> struct HLBoth {
            enum { rank = HL_LARGER(HLType<A>::rank, HLType<B>::rank), size = HL_LARGER(HLType<A>::size, HLType<B>::size) };
            typedef typename HLVector<rank, size>::type type;
            typedef typename HLVector<3, size>::type real;
        };
        template <typename A> struct HLReal { typedef typename HLVector<3, HLType<A>::size>::type type; };

        #define HL_ONE(NAME) template <typename A> static typename HLReal<A>::type hl_##NAME(A a) \\
            { typedef typename HLReal<A>::type T; return metal::NAME(T(a)); }
        #define HL_TWO(NAME, KIND) template <typename A, typename B> static typename HLBoth<A, B>::KIND hl_##NAME(A a, B b) \\
            { typedef typename HLBoth<A, B>::KIND T; return metal::NAME(T(a), T(b)); }
        #define HL_THREE(NAME, CALL, KIND) template <typename A, typename B, typename C> \\
            static typename HLBoth<typename HLBoth<A, B>::type, C>::KIND NAME(A a, B b, C c) \\
            { typedef typename HLBoth<typename HLBoth<A, B>::type, C>::KIND T; return metal::CALL(T(a), T(b), T(c)); }
        HL_ONE(saturate) HL_ONE(sin) HL_ONE(cos) HL_ONE(tan) HL_ONE(asin) HL_ONE(acos) HL_ONE(atan)
        HL_ONE(sinh) HL_ONE(cosh) HL_ONE(tanh) HL_ONE(sqrt) HL_ONE(rsqrt) HL_ONE(exp) HL_ONE(exp2) HL_ONE(log)
        HL_ONE(log2) HL_ONE(log10) HL_ONE(floor) HL_ONE(ceil) HL_ONE(trunc) HL_ONE(sign)
        HL_TWO(min, type) HL_TWO(max, type) HL_TWO(pow, real) HL_TWO(fmod, real) HL_TWO(atan2, real) HL_TWO(step, real)
        HL_THREE(hl_clamp, clamp, type) HL_THREE(lerp, mix, real) HL_THREE(hl_smoothstep, smoothstep, real)
        template <typename A, typename B, typename C> static typename HLBoth<typename HLBoth<A, B>::type, C>::type mad(A a, B b, C c)
            { typedef typename HLBoth<typename HLBoth<A, B>::type, C>::type T; return T(a) * T(b) + T(c); }
        template <typename A> static typename HLReal<A>::type frac(A a) { typedef typename HLReal<A>::type T; return metal::fract(T(a)); }
        template <typename A> static typename HLReal<A>::type hl_round(A a) { typedef typename HLReal<A>::type T; return metal::rint(T(a)); }
        template <typename A> static typename HLReal<A>::type rcp(A a) { typedef typename HLReal<A>::type T; return 1.0f / T(a); }
        template <typename A> static typename HLReal<A>::type radians(A a) { typedef typename HLReal<A>::type T; return T(a) * 0.01745329252f; }
        template <typename A> static typename HLReal<A>::type degrees(A a) { typedef typename HLReal<A>::type T; return T(a) * 57.295779513f; }
        template <typename A> static A ddx(A a) { return metal::dfdx(a); }
        template <typename A> static A ddy(A a) { return metal::dfdy(a); }
        static float hlDot(float a, float b) { return a * b; }
        static float hlDot(float2 a, float2 b) { return metal::dot(a, b); }
        static float hlDot(float3 a, float3 b) { return metal::dot(a, b); }
        static float hlDot(float4 a, float4 b) { return metal::dot(a, b); }
        template <typename A, typename B> static float hl_dot(A a, B b) { typedef typename HLBoth<A, B>::real T; return hlDot(T(a), T(b)); }
        template <typename A> static float hl_length(A a) { typedef typename HLReal<A>::type T; return metal::sqrt(hlDot(T(a), T(a))); }
        template <typename A, typename B> static float hl_distance(A a, B b) { typedef typename HLBoth<A, B>::real T; return hl_length(T(a) - T(b)); }
        static float2 mul(float2x2 m, float2 v) { return v * m; }
        static float3 mul(float3x3 m, float3 v) { return v * m; }
        static float4 mul(float4x4 m, float4 v) { return v * m; }
        static float2 mul(float2 v, float2x2 m) { return m * v; }
        static float3 mul(float3 v, float3x3 m) { return m * v; }
        static float4 mul(float4 v, float4x4 m) { return m * v; }
        static float2x2 mul(float2x2 a, float2x2 b) { return b * a; }
        static float3x3 mul(float3x3 a, float3x3 b) { return b * a; }
        static float4x4 mul(float4x4 a, float4x4 b) { return b * a; }
        static void sincos(float a, thread float &s, thread float &c) { s = metal::sin(a); c = metal::cos(a); }
        static uint asuint(float a) { return as_type<uint>(a); }
        static int asint(float a) { return as_type<int>(a); }
        static float asfloat(uint a) { return as_type<float>(a); }
        static float asfloat(int a) { return as_type<float>(a); }
        typedef float MaterialFloat;
        typedef float2 MaterialFloat2;
        typedef float3 MaterialFloat3;
        typedef float4 MaterialFloat4;

        // MARK: Textures
        typedef sampler SamplerState;
        constexpr sampler repeatSampler(filter::nearest, address::repeat);
        constexpr sampler smoothRepeat(filter::linear, mip_filter::linear, max_anisotropy(8), address::repeat);
        /// A texture that gives the same colors as an engine would: linear, and with the material's own
        /// value where nothing is painted.
        struct Texture2D {
            texture2d<float> image;
            float4 fill;
            float curve;
            float gain;
            float covered; // 1: the picture is premultiplied, and goes over `fill`
            float smooth;  // 1: blends between pixels, as the material's texture style says
            float4 Finish(float4 c) {
                if (covered > 0.5f) { c = float4(fill.rgb * (1.0f - c.a) + c.rgb, 1.0f); }
                if (curve != 1.0f) { c = float4(metal::pow(metal::max(c.rgb, 0.0f), float3(curve)), c.a); }
                return float4(c.rgb * gain, c.a);
            }
            float4 SampleLevel(SamplerState s, float2 uv, float size) {
                return Finish(smooth > 0.5f ? image.sample(smoothRepeat, uv, level(size)) : image.sample(repeatSampler, uv, level(0.0f)));
            }
            float4 Sample(SamplerState s, float2 uv) {
                return smooth > 0.5f ? Finish(image.sample(smoothRepeat, uv)) : SampleLevel(s, uv, 0.0f);
            }
            float4 Load(int3 at) {
                uint2 size = uint2(image.get_width(), image.get_height());
                return Finish(image.read(metal::min(uint2(metal::max(at.xy, 0)), size - 1u)));
            }
            void GetDimensions(thread uint &w, thread uint &h) { w = image.get_width(); h = image.get_height(); }
            void GetDimensions(thread float &w, thread float &h) { w = float(image.get_width()); h = float(image.get_height()); }
        };
        static float4 Texture2DSample(Texture2D t, SamplerState s, float2 uv) { return t.Sample(s, uv); }
        static float4 Texture2DSample(Texture2D t, SamplerState s, float3 uv) { return t.Sample(s, uv.xy); }
        static float4 Texture2DSampleLevel(Texture2D t, SamplerState s, float2 uv, float size) { return t.SampleLevel(s, uv, size); }
        static float4 Texture2DSampleLevel(Texture2D t, SamplerState s, float3 uv, float size) { return t.SampleLevel(s, uv.xy, size); }

        // MARK: What a shader starts from
        struct ShaderPoint {
            float2 UV;
            float Time;
            float3 Position;
            float3 WorldPosition;
            float3 ModelPoint;
            float3 WorldNormal;
            float3 ObjectNormal;
            float3 SurfaceDirection;
            float3 CameraDirection;
            float CameraDistance;
            float2 TextureSize;
        };
        struct ShaderLayers {
            float4 LayerColor;
            float LayerMetallic;
            float LayerRoughness;
            float3 LayerNormal;
            float LayerOpacity;
            float LayerAO;
            float4 LayerEmissive;
            float LayerHeight;
        };
        struct ShaderMaps {
            Texture2D BaseColorMap, MetallicMap, RoughnessMap, NormalMap, OpacityMap, AOMap, EmissiveMap, HeightMap;
            Texture2D Picture0, Picture1, Picture2, Picture3, Picture4, Picture5;
        };
        \(renames.map { "#define \($0) hl_\($0)" }.joined(separator: "\n"))
        \(sizes.map { "#define \($0.from) \($0.to)" }.joined(separator: "\n"))

        """

    static let ending = (renames + sizes.map(\.from)).map { "#undef \($0)" }.joined(separator: "\n") + "\n"

    /// Every number has the same size, as in an engine on a computer. Metal would keep `half` apart, and has no `double`.
    private static let sizes: [(from: String, to: String)] = ["half", "double"].flatMap { type in
        ["", "2", "3", "4", "2x2", "3x3", "4x4"].map { (from: type + $0, to: "float" + $0) }
    }

    /// Functions both languages have, where only HLSL lets the arguments differ.
    private static let renames = [
        "saturate", "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "sqrt", "rsqrt", "exp", "exp2",
        "log", "log2", "log10", "floor", "ceil", "trunc", "sign", "round", "min", "max", "pow", "fmod", "atan2", "step",
        "clamp", "smoothstep", "dot", "length", "distance"
    ]

    // MARK: Typed code

    /// Rewrites the few things in typed code that need more than a name. Lines and columns stay where they are
    /// as far as they can, so errors point at the right place.
    static func rewritten(_ code: String) -> String {
        var bytes = Array(code.utf8)
        let words = ShaderText.words(code)
        func blank(_ w: ShaderText.Word) { for i in w.start..<w.end { bytes[i] = 32 } }
        var inserts: [(at: Int, text: String)] = []
        for (i, w) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1] : nil
            let after = i + 2 < words.count ? words[i + 2] : nil
            switch w.text {
            case "inout", "out":
                // `inout float x` is a reference in Metal: `thread float &x`.
                guard let next, let after, next.previous != 46, after.start >= next.end else { continue }
                blank(w)
                inserts.append((next.start, "thread "))
                inserts.append((after.start, "&"))
            case "in":
                if w.previous == 40 || w.previous == 44 { blank(w) }
            case "static":
                blank(w)
            case "unroll", "loop", "branch", "flatten", "fastopt", "allow_uav_condition":
                // Hints for the compiler, in square brackets.
                guard w.previous == 91 else { continue }
                var a = w.start, z = w.end
                while a > 0, bytes[a] != 91 { a -= 1 }
                while z < bytes.count, bytes[z] != 93, bytes[z] != 10 { z += 1 }
                guard z < bytes.count, bytes[z] == 93 else { continue }
                for k in a...z { bytes[k] = 32 }
            default: break
            }
        }
        for insert in inserts.sorted(by: { $0.at > $1.at }) { bytes.insert(contentsOf: Array(insert.text.utf8), at: insert.at) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Errors

    struct Message {
        /// Counted from 1, in the whole source.
        var line: Int
        var text: String
    }

    /// The errors in what Metal says when a compile fails. An error inside the prelude comes with a note about
    /// the line that led there, which is the one that matters.
    static func errors(_ report: String, prelude lines: Range<Int>) -> [Message] {
        var out: [Message] = []
        for row in report.split(separator: "\n") {
            guard let mark = row.range(of: "program_source:") else { continue }
            let parts = row[mark.upperBound...].split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, let line = Int(parts[0]) else { continue }
            let kind = parts[2].trimmingCharacters(in: .whitespaces)
            let text = parts[3].trimmingCharacters(in: .whitespaces)
            if kind == "error" || kind == "fatal error" {
                out.append(Message(line: line, text: text))
            } else if kind == "note", let last = out.last, lines.contains(last.line), !lines.contains(line), text.contains("instantiation") {
                out[out.count - 1].line = line
            }
        }
        return out
    }

    /// Says what a mistake in typed code comes down to, where that's known. Otherwise the compiler's own words.
    static func explained(_ raw: String) -> String {
        var text = raw
        // "'float3' (vector of 3 'float' values)" and "'vec<float, 3>' (aka 'float3')" both mean float3.
        for (pattern, plain) in [(#"'([a-z]+[234]?)' \(vector of \d '[a-z]+' values\)"#, "$1"),
                                 (#"'[^']*' \(aka '([a-z]+[234]?)'[^)]*\)"#, "$1"), (#"metal::"#, "")] {
            text = text.replacingOccurrences(of: pattern, with: plain, options: .regularExpression)
        }
        func quoted() -> String? {
            let parts = raw.split(separator: "'", omittingEmptySubsequences: false)
            return parts.count > 2 ? String(parts[1]) : nil
        }
        if raw.contains("use of undeclared identifier") || raw.contains("unknown type name"), let name = quoted() {
            return "There’s no “\(name)” here. Make it an input, or check its spelling. Unreal’s own functions don’t work in this app, apart from Texture2DSample."
        }
        if raw.contains("member reference base type"), raw.contains("is not a structure") {
            return "A single number has no parts such as .xxx. Write float3(x, x, x) instead."
        }
        if raw.contains("non-void function does not return") || raw.contains("should return a value") {
            return "The code has to end in return, with the result after it."
        }
        if raw.contains("cannot initialize") || raw.contains("no viable conversion") || raw.contains("cannot convert")
            || raw.contains("assigning to") || raw.contains("implicit conversion") || raw.contains("HLType")
            || raw.contains("cannot be converted") {
            return "These don’t have the same size. Add .rgb, .xy or .x to pick the parts you want. (\(text))"
        }
        if raw.contains("no matching function"), let name = quoted() {
            return "\(name.replacingOccurrences(of: "hl_", with: "")) doesn’t take these values. Check how many there are, and their sizes."
        }
        if raw.contains("call to") && raw.contains("ambiguous") {
            return "Write whole numbers with a point here, such as 2.0. (\(text))"
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
