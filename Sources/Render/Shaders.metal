#include <metal_stdlib>
using namespace metal;

// Must match the Swift structs (MeshData.swift, ViewportView.swift, UVView.swift).
struct Vertex { float3 position; float3 normal; float2 uv; };
struct FrameUniforms { float4x4 viewProj; float4 cameraPos; float4 lightDir; float4 params; };
struct MaterialUniforms { float4 fillColor; float4 params; }; // params: roughness, metallic, materialIndex, -
struct UVUniforms { float4 originSize; float4 viewSize; float4 fill; };

// Hard pixels everywhere: nearest filtering, no mipmaps.
constexpr sampler pixelSampler(filter::nearest, address::clamp_to_edge);

// MARK: - 3D mesh

struct MeshOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float2 uv;
};

vertex MeshOut mesh_vertex(uint vid [[vertex_id]],
                           const device Vertex* verts [[buffer(0)]],
                           constant FrameUniforms& frame [[buffer(1)]]) {
    Vertex v = verts[vid];
    MeshOut o;
    o.position = frame.viewProj * float4(v.position, 1.0);
    o.worldPos = v.position;
    o.normal = v.normal;
    o.uv = v.uv;
    return o;
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]],
                              bool front [[front_facing]],
                              texture2d<float> tex [[texture(0)]],
                              constant FrameUniforms& frame [[buffer(1)]],
                              constant MaterialUniforms& mat [[buffer(2)]]) {
    float4 t = tex.sample(pixelSampler, in.uv);
    float3 base = pow(mix(mat.fillColor.rgb, t.rgb, t.a), float3(2.2));
    float rough = clamp(mat.params.x, 0.04, 1.0);
    float metal = clamp(mat.params.y, 0.0, 1.0);

    float3 N = normalize(in.normal);
    if (!front) { N = -N; }
    float3 V = normalize(frame.cameraPos.xyz - in.worldPos);
    float3 L = normalize(frame.lightDir.xyz);
    float3 H = normalize(V + L);
    float NdotL = max(dot(N, L), 0.0);
    float NdotV = max(dot(N, V), 1e-4);
    float NdotH = max(dot(N, H), 0.0);
    float VdotH = max(dot(V, H), 0.0);

    // Cook-Torrance GGX
    float a = rough * rough;
    float a2 = a * a;
    float d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    float D = a2 / (M_PI_F * d * d);
    float k = (rough + 1.0) * (rough + 1.0) / 8.0;
    float G = (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));
    float3 F0 = mix(float3(0.04), base, metal);
    float3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
    float3 spec = D * G * F / (4.0 * NdotV * max(NdotL, 1e-4));
    float3 kd = (1.0 - F) * (1.0 - metal);
    float3 lightColor = float3(1.0, 0.96, 0.9) * 2.2;
    float3 direct = (kd * base / M_PI_F + spec) * lightColor * NdotL;

    // Simple sky/ground environment for ambient light and reflections.
    float3 sky = float3(0.45, 0.50, 0.60);
    float3 ground = float3(0.18, 0.16, 0.14);
    float3 ambDiffuse = mix(ground, sky, N.y * 0.5 + 0.5);
    float3 R = reflect(-V, N);
    float3 env = mix(mix(ground, sky, R.y * 0.5 + 0.5), ambDiffuse, rough);
    float3 Fr = F0 + (max(float3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);
    float3 ambient = ambDiffuse * base * (1.0 - metal) + env * Fr;

    float3 c = direct + ambient;
    c = c / (1.0 + c);
    return float4(pow(c, float3(1.0 / 2.2)), 1.0);
}

// Picking: UV + material index in target 0, world position in target 1.
struct PickOut {
    float4 a [[color(0)]];
    float4 b [[color(1)]];
};

fragment PickOut pick_fragment(MeshOut in [[stage_in]],
                               constant MaterialUniforms& mat [[buffer(2)]]) {
    PickOut o;
    o.a = float4(in.uv, mat.params.z, 1.0);
    o.b = float4(in.worldPos, 1.0);
    return o;
}

// MARK: - UV view

struct UVOut {
    float4 position [[position]];
    float2 uv;
};

static float4 uvToClip(float2 uv, constant UVUniforms& u) {
    float2 p = u.originSize.xy + uv * u.originSize.zw;
    return float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
}

constant float2 kQuad[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };

vertex UVOut uv_quad_vertex(uint vid [[vertex_id]], constant UVUniforms& u [[buffer(0)]]) {
    UVOut o;
    o.uv = kQuad[vid];
    o.position = uvToClip(o.uv, u);
    return o;
}

fragment float4 uv_quad_fragment(UVOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 constant UVUniforms& u [[buffer(0)]]) {
    float4 t = tex.sample(pixelSampler, in.uv);
    return float4(mix(u.fill.rgb, t.rgb, t.a), 1.0);
}

struct LineOut {
    float4 position [[position]];
};

vertex LineOut uv_line_vertex(uint vid [[vertex_id]],
                              constant UVUniforms& u [[buffer(0)]],
                              const device float2* points [[buffer(1)]]) {
    LineOut o;
    o.position = uvToClip(points[vid], u);
    return o;
}

fragment float4 uv_line_fragment(LineOut in [[stage_in]]) {
    return float4(1.0, 1.0, 1.0, 0.35);
}
