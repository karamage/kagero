// Scene access: intersection, surface reconstruction, material evaluation, and lights.

struct Scene {
    const device InstanceData *instances;
    const device Vertex *vertices;
    const device packed_uint3 *indices;
    const device MaterialData *materials;
    const device TextureRef *textures;
    const device LightTriangle *lights;
    const device AliasEntry *lightAlias;
    const device AliasEntry *envAlias;
    const device packed_float3 *albedo;
    texture2d<float> env;
    Spectra spectra;
};

struct Hit { float t; uint instance, primitive; float2 bary; bool valid; };

// Instance masks: solid surfaces, panes and water that shadow rays may cross, and cut-outs.
constant uint kMaskOpaque = 1u, kMaskPane = 2u, kMaskCutout = 4u, kMaskAll = 0xffu;

inline Hit traceClosest(instance_acceleration_structure as, float3 o, float3 d, float tMax, uint mask = kMaskAll) {
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.force_opacity(forced_opacity::opaque);
    auto r = isect.intersect(ray(o, d, 0.0f, tMax), as, mask);
    Hit h;
    h.valid = r.type != intersection_type::none;
    h.t = r.distance; h.instance = r.instance_id; h.primitive = r.primitive_id;
    h.bary = r.triangle_barycentric_coord;
    return h;
}
inline bool traceAny(instance_acceleration_structure as, float3 o, float3 d, float tMax, uint mask = kMaskAll) {
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.force_opacity(forced_opacity::opaque);
    isect.accept_any_intersection(true);
    return isect.intersect(ray(o, d, 0.0f, tMax), as, mask).type != intersection_type::none;
}

inline float4 fetchTexture(thread const Scene &s, int index, float2 uv) {
    constexpr sampler smp(filter::linear, address::repeat);
    return s.textures[index].tex.sample(smp, float2(uv.x, uv.y), level(0.0f));
}

inline float3 rotateRows(const device float4 *m, float3 v) {
    return float3(dot(m[0].xyz, v), dot(m[1].xyz, v), dot(m[2].xyz, v));
}

struct MaterialSample {
    float3 base, emission;
    float opacity, roughness, metallic;
};

inline float2 materialUV(const device MaterialData &m, float2 uv) { return uv * m.uvTransform.xy + m.uvTransform.zw; }

inline float materialOpacity(thread const Scene &s, const device MaterialData &m, float2 uv) {
    float a = m.baseColor.w;
    if (m.textures.x >= 0) a *= fetchTexture(s, m.textures.x, materialUV(m, uv)).w;
    if (m.emission.w >= 0.0f) a = a < m.emission.w ? 0.0f : 1.0f;
    return a;
}

inline float2 interpolateUV(thread const Scene &s, thread const Hit &h) {
    const device InstanceData &inst = s.instances[h.instance];
    uint3 tri = uint3(s.indices[inst.indexOffset + h.primitive]) + inst.vertexOffset;
    return float2(s.vertices[tri.x].uv) * (1.0f - h.bary.x - h.bary.y)
         + float2(s.vertices[tri.y].uv) * h.bary.x + float2(s.vertices[tri.z].uv) * h.bary.y;
}

/// Rock, scree, meadow and snow chosen by slope and altitude, projected from three sides so that
/// cliffs do not stretch. Two repeats at unrelated scales hide the tiling.
/// `width` is the size of a pixel's footprint in units of one repeat; it picks the mip level.
inline float3 filteredTexture(thread const Scene &s, int index, float2 uv, float width) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    texture2d<float> t = s.textures[index].tex;
    return t.sample(smp, uv, level(log2(max(width * float(t.get_width()), 1.0f)))).xyz;
}
inline float3 triplanar(thread const Scene &s, int tex, float3 p, float3 w, float width) {
    float3 c(0.0f); float sum = 0.0f;
    if (w.x > 0.05f) { c += w.x * filteredTexture(s, tex, p.zy, width); sum += w.x; }
    if (w.y > 0.05f) { c += w.y * filteredTexture(s, tex, p.xz, width); sum += w.y; }
    if (w.z > 0.05f) { c += w.z * filteredTexture(s, tex, p.xy, width); sum += w.z; }
    return c / sum;
}
inline void shadeLandscape(thread const Scene &s, const device MaterialData &m, thread Surface &sf, thread MaterialSample &ms, float distance, float cone) {
    float3 p = sf.position, n = sf.ns;
    bool coarse = cone > 0.02f;         // seen by scattered light only: averages are enough
    float relief = coarse ? 0.0f : m.landscape.w;
    if (relief > 0.0f) {            // detail between the mesh and the texture: 0.4 to 130 m
        float3 g(0.0f); float a = 1.0f, k = 1.0f / 130.0f;
        const float3x3 turn(float3(0.36f, 0.48f, -0.80f), float3(-0.80f, 0.60f, 0.0f), float3(0.48f, 0.64f, 0.60f));
        float3 q = turn * p;        // rotated each octave so that no lattice shows
        float3x3 back = transpose(turn);
        for (int o = 0; o < 8 && k * distance < 420.0f; o++) {
            float e = 0.08f; float3 c = q * k + float(o) * 17.3f; float h = gradientNoise(c);
            g += a * (back * (float3(gradientNoise(c + float3(e, 0, 0)), gradientNoise(c + float3(0, e, 0)), gradientNoise(c + float3(0, 0, e))) - h)) / e;
            q = turn * q; back = back * transpose(turn);
            a *= 0.86f; k *= 2.1f;
        }
        n = normalize(n - relief * (0.35f + 0.65f * saturate((0.92f - n.y) * 3.0f)) * (g - n * dot(g, n)) * 0.22f);
    }
    // Snow and soil settle by the lie of the land, not by every bump.
    float lie = mix(sf.ns.y, n.y, 0.22f);
    float3 w = pow(abs(n), 5.0f); w /= w.x + w.y + w.z;
    float k = m.landscape.z, width = distance * cone * k, patch = fbm(p * 0.0061f, coarse ? 2 : 5), fine = coarse ? 0.0f : fbm(p * 0.07f, 4);
    float3 turned(0.83f * p.x + 0.55f * p.z, p.y, -0.55f * p.x + 0.83f * p.z);
    float3 rock = triplanar(s, m.textures.x, turned * k * 0.093f, w, width * 0.093f);
    if (!coarse) {
        float swap = smoothstep(-0.12f, 0.12f, fbm(p * k * 0.23f, 3));
        float3 near = swap < 1.0f ? triplanar(s, m.textures.x, p * k, w, width) : float3(0.0f);
        if (swap > 0.0f) near = mix(near, triplanar(s, m.textures.x, turned * k * 0.61f + 0.31f, w, width * 0.61f), swap);
        rock = mix(near, rock, 0.45f);
    }
    float strata = coarse ? 0.0f : fbm(float3(p.x * 0.004f, (p.y + 60.0f * patch) * 0.045f, p.z * 0.004f), 4);
    rock *= m.baseColor.xyz * (1.0f + 0.8f * strata + 0.5f * patch);
    float3 color = rock; float rough = 0.88f;
    if (m.textures.y >= 0) {
        float3 meadow = 0.5f * (filteredTexture(s, m.textures.y, p.xz * k * 1.7f, width * 1.7f) + filteredTexture(s, m.textures.y, p.zx * k * 0.21f, width * 0.21f)) * m.patternColor.xyz;
        meadow *= 1.0f + 0.9f * patch + 0.5f * fine;
        float grown = smoothstep(0.66f, 0.82f, lie + 0.25f * patch + 0.16f * fine) * (1.0f - smoothstep(0.75f, 1.15f, (p.y + 420.0f * patch + 90.0f * fine) / max(m.landscape.y, 1.0f)));
        grown *= smoothstep(0.0f, 0.4f, p.y + 0.35f * fine - m.patternColor.w);
        color = mix(color, meadow, grown); rough = mix(rough, 0.95f, grown);
    }
    float snow = smoothstep(-0.10f, 0.12f, (p.y + 620.0f * patch + 160.0f * fine - m.landscape.x) / 1100.0f + 1.1f * (lie - 0.68f));
    snow *= smoothstep(0.44f, 0.62f, lie + 0.25f * fine + 0.12f * strata) * step(m.landscape.x, 1e8f);
    ms.base = mix(saturate(color), float3(0.86f, 0.89f, 0.93f), snow);
    ms.roughness = mix(rough, 0.55f, snow); ms.metallic = 0.0f;
    sf.ns = normalize(mix(n, sf.ns, 0.7f * snow));
}

/// Walks through leaves in a single traversal, keeping each candidate with a probability equal to
/// its opacity. Restarting the ray behind every transparent texel would cost several times more.
inline void traceCutouts(instance_acceleration_structure as, thread const Scene &s, thread Sampler &rng, float3 o, float3 d, float tMax, bool any, thread Hit &h) {
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    params.force_opacity(forced_opacity::non_opaque);
    params.accept_any_intersection(any);
    intersection_query<triangle_data, instancing> q(ray(o, d, 0.0f, tMax), as, kMaskCutout, params);
    while (q.next()) {
        Hit c;
        c.instance = q.get_candidate_instance_id(); c.primitive = q.get_candidate_primitive_id(); c.bary = q.get_candidate_triangle_barycentric_coord();
        const device MaterialData &m = s.materials[s.instances[c.instance].material];
        float a = materialOpacity(s, m, interpolateUV(s, c));
        if (a >= 1.0f || (a > 0.0f && rng.random() < a)) { q.commit_triangle_intersection(); if (any) break; }
    }
    if (q.get_committed_intersection_type() == intersection_type::triangle) {
        h.valid = true; h.t = q.get_committed_distance();
        h.instance = q.get_committed_instance_id(); h.primitive = q.get_committed_primitive_id(); h.bary = q.get_committed_triangle_barycentric_coord();
    }
}

/// Nearest visible surface, with cut-outs already resolved.
inline Hit traceScene(instance_acceleration_structure as, thread const Scene &s, thread Sampler &rng, float3 o, float3 d, float tMax) {
    if (!kUseCutouts) return traceClosest(as, o, d, tMax);
    Hit h = traceClosest(as, o, d, tMax, kMaskOpaque | kMaskPane);
    traceCutouts(as, s, rng, o, d, h.valid ? h.t : tMax, false, h);
    return h;
}

inline Surface reconstruct(thread const Scene &s, thread const Hit &h, float3 rayDir,
                           const device MaterialData &m, thread MaterialSample &ms, float cone = 0.0007f) {
    const device InstanceData &inst = s.instances[h.instance];
    uint3 tri = uint3(s.indices[inst.indexOffset + h.primitive]) + inst.vertexOffset;
    const device Vertex &v0 = s.vertices[tri.x], &v1 = s.vertices[tri.y], &v2 = s.vertices[tri.z];
    float w0 = 1.0f - h.bary.x - h.bary.y, w1 = h.bary.x, w2 = h.bary.y;

    float3 p0(v0.position), p1(v1.position), p2(v2.position);
    float3 n0(v0.normal), n1(v1.normal), n2(v2.normal);
    float3 p = w0 * p0 + w1 * p1 + w2 * p2;
    float3 ngObj = cross(p1 - p0, p2 - p0);
    float3 nObj = w0 * n0 + w1 * n1 + w2 * n2;
    if (dot(nObj, nObj) < 1e-12f || (m.flags.x & kFlagFlatShading)) nObj = ngObj;

    Surface sf;
    sf.uv = float2(v0.uv) * w0 + float2(v1.uv) * w1 + float2(v2.uv) * w2;
    float4 p4(p, 1.0f);
    sf.position = float3(dot(inst.toWorld[0], p4), dot(inst.toWorld[1], p4), dot(inst.toWorld[2], p4));
    sf.ng = normalize(rotateRows(inst.normalToWorld, ngObj));
    sf.ns = normalize(rotateRows(inst.normalToWorld, nObj));
    if (dot(sf.ng, sf.ns) < 0.0f) sf.ng = -sf.ng;      // trust authored normals for orientation
    sf.frontFace = dot(sf.ng, rayDir) < 0.0f;
    float side = sf.frontFace ? 1.0f : -1.0f;

    // Hanika 2021, "Hacking the Shadow Terminator".
    float3 d0 = p - p0, d1 = p - p1, d2 = p - p2;
    d0 -= min(0.0f, dot(d0, side * n0)) * side * n0;
    d1 -= min(0.0f, dot(d1, side * n1)) * side * n1;
    d2 -= min(0.0f, dot(d2, side * n2)) * side * n2;
    sf.shadowOrigin = sf.position + rotateRows(inst.toWorld, w0 * d0 + w1 * d1 + w2 * d2);

    float2 uv = materialUV(m, sf.uv);
    ms.base = m.baseColor.xyz;
    ms.roughness = m.surface.x;
    ms.metallic = m.surface.y;
    ms.emission = m.emission.xyz;
    ms.opacity = 1.0f;
    bool landscape = kUseLandscape && m.landscape.z > 0.0f;
    if (landscape) shadeLandscape(s, m, sf, ms, h.t, cone);
    if (!landscape && m.textures.x >= 0) ms.base *= fetchTexture(s, m.textures.x, uv).xyz;
    if (!landscape && m.textures.y >= 0) {
        float3 orm = fetchTexture(s, m.textures.y, uv).xyz;
        ms.roughness *= orm.y; ms.metallic *= orm.z;
    }
    if (m.extra.x >= 0) ms.roughness *= fetchTexture(s, m.extra.x, uv).x;
    if (m.textures.w >= 0) ms.emission *= fetchTexture(s, m.textures.w, uv).xyz;

    float4 tangent = float4(v0.tangent) * w0 + float4(v1.tangent) * w1 + float4(v2.tangent) * w2;
    sf.tangent = rotateRows(inst.toWorld, tangent.xyz);
    if (m.textures.z >= 0 && dot(sf.tangent, sf.tangent) > 1e-12f) {
        float3 t = normalize(sf.tangent - sf.ns * dot(sf.ns, sf.tangent));
        float3 b = cross(sf.ns, t) * (tangent.w < 0.0f ? -1.0f : 1.0f);
        float3 nm = fetchTexture(s, m.textures.z, uv).xyz * 2.0f - 1.0f;
        nm.xy *= m.detail.x;
        sf.ns = normalize(nm.x * t + nm.y * b + max(nm.z, 1e-3f) * sf.ns);
    }

    int pattern = m.extra.z;
    if (kUsePatterns && pattern != patternNone) {
        float k = m.detail.w;
        float3 q = p * k, nq = normalize(nObj);
        PatternResult r = evalPattern(pattern, q, nq, ms.base, m.patternColor.xyz, ms.roughness, m.patternColor.w);
        ms.base = r.color; ms.roughness = r.roughness;
        if (m.detail.z > 0.0f) {
            const float e = 0.004f;
            float hx = evalPattern(pattern, q + float3(e, 0, 0), nq, ms.base, ms.base, 0.0f, m.patternColor.w).height;
            float hy = evalPattern(pattern, q + float3(0, e, 0), nq, ms.base, ms.base, 0.0f, m.patternColor.w).height;
            float hz = evalPattern(pattern, q + float3(0, 0, e), nq, ms.base, ms.base, 0.0f, m.patternColor.w).height;
            float3 g = (float3(hx, hy, hz) - r.height) * (m.detail.z / e);
            g = normalize(nq - (g - nq * dot(g, nq)));
            sf.ns = normalize(rotateRows(inst.normalToWorld, g));
        }
    }
    if (kUsePatterns && m.detail.y > 0.0f) {
        float3 q = p * max(m.detail.w, 1e-3f);
        float smudge = smoothstep(-0.05f, 0.35f, fbm(q * 1.7f + 3.0f, 5)) + 0.5f * abs(fbm(q * 9.0f, 3));
        ms.roughness = saturate(ms.roughness + m.detail.y * 0.22f * smudge);
    }

    if (!sf.frontFace) { sf.ng = -sf.ng; sf.ns = -sf.ns; }
    // Keep the shading normal in the viewer's hemisphere after normal mapping.
    float c = dot(sf.ns, -rayDir);
    if (c < 0.02f) sf.ns = normalize(sf.ns - rayDir * (0.02f - c));
    return sf;
}

// MARK: Lights

inline float2 envUV(float3 d, float rotation) {
    float u = atan2(d.z, d.x) * (0.5f * kInvPi) + 0.5f + rotation;
    return float2(u - floor(u), acos(clamp(d.y, -1.0f, 1.0f)) * kInvPi);
}
inline float3 envDirection(float2 uv, float rotation) {
    float phi = (uv.x - rotation - 0.5f) * 2.0f * kPi, theta = uv.y * kPi, s = sin(theta);
    return float3(s * cos(phi), cos(theta), s * sin(phi));
}
inline float3 envRadiance(thread const Scene &s, constant RenderParams &rp, float3 d) {
    constexpr sampler smp(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    return s.env.sample(smp, envUV(d, rp.env.x), level(0.0f)).xyz * rp.env.y;
}
inline float envPdf(thread const Scene &s, constant RenderParams &rp, float3 d) {
    float2 uv = envUV(d, rp.env.x);
    uint x = min(uint(uv.x * rp.envDist.x), rp.envDist.x - 1), y = min(uint(uv.y * rp.envDist.y), rp.envDist.y - 1);
    float st = max(safeSqrt(1.0f - d.y * d.y), 1e-5f);
    return s.envAlias[y * rp.envDist.x + x].pdf * float(rp.envDist.x * rp.envDist.y) / (2.0f * kPi * kPi * st);
}
inline bool insideSun(constant RenderParams &rp, float3 d) { return rp.lightPick.y > 0.0f && dot(d, rp.sunDir.xyz) >= rp.sunDir.w; }
inline float sunPdf(constant RenderParams &rp) { return 1.0f / (2.0f * kPi * max(1.0f - rp.sunDir.w, 1e-9f)); }

struct LightSample { float3 wi; float distance; float4 radiance; float pdf; bool valid, sun; };

inline LightSample sampleLight(thread const Scene &s, constant RenderParams &rp, float3 p, float uPick, float2 u, float4 lambda) {
    LightSample l; l.valid = false; l.sun = false; l.distance = kInf; l.pdf = 0.0f;
    float4 pick = rp.lightPick;
    if (uPick < pick.x) {
        uint n = rp.envDist.x * rp.envDist.y;
        uint i = sampleAlias(s.envAlias, n, uPick / pick.x);
        float2 uv = (float2(i % rp.envDist.x, i / rp.envDist.x) + u) / float2(rp.envDist.xy);
        l.wi = envDirection(uv, rp.env.x);
        l.pdf = pick.x * envPdf(s, rp, l.wi);
        l.radiance = illuminant(s.spectra, envRadiance(s, rp, l.wi), lambda);
        l.valid = l.pdf > 0.0f;
    } else if ((uPick -= pick.x) < pick.y) {
        l.wi = makeFrame(rp.sunDir.xyz).toWorld(sampleCone(u, rp.sunDir.w));
        l.sun = true;
        l.pdf = pick.y * sunPdf(rp);
        l.radiance = illuminant(s.spectra, rp.sunRadiance.xyz, lambda);
        l.valid = true;
    } else if (pick.z > 0.0f) {
        uint i = sampleAlias(s.lightAlias, rp.limits.y, min((uPick - pick.y) / pick.z, kOneMinusEps));
        const device LightTriangle &t = s.lights[i];
        float su = sqrt(u.x), b1 = u.y * su, b2 = 1.0f - su;
        float3 q = float3(t.p0) + b1 * float3(t.e1) + b2 * float3(t.e2);
        float3 n = normalize(cross(float3(t.e1), float3(t.e2)));
        float3 d = q - p;
        float d2 = dot(d, d);
        l.distance = sqrt(d2);
        l.wi = d / l.distance;
        float c = -dot(n, l.wi);
        const device MaterialData &m = s.materials[t.material];
        if (m.flags.x & kFlagTwoSidedEmission) c = abs(c);
        if (c <= 1e-5f || d2 <= 1e-10f) return l;
        float3 e = m.emission.xyz;
        l.pdf = pick.z * t.pdf / t.area * d2 / c;
        l.radiance = illuminant(s.spectra, e, lambda);
        l.valid = maxOf(e) > 0.0f;
    }
    return l;
}
