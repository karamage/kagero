// Fresnel equations, thin-film interference and the anisotropic GGX microfacet model.

inline float fresnelDielectric(float cosI, float eta) {      // eta = transmitted / incident
    float sin2T = (1.0f - cosI * cosI) / (eta * eta);
    if (sin2T >= 1.0f) return 1.0f;
    float cosT = sqrt(1.0f - sin2T);
    float rp = (eta * cosI - cosT) / (eta * cosI + cosT);
    float rs = (cosI - eta * cosT) / (cosI + eta * cosT);
    return 0.5f * (rp * rp + rs * rs);
}
inline float4 fresnelConductor(float cosI, float4 n, float4 k) {
    float c2 = cosI * cosI, s2 = 1.0f - c2;
    float4 n2 = n * n, k2 = k * k;
    float4 t0 = n2 - k2 - s2;
    float4 a2b2 = sqrt(max(t0 * t0 + 4.0f * n2 * k2, 0.0f));
    float4 t1 = a2b2 + c2;
    float4 a = sqrt(max(0.5f * (a2b2 + t0), 0.0f));
    float4 t2 = 2.0f * cosI * a;
    float4 rs = (t1 - t2) / (t1 + t2);
    float4 t3 = c2 * a2b2 + s2 * s2, t4 = t2 * s2;
    return 0.5f * rs * (1.0f + (t3 - t4) / (t3 + t4));
}
inline float4 fresnelSchlick(float cosI, float4 f0) { return f0 + (1.0f - f0) * pow5(saturate(1.0f - cosI)); }

/// Airy reflectance of a dielectric film (index n1, thickness d nm) between air and a base of index n2.
inline float4 fresnelThinFilm(float cosI, float n1, float n2, float d, float4 lambda) {
    float s0 = 1.0f - cosI * cosI;
    float c1 = sqrt(max(1.0f - s0 / (n1 * n1), 0.0f));
    float c2 = safeSqrt(1.0f - s0 / (n2 * n2));
    float4 cosPhase = cos(4.0f * kPi * n1 * d * c1 / lambda);
    float rs01 = (cosI - n1 * c1) / (cosI + n1 * c1), rs12 = (n1 * c1 - n2 * c2) / (n1 * c1 + n2 * c2);
    float rp01 = (n1 * cosI - c1) / (n1 * cosI + c1), rp12 = (n2 * c1 - n1 * c2) / (n2 * c1 + n1 * c2);
    float4 xs = 2.0f * rs01 * rs12 * cosPhase, xp = 2.0f * rp01 * rp12 * cosPhase;
    float4 s = (rs01 * rs01 + rs12 * rs12 + xs) / (1.0f + sqr(rs01 * rs12) + xs);
    float4 p = (rp01 * rp01 + rp12 * rp12 + xp) / (1.0f + sqr(rp01 * rp12) + xp);
    return saturate(0.5f * (s + p));
}

inline float ggxD(float3 h, float2 a) {
    float x = h.x / a.x, y = h.y / a.y;
    float d = x * x + y * y + h.z * h.z;
    return 1.0f / (kPi * a.x * a.y * d * d);
}
inline float ggxLambda(float3 v, float2 a) {
    float z2 = v.z * v.z;
    return z2 > 0.0f ? 0.5f * (sqrt(1.0f + (sqr(a.x * v.x) + sqr(a.y * v.y)) / z2) - 1.0f) : kInf;
}
inline float ggxG1(float3 v, float2 a) { return 1.0f / (1.0f + ggxLambda(v, a)); }
inline float ggxG2(float3 o, float3 i, float2 a) { return 1.0f / (1.0f + ggxLambda(o, a) + ggxLambda(i, a)); }

/// Visible normal sampling with spherical caps (Dupuy & Benyoub 2023).
inline float3 sampleVNDF(float3 wo, float2 a, float2 u) {
    float3 w = normalize(float3(a * wo.xy, wo.z));
    float phi = 2.0f * kPi * u.x;
    float z = (1.0f - u.y) * (1.0f + w.z) - w.z;
    float s = safeSqrt(1.0f - z * z);
    float3 h = float3(s * cos(phi), s * sin(phi), z) + w;
    return normalize(float3(a * h.xy, max(h.z, 1e-7f)));
}
inline float pdfVNDF(float3 wo, float3 h, float2 a) {
    return ggxG1(wo, a) * max(dot(wo, h), 0.0f) * ggxD(h, a) / max(abs(wo.z), 1e-6f);
}

/// Charlie sheen (Estevez & Kulla 2017) with the Neubelt visibility term.
inline float sheenLobe(float3 wo, float3 wi, float roughness) {
    float3 h = normalize(wo + wi);
    float inv = 1.0f / max(roughness * roughness, 0.005f);
    float s = safeSqrt(1.0f - h.z * h.z);
    float D = (2.0f + inv) * pow(s, inv) * 0.5f * kInvPi;
    return D / (4.0f * (wo.z + wi.z - wo.z * wi.z) + 1e-5f);
}

// MARK: Directional albedo table

constant int kAlbedoRes = 32;

/// x: GGX scale of F0, y: GGX bias (split sum), z: sheen albedo.
inline float3 albedoTable(const device packed_float3 *t, float cosO, float roughness) {
    float x = saturate(cosO) * (kAlbedoRes - 1), y = saturate(roughness) * (kAlbedoRes - 1);
    int xi = min(int(x), kAlbedoRes - 2), yi = min(int(y), kAlbedoRes - 2);
    float fx = x - xi, fy = y - yi;
    const device packed_float3 *p = t + yi * kAlbedoRes + xi;
    return mix(mix(float3(p[0]), float3(p[1]), fx), mix(float3(p[kAlbedoRes]), float3(p[kAlbedoRes + 1]), fx), fy);
}
