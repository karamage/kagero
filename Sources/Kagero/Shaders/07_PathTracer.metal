// The integrator: unidirectional spectral path tracing with next-event estimation,
// multiple importance sampling, nested dielectrics, participating media and
// random-walk subsurface scattering.

struct MediumStack {
    uint material[4];
    int count = 0;

    int top(const device MaterialData *m) const thread {
        int best = -1;
        for (int i = 0; i < count; i++)
            if (best < 0 || m[material[i]].extra.w >= m[material[best]].extra.w) best = i;
        return best;
    }
    void push(uint id) thread { if (count < 4) material[count++] = id; }
    void remove(uint id) thread {
        for (int i = count - 1; i >= 0; i--)
            if (material[i] == id) { for (int j = i; j < count - 1; j++) material[j] = material[j + 1]; count--; return; }
    }
};

inline float cauchyIor(const device MaterialData &m, float lambda) {
    float um = lambda * 1e-3f;
    return m.surface.z + m.film.z * (1.0f / (um * um) - 1.0f / (0.5876f * 0.5876f));
}

inline float2 fogInterval(constant RenderParams &rp, float3 o, float3 d, float tMax) {
    float3 inv = 1.0f / select(d, float3(1e-8f), abs(d) < 1e-8f);
    float3 a = (rp.fogMin.xyz - o) * inv, b = (rp.fogMax.xyz - o) * inv;
    float3 lo = min(a, b), hi = max(a, b);
    return float2(max(0.0f, max(lo.x, max(lo.y, lo.z))), min(tMax, min(hi.x, min(hi.y, hi.z))));
}


/// Reflectance of a thin sheet (window pane or soap film), including inter-reflections.
inline float4 thinSheetReflectance(const device MaterialData &m, float3 p, float c, float4 lambda) {
    if (m.film.x > 0.0f) {
        float thickness = m.film.x, v = as_type<float>(m.flags.y);
        if (v > 0.0f) {     // draining, swirling film
            float3 q = p * m.detail.w;
            q += 0.9f * float3(fbm(q, 3), fbm(q + 7.1f, 3), fbm(q + 3.7f, 3));
            thickness *= max(1.0f + v * 2.0f * fbm(q * float3(0.8f, 2.2f, 0.8f), 4), 0.05f);
        }
        return fresnelThinFilm(c, m.film.y, 1.0f, thickness, lambda);
    }
    float r = fresnelDielectric(c, m.surface.z);
    return float4(2.0f * r / (1.0f + r));
}

inline float4 mediumAbsorption(thread const Scene &s, const device MaterialData &m, float4 lambda) {
    return m.absorption.w > 0.0f ? -log(max(reflectance(s.spectra, m.absorption.xyz, lambda), 1e-4f)) / m.absorption.w : float4(0.0f);
}

/// Sunlight below a wavy surface gathers under the crests. The curvature of the waves gives the
/// first-order change in ray density, which is enough for the familiar net of bright lines.
inline float waterFocus(const device MaterialData &m, float3 p, float depth) {
    if (!kUsePatterns || m.extra.z != patternWater || m.detail.z <= 0.0f) return 1.0f;
    float k = m.detail.w, e = clamp(depth * 0.05f, 0.012f, 0.25f) * k;
    float3 q = p * k; float sum = 0.0f, c = 0.0f;
    for (int i = 0; i < 5; i++) {
        float3 o = i == 0 ? float3(0.0f) : (i < 3 ? float3(i == 1 ? e : -e, 0, 0) : float3(0, 0, i == 3 ? e : -e));
        float h = evalPattern(patternWater, q + o, float3(0, 1, 0), float3(0.0f), float3(0.0f), 0.0f, m.patternColor.w).height;
        if (i == 0) c = h; else sum += h;
    }
    float laplacian = (sum - 4.0f * c) / (e * e) * m.detail.z * k;
    return min(1.0f / max(abs(1.0f + 0.25f * depth * laplacian), 0.2f), 4.0f);
}

/// Transmittance towards a light. Cut-outs, thin sheets, fog, clouds and water with `clearShadows`
/// let light through; other glass casts its light by refraction, which the path tracer finds itself.
inline float4 visibility(instance_acceleration_structure as, thread const Scene &s, thread const Weather &weather, constant RenderParams &rp,
                         thread Sampler &rng, float3 o, float3 d, float dist, float4 lambda, bool inFog, bool sun) {
    float4 tr(1.0f);
    if (kUseClouds && sun) { tr *= cloudShadow(weather, rp, o); if (tr.x < 1e-4f) return float4(0.0f); }
    float tMax = dist < kInf * 0.5f ? dist * (1.0f - 1e-4f) : kInf;
    if (traceAny(as, o, d, tMax, kMaskOpaque)) return float4(0.0f);
    if (kUseCutouts) {
        Hit h; h.valid = false;
        traceCutouts(as, s, rng, o, d, tMax, true, h);
        if (h.valid) return float4(0.0f);
    }
    if (kUsePassThrough) {
        float3 p = o; float left = tMax;
        for (int i = 0; i < 24; i++) {
            Hit h = traceClosest(as, p, d, left, kMaskPane);
            if (!h.valid) break;
            const device MaterialData &m = s.materials[s.instances[h.instance].material];
            if (m.flags.x & kFlagClearShadows) {
                MaterialSample ms;
                Surface sf = reconstruct(s, h, d, m, ms);
                tr *= 1.0f - fresnelDielectric(saturate(abs(dot(sf.ns, d))), m.surface.z);
                if (!sf.frontFace) {
                    tr *= exp(-mediumAbsorption(s, m, lambda) * h.t);
                    if (sun) tr *= waterFocus(m, sf.position, h.t * abs(d.y));
                }
            } else {
                MaterialSample ms;
                Surface sf = reconstruct(s, h, d, m, ms);
                tr *= m.surface.w * (1.0f - ms.metallic) * (1.0f - thinSheetReflectance(m, sf.position, abs(dot(sf.ns, d)), lambda)) * reflectance(s.spectra, ms.base, lambda);
            }
            if (maxOf(tr) <= 0.0f) return tr;
            float step = h.t + max(1e-4f * rp.misc.x, h.t * 1e-5f);
            p += d * step; left -= step;
            if (left <= 0.0f) break;
        }
    }
    if (kUseFog && inFog) {
        float2 seg = fogInterval(rp, o, d, dist);
        if (seg.y > seg.x)
            tr *= exp(-(unboundedSpectrum(s.spectra, rp.fogScatter.xyz, lambda) + unboundedSpectrum(s.spectra, rp.fogAbsorb.xyz, lambda)) * (seg.y - seg.x));
    }
    return tr;
}

/// Random walk below a surface (Chiang et al. 2016 albedo inversion). Returns the exit point.
inline bool subsurfaceWalk(instance_acceleration_structure as, thread const Scene &s, thread Sampler &rng, float eps,
                           float4 albedo, float4 radius, thread float3 &p, thread float3 &n, thread float4 &beta) {
    albedo = clamp(albedo, 0.0f, 0.999f);
    float4 a = 1.0f - exp(albedo * (-5.09406f + albedo * (2.61188f - albedo * 4.31805f)));
    float4 k = 1.9f - albedo + 3.5f * (albedo - 0.8f) * (albedo - 0.8f);
    float4 st = 1.0f / max(radius * k, 1e-7f);
    float3 d = makeFrame(-n).toWorld(sampleCosine(rng.random2()));
    p = offsetRay(p, -n, eps);
    for (int i = 0; i < 160; i++) {
        float4 w = beta * a;
        float sum = w.x + w.y + w.z + w.w;
        if (!(sum > 0.0f)) return false;
        w /= sum;
        float u = rng.random();
        int ch = u < w.x ? 0 : (u < w.x + w.y ? 1 : (u < w.x + w.y + w.z ? 2 : 3));
        float t = -log(max(1.0f - rng.random(), 1e-9f)) / st[ch];
        Hit h = traceClosest(as, p, d, t);
        float4 tr = exp(-st * (h.valid ? h.t : t));
        if (h.valid) {
            beta *= tr / max(dot(w, tr), 1e-20f);
            const device InstanceData &inst = s.instances[h.instance];
            uint3 tri = uint3(s.indices[inst.indexOffset + h.primitive]) + inst.vertexOffset;
            const device Vertex &v0 = s.vertices[tri.x], &v1 = s.vertices[tri.y], &v2 = s.vertices[tri.z];
            float3 ng = normalize(rotateRows(inst.normalToWorld, cross(float3(v1.position) - float3(v0.position), float3(v2.position) - float3(v0.position))));
            float3 ns = rotateRows(inst.normalToWorld, float3(v0.normal) * (1.0f - h.bary.x - h.bary.y) + float3(v1.normal) * h.bary.x + float3(v2.normal) * h.bary.y);
            ns = dot(ns, ns) > 1e-12f ? normalize(ns) : ng;
            if (dot(ng, d) < 0.0f) ng = -ng;
            if (dot(ns, ng) < 0.0f) ns = -ns;
            p = offsetRay(p + d * h.t, ng, eps);
            n = ns;
            return true;
        }
        beta *= tr * st * a / max(dot(w, tr * st), 1e-20f);
        p += d * t;
        d = sampleSphere(rng.random2());
        if (i > 12) {
            float q = min(mean(beta) * 4.0f, 0.98f);
            if (rng.random() >= q) return false;
            beta /= q;
        }
    }
    return false;
}

inline void cameraRay(constant RenderParams &rp, uint2 pixel, thread Sampler &smp, thread float3 &o, thread float3 &d) {
    float2 jitter = samplePixelFilter(smp.next2D(), rp.misc.y);
    float2 uv = (float2(pixel) + 0.5f + jitter) / float2(rp.frame.xy) * 2.0f - 1.0f;
    float3 dir = float3(uv.x * rp.camRight.w, -uv.y * rp.camUp.w, 1.0f);
    float2 u = smp.next2D();
    float3 origin(0.0f);
    if (rp.camPos.w > 0.0f) {
        float2 a = sampleAperture(u, rp.lens.x, rp.lens.y);
        if (rp.lens.z > 0.0f) {
            // Cat's-eye bokeh: the lens barrel clips the pupil towards the frame edges.
            float2 shift = uv * float2(1.0f, rp.camUp.w / rp.camRight.w) * rp.lens.z;
            for (int i = 0; i < 6 && length(a + shift) > 1.0f; i++) a = sampleAperture(smp.random2(), rp.lens.x, rp.lens.y);
        }
        a.x /= rp.lens.w;
        float3 focus = dir * rp.camForward.w;
        origin = float3(a * rp.camPos.w, 0.0f);
        dir = focus - origin;
    }
    o = rp.camPos.xyz + origin.x * rp.camRight.xyz + origin.y * rp.camUp.xyz;
    d = normalize(dir.x * rp.camRight.xyz + dir.y * rp.camUp.xyz + dir.z * rp.camForward.xyz);
}

struct PathResult { float3 color, albedo, normal; float depth; };

inline PathResult tracePath(instance_acceleration_structure as, thread const Scene &s, thread const Weather &weather, constant RenderParams &rp,
                            uint2 pixel, uint index) {
    // Even and odd samples use independent sequences so their difference measures the noise.
    Sampler smp = makeSampler(pixel, index >> 1, rp.frame.w + (index & 1u) * 0x9e3779b9u);
    PathResult out{float3(0.0f), float3(0.0f), float3(0.0f), 0.0f};
    float4 lambdaPdf;
    float4 lambda = sampleWavelengths(smp.next1D(), lambdaPdf);
    float3 o, d;
    cameraRay(rp, pixel, smp, o, d);

    float4 beta(1.0f), direct(0.0f), indirect(0.0f);
    float3 misOrigin = o;
    float prevPdf = 0.0f, eps = rp.misc.x, spread = 0.0f;
    bool prevDelta = true, monochromatic = false, haveFeatures = false;
    MediumStack stack;
    float4 fogS(0.0f), fogT(0.0f);
    if (kUseFog) {
        fogS = unboundedSpectrum(s.spectra, rp.fogScatter.xyz, lambda);
        fogT = fogS + unboundedSpectrum(s.spectra, rp.fogAbsorb.xyz, lambda);
    }

    uint bounce = 0;
    for (uint step = 0; step < rp.limits.x * 2u + 24u; step++) {
        smp.dim = 4u + step * 8u;
        Hit h = traceScene(as, s, smp, o, d, kInf);

        // --- Clouds and air, for whatever the camera sees directly or in a clear reflection.
        bool crisp = spread < 0.2f && stack.count == 0, marched = kUseClouds && crisp && prevDelta;
        if (marched) {
            CloudHit c = traceClouds(weather, rp, o, d, h.valid ? h.t : kInf, float3(smp.random(), smp.random(), smp.random()));
            if (c.valid) {
                float4 T = airTransmittance(rp, airColumn(rp, o.y, d.y, c.distance), lambda);
                direct += beta * (T * illuminant(s.spectra, c.radiance, lambda) + (1.0f - T) * illuminant(s.spectra, skyTexture(weather, rp, d), lambda));
                if (step == 0) out.depth = c.distance;
                break;
            }
        }
        if (kUseHaze && crisp && h.valid) {
            float4 T = airTransmittance(rp, airColumn(rp, o.y, d.y, h.t), lambda);
            float lost = 1.0f - T.y;
            if (lost > 1e-4f) {
                // One shadow ray at a random depth puts mountains' and clouds' shadows into the air.
                float t = h.t * log(1.0f - smp.random() * lost) / log(max(1.0f - lost, 1e-6f)), lit = 1.0f;
                float share = mix(0.5f, 0.9f, pow(saturate(dot(d, rp.sunDir.xyz)), 4.0f));
                if (rp.lightPick.y > 0.0f) {
                    float3 q = o + d * min(t, h.t * 0.999f);
                    lit = traceAny(as, q, rp.sunDir.xyz, kInf) ? 0.0f : (kUseClouds ? cloudShadow(weather, rp, q) : 1.0f);
                }
                direct += beta * (1.0f - T) * illuminant(s.spectra, horizonRadiance(weather, rp, d), lambda) * mix(1.0f, lit, share);
                beta *= T;
            }
        }

        // --- Participating media between here and the next surface.
        int topIndex = kUseGlass ? stack.top(s.materials) : -1;
        float tEnd = h.valid ? h.t : kInf;
        if (topIndex >= 0) {
            const device MaterialData &m = s.materials[stack.material[topIndex]];
            float4 sa = mediumAbsorption(s, m, lambda), ss(0.0f);
            if (kUseInteriorScattering && maxOf(m.scattering.xyz) > 0.0f) ss = unboundedSpectrum(s.spectra, m.scattering.xyz, lambda);
            if (kUseInteriorScattering && maxOf(ss) > 0.0f && h.valid) {
                float4 st = sa + ss, w = beta / max(beta.x + beta.y + beta.z + beta.w, 1e-20f);
                float u = smp.random();
                int ch = u < w.x ? 0 : (u < w.x + w.y ? 1 : (u < w.x + w.y + w.z ? 2 : 3));
                float t = -log(max(1.0f - smp.random(), 1e-9f)) / max(st[ch], 1e-9f);
                float4 tr = exp(-st * min(t, tEnd));
                if (t < tEnd) {
                    beta *= tr * ss / max(dot(w, tr * st), 1e-20f);
                    o += d * t;
                    d = sampleHG(d, m.scattering.w, smp.random2());
                    prevDelta = true;           // no light sampling from inside solid media
                    // Dense media need many cheap events; let throughput decide when to stop.
                    float q = min(mean(beta), 0.995f);
                    if (smp.random() >= q || ++bounce > 1024u) break;
                    beta /= q;
                    step--;
                    continue;
                }
                beta *= tr / max(dot(w, tr), 1e-20f);
            } else if (h.valid) beta *= exp(-sa * tEnd);
        } else if (kUseFog) {
            float2 seg = fogInterval(rp, o, d, tEnd);
            if (seg.y > seg.x) {
                float4 w = beta / max(beta.x + beta.y + beta.z + beta.w, 1e-20f);
                float u = smp.random();
                int ch = u < w.x ? 0 : (u < w.x + w.y ? 1 : (u < w.x + w.y + w.z ? 2 : 3));
                float t = -log(max(1.0f - smp.random(), 1e-9f)) / max(fogT[ch], 1e-9f);
                float len = seg.y - seg.x;
                float4 tr = exp(-fogT * min(t, len));
                if (t < len) {
                    if (!haveFeatures && h.valid) {     // guide the denoiser by what lies behind the haze
                        const device MaterialData &m = s.materials[s.instances[h.instance].material];
                        MaterialSample ms;
                        out.normal = reconstruct(s, h, d, m, ms).ns; out.albedo = ms.base;
                        haveFeatures = true;
                    }
                    if (step == 0 && h.valid) out.depth = h.t;
                    beta *= tr * fogS / max(dot(w, tr * fogT), 1e-20f);
                    o += d * (seg.x + t);
                    LightSample l = sampleLight(s, rp, o, smp.next1D(), smp.next2D(), lambda);
                    if (l.valid) {
                        float ph = phaseHG(dot(d, l.wi), rp.fogMin.w);
                        float4 v = visibility(as, s, weather, rp, smp, o, l.wi, l.distance, lambda, true, l.sun);
                        float4 c = beta * l.radiance * v * (ph * misWeight(l.pdf, ph) / l.pdf);
                        if (bounce == 0) direct += c; else indirect += c;
                    }
                    float3 nd = sampleHG(d, rp.fogMin.w, smp.next2D());
                    prevPdf = phaseHG(dot(d, nd), rp.fogMin.w);
                    d = nd; prevDelta = false; misOrigin = o;
                    if (++bounce >= rp.limits.x) break;
                    continue;
                }
                beta *= tr / max(dot(w, tr), 1e-20f);
            }
        }

        // --- Escaped: environment and sun.
        if (!h.valid) {
            if (bounce == 0 && rp.background.w > 0.0f) { direct += beta * illuminant(s.spectra, rp.background.xyz, lambda); break; }
            float4 e(0.0f);
            if (rp.env.y > 0.0f) {
                float w = prevDelta || rp.lightPick.x <= 0.0f ? 1.0f : misWeight(prevPdf, rp.lightPick.x * envPdf(s, rp, d));
                e += w * illuminant(s.spectra, marched ? skyTexture(weather, rp, d) : envRadiance(s, rp, d), lambda);
            }
            if (insideSun(rp, d)) {
                float w = prevDelta ? 1.0f : misWeight(prevPdf, rp.lightPick.y * sunPdf(rp));
                if (kUseClouds && !marched) w *= cloudShadow(weather, rp, o);
                e += w * illuminant(s.spectra, rp.sunRadiance.xyz, lambda);
            }
            if (bounce <= 1) direct += beta * e; else indirect += beta * e;
            break;
        }

        uint materialId = s.instances[h.instance].material;
        const device MaterialData &m = s.materials[materialId];

        MaterialSample ms;
        Surface sf = reconstruct(s, h, d, m, ms, 0.0007f + 0.15f * spread * spread);

        // --- Emission.
        if (maxOf(ms.emission) > 0.0f && (sf.frontFace || (m.flags.x & kFlagTwoSidedEmission))) {
            float w = 1.0f;
            uint lo = s.instances[h.instance].lightOffset;
            if (!prevDelta && lo != kNoIndex && rp.lightPick.z > 0.0f) {
                const device LightTriangle &t = s.lights[lo + h.primitive];
                float3 q = sf.position - misOrigin;
                float c = abs(dot(sf.ng, d));
                w = misWeight(prevPdf, rp.lightPick.z * t.pdf / t.area * dot(q, q) / max(c, 1e-6f));
            }
            float4 e = beta * w * illuminant(s.spectra, ms.emission, lambda);
            if (bounce <= 1) direct += e; else indirect += e;
        }

        bool glass = kUseGlass && m.surface.w > 0.0f && ms.metallic < 1.0f;
        float3 wo = -d;

        // --- Thin sheets: reflect or continue straight without breaking the MIS chain.
        bool sheet = kUsePassThrough && glass && (m.flags.x & kFlagThinWalled);
        if (sheet && smp.random() >= m.surface.w * (1.0f - ms.metallic)) { sheet = false; glass = false; }
        if (sheet) {
            float4 R = thinSheetReflectance(m, sf.position, saturate(dot(sf.ns, wo)), lambda);
            float pr = clamp(mean(R), 0.02f, 0.98f);
            if (smp.next1D() < pr) {
                beta *= R / pr;
                d = reflect(d, sf.ns);
                if (dot(d, sf.ng) <= 0.0f) break;
                o = offsetRay(sf.position, sf.ng, eps);
                prevDelta = true; misOrigin = o;
                if (++bounce >= rp.limits.x) break;
            } else {
                beta *= (1.0f - R) / (1.0f - pr) * reflectance(s.spectra, ms.base, lambda);
                o = offsetRay(sf.position, -sf.ng, eps);
            }
            continue;
        }

        // --- Nested dielectrics (Schmidt & Budge 2002): the higher priority medium wins.
        float etaOutside = 1.0f, etaInside = 1.0f;
        if (glass) {
            MediumStack other = stack;
            if (sf.frontFace) other.push(materialId); else other.remove(materialId);
            int a = stack.top(s.materials), b = other.top(s.materials);
            uint ia = a < 0 ? kNoIndex : stack.material[a], ib = b < 0 ? kNoIndex : other.material[b];
            if (ia == ib) {         // this interface is hidden inside another medium
                stack = other;
                o = offsetRay(sf.position, -sf.ng, eps);
                continue;
            }
            if (ia != kNoIndex) etaOutside = cauchyIor(s.materials[ia], lambda.x);
            if (ib != kNoIndex) etaInside = cauchyIor(s.materials[ib], lambda.x);
        }

        // --- Build the BSDF.
        BSDF b;
        b.frame = makeFrame(sf.ns);
        b.ng = sf.ng;
        b.lambda = lambda;
        b.metallic = ms.metallic;
        b.transmission = glass ? m.surface.w : 0.0f;
        b.ior = max(cauchyIor(m, lambda.x), 1.0001f);
        b.eta = etaInside / etaOutside;
        if (abs(b.eta - 1.0f) < 1e-4f) b.eta = 1.0001f;
        b.dispersive = m.film.z > 0.0f;
        b.base = reflectance(s.spectra, ms.base, lambda);
        b.f0 = b.base;
        b.measured = m.extra.y > 0;
        if (b.measured) {
            b.metalN = s.spectra.table(m.extra.y * 2 - 1, lambda);
            b.metalK = s.spectra.table(m.extra.y * 2, lambda);
        }
        b.filmThickness = m.film.x; b.filmIor = m.film.y; b.diffuseRoughness = m.film.w;
        b.coat = m.coat.x; b.coatRoughness = m.coat.y; b.coatIor = max(m.coat.z, 1.0001f);
        b.sheen = maxOf(m.sheen.xyz) > 0.0f ? reflectance(s.spectra, m.sheen.xyz, lambda) : float4(0.0f);
        b.sheenRoughness = m.sheen.w;
        b.subsurface = kUseSubsurface ? m.subsurface.w : 0.0f;
        b.translucency = as_type<float>(m.flags.z);
        // Chlorophyll absorbs less on the way through a leaf than its glossy top suggests.
        if (b.translucency > 0.0f) b.through = reflectance(s.spectra, ms.base * float3(1.35f, 1.45f, 0.55f), lambda);
        b.roughness = max(saturate(ms.roughness), spread * rp.misc.z);
        b.deltaBase = b.roughness < kDeltaRoughness;
        b.deltaCoat = b.coatRoughness < kDeltaRoughness;
        b.coatAlpha = max(sqr(b.coatRoughness), 1e-4f);
        float al = max(sqr(b.roughness), 1e-4f), aspect = sqrt(1.0f - 0.9f * abs(m.coat.w));
        b.alpha = float2(al);
        if (m.coat.w != 0.0f) {
            b.alpha = m.coat.w > 0.0f ? float2(al / aspect, al * aspect) : float2(al * aspect, al / aspect);
            float3 t = sf.tangent - sf.ns * dot(sf.ns, sf.tangent);
            if (dot(t, t) > 1e-12f) { b.frame.t = normalize(t); b.frame.b = cross(sf.ns, b.frame.t); }
        }
        b.wo = b.frame.toLocal(wo);
        prepareBSDF(b, s.albedo);

        // --- Denoiser features from the first non-mirror surface.
        if (!haveFeatures && (!(b.deltaBase && b.pDiffuse < 0.1f) || bounce >= 4)) {
            haveFeatures = true;
            out.albedo = glass ? mix(ms.base, float3(1.0f), 0.5f) : ms.base;
            out.normal = sf.ns;
        }
        if (step == 0) out.depth = h.t;

        // --- Next-event estimation.
        bool scatters = !(b.deltaBase && (b.deltaCoat || b.pCoat <= 0.0f)) || b.pDiffuse > 0.0f;
        float uPick = smp.next1D(); float2 uLight = smp.next2D();
        if (scatters) {
            LightSample l = sampleLight(s, rp, sf.position, uPick, uLight, lambda);
            if (l.valid) {
                float pdf;
                float4 f = evalBSDF(b, l.wi, pdf);
                if (maxOf(f) > 0.0f) {
                    bool above = dot(l.wi, sf.ng) > 0.0f;
                    float3 so = above ? offsetRay(glass ? sf.position : sf.shadowOrigin, sf.ng, eps) : offsetRay(sf.position, -sf.ng, eps);
                    float3 toLight = l.wi; float reach = l.distance;
                    if (reach < kInf * 0.5f) {      // the origin moved, so aim at the sampled point again
                        toLight = sf.position + l.wi * l.distance - so;
                        reach = length(toLight); toLight /= reach;
                    }
                    float4 v = visibility(as, s, weather, rp, smp, so, toLight, reach, lambda, stack.count == 0, l.sun);
                    float4 c = beta * f * l.radiance * v * (misWeight(l.pdf, pdf) / l.pdf);
                    if (bounce == 0) direct += c; else indirect += c;
                }
            }
        }

        // --- Continue the path.
        BSDFSample bs = sampleBSDF(b, smp.next1D(), smp.next2D());
        if (!bs.valid) break;
        beta *= bs.weight;
        if (kUseSubsurface && bs.subsurface) {
            float3 p = sf.position, n = sf.ng;
            float r = maxOf(m.subsurface.xyz);
            float4 radius = r * reflectance(s.spectra, m.subsurface.xyz / max(r, 1e-6f), lambda);
            if (!subsurfaceWalk(as, s, smp, eps, b.base, radius, p, n, beta)) break;
            LightSample l = sampleLight(s, rp, p, smp.next1D(), smp.next2D(), lambda);
            float c = dot(l.wi, n);
            if (l.valid && c > 0.0f) {
                float4 v = visibility(as, s, weather, rp, smp, p, l.wi, l.distance, lambda, stack.count == 0, l.sun);
                float pdf = c * kInvPi;
                float4 e = beta * l.radiance * v * (pdf * misWeight(l.pdf, pdf) / l.pdf);
                if (bounce == 0) direct += e; else indirect += e;
            }
            float3 local = sampleCosine(smp.next2D());
            d = makeFrame(n).toWorld(local);
            o = p; misOrigin = p;
            prevPdf = local.z * kInvPi; prevDelta = false;
            spread = 1.0f;
        } else {
            if (bs.transmitted) {
                if (sf.frontFace) stack.push(materialId); else stack.remove(materialId);
                if (b.dispersive && !monochromatic) { beta = float4(4.0f * beta.x, 0.0f, 0.0f, 0.0f); monochromatic = true; }
            }
            bool above = dot(bs.wi, sf.ng) > 0.0f;
            d = bs.wi;
            o = offsetRay(sf.position, above ? sf.ng : -sf.ng, eps);
            // Light sampling already looked straight through `clearShadows` water, so a path that
            // refracts out of it keeps the weight of the vertex below instead of counting twice.
            // Light sampling used the density of the unrefracted direction, so convert to that.
            if (bs.transmitted && (m.flags.x & kFlagClearShadows) && !prevDelta) {
                prevPdf *= abs(dot(bs.wi, sf.ns)) / max(abs(dot(wo, sf.ns)), 1e-4f);
            } else {
                misOrigin = sf.position;
                prevPdf = bs.pdf; prevDelta = bs.delta;
            }
            spread = max(spread, bs.delta ? 0.0f : bs.roughness);
        }

        if (++bounce >= rp.limits.x) break;
        if (bounce > 2) {
            float q = clamp(mean(beta), 0.05f, 1.0f);
            if (smp.next1D() >= q) break;
            beta /= q;
        }
    }

    float3 cd = spectrumToRGB(s.spectra, direct, lambda, lambdaPdf);
    float3 ci = spectrumToRGB(s.spectra, indirect, lambda, lambdaPdf);
    float limit = rp.lightPick.w;
    if (limit > 0.0f) {
        float m = max(abs(ci.x), max(abs(ci.y), abs(ci.z)));
        if (m > limit) ci *= limit / m;
    }
    out.color = cd + ci;
    if (!all(isfinite(out.color))) out.color = float3(0.0f);
    return out;
}

kernel void pathTrace(constant RenderParams &rp [[buffer(0)]],
                      instance_acceleration_structure as [[buffer(1)]],
                      const device InstanceData *instances [[buffer(2)]],
                      const device Vertex *vertices [[buffer(3)]],
                      const device packed_uint3 *indices [[buffer(4)]],
                      const device MaterialData *materials [[buffer(5)]],
                      const device TextureRef *textures [[buffer(6)]],
                      const device LightTriangle *lights [[buffer(7)]],
                      const device AliasEntry *lightAlias [[buffer(8)]],
                      const device AliasEntry *envAlias [[buffer(9)]],
                      const device packed_float3 *albedoLUT [[buffer(10)]],
                      const device packed_float3 *coefficients [[buffer(11)]],
                      const device float *tables [[buffer(12)]],
                      constant float4 *toRGB [[buffer(13)]],
                      device float4 *evenSamples [[buffer(14)]],
                      device float4 *oddSamples [[buffer(15)]],
                      device float4 *albedoAOV [[buffer(16)]],
                      device float4 *normalAOV [[buffer(17)]],
                      constant uint2 &tileOrigin [[buffer(18)]],
                      texture2d<float> env [[texture(0)]],
                      texture2d<float> clearSky [[texture(1)]],
                      texture2d<float> cloudMap [[texture(2)]],
                      texture3d<float> cloudNoise [[texture(3)]],
                      texture3d<float> cloudLight [[texture(4)]],
                      uint2 tid [[thread_position_in_grid]]) {
    uint2 pixel = tid + tileOrigin;
    if (pixel.x >= rp.frame.x || pixel.y >= rp.frame.y) return;
    Scene s{instances, vertices, indices, materials, textures, lights, lightAlias, envAlias, albedoLUT, env,
            Spectra{coefficients, tables, toRGB[0], toRGB[1], toRGB[2]}};
    Weather weather{clearSky, cloudMap, cloudNoise, cloudLight};
    uint i = pixel.y * rp.frame.x + pixel.x;
    for (uint k = 0; k < rp.limits.w; k++) {
        uint index = rp.frame.z + k;
        PathResult r = tracePath(as, s, weather, rp, pixel, index);
        device float4 *target = (index & 1u) ? oddSamples : evenSamples;
        target[i] += float4(r.color, 1.0f);
        albedoAOV[i] += float4(r.albedo, 1.0f);
        normalAOV[i] += float4(r.normal, r.depth);
    }
}
