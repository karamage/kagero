// Low-discrepancy sampling: padded 2D Sobol' points with hash-based Owen scrambling
// (Burley 2020), plus the usual warps.

inline uint hash32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    return x ^ (x >> 16);
}
inline uint hashCombine(uint a, uint b) { return hash32(a ^ (b + 0x9e3779b9u + (a << 6) + (a >> 2))); }

/// Laine-Karras style permutation. Works on bit-reversed input, so the callers below
/// arrange for the reversals to cancel out.
inline uint laineKarras(uint x, uint seed) {
    x += seed;
    x ^= x * 0x6c50b47cu;
    x ^= x * 0xb82f1e52u;
    x ^= x * 0xc7afe638u;
    x ^= x * 0x8d22f6e6u;
    return x;
}

/// Second Sobol' dimension before bit reversal. Its generator is the Pascal matrix
/// mod 2, i.e. a superset-XOR transform, which needs five steps instead of a 32-entry loop.
inline uint sobolPascal(uint v) {
    v ^= (v & 0xaaaaaaaau) >> 1;
    v ^= (v & 0xccccccccu) >> 2;
    v ^= (v & 0xf0f0f0f0u) >> 4;
    v ^= (v & 0xff00ff00u) >> 8;
    v ^= v >> 16;
    return v;
}

inline float unitFloat(uint v) { return min(float(v) * 2.3283064365386963e-10f, kOneMinusEps); }

struct Sampler {
    uint seed, index, dim;
    uint rng;   // independent PCG stream for unbounded-length walks

    float2 next2D() thread {
        uint s = hashCombine(seed, dim++);
        uint i = reverse_bits(laineKarras(reverse_bits(index), s));
        uint x = reverse_bits(laineKarras(i, hash32(s ^ 0x51633e2du)));
        uint y = reverse_bits(laineKarras(sobolPascal(i), hash32(s ^ 0x68bc21ebu)));
        return float2(unitFloat(x), unitFloat(y));
    }
    float next1D() thread {
        uint s = hashCombine(seed, dim++);
        uint i = reverse_bits(laineKarras(reverse_bits(index), s));
        return unitFloat(reverse_bits(laineKarras(i, hash32(s ^ 0x51633e2du))));
    }
    float random() thread {
        rng = rng * 747796405u + 2891336453u;
        uint w = ((rng >> ((rng >> 28) + 4u)) ^ rng) * 277803737u;
        return unitFloat((w >> 22) ^ w);
    }
    float2 random2() thread { float a = random(); return float2(a, random()); }
};

inline Sampler makeSampler(uint2 pixel, uint index, uint seed) {
    Sampler s;
    s.seed = hashCombine(hashCombine(pixel.x, pixel.y), seed);
    s.index = index;
    s.dim = 0;
    s.rng = hashCombine(s.seed, index ^ 0xa511e9b3u);
    return s;
}

inline float2 sampleDisk(float2 u) {
    float2 o = 2.0f * u - 1.0f;
    if (o.x == 0.0f && o.y == 0.0f) return float2(0.0f);
    float r, phi;
    if (abs(o.x) > abs(o.y)) { r = o.x; phi = (kPi / 4.0f) * (o.y / o.x); }
    else { r = o.y; phi = kPi / 2.0f - (kPi / 4.0f) * (o.x / o.y); }
    return r * float2(cos(phi), sin(phi));
}
inline float3 sampleCosine(float2 u) {
    float2 d = sampleDisk(u);
    return float3(d, safeSqrt(1.0f - dot(d, d)));
}
inline float3 sampleSphere(float2 u) {
    float z = 1.0f - 2.0f * u.x, r = safeSqrt(1.0f - z * z), phi = 2.0f * kPi * u.y;
    return float3(r * cos(phi), r * sin(phi), z);
}
inline float3 sampleCone(float2 u, float cosMax) {
    float z = 1.0f - u.x * (1.0f - cosMax), r = safeSqrt(1.0f - z * z), phi = 2.0f * kPi * u.y;
    return float3(r * cos(phi), r * sin(phi), z);
}
/// Uniform point in a regular polygon with `blades` sides (or a disk below three).
inline float2 sampleAperture(float2 u, float blades, float rotation) {
    if (blades < 3.0f) return sampleDisk(u);
    float s = u.x * blades, k = floor(s);
    float a = sqrt(s - k);
    float b1 = u.y * a;
    float t0 = rotation + 2.0f * kPi * k / blades, t1 = rotation + 2.0f * kPi * (k + 1.0f) / blades;
    return (a - b1) * float2(cos(t0), sin(t0)) + b1 * float2(cos(t1), sin(t1));
}
/// Inverse CDF of a Gaussian-like (Blackman-Harris) pixel filter via a raised-cosine fit.
inline float2 samplePixelFilter(float2 u, float radius) {
    float r = min(sqrt(-2.0f * log(max(1.0f - u.x, 1e-6f))) * 0.40f, 1.5f);
    float phi = 2.0f * kPi * u.y;
    return radius * r * float2(cos(phi), sin(phi));
}

inline float misWeight(float a, float b) {
    float a2 = a * a, b2 = b * b;
    return a2 > 0.0f ? a2 / (a2 + b2) : 0.0f;
}

inline uint sampleAlias(const device AliasEntry *table, uint n, float u) {
    float x = u * float(n);
    uint i = min(uint(x), n - 1);
    return (x - float(i)) < table[i].threshold ? i : table[i].alias;
}

// MARK: Phase functions

inline float phaseHG(float c, float g) {
    float d = 1.0f + g * g - 2.0f * g * c;
    return (1.0f - g * g) / (4.0f * kPi * d * sqrt(max(d, 1e-7f)));
}
inline float3 sampleHG(float3 w, float g, float2 u) {     // w: propagation direction
    float c = 1.0f - 2.0f * u.x;
    if (abs(g) > 1e-3f) { float q = (1.0f - g * g) / (1.0f - g + 2.0f * g * u.x); c = (1.0f + g * g - q * q) / (2.0f * g); }
    float s = safeSqrt(1.0f - c * c), phi = 2.0f * kPi * u.y;
    return makeFrame(w).toWorld(float3(s * cos(phi), s * sin(phi), c));
}
