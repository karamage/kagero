// Tables computed once on the GPU at start-up.

/// Fits sigmoid polynomial coefficients for a whole column of brightness values.
/// `basis` holds, for each quadrature wavelength, the linear sRGB response of a
/// D65-lit unit reflector and (in w) the normalised wavelength.
kernel void fitSpectra(device packed_float3 *out [[buffer(0)]],
                       constant float4 *basis [[buffer(1)]],
                       constant uint &count [[buffer(2)]],
                       uint3 id [[thread_position_in_grid]]) {
    int l = id.z, start = kSpecRes / 5;
    float x = float(id.x) / float(kSpecRes - 1), y = float(id.y) / float(kSpecRes - 1);
    for (int dir = 1; dir >= -1; dir -= 2) {
        float3 c(0.0f);
        for (int k = dir > 0 ? start : start; k >= 0 && k < kSpecRes; k += dir) {
            float z = max(specScale(k), 1e-5f);
            float3 target;
            target[l] = z; target[(l + 1) % 3] = x * z; target[(l + 2) % 3] = y * z;
            for (int it = 0; it < 24; it++) {
                float3 rgb(0.0f), j0(0.0f), j1(0.0f), j2(0.0f);
                for (uint i = 0; i < count; i++) {
                    float t = basis[i].w, v = (c.x * t + c.y) * t + c.z;
                    float q = 1.0f / sqrt(1.0f + v * v);
                    float s = v > 0.0f ? 0.5f + 0.5f * v * q : 0.5f * q * q / (1.0f - v * q);
                    float3 ds = basis[i].xyz * (0.5f * q * q * q);
                    rgb += basis[i].xyz * s;
                    j0 += ds * (t * t); j1 += ds * t; j2 += ds;
                }
                float3 r = rgb - target;
                if (dot(r, r) < 1e-13f * max(z * z, 1e-4f)) break;
                float det = dot(j0, cross(j1, j2));
                if (abs(det) < 1e-24f) break;
                float3 step = float3(dot(r, cross(j1, j2)), dot(j0, cross(r, j2)), dot(j0, cross(j1, r))) / det;
                float len = length(step), cap = 4.0f + 0.5f * length(c);
                c -= step * (len > cap ? cap / len : 1.0f);
                float m = max(abs(c.x), max(abs(c.y), abs(c.z)));
                if (m > 300.0f) c *= 300.0f / m;
            }
            out[((l * kSpecRes + k) * kSpecRes + int(id.y)) * kSpecRes + int(id.x)] = c;
        }
    }
}

kernel void integrateAlbedo(device packed_float3 *out [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float c = max(float(id.x) / float(kAlbedoRes - 1), 1e-3f), rough = float(id.y) / float(kAlbedoRes - 1);
    float2 a(max(rough * rough, 1e-4f));
    float3 wo(safeSqrt(1.0f - c * c), 0.0f, c), sum(0.0f);
    const uint n = 2048;
    for (uint i = 0; i < n; i++) {
        float2 u((float(i) + 0.5f) / float(n), unitFloat(reverse_bits(i)));
        float3 h = sampleVNDF(wo, a, u), wi = reflect(-wo, h);
        if (wi.z > 0.0f) {
            float w = ggxG2(wo, wi, a) / ggxG1(wo, a), f = pow5(saturate(1.0f - dot(wo, h)));
            sum.x += w * (1.0f - f); sum.y += w * f;
        }
        float3 wd = sampleCosine(u);
        sum.z += sheenLobe(wo, wd, max(rough, 0.05f)) * kPi;
    }
    out[id.y * kAlbedoRes + id.x] = min(sum / float(n), 1.0f);
}

// MARK: Spectral atmosphere (Rayleigh, Mie, ozone; multiple scattering after Hillaire 2020)

struct SkyParams {
    float4 sunDir;              // xyz, turbidity
    float4 ground;              // rgb albedo, irradiance scale
    float4 observer;            // altitude (km), ozone scale, angular radius (rad), _
    float4 toRGB0, toRGB1, toRGB2;
};

constant float kEarth = 6360.0f, kAtmosphere = 6460.0f;
constant int kSkyPacks = 4, kMsRes = 32;

inline float4 skyLambda(int pack) { return 380.0f + 22.5f * (float4(0, 1, 2, 3) + 4.0f * pack + 0.5f); }
inline float4 rayleighBeta(float4 l) { return 13.558e-3f * pow(550.0f / l, 4.08f); }
inline float4 ozoneBeta(float4 l) {
    float4 t = (l - 602.0f) / select(float4(64.0f), float4(75.0f), l < 602.0f);
    return 2.9e-3f * exp(-t * t);
}
inline float4 solarSpectrum(float4 l) {     // 5778 K black body, normalised to unit luminance
    float4 um = l * 1e-3f;
    return 0.00917f * pow(0.56f / um, 5.0f) * (exp(14388.0f / (0.56f * 5778.0f)) - 1.0f) / (exp(14388.0f / (um * 5778.0f)) - 1.0f);
}
inline float3 densities(float h) { return float3(exp(-h / 8.0f), exp(-h / 1.2f), max(0.0f, 1.0f - abs(h - 25.0f) / 15.0f)); }
inline float raySphere(float3 o, float3 d, float r) {   // nearest positive hit or -1
    float b = dot(o, d), c = dot(o, o) - r * r, q = b * b - c;
    if (q < 0.0f) return -1.0f;
    q = sqrt(q);
    return -b - q > 0.0f ? -b - q : (-b + q > 0.0f ? -b + q : -1.0f);
}
/// Optical column (Rayleigh, Mie, ozone) from p to space; huge if the Earth is in the way.
inline float3 columnToSpace(float3 p, float3 d) {
    if (raySphere(p, d, kEarth) > 0.0f && dot(p, d) < 0.0f) return float3(1e6f);
    float t = raySphere(p, d, kAtmosphere);
    float3 sum(0.0f); float prev = 0.0f;
    for (int i = 0; i < 24; i++) {
        float x = float(i + 1) / 24.0f, next = t * x * x;
        sum += densities(max(length(p + d * (0.5f * (prev + next))) - kEarth, 0.0f)) * (next - prev);
        prev = next;
    }
    return sum;
}
struct Coefficients { float4 rayleigh, mieS, mieT, ozone; };
inline Coefficients skyCoefficients(int pack, constant SkyParams &sp) {
    float4 l = skyLambda(pack), mie = sp.sunDir.w * pow(550.0f / l, 0.8f);
    return Coefficients{rayleighBeta(l), 3.996e-3f * mie, 4.44e-3f * mie, ozoneBeta(l) * sp.observer.y};
}
inline float4 columnTransmittance(thread const Coefficients &c, float3 col) { return exp(-(c.rayleigh * col.x + c.mieT * col.y + c.ozone * col.z)); }

kernel void skyMultiScatter(constant SkyParams &sp [[buffer(0)]], device float4 *out [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    float cs = float(id.x) / float(kMsRes - 1) * 2.0f - 1.0f, h = 0.01f + sqr(float(id.y) / float(kMsRes - 1)) * 99.0f;
    float3 sun(safeSqrt(1.0f - cs * cs), cs, 0.0f), o(0.0f, kEarth + h, 0.0f);
    float4 l2[4] = {float4(0), float4(0), float4(0), float4(0)}, fms[4] = {float4(0), float4(0), float4(0), float4(0)};
    Coefficients co[4];
    for (int p = 0; p < kSkyPacks; p++) co[p] = skyCoefficients(p, sp);
    float ground = luminance(sp.ground.xyz);
    for (int k = 0; k < 64; k++) {
        float3 d = sampleSphere(float2((float(k) + 0.5f) / 64.0f, unitFloat(reverse_bits(uint(k)))));
        float tg = raySphere(o, d, kEarth);
        float t = tg > 0.0f ? tg : raySphere(o, d, kAtmosphere);
        float3 col(0.0f); float dt = t / 20.0f;
        for (int i = 0; i < 20; i++) {
            float3 p = o + d * (dt * (float(i) + 0.5f));
            float3 den = densities(max(length(p) - kEarth, 0.0f)), cs2 = columnToSpace(p, sun);
            for (int q = 0; q < kSkyPacks; q++) {
                float4 s = co[q].rayleigh * den.x + co[q].mieS * den.y;
                float4 tr = columnTransmittance(co[q], col + den * dt * 0.5f) * dt;
                l2[q] += tr * s * columnTransmittance(co[q], cs2) / (4.0f * kPi);
                fms[q] += tr * s;
            }
            col += den * dt;
        }
        if (tg > 0.0f) {
            float3 p = o + d * tg, n = normalize(p);
            float3 cs2 = columnToSpace(p + n * 0.01f, sun);
            for (int q = 0; q < kSkyPacks; q++)
                l2[q] += columnTransmittance(co[q], col) * columnTransmittance(co[q], cs2) * saturate(dot(n, sun)) * ground * kInvPi;
        }
    }
    for (int q = 0; q < kSkyPacks; q++) out[(id.y * kMsRes + id.x) * kSkyPacks + q] = l2[q] / 64.0f / (1.0f - min(fms[q] / 64.0f, 0.95f));
}

inline float3 skyToRGB(constant SkyParams &sp, thread const float4 *radiance) {
    float3 xyz(0.0f);
    for (int q = 0; q < kSkyPacks; q++) {
        float4 l = skyLambda(q);
        for (int i = 0; i < 4; i++) xyz += cieXYZ(l[i]) * radiance[q][i] * 22.5f;
    }
    return max(float3(dot(sp.toRGB0.xyz, xyz), dot(sp.toRGB1.xyz, xyz), dot(sp.toRGB2.xyz, xyz)), 0.0f);
}

kernel void skyRender(constant SkyParams &sp [[buffer(0)]], const device float4 *ms [[buffer(1)]],
                      texture2d<float, access::write> out [[texture(0)]], uint2 id [[thread_position_in_grid]]) {
    float3 d = envDirection((float2(id) + 0.5f) / float2(out.get_width(), out.get_height()), 0.0f);
    float3 o(0.0f, kEarth + sp.observer.x, 0.0f), sun = sp.sunDir.xyz;
    float tg = raySphere(o, d, kEarth);
    float t = tg > 0.0f ? tg : raySphere(o, d, kAtmosphere);
    float mu = dot(d, sun), phR = 3.0f / (16.0f * kPi) * (1.0f + mu * mu);
    float phM = 0.92f * phaseHG(mu, 0.80f) + 0.08f * phaseHG(mu, 0.98f);
    float4 L[4] = {float4(0), float4(0), float4(0), float4(0)};
    Coefficients co[4];
    for (int p = 0; p < kSkyPacks; p++) co[p] = skyCoefficients(p, sp);
    float3 col(0.0f); float prev = 0.0f;
    const int steps = 48;
    for (int i = 0; i < steps; i++) {
        float x = float(i + 1) / float(steps), next = t * x * x, dt = next - prev;
        float3 p = o + d * (0.5f * (prev + next));
        float r = length(p), h = max(r - kEarth, 0.0f);
        float3 den = densities(h), cs = columnToSpace(p, sun);
        float2 g = float2(dot(p / r, sun) * 0.5f + 0.5f, sqrt(saturate(h / 99.0f))) * (kMsRes - 1);
        int2 gi = clamp(int2(g), 0, kMsRes - 2);
        float2 gf = saturate(g - float2(gi));
        for (int q = 0; q < kSkyPacks; q++) {
            int b = (gi.y * kMsRes + gi.x) * kSkyPacks + q;
            float4 psi = mix(mix(ms[b], ms[b + kSkyPacks], gf.x), mix(ms[b + kMsRes * kSkyPacks], ms[b + (kMsRes + 1) * kSkyPacks], gf.x), gf.y);
            float4 sr = co[q].rayleigh * den.x, sm = co[q].mieS * den.y;
            float4 src = (sr * phR + sm * phM) * columnTransmittance(co[q], cs) + (sr + sm) * psi;
            float4 ext = co[q].rayleigh * den.x + co[q].mieT * den.y + co[q].ozone * den.z;
            L[q] += columnTransmittance(co[q], col) * src * (1.0f - exp(-ext * dt)) / max(ext, 1e-9f);
        }
        col += den * dt; prev = next;
    }
    for (int q = 0; q < kSkyPacks; q++) L[q] *= solarSpectrum(skyLambda(q)) * sp.ground.w;
    float3 rgb = skyToRGB(sp, L);
    if (tg > 0.0f) {
        float3 p = o + d * tg, n = normalize(p), cs = columnToSpace(p + n * 0.01f, sun);
        float4 G[4];
        for (int q = 0; q < kSkyPacks; q++) {
            int b = clamp(int((dot(n, sun) * 0.5f + 0.5f) * (kMsRes - 1)), 0, kMsRes - 1) * kSkyPacks + q;
            float4 e = columnTransmittance(co[q], cs) * saturate(dot(n, sun)) + 2.0f * kPi * ms[b];
            G[q] = columnTransmittance(co[q], col) * e * kInvPi * solarSpectrum(skyLambda(q)) * sp.ground.w;
        }
        rgb += skyToRGB(sp, G) * sp.ground.xyz;
    }
    out.write(float4(rgb, 1.0f), id);
}

kernel void skySun(constant SkyParams &sp [[buffer(0)]], device float4 *out [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    float3 cs = columnToSpace(float3(0.0f, kEarth + sp.observer.x, 0.0f), sp.sunDir.xyz);
    float4 L[4];
    for (int q = 0; q < kSkyPacks; q++) {
        Coefficients c = skyCoefficients(q, sp);
        L[q] = columnTransmittance(c, cs) * solarSpectrum(skyLambda(q)) * sp.ground.w;
    }
    out[id] = float4(skyToRGB(sp, L) / (kPi * sqr(sin(sp.observer.z))), 1.0f);
}
