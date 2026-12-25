// Spectral rendering: each path carries four wavelengths (hero-wavelength sampling,
// Wilkie et al. 2014). RGB inputs are upsampled to smooth spectra with the sigmoid
// polynomials of Jakob & Hanika 2019; the coefficient table is fitted on the GPU at start-up.

constant int kSpecRes = 32;
constant int kSpectraCount = 48;            // 360...830 nm, 10 nm apart
constant float kLambdaMin = 360.0f, kLambdaMax = 830.0f;

inline float asymGauss(float x, float mu, float s1, float s2) {
    float t = (x - mu) / (x < mu ? s1 : s2);
    return exp(-0.5f * t * t);
}
/// Multi-lobe fit of the CIE 1931 observer (Wyman, Sloan & Shirley 2013).
inline float3 cieXYZ(float l) {
    return float3(
        1.056f * asymGauss(l, 599.8f, 37.9f, 31.0f) + 0.362f * asymGauss(l, 442.0f, 16.0f, 26.7f)
            - 0.065f * asymGauss(l, 501.1f, 20.4f, 26.2f),
        0.821f * asymGauss(l, 568.8f, 46.9f, 40.5f) + 0.286f * asymGauss(l, 530.9f, 16.3f, 31.1f),
        1.217f * asymGauss(l, 437.0f, 11.8f, 36.0f) + 0.681f * asymGauss(l, 459.0f, 26.0f, 13.8f));
}

inline float4 sampleWavelengths(float u, thread float4 &pdf) {
    float4 v = fract(u + float4(0.0f, 0.25f, 0.5f, 0.75f));
    float4 l = 538.0f - 138.888889f * atanh(0.85691062f - 1.82750197f * v);
    float4 c = cosh(0.0072f * (l - 538.0f));
    pdf = 0.0039398042f / (c * c);
    return clamp(l, kLambdaMin, kLambdaMax);
}

struct Spectra {
    const device packed_float3 *coefficients;   // 3 * res^3
    const device float *tables;                 // rows of kSpectraCount: D65, then metal n / k pairs
    float4 matrixRow0, matrixRow1, matrixRow2;  // XYZ -> linear sRGB, for this observer fit

    float4 table(int row, float4 lambda) const thread {
        float4 x = clamp((lambda - kLambdaMin) * 0.1f, 0.0f, float(kSpectraCount - 1) - 1e-3f);
        int4 i = int4(x);
        float4 f = x - float4(i);
        const device float *t = tables + row * kSpectraCount;
        float4 a(t[i.x], t[i.y], t[i.z], t[i.w]);
        float4 b(t[i.x + 1], t[i.y + 1], t[i.z + 1], t[i.w + 1]);
        return mix(a, b, f);
    }
};

inline float smoothstepInv(float y) {   // inverse of x*x*(3-2x)
    return 0.5f - sin(asin(clamp(1.0f - 2.0f * y, -1.0f, 1.0f)) / 3.0f);
}
/// The table is warped twice with smoothstep to resolve very dark and very bright colours.
inline float specScale(int k) {
    float x = float(k) / float(kSpecRes - 1);
    x = x * x * (3.0f - 2.0f * x);
    return x * x * (3.0f - 2.0f * x);
}

inline float4 evalSigmoid(float3 c, float4 lambda) {
    float4 t = (lambda - 595.0f) * (1.0f / 235.0f);     // 360...830 nm -> -1...1
    float4 x = (c.x * t + c.y) * t + c.z;
    return 0.5f + x / (2.0f * sqrt(1.0f + x * x));
}

/// Reflectance spectrum for a linear sRGB colour in [0, 1].
inline float4 reflectance(thread const Spectra &sp, float3 rgb, float4 lambda) {
    rgb = saturate(rgb);
    float lo = min(rgb.x, min(rgb.y, rgb.z)), z = maxOf(rgb);
    if (z - lo < 1e-4f) return float4(z);       // greys are exactly flat
    int l = rgb.x >= rgb.y ? (rgb.x >= rgb.z ? 0 : 2) : (rgb.y >= rgb.z ? 1 : 2);
    float scale = float(kSpecRes - 1);
    float x = rgb[(l + 1) % 3] / z * scale, y = rgb[(l + 2) % 3] / z * scale;
    float w = smoothstepInv(smoothstepInv(z)) * scale;
    int xi = clamp(int(x), 0, kSpecRes - 2), yi = clamp(int(y), 0, kSpecRes - 2), zi = clamp(int(w), 0, kSpecRes - 2);
    float fx = x - xi, fy = y - yi;
    float z0 = specScale(zi), z1 = specScale(zi + 1);
    float fz = saturate((z - z0) / (z1 - z0));
    int base = ((l * kSpecRes + zi) * kSpecRes + yi) * kSpecRes + xi;
    const device packed_float3 *c = sp.coefficients + base;
    int dy = kSpecRes, dz = kSpecRes * kSpecRes;
    float3 a = mix(mix(float3(c[0]), float3(c[1]), fx), mix(float3(c[dy]), float3(c[dy + 1]), fx), fy);
    float3 b = mix(mix(float3(c[dz]), float3(c[dz + 1]), fx), mix(float3(c[dz + dy]), float3(c[dz + dy + 1]), fx), fy);
    return evalSigmoid(mix(a, b, fz), lambda);
}
/// Unbounded non-negative RGB quantity (coefficients, scale factors).
inline float4 unboundedSpectrum(thread const Spectra &sp, float3 rgb, float4 lambda) {
    float m = 2.0f * maxOf(rgb);
    return m > 0.0f ? m * reflectance(sp, rgb / m, lambda) : float4(0.0f);
}
/// Emitted radiance: RGB (1,1,1) maps to D65.
inline float4 illuminant(thread const Spectra &sp, float3 rgb, float4 lambda) {
    return maxOf(rgb) > 0.0f ? unboundedSpectrum(sp, rgb, lambda) * sp.table(0, lambda) : float4(0.0f);
}

/// Radiometric samples -> linear sRGB. The tables are normalised so that D65 has Y = 1.
inline float3 spectrumToRGB(thread const Spectra &sp, float4 radiance, float4 lambda, float4 pdf) {
    float4 w = radiance / pdf * 0.25f;
    float3 xyz = w.x * cieXYZ(lambda.x) + w.y * cieXYZ(lambda.y) + w.z * cieXYZ(lambda.z) + w.w * cieXYZ(lambda.w);
    return float3(dot(sp.matrixRow0.xyz, xyz), dot(sp.matrixRow1.xyz, xyz), dot(sp.matrixRow2.xyz, xyz));
}
