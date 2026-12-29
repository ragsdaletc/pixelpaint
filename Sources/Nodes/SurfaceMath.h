static inline float4 surfaceValue(float x) { return float4(x,x,x,1); }
static float mathOp(int op, float a, float b, float factor) {
    switch (op) {
        case 0: return a + b;
        case 1: return a - b;
        case 2: return a * b;
        case 3: return b == 0.0 ? 0.0 : a / b;
        case 4: return min(a, b);
        case 5: return max(a, b);
        case 6: return pow(max(a, 0.0), b);
        case 7: return abs(a);
        case 8: return floor(a);
        case 9: return b == 0.0 ? 0.0 : a - b * floor(a / b);    // modulo (result has b's sign)
        case 10: return a >= b ? 1.0 : 0.0;                      // step: 1 where A >= B
        case 11: {                                               // smoothstep: A from 0 to B
            if (b <= 0.0) { return a >= b ? 1.0 : 0.0; }
            float t = clamp(a / b, 0.0, 1.0);
            return t * t * (3.0 - 2.0 * t);
        }
        case 12: return sin(a);                                  // radians
        case 13: return cos(a);                                  // radians
        case 14: return a - floor(a);                            // fraction
        case 15: return mix(a, b, factor);                       // lerp
        case 16: return a > 0.0 ? 1.0 : (a < 0.0 ? -1.0 : 0.0); // sign
        case 17: return -a;                                      // negate
        case 18: return clamp(a, 0.0, 1.0);
        default: return a;
    }
}

static float4 surfaceVector(int op,float3 a,float3 b,float amount) {
    float3 v = a;
    float s = 0.0;
    switch (op) {
        case 0: v = a + b; s = length(v); break;
        case 1: v = a - b; s = length(v); break;
        case 2: v = a * b; s = length(v); break;
        case 3: v = float3(b.x == 0.0 ? 0.0 : a.x / b.x,
                           b.y == 0.0 ? 0.0 : a.y / b.y,
                           b.z == 0.0 ? 0.0 : a.z / b.z);
                s = length(v); break;
        case 4: s = dot(a, b); v = float3(s); break;
        case 5: v = cross(a, b); s = length(v); break;
        case 6: s = length(a); v = float3(s); break;
        case 7: s = distance(a, b); v = float3(s); break;
        case 8: {
            float len = length(a);
            v = len > 1e-8 ? a / len : float3(0.0);
            s = length(v);
            break;
        }
        case 9: v = a * amount; s = length(v); break;
        case 10: {
            float r = amount * (M_PI_F / 180.0);
            float sn = sin(r), cs = cos(r);
            v = float3(cs * a.x - sn * a.y, sn * a.x + cs * a.y, a.z);
            s = length(v);
            break;
        }
        default: break;
    }
    return float4(v,s);
}
static float4 surfaceBlend(int mode,float4 a,float4 b,float f) {
    float k = clamp(f, 0.0, 1.0) * clamp(b.a, 0.0, 1.0);
    float aa = clamp(a.a, 0.0, 1.0);
    float3 blended = blendColor(mode, clamp(a.rgb, 0.0, 1.0), clamp(b.rgb, 0.0, 1.0), true);
    float3 cs = mix(b.rgb, blended, aa);
    float alpha = k + aa * (1.0 - k);
    float3 rgb = alpha > 1e-5 ? (cs * k + a.rgb * aa * (1.0 - k)) / alpha : float3(0.0);
    return float4(rgb,alpha);
}
static float4 convertSocket(float4 v, int from, int to) {
    if (from == to) { return v; }
    if (from == 0) { return float4(v.x, v.x, v.x, 1.0); }               // value -> vector / color
    if (to == 0) {
        if (from == 2) { return surfaceValue(0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z); }
        return surfaceValue((v.x + v.y + v.z) / 3.0);                     // vector -> value
    }
    if (from == 2) { return float4(v.xyz, 0.0); }                         // color -> vector
    return float4(v.xyz, 1.0);                                            // vector -> color
}
