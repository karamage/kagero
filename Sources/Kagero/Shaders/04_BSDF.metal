// The Kagero surface model: coat over a mixture of metal, dielectric-over-diffuse and glass,
// with sheen, thin film, random-walk subsurface and measured metals.
// All values returned by eval/sample already include the cosine term.

constant float kDeltaRoughness = 0.025f;   // smoother than this is treated as a perfect mirror

struct Surface {
    float3 position, ng, ns;        // both normals face the viewer
    float3 tangent;
    float2 uv;
    bool frontFace;
    float3 shadowOrigin;            // terminator-corrected origin for diffuse shadow rays
};

struct BSDF {
    Frame frame;
    float3 ng;
    float4 base, sheen;
    float4 metalN, metalK, f0;
    bool measured;
    float metallic, transmission, coat, subsurface, translucency;
    float4 through;                 // colour of light passing through a leaf
    float roughness, coatRoughness, sheenRoughness, diffuseRoughness;
    float2 alpha;
    float coatAlpha;
    float ior;                      // absolute index at the hero wavelength (opaque lobes, film base)
    float coatIor;
    float eta;                      // glass: transmitted / incident at the hero wavelength
    float filmThickness, filmIor;
    bool dispersive, deltaBase, deltaCoat;
    // directional quantities for the current wo
    float3 wo;
    float baseScale;                // energy left under the coat and sheen
    float4 metalComp;
    float specComp, diffuseScale;
    // lobe probabilities
    float pCoat, pMetal, pSpec, pGlass, pDiffuse;
    float4 lambda;
};

struct BSDFSample {
    float3 wi;
    float4 weight;                  // f * cos / pdf
    float pdf;
    bool delta, transmitted, subsurface, valid;
    float roughness;
};

inline float4 metalFresnel(thread const BSDF &b, float c) {
    if (b.filmThickness > 0.0f && !b.measured) {
        // Treat the film as modulating the metal's Schlick reflectance.
        float4 film = fresnelThinFilm(c, b.filmIor, 2.5f, b.filmThickness, b.lambda);
        return saturate(fresnelSchlick(c, b.f0) * (0.35f + 1.9f * film));
    }
    return b.measured ? fresnelConductor(c, b.metalN, b.metalK) * b.base : fresnelSchlick(c, b.f0);
}
inline float4 specularFresnel(thread const BSDF &b, float c) {
    return b.filmThickness > 0.0f ? fresnelThinFilm(c, b.filmIor, b.ior, b.filmThickness, b.lambda)
                                  : float4(fresnelDielectric(c, b.ior));
}

/// Energy-preserving Oren-Nayar (Portsmouth, Kutz & Hill 2024), multiplied by cos(wi).
inline float eonAlbedo(float mu, float r) {
    float m = 1.0f - mu;
    float g = m * (0.0571085289f + m * (0.491881867f + m * (-0.332181442f + m * 0.0714429953f)));
    return (1.0f + r * g) / (1.0f + (0.5f - 2.0f / (3.0f * kPi)) * r);
}
inline float4 diffuseLobe(float4 rho, float r, float3 wo, float3 wi) {
    if (r <= 0.0f) return rho * (kInvPi * wi.z);
    const float c1 = 0.5f - 2.0f / (3.0f * kPi), c2 = 2.0f / 3.0f - 28.0f / (15.0f * kPi);
    float s = dot(wi, wo) - wi.z * wo.z;
    float st = s > 0.0f ? s / max(wi.z, wo.z) : s;
    float af = 1.0f / (1.0f + c1 * r);
    float4 single = rho * (kInvPi * af * (1.0f + r * st));
    float eo = eonAlbedo(wo.z, r), ei = eonAlbedo(wi.z, r), avg = af * (1.0f + c2 * r);
    float4 rhoMs = rho * rho * avg / (1.0f - rho * (1.0f - avg));
    float4 multi = rhoMs * (kInvPi * max(1e-7f, 1.0f - eo) * max(1e-7f, 1.0f - ei) / max(1e-7f, 1.0f - avg));
    return (single + multi) * wi.z;
}

/// Computes the view-dependent energy terms and lobe selection probabilities.
inline void prepareBSDF(thread BSDF &b, const device packed_float3 *albedo) {
    float co = max(b.wo.z, 1e-4f);
    float3 e = albedoTable(albedo, co, b.roughness);
    float ess = max(e.x + e.y, 1e-3f), lost = 1.0f / ess - 1.0f;

    float4 mf0 = b.measured ? metalFresnel(b, 1.0f) : b.f0;
    b.metalComp = 1.0f + mf0 * lost;
    float r0 = sqr((b.ior - 1.0f) / (b.ior + 1.0f));
    b.specComp = 1.0f + r0 * lost;
    float specE = saturate((r0 * e.x + e.y) * b.specComp);
    if (b.filmThickness > 0.0f) specE = saturate(mean(fresnelThinFilm(co, b.filmIor, b.ior, b.filmThickness, b.lambda)));
    b.diffuseScale = 1.0f - specE;

    float coatE = 0.0f;
    if (b.coat > 0.0f) {
        float3 ec = albedoTable(albedo, co, b.coatRoughness);
        float c0 = sqr((b.coatIor - 1.0f) / (b.coatIor + 1.0f));
        coatE = b.deltaCoat ? fresnelDielectric(co, b.coatIor) : c0 * ec.x + ec.y;
    }
    float sheenE = albedoTable(albedo, co, b.sheenRoughness).z;
    b.baseScale = (1.0f - b.coat * coatE) * (1.0f - maxOf(b.sheen) * sheenE);

    float opaque = (1.0f - b.metallic) * (1.0f - b.transmission);
    b.pCoat = b.coat * coatE;
    b.pMetal = b.baseScale * b.metallic * mean(mf0);
    b.pSpec = b.baseScale * opaque * specE;
    b.pGlass = b.baseScale * (1.0f - b.metallic) * b.transmission;
    b.pDiffuse = b.baseScale * opaque * b.diffuseScale * mean(b.base) + (1.0f - b.coat * coatE) * mean(b.sheen) * sheenE;
    if (opaque > 0.0f) b.pDiffuse = max(b.pDiffuse, 0.05f);
    float sum = b.pCoat + b.pMetal + b.pSpec + b.pGlass + b.pDiffuse;
    if (sum <= 0.0f) { b.pMetal = 1.0f; sum = 1.0f; }
    float inv = 1.0f / sum;
    b.pCoat *= inv; b.pMetal *= inv; b.pSpec *= inv; b.pGlass *= inv; b.pDiffuse *= inv;
}

/// Sum of every non-delta lobe. `wi` is in the local frame.
inline float4 evalLocal(thread const BSDF &b, float3 wi, thread float &pdf) {
    pdf = 0.0f;
    float4 f(0.0f);
    float3 wo = b.wo;
    if (wo.z <= 1e-5f || abs(wi.z) <= 1e-5f) return f;

    if (wi.z > 0.0f) {
        float3 h = normalize(wo + wi);
        float c = saturate(dot(wo, h));
        if (b.pCoat > 0.0f && !b.deltaCoat) {
            float2 a(b.coatAlpha);
            float D = ggxD(h, a);
            f += b.coat * fresnelDielectric(c, b.coatIor) * D * ggxG2(wo, wi, a) / (4.0f * wo.z);
            pdf += b.pCoat * pdfVNDF(wo, h, a) / (4.0f * max(c, 1e-6f));
        }
        float opaque = (1.0f - b.metallic) * (1.0f - b.transmission);
        if (!b.deltaBase && b.pMetal + b.pSpec + b.pGlass > 0.0f) {
            float lobe = ggxD(h, b.alpha) * ggxG2(wo, wi, b.alpha) / (4.0f * wo.z) * b.baseScale;
            float pG = 0.0f;
            if (b.metallic > 0.0f) f += b.metallic * metalFresnel(b, c) * b.metalComp * lobe;
            if (opaque > 0.0f) f += opaque * specularFresnel(b, c) * b.specComp * lobe;
            if (b.pGlass > 0.0f) {
                float F = fresnelDielectric(c, b.eta);
                f += (1.0f - b.metallic) * b.transmission * F * lobe;
                pG = b.pGlass * F;
            }
            pdf += (b.pMetal + b.pSpec + pG) * pdfVNDF(wo, h, b.alpha) / (4.0f * max(c, 1e-6f));
        }
        if (b.pDiffuse > 0.0f) {
            if (opaque > 0.0f)
                f += opaque * b.baseScale * b.diffuseScale * (1.0f - b.subsurface) * (1.0f - b.translucency) * diffuseLobe(b.base, b.diffuseRoughness, wo, wi);
            if (maxOf(b.sheen) > 0.0f) f += b.sheen * sheenLobe(wo, wi, b.sheenRoughness) * wi.z;
            pdf += b.pDiffuse * (1.0f - b.subsurface) * (1.0f - b.translucency) * wi.z * kInvPi;
        }
    } else if (b.translucency > 0.0f) {
        float opaque = (1.0f - b.metallic) * (1.0f - b.transmission);
        f = opaque * b.baseScale * b.diffuseScale * (1.0f - b.subsurface) * b.translucency * b.through * (-wi.z * kInvPi);
        pdf = b.pDiffuse * (1.0f - b.subsurface) * b.translucency * -wi.z * kInvPi;
    } else if (b.pGlass > 0.0f && !b.deltaBase) {
        float3 h = normalize(wo + wi * b.eta);
        if (h.z < 0.0f) h = -h;
        float co = dot(wo, h), ci = dot(wi, h);
        if (co <= 0.0f || ci >= 0.0f) return f;
        float F = fresnelDielectric(co, b.eta);
        float d = ci + co / b.eta;
        float jac = -ci / max(d * d, 1e-12f);
        float D = ggxD(h, b.alpha);
        // Radiance is compressed into a narrower cone inside the denser medium, hence 1 / eta^2.
        f = (1.0f - b.metallic) * b.transmission * b.baseScale * b.base * (1.0f - F) * D * ggxG2(wo, wi, b.alpha) * co * jac / (wo.z * sqr(b.eta));
        pdf = b.pGlass * (1.0f - F) * pdfVNDF(wo, h, b.alpha) * jac;
    }
    return f;
}

inline float4 evalBSDF(thread const BSDF &b, float3 wiWorld, thread float &pdf) {
    float3 wi = b.frame.toLocal(wiWorld);
    // Reject directions where shading and geometric normals disagree (light leaks).
    if (wi.z * dot(wiWorld, b.ng) <= 0.0f) { pdf = 0.0f; return float4(0.0f); }
    return evalLocal(b, wi, pdf);
}

inline BSDFSample sampleBSDF(thread const BSDF &b, float uLobe, float2 u) {
    BSDFSample s;
    s.valid = false; s.delta = false; s.transmitted = false; s.subsurface = false;
    s.pdf = 0.0f; s.weight = float4(0.0f); s.wi = float3(0.0f, 0.0f, 1.0f);
    s.roughness = 1.0f;
    float3 wo = b.wo, wi;
    float opaque = (1.0f - b.metallic) * (1.0f - b.transmission);

    float x = uLobe;
    if (x < b.pCoat) {
        s.roughness = b.coatRoughness;
        if (b.deltaCoat) {
            wi = float3(-wo.xy, wo.z);
            s.delta = true; s.pdf = b.pCoat;
            s.weight = float4(b.coat * fresnelDielectric(wo.z, b.coatIor) / b.pCoat);
        } else {
            wi = reflect(-wo, sampleVNDF(wo, float2(b.coatAlpha), u));
        }
    } else if ((x -= b.pCoat) < b.pMetal + b.pSpec) {
        s.roughness = b.roughness;
        if (b.deltaBase) {
            wi = float3(-wo.xy, wo.z);
            s.delta = true;
            bool metal = x < b.pMetal;
            s.pdf = metal ? b.pMetal : b.pSpec;
            s.weight = b.baseScale / s.pdf * (metal ? b.metallic * metalFresnel(b, wo.z) : opaque * specularFresnel(b, wo.z));
        } else {
            wi = reflect(-wo, sampleVNDF(wo, b.alpha, u));
        }
    } else if ((x -= b.pMetal + b.pSpec) < b.pGlass) {
        s.roughness = b.roughness;
        float3 h = b.deltaBase ? float3(0.0f, 0.0f, 1.0f) : sampleVNDF(wo, b.alpha, u);
        float c = dot(wo, h);
        float F = fresnelDielectric(c, b.eta);
        bool reflected = x / b.pGlass < F;
        if (reflected) wi = reflect(-wo, h);
        else {
            wi = refract(-wo, h, 1.0f / b.eta);
            if (wi.z >= 0.0f) return s;
        }
        s.transmitted = !reflected;
        if (b.deltaBase) {
            s.delta = true;
            s.pdf = b.pGlass * (reflected ? F : 1.0f - F);
            s.weight = (1.0f - b.metallic) * b.transmission * b.baseScale / b.pGlass * (reflected ? float4(1.0f) : b.base / sqr(b.eta));
        }
    } else {
        // Diffuse, sheen and subsurface share this branch.
        float v = saturate((x - b.pGlass) / max(b.pDiffuse, 1e-6f));
        if (v < b.subsurface) {
            s.subsurface = true; s.valid = true;
            s.weight = float4(opaque * b.baseScale * b.diffuseScale / b.pDiffuse);
            return s;
        }
        wi = sampleCosine(u);
        if ((v - b.subsurface) / max(1.0f - b.subsurface, 1e-6f) < b.translucency) wi.z = -wi.z;
    }

    s.wi = b.frame.toWorld(wi);
    if (wi.z * dot(s.wi, b.ng) <= 0.0f || abs(wi.z) < 1e-5f) return s;
    if (!s.delta) {
        float pdf;
        float4 f = evalLocal(b, wi, pdf);
        if (!(pdf > 1e-9f)) return s;
        s.pdf = pdf;
        s.weight = f / pdf;
    }
    s.valid = true;
    return s;
}
