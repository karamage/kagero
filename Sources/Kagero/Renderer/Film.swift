import Foundation
import Metal
import simd

/// Sample accumulation buffers and everything that happens after tracing.
final class Film {
    let width, height: Int
    let even, odd, albedo, normal: MTLBuffer
    private let resolved: MTLBuffer
    private let device: MTLDevice
    private var scratch: [MTLBuffer] = []
    private var bloomLevels: [MTLTexture] = [], bloomTargets: [MTLTexture] = []

    init(device: MTLDevice, width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { throw KageroError.scene("invalid image size \(width)x\(height)") }
        self.device = device; self.width = width; self.height = height
        func make(_ label: String) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: width * height * 16, options: .storageModeShared) else { throw KageroError.gpu("film does not fit in memory") }
            b.label = label
            return b
        }
        even = try make("even samples"); odd = try make("odd samples"); albedo = try make("albedo"); normal = try make("normal"); resolved = try make("resolved")
    }

    private var grid: MTLSize { MTLSize(width: width, height: height, depth: 1) }

    func clear(_ cb: MTLCommandBuffer) {
        let e = cb.makeBlitCommandEncoder()!
        for b in [even, odd, albedo, normal] { e.fill(buffer: b, range: 0..<b.length, value: 0) }
        e.endEncoding()
    }

    func read(_ b: MTLBuffer) -> FloatImage {
        let p = UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: Vec4.self), count: width * height)
        return FloatImage(width: width, height: height, pixels: Array(p))
    }

    func resolve(_ layer: Renderer.Layer, denoise: Bool, queue: MTLCommandQueue, shaders: ShaderLibrary) throws -> MTLBuffer {
        var size = SIMD2<UInt32>(UInt32(width), UInt32(height))
        if layer != .beauty {
            let p = try shaders.pipeline("resolveFeature")
            var mode: UInt32 = layer == .albedo ? 0 : (layer == .normal ? 1 : 2)
            try queue.run { cb in
                cb.compute(p, grid) { e in
                    e.setBytes(&size, length: 8, index: 0); e.setBuffer(layer == .albedo ? albedo : normal, offset: 0, index: 1)
                    e.setBuffer(albedo, offset: 0, index: 2); e.setBytes(&mode, length: 4, index: 3); e.setBuffer(resolved, offset: 0, index: 4)
                }
            }
            return resolved
        }
        // The denoiser needs both half buffers.
        if denoise, odd.contents().load(fromByteOffset: 12, as: Float.self) > 0 { try runDenoiser(queue, shaders); return resolved }
        let p = try shaders.pipeline("resolveSamples")
        try queue.run { cb in
            cb.compute(p, grid) { e in
                e.setBytes(&size, length: 8, index: 0)
                for (i, b) in [even, odd, resolved].enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
            }
        }
        return resolved
    }

    private func runDenoiser(_ queue: MTLCommandQueue, _ shaders: ShaderLibrary) throws {
        if scratch.isEmpty {
            scratch = try (0..<4).map { _ in
                guard let b = device.makeBuffer(length: width * height * 16, options: .storageModePrivate) else { throw KageroError.gpu("denoiser does not fit in memory") }
                return b
            }
        }
        var p = DenoiseParams()
        p.size = SIMD2(UInt32(width), UInt32(height))
        let length = MemoryLayout<DenoiseParams>.stride
        let prepare = try shaders.pipeline("denoisePrepare"), variance = try shaders.pipeline("denoiseVariance"), nlm = try shaders.pipeline("denoiseNLM")
        try queue.run { cb in
            cb.compute(prepare, grid) { e in
                e.setBytes(&p, length: length, index: 0)
                for (i, b) in ([even, odd, albedo, normal] + scratch).enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
            }
            cb.compute(variance, grid) { e in e.setBytes(&p, length: length, index: 0); e.setBuffer(scratch[0], offset: 0, index: 1); e.setBuffer(scratch[1], offset: 0, index: 2) }
        }
        let rows = max(65536 / width, 8)
        for y in stride(from: 0, to: height, by: rows) {
            var origin = SIMD2<UInt32>(0, UInt32(y))
            try queue.run { cb in
                cb.compute(nlm, MTLSize(width: width, height: min(rows, height - y), depth: 1)) { e in
                    e.setBytes(&p, length: length, index: 0)
                    for (i, b) in (scratch + [resolved]).enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
                    e.setBytes(&origin, length: 8, index: 6)
                }
            }
        }
    }

    /// Centre-weighted log-average metering that ignores the darkest and brightest tails.
    func exposure(_ e: Development.Exposure, _ linear: MTLBuffer) -> Float {
        switch e {
        case .manual(let ev): return exp2f(ev)
        case .auto(let compensation):
            let p = linear.contents().assumingMemoryBound(to: Vec4.self), step = max(width / 160, 1)
            var values: [(Float, Float)] = []
            for y in stride(from: 0, to: height, by: step) { for x in stride(from: 0, to: width, by: step) {
                let c = p[y * width + x], l = luminance(RGB(c.x, c.y, c.z))
                guard l > 1e-7, l.isFinite else { continue }
                let d = Vec2(Float(x) / Float(width) - 0.5, Float(y) / Float(height) - 0.5)
                values.append((log2f(l), expf(-simd_length_squared(d) * 5)))
            } }
            guard !values.isEmpty else { return exp2f(compensation) }
            values.sort { $0.0 < $1.0 }
            let mid = values[values.count * 15 / 100..<max(values.count * 95 / 100, values.count * 15 / 100 + 1)]
            let sum = mid.reduce(into: (Float(0), Float(0))) { $0.0 += $1.0 * $1.1; $0.1 += $1.1 }
            return 0.18 / exp2f(sum.0 / sum.1) * exp2f(compensation)
        }
    }

    private func makeBloomTextures() throws {
        guard bloomLevels.isEmpty else { return }
        var w = max(width / 2, 1), h = max(height / 2, 1)
        for level in 0..<8 {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
            guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d) else { throw KageroError.gpu("cannot allocate glare textures") }
            bloomLevels.append(a); bloomTargets.append(b)
            if level > 0, min(w, h) <= 4 { break }
            w = max(w / 2, 1); h = max(h / 2, 1)
        }
    }

    func develop(_ cb: MTLCommandBuffer, linear: MTLBuffer, into target: MTLTexture, _ d: Development, exposure: Float, shaders: ShaderLibrary) throws {
        try makeBloomTextures()
        var size = SIMD2<UInt32>(UInt32(width), UInt32(height))
        func extent(_ t: MTLTexture) -> MTLSize { MTLSize(width: t.width, height: t.height, depth: 1) }
        if d.bloom > 0 {
            let extract = try shaders.pipeline("bloomExtract"), down = try shaders.pipeline("bloomDown"), up = try shaders.pipeline("bloomUp")
            cb.compute(extract, extent(bloomLevels[0])) { e in e.setBytes(&size, length: 8, index: 0); e.setBuffer(linear, offset: 0, index: 1); e.setTexture(bloomLevels[0], index: 0) }
            for i in 1..<bloomLevels.count {
                cb.compute(down, extent(bloomLevels[i])) { e in e.setTexture(bloomLevels[i - 1], index: 0); e.setTexture(bloomLevels[i], index: 1) }
            }
            for i in stride(from: bloomLevels.count - 2, through: 0, by: -1) {
                var spread: Float = 0.72
                cb.compute(up, extent(bloomLevels[i])) { e in
                    e.setTexture(i == bloomLevels.count - 2 ? bloomLevels[i + 1] : bloomTargets[i + 1], index: 0)
                    e.setTexture(bloomLevels[i], index: 1); e.setTexture(bloomTargets[i], index: 2); e.setBytes(&spread, length: 4, index: 0)
                }
            }
        }
        var p = PostParams()
        p.size = SIMD4(UInt32(width), UInt32(height), UInt32(d.toneMap.rawValue), 7)
        p.grade = Vec4(exposure, d.contrast, d.saturation, d.bloom)
        p.lens = Vec4(d.vignette, d.grain, d.sharpening, 255)
        if let k = d.whiteBalance {
            let m = ColorScience.whiteBalance(kelvin: k).transpose
            func row(_ c: SIMD3<Double>) -> Vec4 { Vec4(Float(c.x), Float(c.y), Float(c.z), 0) }
            p.whiteBalance = (row(m.columns.0), row(m.columns.1), row(m.columns.2))
        }
        cb.compute(try shaders.pipeline("develop"), extent(target)) { e in
            e.setBytes(&p, length: MemoryLayout<PostParams>.stride, index: 0); e.setBuffer(linear, offset: 0, index: 1)
            e.setTexture(bloomTargets[0], index: 0); e.setTexture(target, index: 1)
        }
    }
}
