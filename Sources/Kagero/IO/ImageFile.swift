import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// Floating-point RGBA image, top row first.
public struct FloatImage {
    public var width, height: Int
    public var pixels: [Vec4]
    public init(width: Int, height: Int, pixels: [Vec4]) {
        precondition(pixels.count == width * height)
        self.width = width; self.height = height; self.pixels = pixels
    }
    public subscript(x: Int, y: Int) -> Vec4 { get { pixels[y * width + x] } set { pixels[y * width + x] = newValue } }
}

public enum ImageFile {
    /// Reads Radiance .hdr natively and anything else (EXR included) through ImageIO, as linear sRGB.
    public static func readLinear(_ url: URL) throws -> FloatImage {
        if ["hdr", "rgbe", "pic"].contains(url.pathExtension.lowercased()) { return try readRadiance(Data(contentsOf: url), name: url.lastPathComponent) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldAllowFloat: true] as CFDictionary),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary) else {
            throw KageroError.file("cannot decode \(url.path)")
        }
        let w = cg.width, h = cg.height
        var pixels = [Vec4](repeating: Vec4(), count: w * h)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                      space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, bitmapInfo: info) else { return false }
            ctx.setBlendMode(.copy)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw KageroError.file("cannot convert \(url.path) to float") }
        return FloatImage(width: w, height: h, pixels: pixels)
    }

    static func readRadiance(_ data: Data, name: String) throws -> FloatImage {
        let bytes = [UInt8](data)
        func fail(_ why: String) -> KageroError { .file("\(name): \(why)") }
        var pos = 0
        func line() -> String? {
            guard let end = bytes[pos...].firstIndex(of: 10) else { return nil }
            defer { pos = end + 1 }
            return String(decoding: bytes[pos..<end], as: UTF8.self)
        }
        guard let magic = line(), magic.hasPrefix("#?") else { throw fail("not a Radiance file") }
        while let l = line(), !l.isEmpty {
            if l.hasPrefix("FORMAT="), !l.contains("32-bit_rle_rgbe") { throw fail("unsupported format \(l)") }
        }
        guard let parts = line()?.split(separator: " "), parts.count == 4, parts[0] == "-Y", parts[2] == "+X",
              let h = Int(parts[1]), let w = Int(parts[3]), w > 0, h > 0, w <= 32768, h <= 32768 else { throw fail("unsupported orientation or size") }

        let scale: [Float] = (0..<256).map { $0 == 0 ? 0 : ldexpf(1, $0 - 136) }
        var out = [Vec4](repeating: Vec4(0, 0, 0, 1), count: w * h)
        var row = [UInt8](repeating: 0, count: w * 4)
        for y in 0..<h {
            guard pos + 4 <= bytes.count else { throw fail("truncated") }
            if w >= 8, w < 32768, bytes[pos] == 2, bytes[pos + 1] == 2, Int(bytes[pos + 2]) << 8 | Int(bytes[pos + 3]) == w {
                pos += 4
                for c in 0..<4 {
                    var x = 0
                    while x < w {
                        guard pos + 1 < bytes.count else { throw fail("truncated") }
                        let n = Int(bytes[pos]); pos += 1
                        if n > 128 {
                            guard n - 128 <= w - x else { throw fail("corrupt run length") }
                            let v = bytes[pos]; pos += 1
                            for _ in 0..<(n - 128) { row[x * 4 + c] = v; x += 1 }
                        } else {
                            guard n > 0, n <= w - x, pos + n <= bytes.count else { throw fail("corrupt run length") }
                            for _ in 0..<n { row[x * 4 + c] = bytes[pos]; pos += 1; x += 1 }
                        }
                    }
                }
            } else {
                guard pos + w * 4 <= bytes.count else { throw fail("truncated") }
                for k in 0..<w * 4 { row[k] = bytes[pos + k] }
                pos += w * 4
            }
            for x in 0..<w {
                let s = scale[Int(row[x * 4 + 3])]
                out[y * w + x] = Vec4(Float(row[x * 4]) * s, Float(row[x * 4 + 1]) * s, Float(row[x * 4 + 2]) * s, 1)
            }
        }
        return FloatImage(width: w, height: h, pixels: out)
    }

    /// Writes scene-linear data as OpenEXR.
    public static func writeEXR(_ image: FloatImage, to url: URL) throws {
        let data = image.pixels.withUnsafeBytes { Data($0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: image.width * 16,
                               space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, bitmapInfo: info, provider: provider,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw KageroError.file("cannot build EXR image") }
        try write(cg, type: "com.ilm.openexr-image", to: url, quality: nil)
    }

    /// Writes display-encoded sRGB values: PNG (8 or 16 bit), JPEG or TIFF according to the extension.
    public static func writeDisplay(_ image: FloatImage, to url: URL, sixteenBit: Bool = false, quality: Double = 0.93) throws {
        let ext = url.pathExtension.lowercased()
        let types = ["png": UTType.png, "jpg": .jpeg, "jpeg": .jpeg, "tif": .tiff, "tiff": .tiff]
        guard let type = types[ext] else { throw KageroError.file("unsupported image extension .\(ext) (use png, jpg, tiff or exr)") }
        guard let cg = displayImage(image, sixteenBit: sixteenBit && type != .jpeg) else { throw KageroError.file("cannot build image") }
        try write(cg, type: type.identifier, to: url, quality: type == .jpeg ? quality : nil)
    }

    public static func displayImage(_ image: FloatImage, sixteenBit: Bool = false) -> CGImage? {
        let w = image.width, h = image.height, space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data: Data, bits: Int
        var info = CGImageAlphaInfo.noneSkipLast.rawValue
        if sixteenBit {
            bits = 16; info |= CGBitmapInfo.byteOrder16Little.rawValue
            data = image.pixels.map { SIMD4<UInt16>(simd_clamp($0, Vec4(), Vec4(repeating: 1)) * 65535, rounding: .toNearestOrEven) }.withUnsafeBytes { Data($0) }
        } else {
            bits = 8
            data = image.pixels.map { SIMD4<UInt8>(simd_clamp($0, Vec4(), Vec4(repeating: 1)) * 255, rounding: .toNearestOrEven) }.withUnsafeBytes { Data($0) }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: w * bits / 2, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func write(_ cg: CGImage, type: String, to url: URL, quality: Double?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { throw KageroError.file("cannot write \(url.path)") }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(dst, cg, options)
        guard CGImageDestinationFinalize(dst) else { throw KageroError.file("cannot write \(url.path)") }
    }
}
