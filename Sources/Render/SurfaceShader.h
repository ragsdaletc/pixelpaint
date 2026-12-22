#include "../Nodes/SurfaceMath.h"
#include "../Nodes/GeometryFields.h"
#include "../Nodes/SurfaceGradient.h"

// Read exactly the same texel as the UV evaluator. Explicit texture slots
// avoid non-uniform sampler indexing on simulator and older Metal devices.
static float4 surfaceTexel(texture2d<float> image,float2 uv) {
    uint2 size = uint2(image.get_width(),image.get_height());
    return image.read(min(uint2(saturate(uv)*float2(size)),size-1));
}

static float4 surfaceRead(array<texture2d<float>,16> images,int slot,float2 uv) {
    switch (slot) {
        case 0: return surfaceTexel(images[0],uv);
        case 1: return surfaceTexel(images[1],uv);
        case 2: return surfaceTexel(images[2],uv);
        case 3: return surfaceTexel(images[3],uv);
        case 4: return surfaceTexel(images[4],uv);
        case 5: return surfaceTexel(images[5],uv);
        case 6: return surfaceTexel(images[6],uv);
        case 7: return surfaceTexel(images[7],uv);
        case 8: return surfaceTexel(images[8],uv);
        case 9: return surfaceTexel(images[9],uv);
        case 10: return surfaceTexel(images[10],uv);
        case 11: return surfaceTexel(images[11],uv);
        case 12: return surfaceTexel(images[12],uv);
        case 13: return surfaceTexel(images[13],uv);
        case 14: return surfaceTexel(images[14],uv);
        case 15: return surfaceTexel(images[15],uv);
        default: return float4(0);
    }
}

// Op indices follow SurfaceProgram.Op. All operands refer to earlier registers.
// UV inputs remain nearest-sampled textures, even inside a live surface branch.
static float4 evalSurface(MeshOut in, constant float4 *frame, device const float4 *code,
                          array<texture2d<float>,16> images, device const float4 *scene, thread float4 *channels) {
    float4 reg[64];
    reg[0] = 0;
    for (int i=0; i<int(frame[0].x); ++i) {
        device const float4 *p = code + i*8;
        float3 cfg = p[0].yzw;
        int op = int(p[0].x), x = int(cfg.x), y = int(cfg.y), sub = int(p[2].x);
        int4 args = int4(p[1]);
        float4 a = reg[args.x], b = reg[args.y], c = reg[args.z], d = reg[args.w];
        float4 v = p[3];
        float f = v.x, g = p[4].x, h = p[5].x, j = p[6].x;
        switch (op) {
            case 0: break;
            case 1: v = surfaceRead(images,x,in.uv); break;
            case 2: {
                float4 pos = float4(in.worldPos,1);
                v = float4(saturate(float3(dot(pos,frame[1]),dot(pos,frame[2]),dot(pos,frame[3]))),0);
                break;
            }
            case 3: {
                float3 n = float3(dot(in.normal,frame[4].xyz),dot(in.normal,frame[5].xyz),dot(in.normal,frame[6].xyz));
                v = float4(n/max(length(n),1e-12f),0);
                break;
            }
            case 4: v = convertSocket(a,x,y); break;
            case 5: v = surfaceValue(a[sub]); break;
            case 6: v = float4(a.x,b.x,c.x,d.x); break;
            case 7: v = surfaceValue(mathOp(x,a.x,b.x,c.x)); break;
            case 8: {
                float4 r = surfaceVector(x,a.xyz,b.xyz,c.x);
                v = sub == 0 ? float4(r.xyz,0) : surfaceValue(r.w);
                break;
            }
            case 9: v = mix(a,b,x == 0 ? c.x : saturate(c.x)); break;
            case 10: v = surfaceBlend(y,a,b,f*c.x); break;
            case 11: v = surfaceValue(h+(j-h)*(abs(g-f)<1e-8f ? 0.0f : (a.x-f)/(g-f))); break;
            case 12: v = surfaceValue(min(max(a.x,f),g)); break;
            case 13: v = surfaceValue(surfaceGradient(a.xyz,x,y,int(cfg.z),f,p[4].xy)); break;
            case 14: v = float4(1.0-a.rgb,a.a); break;
            case 15: {
                float3 t = saturate((a.rgb-f)/max(g-f,1e-5f));
                v = float4(j+pow(t,float3(1.0/max(h,0.01f)))*(p[7].x-j),a.a);
                break;
            }
            case 16: {
                v = y ? code[x] : surfaceValue(a.x);
                for (int k=1;k<y;++k) {
                    int z = x+2*k;
                    float lo=code[z-1].x, hi=code[z+1].x;
                    if (a.x <= lo) break;
                    v = mix(code[z-2],code[z],hi-lo > 1e-6f ? saturate((a.x-lo)/(hi-lo)) : 1.0f);
                    if (a.x < hi) break;
                }
                break;
            }
            case 17: {
                b = saturate(b);
                float3 src = (sub & 1) && b.a > 0 ? b.rgb/max(b.a,1e-8f) : b.rgb;
                float k = cfg.y*saturate(c.x);
                float alpha = k*b.a;
                float3 dst = a.rgb/max(a.a,1e-8f);
                float3 blended = blendColor(x,dst,src,cfg.z > 0);
                if (sub & 2) v = float4(mix(a.rgb,(x == 1 ? src : blended)*a.a,alpha),a.a);
                else if (x == 1) v = mix(a,float4(src*b.a,b.a),b.a > 0 ? k : 0.0f);
                else v = float4(alpha*mix(src,blended,a.a)+(1.0-alpha)*a.rgb,alpha+a.a*(1.0-alpha));
                break;
            }
            case 18: channels[x] = a; break;
            case 20: {
                float3 hsv = rgb2hsvB(saturate(a.rgb));
                hsv.x = fract(hsv.x+f);
                hsv.yz = saturate(hsv.yz*float2(g,h));
                v = float4(hsv2rgbB(hsv),a.a);
                break;
            }
            case 21: v = surfaceValue(a.x >= f ? 1.0 : 0.0); break;
            case 22: {
                float m = float(max(x,2)-1);
                v = float4(floor(saturate(a.rgb)*m+0.5)/m,a.a);
                break;
            }
            case 23: {
                float3 fields = geometryBend(scene,int(frame[0].y),in.worldPos,f,g,h);
                v = surfaceValue(fields[sub]);
                break;
            }
            case 24: v = surfaceValue(geometryAO(scene,in.worldPos,in.normal,f,g)); break;
            case 19: {
                if (x == 3) return float4(a.xyz*0.5+0.5,1);
                if (x == 2) return float4(mix(float3(0.2),saturate(a.rgb),saturate(a.a)),1);
                return float4(saturate(a.xyz),1);
            }
        }
        reg[i] = v;
    }
    return float4(0);
}
