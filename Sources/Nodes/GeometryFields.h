#pragma once
// Geometry layout is written in SurfaceAnalysis.words. Inputs are always
// world coordinates, including when the caller is rasterizing a UV texture.
static float3 geometryBend(device const float4 *scene, int owner, float3 point,
                           float radius, float intensity, float contrast) {
    float2 masks = 0;
    if (owner < 0 || owner >= int(scene[0].x)) return float3(0.5,0,0);
    float4 item = scene[owner+1];
    float width = max(1e-9f,item.z * radius * 0.01f);
    float limit = width*width;
    int i = int(item.x);
    while (i < int(item.y)) {
        float4 a = scene[i], b = scene[i+1];
        if (a.w == 0) {
            float3 delta = point - clamp(point,a.xyz,b.xyz);
            i = dot(delta,delta) > limit ? int(b.w) : i+2;
            continue;
        }
        i += 2;
        float3 edge = b.xyz-a.xyz;
        float3 v = point-a.xyz;
        float3 delta = v-edge*saturate(dot(v,edge)/max(dot(edge,edge),1e-20f));
        float dist = dot(delta,delta);
        if (dist >= limit) continue;
        float weight = 1.0-smoothstep(0.0f,width,sqrt(dist));
        masks = max(masks,float2(a.w,-a.w)*weight);
    }
    masks = pow(saturate(masks*intensity),float2(max(contrast,0.01f)));
    return float3(0.5+0.5*(masks.x-masks.y),masks);
}

static float geometryAO(device const float4 *scene,float3 point,float3 n,float strength,float contrast) {
    int views = int(scene[0].z), size = int(scene[0].w);
    if (views == 0) return 1;
    n /= max(length(n),1e-12f);
    float total = 0, blocked = 0;
    int base = int(scene[0].y);
    for (int i=0; i<views; ++i) {
        int k = base+i*(4+size*size/4);
        float3 d = scene[k+3].xyz;
        float weight = dot(n,d);
        if (weight <= 0) continue;
        total += weight;
        float4 info = scene[k];
        float3 local = point-info.xyz;
        float2 q = float2(dot(local,scene[k+1].xyz),dot(local,scene[k+2].xyz))/info.w + 0.5*float(size);
        if (any(q < 0.0) || any(q >= float(size))) continue;
        int index = int(q.y)*size+int(q.x);
        float z = scene[k+4+index/4][index%4];
        // A slope-aware offset rejects self-shadow on grazing planes.
        float bias = info.w*(0.6f+0.75f/max(weight,0.08f));
        if (z > dot(local,d)+bias) blocked += weight;
    }
    float visibility = 1.0-saturate(strength*blocked/max(total,1e-6f));
    return pow(visibility,max(contrast,0.01f));
}
