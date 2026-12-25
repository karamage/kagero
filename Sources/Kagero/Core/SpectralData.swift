import Foundation
import simd

/// Metals with tabulated complex refractive indices.
public enum MeasuredMetal: Int, CaseIterable, Sendable {
    case gold = 1, silver, copper, aluminium, brass
}

/// Colorimetric and optical constants, resampled to 360...830 nm in 10 nm steps for the GPU.
enum SpectralData {
    static let wavelengths = stride(from: 360.0, through: 830.0, by: 10.0).map { $0 }

    /// Multi-lobe fit of the CIE 1931 observer (Wyman, Sloan & Shirley 2013). Must match `cieXYZ` in the shaders.
    static func observer(_ l: Double) -> SIMD3<Double> {
        func g(_ mu: Double, _ a: Double, _ b: Double) -> Double { let t = (l - mu) / (l < mu ? a : b); return exp(-0.5 * t * t) }
        return SIMD3(1.056 * g(599.8, 37.9, 31.0) + 0.362 * g(442.0, 16.0, 26.7) - 0.065 * g(501.1, 20.4, 26.2),
                     0.821 * g(568.8, 46.9, 40.5) + 0.286 * g(530.9, 16.3, 31.1),
                     1.217 * g(437.0, 11.8, 36.0) + 0.681 * g(459.0, 26.0, 13.8))
    }

    /// CIE standard illuminant D65.
    private static let d65Raw: [Double] = [
        46.6383, 52.0891, 49.9755, 54.6482, 82.7549, 91.486, 93.4318, 86.6823, 104.865, 117.008, 117.812, 114.861,
        115.923, 108.811, 109.354, 107.802, 104.79, 107.689, 104.405, 104.046, 100, 96.3342, 95.788, 88.6856,
        90.0062, 89.5991, 87.6987, 83.2886, 83.6992, 80.0268, 80.2146, 82.2778, 78.2842, 69.7213, 71.6091, 74.349,
        61.604, 69.8856, 75.087, 63.5927, 46.4182, 66.8054, 63.3828, 64.304, 59.4519, 51.959, 57.4406, 60.3125,
    ]

    private static func lookup(_ row: [Double], _ l: Double) -> Double {
        let x = min(max((l - 360) / 10, 0), Double(row.count - 1) - 1e-9), i = Int(x)
        return row[i] + (row[i + 1] - row[i]) * (x - Double(i))
    }

    /// D65 scaled so that its luminance under the fitted observer is exactly one.
    static let d65: [Double] = {
        var y = 0.0
        for l in stride(from: 360.5, to: 830, by: 1) { y += observer(l).y * lookup(d65Raw, l) }
        return d65Raw.map { $0 / y }
    }()

    static let whiteXYZ: SIMD3<Double> = {
        var w = SIMD3<Double>(repeating: 0)
        for l in stride(from: 360.5, to: 830, by: 1) { w += observer(l) * lookup(d65, l) }
        return w
    }()

    /// Built from the sRGB primaries and *our* D65 white, so a white reflector renders as exactly (1, 1, 1).
    static let rgbToXYZ: simd_double3x3 = {
        func xyz(_ x: Double, _ y: Double) -> SIMD3<Double> { SIMD3(x / y, 1, (1 - x - y) / y) }
        let p = simd_double3x3(xyz(0.64, 0.33), xyz(0.30, 0.60), xyz(0.15, 0.06))
        return p * simd_double3x3(diagonal: p.inverse * whiteXYZ)
    }()
    static let xyzToRGB = rgbToXYZ.inverse
    static var matrixRows: [Vec4] {
        let t = xyzToRGB.transpose
        return [t.columns.0, t.columns.1, t.columns.2].map { Vec4(Float($0.x), Float($0.y), Float($0.z), 0) }
    }

    /// Quadrature for the spectral upsampling fit: rgb response per wavelength, and normalised wavelength.
    static var fitBasis: [Vec4] {
        stride(from: 362.5, to: 830.0, by: 5).map { l in
            let c = xyzToRGB * (observer(l) * lookup(d65, l) * 5)
            return Vec4(Float(c.x), Float(c.y), Float(c.z), Float((l - 595) / 235))
        }
    }

    private struct Metal { let nm, n, k: [Double] }

    // Gold, silver and copper: Johnson & Christy 1972. Aluminium: Rakić 1995 (rounded).
    // Brass: approximate values for a 70/30 Cu-Zn alloy.
    private static let jcWavelengths: [Double] = [354, 368, 381, 397, 413, 431, 451, 471, 496, 521, 549, 582, 617, 660, 705, 756, 821]
    private static let metals: [Metal] = [
        Metal(nm: jcWavelengths,
              n: [1.50, 1.48, 1.46, 1.47, 1.46, 1.45, 1.38, 1.31, 1.04, 0.62, 0.43, 0.29, 0.21, 0.14, 0.13, 0.14, 0.16],
              k: [1.866, 1.895, 1.933, 1.952, 1.958, 1.948, 1.914, 1.849, 1.833, 2.081, 2.455, 2.863, 3.272, 3.697, 4.103, 4.542, 5.083]),
        Metal(nm: jcWavelengths,
              n: [0.10, 0.07, 0.05, 0.05, 0.05, 0.04, 0.04, 0.05, 0.05, 0.05, 0.06, 0.05, 0.06, 0.05, 0.04, 0.03, 0.04],
              k: [1.419, 1.657, 1.864, 2.070, 2.275, 2.462, 2.657, 2.869, 3.093, 3.324, 3.586, 3.858, 4.152, 4.483, 4.838, 5.242, 5.727]),
        Metal(nm: jcWavelengths,
              n: [1.28, 1.27, 1.25, 1.24, 1.22, 1.20, 1.17, 1.15, 1.13, 1.12, 1.02, 0.70, 0.30, 0.22, 0.21, 0.24, 0.26],
              k: [1.88, 1.95, 2.045, 2.13, 2.207, 2.304, 2.397, 2.500, 2.564, 2.600, 2.577, 2.704, 3.205, 3.747, 4.205, 4.665, 5.180]),
        Metal(nm: [350, 400, 450, 500, 550, 600, 650, 700, 750, 800, 850],
              n: [0.37, 0.49, 0.62, 0.77, 0.96, 1.20, 1.47, 1.83, 2.40, 2.80, 2.61],
              k: [4.25, 4.86, 5.48, 6.08, 6.69, 7.26, 7.79, 8.31, 8.62, 8.45, 8.22]),
        Metal(nm: [350, 400, 450, 500, 550, 600, 650, 700, 750, 800, 850],
              n: [1.50, 1.47, 1.42, 0.98, 0.58, 0.45, 0.44, 0.45, 0.48, 0.52, 0.56],
              k: [1.75, 1.83, 1.87, 2.05, 2.72, 3.25, 3.70, 4.10, 4.50, 4.90, 5.30]),
    ]

    /// Row 0: D65. Rows 2m-1 and 2m: n and k of `MeasuredMetal` m.
    static var tables: [Float] {
        var out = d65.map { Float($0) }
        for m in metals {
            for values in [m.n, m.k] {
                for l in wavelengths {
                    let i = max(1, min(m.nm.firstIndex { $0 >= l } ?? m.nm.count - 1, m.nm.count - 1))
                    let t = min(max((l - m.nm[i - 1]) / (m.nm[i] - m.nm[i - 1]), 0), 1)
                    out.append(Float(values[i - 1] + (values[i] - values[i - 1]) * t))
                }
            }
        }
        return out
    }
}
