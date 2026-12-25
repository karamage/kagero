// Clouds and aerial perspective.
//
// Clouds are a density field: a tiling weather map says where they grow, a height profile gives
// them flat bases and billowing tops, and Worley noise carves the edges. Camera rays walk through
// the field and stop at a random depth, so each sample shades one point and the average converges.
// Light inside a cloud scatters hundreds of times; Wrenninge's octaves ("Oz: The Great and
// Volumetric", 2013) stand in for the higher orders. Every other ray sees the clouds baked into
// the environment map, which keeps light sampling cheap and free of noise.

struct Weather {
    texture2d<float> clearSky;      // the environment without clouds
    texture2d<float> map;           // coverage, height
    texture3d<float> noise;         // Perlin-Worley, then Worley at three scales
    texture3d<float> light;         // optical depth towards the sun and towards the zenith
};

constexpr sampler kTiling(filter::linear, address::repeat);
constexpr sampler kLightVolume(filter::linear, s_address::repeat, t_address::clamp_to_edge, r_address::repeat);
constant float kEarthMeters = 6.36e6f;

inline float remap(float v, float a, float b) { return saturate((v - a) / max(b - a, 1e-5f)); }

// MARK: Air

/// Metres of sea-level air (molecules, aerosol) along a segment.
inline float2 airColumn(constant RenderParams &rp, float y, float dy, float t) {
    float2 height = float2(8000.0f, max(rp.haze.z, 1.0f)), y0 = float2(max(y - rp.haze.w, 0.0f)) / height;
    float2 k = dy * t / height;
    float2 mean = select((1.0f - exp(-k)) / k, float2(1.0f), abs(k) < 1e-3f);
    return exp(-y0) * min(mean, 50.0f) * t;
}
inline float4 airTransmittance(constant RenderParams &rp, float2 column, float4 lambda) {
    float4 rayleigh = 1.3558e-5f * rp.haze.x * pow(550.0f / lambda, 4.08f);
    float4 mie = rp.haze.y * pow(550.0f / lambda, 0.8f);
    return exp(-(rayleigh * column.x + mie * column.y));
}
inline float3 skyTexture(thread const Weather &w, constant RenderParams &rp, float3 d) {
    constexpr sampler smp(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    return w.clearSky.sample(smp, envUV(d, rp.env.x), level(0.0f)).xyz * rp.env.y;
}
/// What an infinitely long column of air looks like in this direction. Haze converges to it, so
/// distant land melts into the sky without a seam.
inline float3 horizonRadiance(thread const Weather &w, constant RenderParams &rp, float3 d) {
    return skyTexture(w, rp, normalize(float3(d.x, max(d.y, 0.012f), d.z)));
}

// MARK: Clouds

inline float cloudAltitude(float3 p, float2 observer) {     // clouds follow the curve of the Earth
    float2 q = p.xz - observer;
    return p.y + dot(q, q) / (2.0f * kEarthMeters);
}

inline float cloudDensity(thread const Weather &w, constant RenderParams &rp, float3 p, float altitude, bool detailed) {
    float base = rp.cloudLayer.x, h = (altitude - base) / (rp.cloudLayer.y - base);
    if (h <= 0.0f || h >= 1.0f) return 0.0f;
    float2 weather = w.map.sample(kTiling, (p.xz + rp.cloudDomain.yz) / rp.cloudDomain.x, level(0.0f)).xy;
    float cover = weather.x;
    if (cover <= 0.0f) return 0.0f;
    float top = mix(0.22f, 1.0f, weather.y * sqrt(cover));
    float profile = remap(h, 0.0f, 0.05f) * (1.0f - remap(h, 0.35f * top, top));
    if (profile <= 0.0f) return 0.0f;
    float3 q = float3(p.x + rp.cloudDomain.y, altitude, p.z + rp.cloudDomain.z);
    float4 n = w.noise.sample(kTiling, q / 4300.0f, level(0.0f));
    float billow = n.x * 0.75f + 0.25f * (0.625f * n.y + 0.25f * n.z + 0.125f * n.w);
    float d = remap(billow * sqrt(profile), 1.0f - cover * 0.98f, 1.0f - cover * 0.98f + 0.50f);
    if (d <= 0.0f || !detailed) return d;
    float4 f = w.noise.sample(kTiling, q / 2700.0f + 0.37f, level(0.0f));
    float4 g = w.noise.sample(kTiling, (q + 160.0f * (f.yzw - 0.5f)) / 610.0f + 0.11f, level(0.0f));
    float broad = 0.45f * f.y + 0.33f * f.z + 0.22f * f.w, small = 0.45f * g.y + 0.35f * g.z + 0.20f * g.w;
    float lobes = saturate(h * 6.0f);                       // wisps below, cauliflower above
    broad = mix(broad, 1.0f - broad, lobes); small = mix(small, 1.0f - small, lobes);
    d -= rp.cloudDomain.w * (0.85f * remap(broad, 0.28f, 0.78f) + 0.34f * remap(small, 0.25f, 0.80f));
    return saturate(d * 2.6f) * mix(0.5f, 1.0f, h);
}

inline float3 cloudLightCoord(constant RenderParams &rp, float3 p, float altitude) {
    float3 q = float3(p.x + rp.cloudDomain.y, 0.0f, p.z + rp.cloudDomain.z) / rp.cloudDomain.x;
    q.y = (altitude - rp.cloudLayer.x) / (rp.cloudLayer.y - rp.cloudLayer.x);
    return q;
}

/// Fraction of sunlight that gets through the clouds to a point.
inline float cloudShadow(thread const Weather &w, constant RenderParams &rp, float3 p) {
    if (rp.sunDir.y < 0.01f || p.y > rp.cloudLayer.y) return 1.0f;
    if (p.y < rp.cloudLayer.x) p += rp.sunDir.xyz * ((rp.cloudLayer.x - p.y) / rp.sunDir.y);
    return exp(-w.light.sample(kLightVolume, cloudLightCoord(rp, p, p.y), level(0.0f)).x);
}

/// Distance at which a ray reaches an altitude, or -1.
inline float reachAltitude(float y, float3 d, float altitude, bool nearest) {
    float a = max(dot(d.xz, d.xz), 1e-9f) / (2.0f * kEarthMeters), c = y - altitude, q = d.y * d.y - 4.0f * a * c;
    if (q < 0.0f) return -1.0f;
    q = sqrt(q);
    // Citardauq form: `a` is tiny, so the textbook formula would cancel catastrophically.
    float s = -0.5f * (d.y + (d.y < 0.0f ? -q : q));
    float t0 = s / a, t1 = abs(s) > 1e-20f ? c / s : -1.0f;
    float lo = min(t0, t1), hi = max(t0, t1);
    return nearest && lo > 0.0f ? lo : hi;
}

struct CloudHit { bool valid; float distance; float3 radiance; };

inline float3 shadeCloud(thread const Weather &w, constant RenderParams &rp, float3 p, float altitude, float2 observer, float cosine, float jitter) {
    // Nearby occluders are marched with full detail for crisp folds; the volume covers the rest.
    float3 s = rp.sunDir.xyz, q = p;
    float tau = 0.0f, stepSize = 14.0f, travelled = 0.0f;
    for (int i = 0; i < 6; i++) {
        q = p + s * (travelled + stepSize * jitter);
        tau += cloudDensity(w, rp, q, cloudAltitude(q, observer), i < 5) * stepSize;
        travelled += stepSize; stepSize *= 1.7f;
    }
    tau *= rp.cloudLayer.w;
    q = p + s * travelled;
    float qa = cloudAltitude(q, observer);
    if (qa < rp.cloudLayer.y) tau += w.light.sample(kLightVolume, cloudLightCoord(rp, q, qa), level(0.0f)).x;
    float up = w.light.sample(kLightVolume, cloudLightCoord(rp, p, altitude), level(0.0f)).y;

    float sun = 0.0f, a = 1.0f, b = 1.0f, g = 1.0f;
    for (int i = 0; i < 9; i++) {
        float phase = 0.72f * phaseHG(cosine, 0.82f * g) + 0.28f * phaseHG(cosine, -0.22f * g);
        sun += b * phase * exp(-a * tau);
        a *= 0.40f; b *= 0.72f; g *= 0.5f;
    }
    float h = saturate((altitude - rp.cloudLayer.x) / (rp.cloudLayer.y - rp.cloudLayer.x));
    float open = 0.55f * exp(-0.10f * up) + 0.25f * exp(-0.018f * up) + 0.05f;
    return rp.cloudSun.xyz * sun + rp.cloudSky.xyz * open + rp.cloudGround.xyz * (0.38f * (1.0f - 0.7f * h));
}

/// Walks a ray through the clouds and stops at a random optical depth.
inline CloudHit traceClouds(thread const Weather &w, constant RenderParams &rp, float3 o, float3 d, float tMax, float3 u) {
    CloudHit hit{false, 0.0f, float3(0.0f)};
    float base = rp.cloudLayer.x, top = rp.cloudLayer.y;
    float t0 = 0.0f, t1;
    if (rp.cloudLayer.z > 0.0f) {
        bool below = o.y < base, above = o.y > top;
        if (below) { t0 = d.y > -0.002f ? reachAltitude(o.y, d, base, false) : -1.0f; t1 = reachAltitude(o.y, d, top, false); }
        else if (above) { t0 = d.y < 0.0f ? reachAltitude(o.y, d, top, true) : -1.0f; t1 = reachAltitude(o.y, d, base, true); if (t1 < t0) t1 = kInf; }
        else { float a = reachAltitude(o.y, d, base, true), b = reachAltitude(o.y, d, top, true); t1 = min(a > 0.0f ? a : kInf, b > 0.0f ? b : kInf); }
        t1 = min(min(t1, tMax), t0 + 70000.0f);
        if (t0 >= 0.0f && t0 < 160000.0f && t1 > t0) {
            const int steps = 110;
            float dt = (t1 - t0) / float(steps), target = -log(max(1.0f - u.x, 1e-7f)) / rp.cloudLayer.w, sum = 0.0f;
            for (int i = 0; i < steps; i++) {
                float t = t0 + (float(i) + u.y) * dt;
                float3 p = o + d * t;
                float altitude = cloudAltitude(p, o.xz), density = cloudDensity(w, rp, p, altitude, true);
                if (density <= 0.0f) continue;
                if (sum + density * dt >= target) {
                    t = max(t - dt * (1.0f - (target - sum) / (density * dt)), t0);
                    p = o + d * t;
                    hit.valid = true; hit.distance = t;
                    hit.radiance = shadeCloud(w, rp, p, cloudAltitude(p, o.xz), o.xz, dot(d, rp.sunDir.xyz), u.z);
                    return hit;
                }
                sum += density * dt;
            }
        }
    }
    // Cirrus: a thin sheet of ice far above.
    if (rp.cirrus.x > 0.0f && o.y < rp.cirrus.y && d.y > 0.0f) {
        float t = reachAltitude(o.y, d, rp.cirrus.y, false);
        if (t > 0.0f && t < tMax && t < 260000.0f) {
            float2 q = (o + d * t).xz + rp.cloudDomain.yz;
            float2 warp = w.noise.sample(kTiling, float3(q / 61000.0f, 0.3f), level(0.0f)).xy - 0.5f;
            float2 r = float2(0.86f * q.x + 0.5f * q.y, -0.5f * q.x + 0.86f * q.y) + warp * 14000.0f;
            float a = w.noise.sample(kTiling, float3(r.x / 78000.0f, r.y / 13000.0f, 0.7f), level(0.0f)).x;
            float b = w.noise.sample(kTiling, float3(r.x / 21000.0f, r.y / 2600.0f, 0.2f), level(0.0f)).x;
            float c = w.noise.sample(kTiling, float3(q / 90000.0f, 0.9f), level(0.0f)).x;
            float tau = rp.cirrus.x * remap(c, 0.42f, 0.8f) * remap(a * 0.65f + b * 0.35f, 0.34f, 0.8f) * 0.55f / max(d.y, 0.12f);
            if (u.x < 1.0f - exp(-tau)) {
                hit.valid = true; hit.distance = t * 0.4f;      // most of the air lies below the cirrus
                float cosine = dot(d, rp.sunDir.xyz);
                hit.radiance = rp.cloudSun.xyz * (0.6f * phaseHG(cosine, 0.75f) + 0.4f * phaseHG(cosine, 0.0f) + 0.05f) + rp.cloudSky.xyz * 0.5f;
            }
        }
    }
    return hit;
}

// MARK: Tables

inline float tilingGradient(float3 p, int period) {
    int3 i = int3(floor(p)); float3 f = p - float3(i), u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
#define G(x, y, z) dot(gradientHash(((i + int3(x, y, z)) % period + period) % period), f - float3(x, y, z))
    float r = mix(mix(mix(G(0,0,0), G(1,0,0), u.x), mix(G(0,1,0), G(1,1,0), u.x), u.y),
                  mix(mix(G(0,0,1), G(1,0,1), u.x), mix(G(0,1,1), G(1,1,1), u.x), u.y), u.z);
#undef G
    return r;
}
inline float tilingWorley(float3 p, int period) {      // 1 at the feature points
    int3 i = int3(floor(p)); float3 f = p - float3(i); float best = 1.0f;
    for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int3 c = ((i + int3(x, y, z)) % period + period) % period;
        float3 q = float3(x, y, z) + 0.5f + 0.5f * gradientHash(c + 91) - f;
        best = min(best, dot(q, q));
    }
    return 1.0f - sqrt(best);
}

kernel void cloudNoise(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
    float3 p = (float3(id) + 0.5f) / float(out.get_width());
    float perlin = 0.0f, a = 0.5f;
    for (int o = 0, k = 4; o < 6; o++, k *= 2) { perlin += a * tilingGradient(p * float(k), k); a *= 0.55f; }
    float w[5];
    for (int o = 0, k = 5; o < 5; o++, k *= 2) w[o] = tilingWorley(p * float(k), k);
    float f0 = 0.625f * w[0] + 0.25f * w[1] + 0.125f * w[2], f1 = 0.625f * w[1] + 0.25f * w[2] + 0.125f * w[3], f2 = 0.625f * w[2] + 0.25f * w[3] + 0.125f * w[4];
    float pw = remap(saturate(0.5f + 1.1f * perlin), (1.0f - f0) * 0.55f - 0.12f, 1.0f);
    out.write(float4(pw, f0, f1, f2), id);
}

kernel void cloudWeather(texture2d<float, access::write> out [[texture(0)]], constant RenderParams &rp [[buffer(0)]], constant float &seed [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    float2 p = (float2(id) + 0.5f) / float2(out.get_width());
    float s = 0.0f, t = 0.0f, a = 0.5f;
    for (int o = 0, k = 7; o < 5; o++, k *= 2) {
        s += a * tilingGradient(float3(p * float(k), seed + 0.5f), k); t += a * tilingGradient(float3(p * float(k), seed + 7.5f), k); a *= 0.5f;
    }
    float cells = 1.0f - tilingWorley(float3(p * 16.0f, seed + 0.25f), 16);
    float v = 0.5f + 1.15f * s - 0.22f * (cells - 0.5f), threshold = 1.0f - rp.cloudLayer.z;
    out.write(float4(saturate((v - threshold * 0.92f) / 0.34f), saturate(0.55f + 1.4f * t), 0.0f, 0.0f), id);
}

kernel void cloudLight(texture3d<float, access::write> out [[texture(0)]], constant RenderParams &rp [[buffer(0)]],
                       texture2d<float> map [[texture(1)]], texture3d<float> noise [[texture(2)]], uint3 id [[thread_position_in_grid]]) {
    Weather w{map, map, noise, noise};
    float3 size(out.get_width(), out.get_height(), out.get_depth()), q = (float3(id) + 0.5f) / size;
    float thickness = rp.cloudLayer.y - rp.cloudLayer.x;
    float3 p(q.x * rp.cloudDomain.x - rp.cloudDomain.y, rp.cloudLayer.x + (float(id.y) / (size.y - 1.0f)) * thickness, q.z * rp.cloudDomain.x - rp.cloudDomain.z);
    float2 tau(0.0f);
    float3 s = rp.sunDir.xyz;
    float reach = min((rp.cloudLayer.y - p.y) / max(s.y, 0.02f), 14000.0f), rise = rp.cloudLayer.y - p.y;
    const int n = 72;
    for (int i = 0; i < n; i++) {
        float3 a = p + s * (reach * (float(i) + 0.5f) / float(n)), b = p + float3(0.0f, rise * (float(i) + 0.5f) / float(n), 0.0f);
        tau += float2(cloudDensity(w, rp, a, a.y, true) * reach, cloudDensity(w, rp, b, b.y, false) * rise) / float(n);
    }
    out.write(float4(tau * rp.cloudLayer.w, 0.0f, 0.0f), id);
}

/// Bakes the clouds into the environment map seen by reflections and by light sampling.
kernel void cloudEnvironment(texture2d<float, access::write> out [[texture(0)]], constant RenderParams &rp [[buffer(0)]],
                             texture2d<float> sky [[texture(1)]], texture2d<float> map [[texture(2)]],
                             texture3d<float> noise [[texture(3)]], texture3d<float> light [[texture(4)]], uint2 id [[thread_position_in_grid]]) {
    Weather w{sky, map, noise, light};
    float3 sum(0.0f), o = rp.camPos.xyz;
    const uint n = 20;
    uint seed = hash32(id.x * 73856093u ^ id.y * 19349663u);
    for (uint i = 0; i < n; i++) {
        float3 u(unitFloat(hash32(seed + i * 3u)), unitFloat(hash32(seed + i * 3u + 1u)), unitFloat(hash32(seed + i * 3u + 2u)));
        u.x = (float(i) + u.x) / float(n);
        float3 d = envDirection((float2(id) + u.yz) / float2(out.get_width(), out.get_height()), rp.env.x), L = skyTexture(w, rp, d);
        CloudHit c = traceClouds(w, rp, o, d, kInf, u);
        if (c.valid) {
            float3 T = airTransmittance(rp, airColumn(rp, o.y, d.y, c.distance), float4(611.0f, 549.0f, 465.0f, 550.0f)).xyz;
            L = mix(L, c.radiance, T);
        }
        sum += L;
    }
    out.write(float4(sum / (float(n) * max(rp.env.y, 1e-9f)), 1.0f), id);
}
