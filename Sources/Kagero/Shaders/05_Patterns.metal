// Procedural patterns evaluated in object space: useful for asset-free scenes and for the
// small imperfections (smudges, dust, unevenness) that keep surfaces from looking synthetic.

inline float3 gradientHash(int3 p) {
    uint h = hash32(uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ uint(p.z) * 83492791u);
    uint3 q = uint3(h, hash32(h + 1u), hash32(h + 2u));
    return float3(q) * (2.0f / 4294967295.0f) - 1.0f;
}
inline float gradientNoise(float3 p) {
    int3 i = int3(floor(p));
    float3 f = p - float3(i);
    float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
#define G(x, y, z) dot(gradientHash(i + int3(x, y, z)), f - float3(x, y, z))
    float r = mix(mix(mix(G(0,0,0), G(1,0,0), u.x), mix(G(0,1,0), G(1,1,0), u.x), u.y),
                  mix(mix(G(0,0,1), G(1,0,1), u.x), mix(G(0,1,1), G(1,1,1), u.x), u.y), u.z);
#undef G
    return r;
}
inline float fbm(float3 p, int octaves) {
    float a = 0.5f, s = 0.0f;
    for (int i = 0; i < octaves; i++) {
        s += a * gradientNoise(p);
        p = float3(0.80f * p.x + 0.60f * p.z, p.y, -0.60f * p.x + 0.80f * p.z) * 2.03f + 17.3f;
        a *= 0.5f;
    }
    return s;
}

enum PatternKind { patternNone = 0, patternChecker, patternMarble, patternWood, patternConcrete, patternRipples, patternTiles, patternWater };

struct PatternResult { float3 color; float roughness; float height; };

inline PatternResult evalPattern(int kind, float3 p, float3 n, float3 a, float3 b, float roughness, float param) {
    PatternResult r{a, roughness, 0.0f};
    switch (kind) {
    case patternChecker: {
        float3 q = floor(p + 1e-3f);
        float m = abs(n.y) > 0.5f ? q.x + q.z : (abs(n.x) > 0.5f ? q.y + q.z : q.x + q.y);
        r.color = fmod(abs(m), 2.0f) < 0.5f ? a : b;
        break;
    }
    case patternMarble: {
        float3 w = p + 1.4f * float3(fbm(p * 0.7f, 5), fbm(p * 0.7f + 5.2f, 5), fbm(p * 0.7f + 9.7f, 5));
        float v1 = 1.0f - abs(fbm(w * 0.9f, 6)) * 5.5f, v2 = 1.0f - abs(fbm(w * 2.6f + 3.0f, 5)) * 9.0f;
        float vein = saturate(pow(saturate(v1), 5.0f) + 0.35f * pow(saturate(v2), 6.0f));
        float cloud = 0.5f + fbm(p * 1.3f + 31.0f, 4);
        r.color = mix(a * (0.9f + 0.14f * cloud), b, vein * saturate(0.35f + cloud * param));
        break;
    }
    case patternWood: {
        float3 q = float3(p.x * 0.18f, p.y, p.z) * 1.6f;
        float warp = fbm(q * float3(0.7f, 1.0f, 1.0f), 4) * 2.2f;
        float ring = length(q.yz + float2(3.1f, 0.4f)) * 4.0f + warp;
        float g = fract(ring);
        float late = smoothstep(0.25f, 0.95f, g) * (1.0f - smoothstep(0.95f, 1.0f, g));
        float fibre = fbm(float3(p.x * 2.0f, p.y * 60.0f, p.z * 60.0f), 3);
        float t = saturate(0.75f * late + 0.7f * fibre + 0.12f);
        r.color = mix(a, b, t) * (0.92f + 0.35f * fbm(p * 0.6f + 11.0f, 3));
        r.roughness = saturate(roughness * (1.0f + 0.25f * t));
        r.height = -0.35f * t - 0.25f * fibre;
        break;
    }
    case patternConcrete: {
        float big = fbm(p * 0.8f, 6), fine = fbm(p * 11.0f, 5);
        float pits = smoothstep(0.24f, 0.36f, fbm(p * 7.0f + 4.0f, 3));
        r.color = mix(a, b, saturate(0.5f + 1.3f * big + 0.35f * fine)) * (1.0f - 0.45f * pits);
        r.roughness = saturate(roughness * (0.9f + 0.5f * fine) - 0.25f * saturate(big * 2.0f) * param);
        r.height = 0.3f * fine + 0.35f * big - 0.9f * pits;
        break;
    }
    case patternRipples:
        r.height = fbm(p, 5) + 0.4f * fbm(p * float3(2.7f, 1.0f, 3.1f) + 4.0f, 4);
        break;
    case patternWater: {       // small waves drifting along x, sharper crests than plain noise
        float2 q = p.xz + 0.55f * float2(fbm(float3(p.xz * 0.35f, 1.7f), 3), fbm(float3(p.xz * 0.35f, 9.2f), 3));
        float a = fbm(float3(q.x * 0.55f, param, q.y), 4), c = fbm(float3(q.x * 1.9f, param + 3.0f, q.y * 2.6f), 3);
        r.height = 0.75f * a + 0.22f * c - 0.25f * abs(a);
        break;
    }
    case patternTiles: {
        float3 c = floor(p), f = abs(fract(p) - 0.5f);
        float2 e = abs(n.y) > 0.5f ? f.xz : (abs(n.x) > 0.5f ? f.yz : f.xy);
        float edge = max(e.x, e.y), grout = smoothstep(0.5f - param, 0.5f - param * 0.6f, edge);
        float id = float(hash32(uint(int(c.x) * 7919 + int(c.y) * 104729 + int(c.z) * 1299709))) / 4294967295.0f;
        r.color = mix(a * (0.86f + 0.24f * id), b, grout);
        r.roughness = mix(roughness, 0.85f, grout);
        r.height = -grout + 0.1f * fbm(p * 0.9f + id * 40.0f, 2);
        break;
    }
    default: break;
    }
    return r;
}
