// How a surface is lit. The app is built with this, and it's also shipped as text: a material's own
// shader is compiled around it on the iPad (ShaderProgram.swift).
#pragma once
#include <metal_stdlib>
using namespace metal;

// Must match the Swift structs (MeshData.swift, ViewportView.swift).
struct Vertex { float3 position; float3 normal; float2 uv; float4 tangent; };
struct FrameUniforms { float4x4 viewProj; float4 cameraPos; float4 lightDir; float4 params; };
struct MaterialUniforms {
    float4 baseFill;
    float4 emissiveFill;
    float4 scalars;   // roughness, metallic, opacity, ao fills
    float4 params;    // height fill, normal strength, emissive strength, material index
    float4 view;      // view mode, solid from this opacity up, object, 1 = see-through pass
    float4 style;     // 1 = smooth texture
};
struct LightingUniforms {
    float4 light;       // main light radiance, exposure multiplier
    float4 environment; // which, strength, sine and cosine of the rotation
};

// The Pixel style has hard pixels everywhere: nearest filtering, no mipmaps. The Smooth one blends between them.
constexpr sampler pixelSampler(filter::nearest, address::clamp_to_edge);
constexpr sampler smoothTexture(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);

static float4 materialSample(texture2d<float> tex, float2 uv, constant MaterialUniforms& mat) {
    return mat.style.x > 0.5 ? tex.sample(smoothTexture, uv) : tex.sample(pixelSampler, uv);
}

struct MeshOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float4 tangent;
    // Where the model covers only part of a dot, this still lies on it, and not past the edge of its UV island.
    float2 uv [[centroid_perspective]];
};

/// From the scene's axes, where Y is up, to the ones the app shows, where Z is.
static float3 shownAxes(float3 v) { return float3(v.x, -v.z, v.y); }
/// A direction as a post process reads it (SceneView.Normal).
static float4 keptNormal(float3 n) { return float4(shownAxes(n) * 0.5 + 0.5, 1.0); }

// Layer composites are premultiplied; show the material's fill where unpainted.
static float4 channelValue(texture2d<float> tex, float2 uv, float4 fill, constant MaterialUniforms& mat) {
    float4 t = materialSample(tex, uv, mat);
    return float4(fill.rgb * (1.0 - t.a) + t.rgb, 1.0);
}

// Layers that read the model run here. A shader compiled without any leaves them out.
#ifndef LIVE_LAYERS
#define LIVE_LAYERS 1
#endif
#if LIVE_LAYERS
#include "BlendCommon.h"
#include "SurfaceShader.h"
#endif

// MARK: - The painted layers

/// What the layers hold at a point, as stored: screen colors, and the normal as 0 to 1.
struct PaintedLayers {
    float3 base;
    float rough;
    float metal;
    float opacity;
    float ao;
    float height;
    float3 emissive;
    float3 normal;
};

static PaintedLayers paintedLayers(float2 uv, texture2d<float> baseTex, texture2d<float> roughTex, texture2d<float> metalTex,
                                   texture2d<float> opacityTex, texture2d<float> normalTex, texture2d<float> emissiveTex,
                                   texture2d<float> aoTex, texture2d<float> heightTex, constant MaterialUniforms& mat) {
    PaintedLayers p;
    p.base = channelValue(baseTex, uv, mat.baseFill, mat).rgb;
    p.rough = channelValue(roughTex, uv, float4(mat.scalars.x), mat).r;
    p.metal = channelValue(metalTex, uv, float4(mat.scalars.y), mat).r;
    p.opacity = channelValue(opacityTex, uv, float4(mat.scalars.z), mat).r;
    p.ao = channelValue(aoTex, uv, float4(mat.scalars.w), mat).r;
    p.height = channelValue(heightTex, uv, float4(mat.params.x), mat).r;
    p.emissive = channelValue(emissiveTex, uv, mat.emissiveFill, mat).rgb;
    p.normal = materialSample(normalTex, uv, mat).xyz;
    return p;
}

#if LIVE_LAYERS
static void addLiveLayers(MeshOut in, constant float4 *surfaceFrame, device const float4 *surfaceCode,
                          array<texture2d<float>,16> surfaceImages, device const float4 *surfaceScene,
                          constant MaterialUniforms& mat, thread PaintedLayers& p) {
    if (surfaceFrame[0].x <= 0) { return; }
    float4 channel[8];
    for (int k=0;k<8;++k) channel[k] = float4(-1);
    evalSurface(in,surfaceFrame,surfaceCode,surfaceImages,surfaceScene,channel);
    if (channel[0].a >= 0) p.base = channel[0].rgb+mat.baseFill.rgb*(1-channel[0].a);
    if (channel[1].a >= 0) p.rough = channel[1].r+mat.scalars.x*(1-channel[1].a);
    if (channel[2].a >= 0) p.metal = channel[2].r+mat.scalars.y*(1-channel[2].a);
    if (channel[3].a >= 0) p.opacity = channel[3].r+mat.scalars.z*(1-channel[3].a);
    if (channel[5].a >= 0) p.emissive = channel[5].rgb+mat.emissiveFill.rgb*(1-channel[5].a);
    if (channel[6].a >= 0) p.ao = channel[6].r+mat.scalars.w*(1-channel[6].a);
}
#endif

// MARK: - Surroundings

// A step and a rectangular lamp, both softened over `blur`.
static float softStep(float x, float blur) { return 0.5 + 0.5 * tanh(clamp(x / blur, -4.0, 4.0)); }
static float lamp(float3 dir, float3 toward, float2 halfSize, float blur) {
    float3 u = normalize(cross(float3(0, 1, 0), toward));
    float3 v = cross(toward, u);
    float x = dot(dir, u), y = dot(dir, v);
    return (softStep(x + halfSize.x, blur) - softStep(x - halfSize.x, blur))
         * (softStep(y + halfSize.y, blur) - softStep(y - halfSize.y, blur))
         * softStep(dot(dir, toward), max(blur, 0.05));
}

/// Light arriving around `dir`, blurred the way a surface this rough would reflect it.
/// At roughness 1 it's also what a matte surface facing `dir` receives.
static float3 surroundings(float3 dir, float rough, constant LightingUniforms& light) {
    float s = light.environment.z, c = light.environment.w;
    dir = float3(c * dir.x - s * dir.z, dir.y, s * dir.x + c * dir.z);
    float blur = 0.012 + rough * rough;
    float up = softStep(dir.y, blur);
    float high = softStep(dir.y - 0.35, 0.3 + blur);
    int kind = int(light.environment.x + 0.5);
    if (kind == 1) { // Outdoor: blue sky, bright toward one side of the horizon
        float3 sky = mix(float3(0.62, 0.72, 0.85), float3(0.16, 0.32, 0.72), high);
        float3 glow = float3(1.5, 1.15, 0.8) * lamp(dir, normalize(float3(0.8, 0.22, 0.55)), float2(0.7, 0.2), max(blur, 0.2));
        return mix(float3(0.13, 0.11, 0.085), sky, up) + glow;
    }
    if (kind == 2) { // Overcast: soft and even, brightest overhead
        return mix(float3(0.16, 0.155, 0.15), mix(float3(0.42, 0.44, 0.47), float3(0.72, 0.74, 0.77), high), up);
    }
    // Studio: a dim room with a large soft lamp, a tall strip and a cool one behind
    float3 room = mix(float3(0.06), mix(float3(0.15), float3(0.10), high), up);
    room += float3(3.2, 3.1, 3.0) * lamp(dir, normalize(float3(0.45, 0.85, 0.55)), float2(0.42, 0.28), blur);
    room += float3(2.4, 2.35, 2.3) * lamp(dir, normalize(float3(-0.9, 0.15, 0.45)), float2(0.13, 0.6), blur);
    room += float3(1.3, 1.5, 1.8) * lamp(dir, normalize(float3(0.35, 0.25, -0.9)), float2(0.5, 0.2), blur);
    return room;
}

/// How much of the surroundings a surface reflects (Karis' fit, used by Unreal on mobile).
static float3 environmentReflectance(float3 F0, float rough, float NdotV) {
    float4 r = rough * float4(-1.0, -0.0275, -0.572, 0.022) + float4(1.0, 0.0425, 1.04, -0.04);
    float k = min(r.x * r.x, exp2(-9.28 * NdotV)) * r.x + r.y;
    float2 ab = float2(-1.04, 1.04) * k + r.zw;
    return max(F0 * ab.x + ab.y, 0.0);
}

/// A filmic curve fitted to Unreal's default tone mapper: middle gray stays, highlights roll off.
static float3 filmic(float3 c) {
    c *= 0.723;
    return clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
}

// MARK: - Lighting

/// A point of a surface, ready for light. Colors are linear.
struct LitSurface {
    float3 base;
    float metal;
    float rough;
    float3 normal;    // on the surface: x along +u, y along +v (down the texture), z out of it
    float opacity;
    float ao;
    float specular;   // 0.5 reflects 4%, like most things that aren't metal
    float3 emissive;
};

static LitSurface litLayers(PaintedLayers p, constant MaterialUniforms& mat) {
    LitSurface s;
    s.base = pow(p.base, float3(2.2));
    s.metal = p.metal;
    s.rough = p.rough;
    s.normal = p.normal * 2.0 - 1.0;
    s.opacity = p.opacity;
    s.ao = p.ao;
    s.specular = 0.5;
    s.emissive = pow(p.emissive, float3(2.2)) * mat.params.z;
    return s;
}

/// The direction the surface faces with its normal map, in the world.
static float3 bentNormal(MeshOut in, bool front, float3 nt) {
    float3 N = normalize(in.normal);
    if (!front) { N = -N; }
    float3 T = in.tangent.xyz - N * dot(N, in.tangent.xyz);
    if (dot(T, T) > 1e-8) {
        T = normalize(T);
        float3 B = cross(N, T) * (in.tangent.w < 0.0 ? -1.0 : 1.0);
        N = normalize(T * nt.x + B * nt.y + N * nt.z);
    }
    return N;
}

static float3 shadeSurface(MeshOut in, LitSurface s, float3 N, constant FrameUniforms& frame, constant LightingUniforms& lighting) {
    float3 base = s.base;
    float rough = clamp(s.rough, 0.04, 1.0);
    float metal = clamp(s.metal, 0.0, 1.0);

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
    float3 F0 = mix(float3(0.08 * saturate(s.specular)), base, metal);
    float3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
    float3 spec = D * G * F / (4.0 * NdotV * max(NdotL, 1e-4));
    float3 kd = (1.0 - F) * (1.0 - metal);
    float3 direct = (kd * base / M_PI_F + spec) * lighting.light.rgb * NdotL;

    // Ambient light and reflections from the surroundings, darkened by AO.
    float3 R = reflect(-V, N);
    float3 ambDiffuse, env, Fr;
    if (lighting.environment.x > 2.5) { // Simple: plain sky and ground
        float3 sky = float3(0.45, 0.50, 0.60);
        float3 ground = float3(0.18, 0.16, 0.14);
        ambDiffuse = mix(ground, sky, N.y * 0.5 + 0.5);
        env = mix(mix(ground, sky, R.y * 0.5 + 0.5), ambDiffuse, rough);
        Fr = F0 + (max(float3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);
    } else {
        ambDiffuse = surroundings(N, 1.0, lighting);
        env = surroundings(R, rough, lighting);
        Fr = environmentReflectance(F0, rough, NdotV);
    }
    float3 ambient = (ambDiffuse * base * (1.0 - metal) + env * Fr) * s.ao * lighting.environment.y;

    float3 c = (direct + ambient + s.emissive) * lighting.light.w;
    c = filmic(c);
    return pow(c, float3(1.0 / 2.2));
}

/// Solid texels draw first and write depth. Partly see-through ones blend over them in a
/// second pass, so hard cutouts stay crisp and need no sorting.
static bool skipsPass(float opacity, constant MaterialUniforms& mat) {
    return mat.view.w > 0.5 ? (opacity <= 0.002 || opacity >= mat.view.y) : opacity < mat.view.y;
}
