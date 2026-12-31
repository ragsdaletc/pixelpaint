static float surfaceGradient(float3 c,int type,int repeatCount,int mirror,float angle,float2 center) {
    float2 d = c.xy - center;
    float t;
    if (type == 1) {
        t = 2.0 * length(d);
    } else if (type == 2) {
        t = atan2(d.y, d.x) / (2.0 * M_PI_F) + 0.5;
    } else if (type == 3) {
        t = 2.0 * (fabs(d.x) + fabs(d.y));
    } else if (type == 4) {
        t = 2.0 * max(fabs(d.x), fabs(d.y));
    } else {
        float a = angle * (M_PI_F / 180.0);
        t = dot(c.xy - 0.5, float2(cos(a), sin(a))) + 0.5;
    }
    int count = clamp(repeatCount, 1, 4096);
    float g = clamp(t, 0.0, 1.0) * float(count);
    float r;
    if (mirror != 0) {
        r = 1.0 - fabs(fmod(g, 2.0) - 1.0);
    } else {
        r = g >= float(count) ? 1.0 : fract(g);
    }
    return r;
}
