// Kagero — shared types and small math helpers.
//
// Shaders are compiled at run time (see ShaderLibrary.swift): every file in this
// folder is concatenated in name order, so no Xcode or `metal` toolchain is needed.
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

constant float kPi = 3.14159265358979f;
constant float kInvPi = 0.318309886183791f;
constant float kInf = 1e20f;
constant float kOneMinusEps = 0.99999994f;

// MARK: Types mirrored in GPUTypes.swift (their sizes are checked at start-up)

struct Vertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float2 uv;
    packed_float4 tangent;      // w = handedness
};

struct InstanceData {
    float4 toWorld[3];          // rows of the 3x4 object-to-world matrix
    float4 normalToWorld[3];    // rows of the inverse transpose
    uint vertexOffset;
    uint indexOffset;
    uint material;
    uint lightOffset;           // first emissive triangle, or kNoIndex
};

struct MaterialData {
    float4 baseColor;           // rgb, opacity
    float4 emission;            // rgb radiance, alpha cutoff (<0: stochastic)
    float4 surface;             // roughness, metallic, ior, transmission
    float4 coat;                // weight, roughness, ior, anisotropy
    float4 sheen;               // rgb, roughness
    float4 subsurface;          // rgb mean free path, weight
    float4 absorption;          // rgb transmittance after `w` units of travel
    float4 scattering;          // rgb scattering coefficient, phase g
    float4 film;                // thickness (nm), film ior, Cauchy B (um^2), diffuse roughness
    float4 detail;              // normal scale, imperfection, bump strength, pattern scale
    float4 patternColor;        // rgb second colour, pattern parameter
    float4 uvTransform;         // scale.xy, offset.xy
    int4 textures;              // base colour, occlusion/roughness/metallic, normal, emission
    int4 extra;                 // roughness texture, measured metal, pattern, priority
    uint4 flags;                // MaterialFlags, film thickness variation, translucency (float bits), _
    float4 landscape;           // snow line, meadow line (m), texture repeats per metre, relief
};

struct LightTriangle {
    packed_float3 p0; uint material;
    packed_float3 e1; float area;
    packed_float3 e2; float pdf;      // discrete selection probability
};

struct AliasEntry { float threshold; uint alias; float pdf; };

struct RenderParams {
    float4 camPos;              // xyz, lens radius
    float4 camRight;            // xyz, half width at unit distance
    float4 camUp;               // xyz, half height at unit distance
    float4 camForward;          // xyz, focus distance
    float4 lens;                // blades, blade rotation, cat-eye strength, anamorphic squeeze
    uint4 frame;                // width, height, first sample, seed
    uint4 limits;               // max depth, light count, flags, samples this pass
    float4 lightPick;           // P(env), P(sun), P(triangles), indirect clamp
    float4 env;                 // rotation, intensity, visible to camera, max texel (unused)
    uint4 envDist;              // importance map width, height, _, _
    float4 sunDir;              // xyz towards the sun, cos(angular radius)
    float4 sunRadiance;         // rgb, _
    float4 fogMin;              // xyz, phase g
    float4 fogMax;              // xyz, enabled
    float4 fogScatter;          // rgb, _
    float4 fogAbsorb;           // rgb, _
    float4 background;          // rgb, use flat background
    float4 misc;                // ray epsilon scale, filter radius, path regularisation, _
    float4 haze;                // molecular density, aerosol extinction (1/m), aerosol scale height, ground level
    float4 cloudLayer;          // base, top (m), coverage, extinction (1/m)
    float4 cloudDomain;         // size of the repeating weather map (m), offset x, offset z, erosion
    float4 cirrus;              // optical thickness, altitude (m), _, _
    float4 cloudSun;            // irradiance from the sun, _
    float4 cloudSky;            // mean sky radiance, _
    float4 cloudGround;         // mean radiance of the ground, _
};

struct PostParams {
    uint4 size;                 // width, height, tone map, frame seed
    float4 grade;               // exposure multiplier, contrast, saturation, bloom mix
    float4 lens;                // vignette, grain, sharpen, dither levels
    float4 whiteBalance0, whiteBalance1, whiteBalance2;
};

constant uint kNoIndex = 0xffffffffu;
constant uint kFlagThinWalled = 1u;
constant uint kFlagTwoSidedEmission = 2u;
constant uint kFlagHasAlpha = 4u;
constant uint kFlagFlatShading = 8u;
constant uint kFlagClearShadows = 16u;

// Per-scene specialisation: unused features are compiled out of the integrator.
constant bool kUseFog [[function_constant(0)]];
constant bool kUseGlass [[function_constant(1)]];
constant bool kUseSubsurface [[function_constant(2)]];
constant bool kUsePatterns [[function_constant(3)]];
constant bool kUsePassThrough [[function_constant(4)]];
constant bool kUseInteriorScattering [[function_constant(5)]];
constant bool kUseHaze [[function_constant(6)]];
constant bool kUseClouds [[function_constant(7)]];
constant bool kUseLandscape [[function_constant(8)]];
constant bool kUseCutouts [[function_constant(9)]];

struct TextureRef { texture2d<float> tex; };

// MARK: Math

inline float sqr(float x) { return x * x; }
inline float pow5(float x) { float x2 = x * x; return x2 * x2 * x; }
inline float maxOf(float3 v) { return max(v.x, max(v.y, v.z)); }
inline float maxOf(float4 v) { return max(max(v.x, v.y), max(v.z, v.w)); }
inline float mean(float4 v) { return dot(v, float4(0.25f)); }
inline float luminance(float3 c) { return dot(c, float3(0.2126f, 0.7152f, 0.0722f)); }
inline float safeSqrt(float x) { return sqrt(max(x, 0.0f)); }

/// Duff et al. 2017, "Building an Orthonormal Basis, Revisited".
inline void basis(float3 n, thread float3 &t, thread float3 &b) {
    float s = n.z >= 0.0f ? 1.0f : -1.0f;
    float a = -1.0f / (s + n.z);
    float c = n.x * n.y * a;
    t = float3(1.0f + s * n.x * n.x * a, s * c, -s * n.x);
    b = float3(c, s + n.y * n.y * a, -n.y);
}

struct Frame {
    float3 t, b, n;
    float3 toLocal(float3 v) const { return float3(dot(v, t), dot(v, b), dot(v, n)); }
    float3 toWorld(float3 v) const { return v.x * t + v.y * b + v.z * n; }
};
inline Frame makeFrame(float3 n) { Frame f; f.n = n; basis(n, f.t, f.b); return f; }

/// Wächter & Binder, "A Fast and Robust Method for Avoiding Self-Intersection".
inline float3 offsetRay(float3 p, float3 n, float scale) {
    int3 oi = int3(256.0f * scale * n);
    float3 pi = as_type<float3>(as_type<int3>(p) + select(oi, -oi, p < 0.0f));
    return select(pi, p + (scale / 65536.0f) * n, abs(p) < 1.0f / 32.0f);
}
