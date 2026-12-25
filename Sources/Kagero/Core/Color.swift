import Foundation
import simd

/// Linear sRGB (Rec. 709 primaries, D65 white).
public typealias RGB = SIMD3<Float>

public extension SIMD3 where Scalar == Float {
    /// A colour from an sRGB hex code such as `0xC8553D`.
    static func srgb(_ hex: UInt32) -> RGB {
        func channel(_ shift: UInt32) -> Float {
            let c = Float((hex >> shift) & 255) / 255
            return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
        }
        return RGB(channel(16), channel(8), channel(0))
    }
    static func gray(_ v: Float) -> RGB { RGB(repeating: v) }

    /// Chromaticity of a black body, normalised to unit luminance.
    static func blackbody(_ kelvin: Float) -> RGB {
        var xyz = SIMD3<Double>(repeating: 0)
        for l in stride(from: 360.0, through: 830.0, by: 5) {
            let um: Double = l * 1e-3, exponent: Double = 14388 / (um * Double(kelvin))
            let planck: Double = 1 / (pow(um, 5) * (exp(exponent) - 1))
            xyz += SpectralData.observer(l) * planck
        }
        let rgb = SpectralData.xyzToRGB * (xyz / xyz.y)
        return simd_max(RGB(Float(rgb.x), Float(rgb.y), Float(rgb.z)), RGB(repeating: 0))
    }
}

func luminance(_ c: RGB) -> Float { simd_dot(c, RGB(0.2126, 0.7152, 0.0722)) }

enum ColorScience {
    /// Bradford adaptation in linear sRGB that renders light of the given temperature as neutral.
    static func whiteBalance(kelvin: Float) -> simd_double3x3 {
        let source = SpectralData.rgbToXYZ * SIMD3<Double>(RGB.blackbody(kelvin)), target = SpectralData.rgbToXYZ * SIMD3<Double>(1, 1, 1)
        let bradford = simd_double3x3(rows: [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]])
        let a = bradford * source, b = bradford * target
        let cat = bradford.inverse * simd_double3x3(diagonal: b / a) * bradford
        return SpectralData.xyzToRGB * cat * SpectralData.rgbToXYZ
    }
}
