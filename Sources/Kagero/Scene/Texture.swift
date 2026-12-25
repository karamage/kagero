import CoreGraphics
import Foundation
import ImageIO

/// An image used by materials. Decoding is deferred until the scene is uploaded.
public final class Texture {
    public enum ColorSpace { case sRGB, linear }
    enum Source { case file(URL), data(Data), pixels([UInt8], width: Int, height: Int) }

    let source: Source
    public let colorSpace: ColorSpace

    init(source: Source, colorSpace: ColorSpace) { self.source = source; self.colorSpace = colorSpace }
    public convenience init(contentsOf url: URL, colorSpace: ColorSpace = .sRGB) { self.init(source: .file(url), colorSpace: colorSpace) }
    /// Encoded image data (PNG, JPEG, WebP...).
    public convenience init(data: Data, colorSpace: ColorSpace = .sRGB) { self.init(source: .data(data), colorSpace: colorSpace) }
    /// Tightly packed RGBA8 pixels, top row first.
    public convenience init(rgba8 pixels: [UInt8], width: Int, height: Int, colorSpace: ColorSpace = .sRGB) {
        precondition(pixels.count == width * height * 4, "expected \(width * height * 4) bytes")
        self.init(source: .pixels(pixels, width: width, height: height), colorSpace: colorSpace)
    }

    struct Decoded { var pixels: [UInt8]; var width, height: Int; var hasAlpha: Bool }

    func decode() throws -> Decoded {
        let image: CGImageSource?
        switch source {
        case .pixels(let p, let w, let h):
            return Decoded(pixels: p, width: w, height: h, hasAlpha: stride(from: 3, to: p.count, by: 4).contains { p[$0] < 255 })
        case .file(let url): image = CGImageSourceCreateWithURL(url as CFURL, nil)
        case .data(let data): image = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard let image, let cg = CGImageSourceCreateImageAtIndex(image, 0, nil) else {
            if case .file(let url) = source { throw KageroError.file("cannot decode image \(url.path)") }
            throw KageroError.file("cannot decode embedded image")
        }
        let w = cg.width, h = cg.height
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        // Draw in the image's own RGB space so that the stored code values survive untouched.
        let space = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info) else { return false }
            ctx.setBlendMode(.copy)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw KageroError.file("cannot convert image to RGBA") }
        if alpha {      // undo premultiplication
            pixels.withUnsafeMutableBufferPointer { p in
                for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] > 0 && p[i + 3] < 255 {
                    let a = Int(p[i + 3])
                    for c in 0..<3 { p[i + c] = UInt8(min(255, (Int(p[i + c]) * 255 + a / 2) / a)) }
                }
            }
        }
        return Decoded(pixels: pixels, width: w, height: h, hasAlpha: alpha)
    }
}
