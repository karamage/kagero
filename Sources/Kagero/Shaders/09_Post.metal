// Film development: resolve, joint non-local-means denoising, glare, tone mapping.

struct DenoiseParams { uint2 size; int window, patch; float strength, sigmaNormal, sigmaAlbedo, _pad; };

inline float3 compress(float3 c) { return c / (1.0f + maxOf(c)); }

/// Limits a pixel to the brightest value around it. A real glint shows up in both halves and
/// survives; an isolated outlier exists in only one of them.
inline float3 despeckle(constant DenoiseParams &dp, const device float4 *own, const device float4 *other, int2 p) {
    int w = int(dp.size.x);
    float4 c = own[p.y * w + p.x], o = other[p.y * w + p.x];
    float3 v = max(c.xyz / max(c.w, 1.0f), 0.0f);
    float limit = maxOf(o.xyz) / max(o.w, 1.0f);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 q = p + int2(x, y);
        if ((x == 0 && y == 0) || q.x < 0 || q.y < 0 || q.x >= w || q.y >= int(dp.size.y)) continue;
        float4 n = own[q.y * w + q.x];
        limit = max(limit, maxOf(n.xyz) / max(n.w, 1.0f));
    }
    float m = maxOf(v);
    return m > limit ? v * (limit / m) : v;
}

/// Averages the sample buffers, divides out albedo, and estimates per-pixel variance.
kernel void denoisePrepare(constant DenoiseParams &dp [[buffer(0)]],
                           const device float4 *even [[buffer(1)]], const device float4 *odd [[buffer(2)]],
                           const device float4 *albedo [[buffer(3)]], const device float4 *normal [[buffer(4)]],
                           device float4 *a [[buffer(5)]], device float4 *b [[buffer(6)]],
                           device float4 *guide0 [[buffer(7)]], device float4 *guide1 [[buffer(8)]],
                           uint2 id [[thread_position_in_grid]]) {
    uint i = id.y * dp.size.x + id.x;
    float n = max(albedo[i].w, 1.0f);
    float3 al = albedo[i].xyz / n, demod = max(al, 0.04f);
    float3 ca = despeckle(dp, even, odd, int2(id)) / demod, cb = despeckle(dp, odd, even, int2(id)) / demod;
    float3 dv = compress(ca) - compress(cb);
    a[i] = float4(ca, dot(dv, dv) / 12.0f);
    b[i] = float4(cb, 0.0f);
    guide0[i] = float4(al, normal[i].w / n);
    guide1[i] = float4(normal[i].xyz / n, 0.0f);
}

kernel void denoiseVariance(constant DenoiseParams &dp [[buffer(0)]], const device float4 *a [[buffer(1)]],
                            device float4 *b [[buffer(2)]], uint2 id [[thread_position_in_grid]]) {
    float sum = 0.0f, w = 0.0f;
    for (int y = -3; y <= 3; y++) for (int x = -3; x <= 3; x++) {
        int2 q = clamp(int2(id) + int2(x, y), int2(0), int2(dp.size) - 1);
        float k = exp(-float(x * x + y * y) / 6.0f);
        sum += k * a[q.y * dp.size.x + q.x].w; w += k;
    }
    b[id.y * dp.size.x + id.x].w = sum / w;
}

/// Each half buffer is filtered with weights measured on the other half, so noise in the
/// weights stays uncorrelated with the noise being removed (Rousselle et al. 2012).
kernel void denoiseNLM(constant DenoiseParams &dp [[buffer(0)]],
                       const device float4 *a [[buffer(1)]], const device float4 *b [[buffer(2)]],
                       const device float4 *guide0 [[buffer(3)]], const device float4 *guide1 [[buffer(4)]],
                       device float4 *out [[buffer(5)]], constant uint2 &origin [[buffer(6)]],
                       uint2 tid [[thread_position_in_grid]]) {
    int2 p = int2(tid + origin), size = int2(dp.size);
    if (p.x >= size.x || p.y >= size.y) return;
    int w = size.x, pi = p.y * w + p.x;
    float3 sumA(0.0f), sumB(0.0f); float wA = 0.0f, wB = 0.0f;
    float k2 = sqr(dp.strength);
    float4 g0 = guide0[pi], g1 = guide1[pi];
    for (int dy = -dp.window; dy <= dp.window; dy++) for (int dx = -dp.window; dx <= dp.window; dx++) {
        int2 q = p + int2(dx, dy);
        if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) continue;
        int qi = q.y * w + q.x;
        float3 dn = g1.xyz - guide1[qi].xyz, da = g0.xyz - guide0[qi].xyz;
        float dz = abs(g0.w - guide0[qi].w) / max(max(g0.w, guide0[qi].w), 1e-4f);
        float feature = dot(dn, dn) / dp.sigmaNormal + dot(da, da) / dp.sigmaAlbedo + dz * dz * 100.0f;
        if (feature > 6.0f) continue;
        float distA = 0.0f, distB = 0.0f; int n = 0;
        for (int y = -dp.patch; y <= dp.patch; y++) for (int x = -dp.patch; x <= dp.patch; x++) {
            int2 pp = clamp(p + int2(x, y), int2(0), size - 1), qq = clamp(q + int2(x, y), int2(0), size - 1);
            int i0 = pp.y * w + pp.x, i1 = qq.y * w + qq.x;
            float v0 = 2.0f * b[i0].w, v1 = 2.0f * b[i1].w;
            float norm = 1.0f / (1e-7f + k2 * (v0 + v1)), bias = v0 + min(v0, v1);
            float3 eA = compress(a[i0].xyz) - compress(a[i1].xyz), eB = compress(b[i0].xyz) - compress(b[i1].xyz);
            distA += (dot(eA, eA) / 3.0f - bias) * norm;
            distB += (dot(eB, eB) / 3.0f - bias) * norm;
            n++;
        }
        float fw = exp(-feature);
        float ka = fw * exp(-max(distB / n, 0.0f)), kb = fw * exp(-max(distA / n, 0.0f));
        sumA += ka * a[qi].xyz; wA += ka;
        sumB += kb * b[qi].xyz; wB += kb;
    }
    float3 c = 0.5f * (sumA / max(wA, 1e-6f) + sumB / max(wB, 1e-6f));
    out[pi] = float4(c * max(g0.xyz, 0.04f), 1.0f);
}

kernel void resolveSamples(constant uint2 &size [[buffer(0)]], const device float4 *even [[buffer(1)]],
                           const device float4 *odd [[buffer(2)]], device float4 *out [[buffer(3)]],
                           uint2 id [[thread_position_in_grid]]) {
    uint i = id.y * size.x + id.x;
    float4 s = even[i] + odd[i];
    out[i] = float4(s.xyz / max(s.w, 1.0f), 1.0f);
}

kernel void resolveFeature(constant uint2 &size [[buffer(0)]], const device float4 *in [[buffer(1)]],
                           const device float4 *albedo [[buffer(2)]], constant uint &mode [[buffer(3)]],
                           device float4 *out [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {
    uint i = id.y * size.x + id.x;
    float4 v = in[i] / max(albedo[i].w, 1.0f);
    out[i] = float4(mode == 0 ? v.xyz : (mode == 1 ? v.xyz * 0.5f + 0.5f : float3(v.w)), 1.0f);
}

// MARK: Glare — an energy-conserving pyramid blur approximating scatter inside a lens.

constexpr sampler kLinear(filter::linear, address::clamp_to_edge);

kernel void bloomExtract(constant uint2 &size [[buffer(0)]], const device float4 *in [[buffer(1)]],
                         texture2d<float, access::write> out [[texture(0)]], uint2 id [[thread_position_in_grid]]) {
    float3 s(0.0f); float w = 0.0f;
    for (uint y = 0; y < 2; y++) for (uint x = 0; x < 2; x++) {
        uint2 q = min(id * 2 + uint2(x, y), size - 1);
        s += min(in[q.y * size.x + q.x].xyz, 5e3f); w += 1.0f;
    }
    out.write(float4(s / w, 1.0f), id);
}
kernel void bloomDown(texture2d<float> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
    float2 px = 1.0f / float2(in.get_width(), in.get_height()), uv = (float2(id) + 0.5f) / float2(out.get_width(), out.get_height());
    float3 c = in.sample(kLinear, uv).xyz * 0.125f;
#define T(x, y) in.sample(kLinear, uv + px * float2(x, y)).xyz
    c += (T(-1, -1) + T(1, -1) + T(-1, 1) + T(1, 1)) * 0.125f;
    c += (T(-2, 0) + T(2, 0) + T(0, -2) + T(0, 2)) * 0.0625f;
    c += (T(-2, -2) + T(2, -2) + T(-2, 2) + T(2, 2)) * 0.03125f;
#undef T
    out.write(float4(c, 1.0f), id);
}
kernel void bloomUp(texture2d<float> coarse [[texture(0)]], texture2d<float> fine [[texture(1)]],
                    texture2d<float, access::write> out [[texture(2)]], constant float &spread [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 px = 1.0f / float2(coarse.get_width(), coarse.get_height()), uv = (float2(id) + 0.5f) / float2(out.get_width(), out.get_height());
    float3 c(0.0f);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++)
        c += coarse.sample(kLinear, uv + px * float2(x, y)).xyz * float((2 - abs(x)) * (2 - abs(y))) / 16.0f;
    out.write(float4(mix(fine.read(id).xyz, c, spread), 1.0f), id);
}

// MARK: Tone mapping

inline float3 agx(float3 c, bool punchy) {
    // AgX by Troy Sobotka; polynomial form by Benjamin Wrensch.
    const float3x3 inset(float3(0.842479062253094f, 0.0423282422610123f, 0.0423756549057051f),
                         float3(0.0784335999999992f, 0.878468636469772f, 0.0784336f),
                         float3(0.0792237451477643f, 0.0791661274605434f, 0.879142973793104f));
    const float3x3 outset(float3(1.19687900512017f, -0.0528968517574562f, -0.0529716355144438f),
                          float3(-0.0980208811401368f, 1.15190312990417f, -0.0980434501171241f),
                          float3(-0.0990297440797205f, -0.0989611768448433f, 1.15107367264116f));
    float3 x = saturate((log2(max(inset * c, 1e-10f)) + 12.47393f) / (4.026069f + 12.47393f));
    float3 x2 = x * x, x4 = x2 * x2;
    x = 15.5f * x4 * x2 - 40.14f * x4 * x + 31.96f * x4 - 6.868f * x2 * x + 0.4298f * x2 + 0.1191f * x - 0.00232f;
    if (punchy) { x = pow(max(x, 0.0f), 1.18f); x = mix(float3(luminance(x)), x, 1.22f); }
    return pow(max(outset * x, 0.0f), 2.2f);
}
inline float3 acesFitted(float3 c) {        // Stephen Hill's fit of the ACES RRT + ODT
    const float3x3 a(float3(0.59719f, 0.07600f, 0.02840f), float3(0.35458f, 0.90834f, 0.13383f), float3(0.04823f, 0.01566f, 0.83777f));
    const float3x3 b(float3(1.60475f, -0.10208f, -0.00327f), float3(-0.53108f, 1.10813f, -0.07276f), float3(-0.07367f, -0.00605f, 1.07602f));
    c = a * (c * 1.6f);
    c = (c * (c + 0.0245786f) - 0.000090537f) / (c * (0.983729f * c + 0.4329510f) + 0.238081f);
    return b * c;
}
inline float3 neutral(float3 c) {           // Khronos PBR Neutral
    const float start = 0.8f - 0.04f, desat = 0.15f;
    float x = min(c.x, min(c.y, c.z)), offset = x < 0.08f ? x - 6.25f * x * x : 0.04f;
    c -= offset;
    float peak = maxOf(c);
    if (peak < start) return c;
    float d = 1.0f - start, np = 1.0f - d * d / (peak + d - start);
    c *= np / peak;
    return mix(c, float3(np), 1.0f - 1.0f / (desat * (peak - np) + 1.0f));
}
inline float3 encodeSRGB(float3 c) {
    c = saturate(c);
    return select(1.055f * pow(c, 1.0f / 2.4f) - 0.055f, 12.92f * c, c <= 0.0031308f);
}

kernel void develop(constant PostParams &pp [[buffer(0)]], const device float4 *in [[buffer(1)]],
                    texture2d<float> bloom [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                    uint2 id [[thread_position_in_grid]]) {
    if (id.x >= out.get_width() || id.y >= out.get_height()) return;
    // Nearest fetch when the output size differs (interactive preview at reduced resolution).
    uint2 q = min(uint2((float2(id) + 0.5f) * float2(pp.size.xy) / float2(out.get_width(), out.get_height())), pp.size.xy - 1);
    float2 uv = (float2(id) + 0.5f) / float2(out.get_width(), out.get_height());
    float3 c = in[q.y * pp.size.x + q.x].xyz;
    if (pp.lens.z > 0.0f) {
        float3 blur(0.0f);
        for (int k = 0; k < 4; k++) {
            int2 o = k == 0 ? int2(1, 0) : (k == 1 ? int2(-1, 0) : (k == 2 ? int2(0, 1) : int2(0, -1)));
            int2 r = clamp(int2(q) + o, int2(0), int2(pp.size.xy) - 1);
            blur += in[r.y * pp.size.x + r.x].xyz;
        }
        // Sharpen in a compressed domain so highlights do not ring.
        float3 cc = compress(c), bc = compress(blur * 0.25f);
        float3 s = clamp(cc + (cc - bc) * pp.lens.z, 0.0f, 0.9995f);
        c = s / (1.0f - min(maxOf(s), 0.9995f));
    }
    c = mix(c, bloom.sample(kLinear, uv).xyz, pp.grade.w);
    c = float3(dot(pp.whiteBalance0.xyz, c), dot(pp.whiteBalance1.xyz, c), dot(pp.whiteBalance2.xyz, c));
    c = max(c, 0.0f) * pp.grade.x;

    float2 v = (uv - 0.5f) * float2(1.0f, float(pp.size.y) / float(pp.size.x));
    float falloff = 1.0f + dot(v, v) * 1.6f * pp.lens.x;      // cos^4-style natural vignetting
    c /= falloff * falloff;

    switch (pp.size.z) {
    case 0: c = agx(c, false); break;
    case 1: c = agx(c, true); break;
    case 2: c = acesFitted(c); break;
    case 3: c = neutral(c); break;
    default: break;
    }
    c = max(c, 0.0f);
    c = pow(c / 0.18f, pp.grade.y) * 0.18f;
    c = max(mix(float3(luminance(c)), c, pp.grade.z), 0.0f);
    float3 e = encodeSRGB(c);

    uint seed = hashCombine(hashCombine(id.x, id.y), pp.size.w);
    if (pp.lens.y > 0.0f) {
        float g = unitFloat(hash32(seed)) + unitFloat(hash32(seed + 1u)) + unitFloat(hash32(seed + 2u)) - 1.5f;
        float l = luminance(e);
        e += g * pp.lens.y * 0.06f * (0.25f + 2.0f * l * (1.0f - l));
    }
    if (pp.lens.w > 0.0f) {                                    // triangular dither before quantisation
        float3 t = float3(unitFloat(hash32(seed + 3u)), unitFloat(hash32(seed + 4u)), unitFloat(hash32(seed + 5u)))
                 - float3(unitFloat(hash32(seed + 6u)), unitFloat(hash32(seed + 7u)), unitFloat(hash32(seed + 8u)));
        e += t / pp.lens.w;
    }
    out.write(float4(saturate(e), 1.0f), id);
}
