import Foundation
import Metal
import simd

public struct RenderSettings {
    public var width = 1280
    public var height = 720
    /// Maximum number of scattering events per path.
    public var maxDepth = 16
    /// Limits the brightness of a single indirect sample to suppress fireflies. Zero is unbiased.
    public var indirectClamp: Float = 20
    /// Blurs materials seen through rough bounces so that caustics converge. Zero is unbiased.
    public var pathRegularization: Float = 0
    /// Pixel filter radius in units of the default (Gaussian, sigma 0.4 px).
    public var filterRadius: Float = 1
    public var seed: UInt32 = 0
    public init(width: Int = 1280, height: Int = 720) { self.width = width; self.height = height }
    public func with(_ change: (inout RenderSettings) -> Void) -> RenderSettings { var s = self; change(&s); return s }
}

public enum ToneMap: Int, CaseIterable, Sendable { case agx = 0, agxPunchy, aces, neutral, none }

/// The darkroom: how scene-linear light becomes a picture.
public struct Development {
    public enum Exposure: Equatable, Sendable {
        /// Metered from the image, then shifted by the given number of stops.
        case auto(Float)
        /// Fixed multiplier of 2^ev.
        case manual(Float)
    }
    public var exposure: Exposure = .auto(0)
    public var toneMap: ToneMap = .agx
    public var contrast: Float = 1
    public var saturation: Float = 1
    /// Temperature in kelvin that should render as neutral white.
    public var whiteBalance: Float?
    /// Fraction of light scattered inside the lens.
    public var bloom: Float = 0.03
    public var vignette: Float = 0.5
    public var grain: Float = 0
    public var sharpening: Float = 0
    public init() {}
    public func with(_ change: (inout Development) -> Void) -> Development { var d = self; change(&d); return d }
}

public struct RenderProgress {
    public let samples: Int, target: Int
    public let elapsed: TimeInterval
}

/// Progressive spectral path tracer. Not thread-safe; use one instance per thread.
public final class Renderer {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let shaders: ShaderLibrary
    let shared: SharedTables

    public private(set) var settings: RenderSettings
    public private(set) var sampleCount = 0
    private var gpuScene: GPUScene?
    private var camera: Camera?
    private var fog: Fog?
    private var background: RGB?
    private var film: Film

    public init(device: MTLDevice? = nil, settings: RenderSettings = RenderSettings()) throws {
        guard let d = device ?? MTLCreateSystemDefaultDevice() else { throw KageroError.noDevice }
        guard d.supportsRaytracing else { throw KageroError.unsupportedDevice(d.name) }
        guard let q = d.makeCommandQueue() else { throw KageroError.gpu("cannot create command queue") }
        self.device = d; queue = q; self.settings = settings
        shaders = try ShaderLibrary(device: d)
        shared = try SharedTables(device: d, queue: q, shaders: shaders)
        film = try Film(device: d, width: settings.width, height: settings.height)
    }

    /// Uploads a scene and clears the film.
    public func load(_ scene: Scene) throws {
        let s = try GPUScene(scene, device: device, queue: queue, shaders: shaders)
        gpuScene = s; camera = scene.camera; fog = scene.fog; background = scene.environment.background
        try reset()
    }
    /// Moves the camera without re-uploading geometry.
    public func setCamera(_ c: Camera) throws { camera = c; try reset() }
    public func setEnvironment(_ e: Environment) throws { try gpuScene?.loadEnvironment(e); background = e.background; try reset() }
    public func setSettings(_ s: RenderSettings) throws {
        if s.width != settings.width || s.height != settings.height { film = try Film(device: device, width: s.width, height: s.height) }
        settings = s
        try reset()
    }
    public func reset() throws {
        sampleCount = 0
        try queue.run { film.clear($0) }
    }

    public var triangleCount: Int { gpuScene?.triangleCount ?? 0 }

    // MARK: Tracing

    private func parameters(firstSample: Int, samples: Int) throws -> (RenderParams, GPUScene) {
        guard let s = gpuScene, let camera else { throw KageroError.scene("no scene loaded") }
        var p = RenderParams()
        camera.write(to: &p, width: settings.width, height: settings.height)
        p.frame = SIMD4(UInt32(settings.width), UInt32(settings.height), UInt32(firstSample), settings.seed)
        p.limits = SIMD4(UInt32(max(settings.maxDepth, 1)), UInt32(s.lightCount), 0, UInt32(samples))
        var pick = Vec3(s.hasEnvironmentLight ? 1 : 0, s.sun != nil ? 1 : 0, s.lightCount > 0 ? 1 : 0)
        pick /= max(simd_reduce_add(pick), 1)
        p.lightPick = Vec4(pick, settings.indirectClamp)
        p.env = Vec4(s.envRotation, s.hasEnvironmentLight ? s.envIntensity : 0, 1, 0)
        p.envDist = SIMD4(UInt32(s.envSize.x), UInt32(s.envSize.y), 0, 0)
        if let sun = s.sun { p.sunDir = Vec4(sun.direction, sun.cosRadius); p.sunRadiance = Vec4(sun.radiance, 0) }
        if let f = fog {
            p.fogMin = Vec4(f.bounds.min, f.anisotropy); p.fogMax = Vec4(f.bounds.max, 1)
            p.fogScatter = Vec4(f.scattering, 0); p.fogAbsorb = Vec4(f.absorption, 0)
        }
        let w = s.weather
        p.haze = w.haze; p.cloudLayer = w.cloudLayer; p.cloudDomain = w.cloudDomain; p.cirrus = w.cirrus
        p.cloudSun = w.cloudSun; p.cloudSky = w.cloudSky; p.cloudGround = w.cloudGround
        if let b = background { p.background = Vec4(b, 1) }
        p.misc = Vec4(1, settings.filterRadius, settings.pathRegularization, 0)
        return (p, s)
    }

    /// Encodes `samples` samples per pixel for the given band of rows.
    private func encode(_ cb: MTLCommandBuffer, firstSample: Int, samples: Int, rows: Range<Int>) throws {
        var (p, s) = try parameters(firstSample: firstSample, samples: samples)
        var origin = SIMD2<UInt32>(0, UInt32(rows.lowerBound))
        let pipeline = try shaders.pipeline("pathTrace", features: [fog != nil] + s.features)
        cb.compute(pipeline, MTLSize(width: settings.width, height: rows.count, depth: 1)) { e in
            e.setBytes(&p, length: MemoryLayout<RenderParams>.stride, index: 0)
            e.setAccelerationStructure(s.accelerationStructure, bufferIndex: 1)
            for (i, b) in [s.instances, s.vertices, s.indices, s.materials, s.textureTable, s.lights, s.lightAlias, s.envAlias!,
                           shared.albedo, shared.coefficients, shared.tables, shared.toRGB, film.even, film.odd, film.albedo, film.normal].enumerated() {
                e.setBuffer(b, offset: 0, index: i + 2)
            }
            e.setBytes(&origin, length: 8, index: 18)
            e.setTexture(s.envTexture, index: 0)
            for (i, t) in s.weatherTextures.enumerated() { e.setTexture(t, index: i + 1) }
            e.useResources(s.allBottomLevels, usage: .read)
            if !s.allTextures.isEmpty { e.useResources(s.allTextures, usage: .read) }
        }
    }

    /// Renders until the film holds `samples` samples per pixel. Work is split into command
    /// buffers of roughly a tenth of a second so that the desktop stays responsive.
    /// Return `false` from `progress` to stop early.
    public func render(samples target: Int, progress: ((RenderProgress) -> Bool)? = nil) throws {
        let start = Date(), h = settings.height, budget = 0.12
        var costPerRow = 0.0        // seconds per row per sample
        while sampleCount < target {
            let frameCost = costPerRow * Double(h)
            let spp = frameCost > 0 ? min(max(Int(budget / frameCost), 1), min(64, target - sampleCount)) : 1
            let rows = frameCost > budget ? max(Int(budget / costPerRow), 8) : (frameCost > 0 ? h : max(h / 8, 8))
            var spent = 0.0, y = 0
            while y < h {
                let band = y..<min(y + rows, h)
                spent += try queue.run { try encode($0, firstSample: sampleCount, samples: spp, rows: band) }
                y = band.upperBound
            }
            costPerRow = spent / Double(h * spp)
            sampleCount += spp
            if let progress, !progress(RenderProgress(samples: sampleCount, target: target, elapsed: Date().timeIntervalSince(start))) { return }
        }
    }

    // MARK: Output

    public enum Layer: Sendable { case beauty, albedo, normal, depth }

    /// Scene-linear pixels, optionally denoised.
    public func linearImage(_ layer: Layer = .beauty, denoise: Bool = false) throws -> FloatImage {
        let b = try film.resolve(layer, denoise: denoise, queue: queue, shaders: shaders)
        return film.read(b)
    }

    /// Runs the full development pipeline and returns display-encoded sRGB pixels.
    public func develop(_ d: Development = Development(), denoise: Bool = false) throws -> FloatImage {
        let linear = try film.resolve(.beauty, denoise: denoise, queue: queue, shaders: shaders)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: film.width, height: film.height, mipmapped: false)
        desc.usage = .shaderWrite; desc.storageMode = .shared
        guard let t = device.makeTexture(descriptor: desc) else { throw KageroError.gpu("cannot allocate output") }
        let exposure = film.exposure(d.exposure, linear)
        try queue.run { try film.develop($0, linear: linear, into: t, d, exposure: exposure, shaders: shaders) }
        var out = FloatImage(width: film.width, height: film.height, pixels: [Vec4](repeating: Vec4(), count: film.width * film.height))
        out.pixels.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: film.width * 16, from: MTLRegionMake2D(0, 0, film.width, film.height), mipmapLevel: 0) }
        return out
    }

    /// Distance from the camera to whatever is visible at a pixel, for click-to-focus. `nil` for the sky.
    public func distance(x: Int, y: Int) -> Float? {
        guard (0..<film.width).contains(x), (0..<film.height).contains(y) else { return nil }
        let i = (y * film.width + x) * 16
        let sum = film.normal.contents().load(fromByteOffset: i, as: Vec4.self).w, n = film.albedo.contents().load(fromByteOffset: i, as: Vec4.self).w
        return n > 0 && sum > 0 ? sum / n : nil
    }

    /// Traces one interactive step and develops straight into a texture such as a drawable.
    public func drawInteractive(into texture: MTLTexture, samples: Int, _ d: Development, denoise: Bool, present: MTLDrawable?) throws {
        if samples > 0 {
            try queue.run { try encode($0, firstSample: sampleCount, samples: samples, rows: 0..<settings.height) }
            sampleCount += samples
        }
        let linear = try film.resolve(.beauty, denoise: denoise, queue: queue, shaders: shaders)
        let exposure = film.exposure(d.exposure, linear)
        try queue.run { cb in
            try film.develop(cb, linear: linear, into: texture, d, exposure: exposure, shaders: shaders)
            if let present { cb.present(present) }
        }
    }

    /// Saves to PNG, JPEG or TIFF (developed) or EXR (scene-linear), chosen by extension.
    public func write(to url: URL, _ d: Development = Development(), denoise: Bool = false, sixteenBit: Bool = false) throws {
        if url.pathExtension.lowercased() == "exr" { try ImageFile.writeEXR(linearImage(denoise: denoise), to: url) }
        else { try ImageFile.writeDisplay(develop(d, denoise: denoise), to: url, sixteenBit: sixteenBit) }
    }
}
