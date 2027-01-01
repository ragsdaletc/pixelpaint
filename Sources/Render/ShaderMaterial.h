// A material's own shader. It isn't part of the app's build: ShaderProgram.swift compiles it on the iPad, with
// the code of the material's graph where GeneratedShader.h is included. HAS_OFFSET, HAS_NORMAL, HAS_SURFACE and
// HAS_NODES say which of shaderOffset, shaderNormal, shaderSurface and shaderNode that code has.
#include "MaterialShading.h"
#include "GeneratedShader.h"

// Must match ShaderUniforms in ShaderProgram.swift. Rows are multiplied with a point or direction of the world.
struct ShaderUniforms {
    float4 info;    // seconds, how much of Position offset to use (-1: laid out flat), texture size
    float4 box[3];  // the object's box, 0 to 1
    float4 turn[3]; // the object's normals, as layers get them
    float4 axes[3]; // the object's axes, all one long. axes[0].w: its largest size
    float4 model;   // the middle of the whole model, and its largest size
    float4 place;   // for the UV view: where the texture is drawn, as origin and size in the view's -1 to 1
};

static float3 rows(constant float4 *m, float3 v) { return float3(dot(m[0].xyz, v), dot(m[1].xyz, v), dot(m[2].xyz, v)); }

static ShaderPoint shaderPoint(float3 world, float3 normal, float2 uv, float3 eye, constant ShaderUniforms& u) {
    ShaderPoint p;
    float4 at = float4(world, 1.0);
    float3 n = normal / max(length(normal), 1e-12);
    float3 own = rows(u.turn, n);
    float3 toEye = eye - world;
    p.UV = uv;
    p.Time = u.info.x;
    p.Position = saturate(float3(dot(at, u.box[0]), dot(at, u.box[1]), dot(at, u.box[2])));
    p.WorldPosition = shownAxes(world);
    p.ModelPoint = shownAxes((world - u.model.xyz) / max(u.model.w, 1e-6));
    p.WorldNormal = shownAxes(n);
    p.ObjectNormal = own / max(length(own), 1e-12);
    p.SurfaceDirection = rows(u.axes, n);
    p.CameraDistance = length(toEye);
    p.CameraDirection = rows(u.axes, toEye / max(p.CameraDistance, 1e-12));
    p.TextureSize = u.info.zw;
    return p;
}

static ShaderLayers shaderLayers(LitSurface s, float height) {
    ShaderLayers l;
    l.LayerColor = float4(s.base, 1.0);
    l.LayerMetallic = s.metal;
    l.LayerRoughness = s.rough;
    l.LayerNormal = s.normal;
    l.LayerOpacity = s.opacity;
    l.LayerAO = s.ao;
    l.LayerEmissive = float4(s.emissive, 1.0);
    l.LayerHeight = height;
    return l;
}

#define SHADER_TEXTURES \
    texture2d<float> baseTex [[texture(0)]], texture2d<float> roughTex [[texture(1)]], \
    texture2d<float> metalTex [[texture(2)]], texture2d<float> opacityTex [[texture(3)]], \
    texture2d<float> normalTex [[texture(4)]], texture2d<float> emissiveTex [[texture(5)]], \
    texture2d<float> aoTex [[texture(6)]], texture2d<float> heightTex [[texture(7)]], \
    texture2d<float> picture0 [[texture(24)]], texture2d<float> picture1 [[texture(25)]], \
    texture2d<float> picture2 [[texture(26)]], texture2d<float> picture3 [[texture(27)]], \
    texture2d<float> picture4 [[texture(28)]], texture2d<float> picture5 [[texture(29)]], \
    constant FrameUniforms& frame [[buffer(1)]], constant MaterialUniforms& mat [[buffer(2)]], \
    constant float4 *V [[buffer(7)]], constant ShaderUniforms& u [[buffer(8)]]

static ShaderMaps shaderMaps(texture2d<float> baseTex, texture2d<float> roughTex, texture2d<float> metalTex,
                             texture2d<float> opacityTex, texture2d<float> normalTex, texture2d<float> emissiveTex,
                             texture2d<float> aoTex, texture2d<float> heightTex, texture2d<float> picture0,
                             texture2d<float> picture1, texture2d<float> picture2, texture2d<float> picture3,
                             texture2d<float> picture4, texture2d<float> picture5, constant MaterialUniforms& mat) {
    float4 none = float4(0.0);
    ShaderMaps m = {
        { baseTex, mat.baseFill, 2.2f, 1.0f, 1.0f, mat.style.x },
        { metalTex, float4(mat.scalars.y), 1.0f, 1.0f, 1.0f, mat.style.x },
        { roughTex, float4(mat.scalars.x), 1.0f, 1.0f, 1.0f, mat.style.x },
        { normalTex, none, 1.0f, 1.0f, 0.0f, mat.style.x },
        { opacityTex, float4(mat.scalars.z), 1.0f, 1.0f, 1.0f, mat.style.x },
        { aoTex, float4(mat.scalars.w), 1.0f, 1.0f, 1.0f, mat.style.x },
        { emissiveTex, mat.emissiveFill, 2.2f, mat.params.z, 1.0f, mat.style.x },
        { heightTex, float4(mat.params.x), 1.0f, 1.0f, 1.0f, mat.style.x },
        { picture0, none, 1.0f, 1.0f, 0.0f, mat.style.x }, { picture1, none, 1.0f, 1.0f, 0.0f, mat.style.x },
        { picture2, none, 1.0f, 1.0f, 0.0f, mat.style.x }, { picture3, none, 1.0f, 1.0f, 0.0f, mat.style.x },
        { picture4, none, 1.0f, 1.0f, 0.0f, mat.style.x }, { picture5, none, 1.0f, 1.0f, 0.0f, mat.style.x }
    };
    return m;
}
#define SHADER_MAPS shaderMaps(baseTex, roughTex, metalTex, opacityTex, normalTex, emissiveTex, aoTex, heightTex, \
                               picture0, picture1, picture2, picture3, picture4, picture5, mat)
#define SHADER_PAINT(UV) paintedLayers(UV, baseTex, roughTex, metalTex, opacityTex, normalTex, emissiveTex, aoTex, heightTex, mat)

// MARK: - Moving the model

#if HAS_OFFSET
#define OFFSET_ARGUMENTS SHADER_TEXTURES
#else
#define OFFSET_ARGUMENTS constant FrameUniforms& frame [[buffer(1)]]
#endif

vertex MeshOut shader_vertex(uint vid [[vertex_id]], const device Vertex *verts [[buffer(0)]], OFFSET_ARGUMENTS) {
    Vertex v = verts[vid];
    MeshOut o;
    float3 world = v.position;
#if HAS_OFFSET
    if (u.info.y > 0.0) {
        PaintedLayers p = SHADER_PAINT(v.uv);
        ShaderPoint at = shaderPoint(v.position, v.normal, v.uv, frame.cameraPos.xyz, u);
        float3 push = shaderOffset(at, shaderLayers(litLayers(p, mat), p.height), SHADER_MAPS, V) * u.axes[0].w * u.info.y;
        world += u.axes[0].xyz * push.x + u.axes[1].xyz * push.y + u.axes[2].xyz * push.z;
    }
#endif
    o.position = frame.viewProj * float4(world, 1.0);
    // The place it was modeled at, so painting and the graph don't notice that it moved.
    o.worldPos = v.position;
    o.normal = v.normal;
    o.tangent = v.tangent;
    o.uv = v.uv;
    return o;
}

/// The model laid out flat, as its UVs are.
vertex MeshOut shader_uv_vertex(uint vid [[vertex_id]], const device Vertex *verts [[buffer(0)]],
                                constant ShaderUniforms& u [[buffer(8)]]) {
    Vertex v = verts[vid];
    MeshOut o;
    o.position = float4(u.place.xy + v.uv * u.place.zw, 0.0, 1.0);
    o.worldPos = v.position;
    o.normal = v.normal;
    o.tangent = v.tangent;
    o.uv = v.uv;
    return o;
}

// MARK: - Color

#if LIVE_LAYERS
#define LIVE_ARGUMENTS , constant float4 *surfaceFrame [[buffer(3)]], device const float4 *surfaceCode [[buffer(4)]], \
    device const float4 *surfaceScene [[buffer(5)]], array<texture2d<float>,16> surfaceImages [[texture(8)]]
#define ADD_LIVE_LAYERS addLiveLayers(in, surfaceFrame, surfaceCode, surfaceImages, surfaceScene, mat, p);
#else
#define LIVE_ARGUMENTS
#define ADD_LIVE_LAYERS
#endif

// What both fragments start with: the layers, the point, and the normal the graph gives it.
#define SHADER_START \
    PaintedLayers p = SHADER_PAINT(in.uv); \
    ADD_LIVE_LAYERS \
    LitSurface s = litLayers(p, mat); \
    ShaderLayers layers = shaderLayers(s, p.height); \
    ShaderPoint at = shaderPoint(in.worldPos, in.normal, in.uv, frame.cameraPos.xyz, u); \
    at.SurfaceDirection = rows(u.axes, bentNormal(in, front, float3(0.0, 0.0, 1.0))); \
    ShaderMaps maps = SHADER_MAPS; \
    BEND_NORMAL \
    float3 N = bentNormal(in, front, s.normal); \
    at.SurfaceDirection = rows(u.axes, N);

#if HAS_NORMAL
#define BEND_NORMAL s.normal = shaderNormal(at, layers, maps, V);
#else
#define BEND_NORMAL
#endif

#if !HAS_NODES
fragment float4 shader_fragment(MeshOut in [[stage_in]], bool front [[front_facing]], SHADER_TEXTURES,
                                constant LightingUniforms& lighting [[buffer(6)]] LIVE_ARGUMENTS) {
    SHADER_START
#if HAS_SURFACE
    shaderSurface(at, layers, maps, V, s);
#endif
    if (skipsPass(s.opacity, mat)) { discard_fragment(); }
    return float4(shadeSurface(in, s, N, frame, lighting), mat.view.w > 0.5 ? s.opacity : 1.0);
}

/// Which way it faces, for a post process that asks.
fragment float4 shader_normal_fragment(MeshOut in [[stage_in]], bool front [[front_facing]], SHADER_TEXTURES LIVE_ARGUMENTS) {
    SHADER_START
#if HAS_SURFACE
    shaderSurface(at, layers, maps, V, s);
#endif
    if (skipsPass(s.opacity, mat)) { discard_fragment(); }
    return keptNormal(N);
}
#else
/// One output of one node. pick.x: which one. pick.y: 0 value, 1 vector, 2 linear color, 3 direction, 4 screen color,
/// 5 the plain numbers.
fragment float4 shader_node_fragment(MeshOut in [[stage_in]], bool front [[front_facing]], SHADER_TEXTURES,
                                     constant int4& pick [[buffer(9)]] LIVE_ARGUMENTS) {
    // Laid out flat, a mirrored UV island would look like the back of the model.
    front = front || u.info.y < 0.0;
    SHADER_START
    float4 v = shaderNode(pick.x, at, layers, maps, V);
    if (pick.y == 5) { return v; }
    if (pick.y == 0) { return float4(float3(saturate(v.x)), 1.0); }
    if (pick.y == 1) { return float4(saturate(v.xyz), 1.0); }
    if (pick.y == 3) { return float4(v.xyz * 0.5 + 0.5, 1.0); }
    float3 c = saturate(v.rgb);
    if (pick.y == 2) { c = pow(c, float3(1.0 / 2.2)); }
    return float4(mix(float3(0.2), c, saturate(v.a)), 1.0);
}
#endif
