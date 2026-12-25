import Foundation
import Kagero
import Metal
import QuartzCore
import simd

/// Owns the renderer on a private thread. The UI only ever posts changes to it.
final class RenderLoop: @unchecked Sendable {
    struct Status: Sendable { var samples = 0; var target = 0; var size = SIMD2<Int>(0, 0); var error: String? }

    let layer = CAMetalLayer()
    var onStatus: (@Sendable (Status) -> Void)?

    private let condition = NSCondition()
    private var pending: [(Renderer) throws -> Void] = []
    private var needsPresent = true, running = true
    private var drawableSize = SIMD2<Int>(960, 600)
    private var lastMotion = Date.distantPast
    // Touched only on the render thread.
    private var camera = Camera(position: Vec3(0, 1, 5), target: Vec3()), development = Development(), denoise = true, target = 4096
    private var base = RenderSettings(), previewScale = 2

    init() {
        layer.device = MTLCreateSystemDefaultDevice()
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = true
        let t = Thread { [self] in main() }
        t.name = "Kagero render loop"; t.qualityOfService = .userInitiated; t.stackSize = 8 << 20
        t.start()
    }

    private func post(_ change: @escaping (Renderer) throws -> Void) {
        condition.lock(); pending.append(change); needsPresent = true; condition.signal(); condition.unlock()
    }
    func load(_ make: @escaping @Sendable () throws -> (Scene, RenderSettings), ready: @escaping @Sendable (Camera) -> Void) {
        post { [self] r in
            let (scene, settings) = try make()
            base = settings; camera = scene.camera
            try r.setSettings(sized(full: true)); try r.load(scene)
            ready(scene.camera)
        }
    }
    func set(camera c: Camera, moving: Bool) {
        condition.lock(); if moving { lastMotion = Date() }; condition.unlock()
        post { [self] r in camera = c; if !moving { try r.setCamera(c) } else { try preview(r) } }
    }
    func set(development d: Development, denoise n: Bool) { post { [self] _ in development = d; denoise = n } }
    func resize(_ size: SIMD2<Int>) {
        condition.lock(); drawableSize = size; condition.unlock()
        post { [self] r in layer.drawableSize = CGSize(width: size.x, height: size.y); try r.setSettings(sized(full: true)) }
    }
    func save(to url: URL, done: @escaping @Sendable (String?) -> Void) {
        post { [self] r in
            do { try r.write(to: url, development, denoise: denoise); done(nil) } catch { done("\(error)") }
        }
    }
    /// Reports the distance along the view axis at a point given in 0...1 coordinates.
    func pick(_ p: Vec2, _ found: @escaping @Sendable (Float) -> Void) {
        post { [self] r in
            let w = r.settings.width, h = r.settings.height
            guard let d = r.distance(x: Int(p.x * Float(w)), y: Int(p.y * Float(h))) else { return }
            let half = camera.sensorWidth * 0.5 / camera.focalLength, x = (p.x * 2 - 1) * half, y = (p.y * 2 - 1) * half * Float(h) / Float(w)
            found(d / sqrtf(1 + x * x + y * y))
        }
    }
    func stop() { condition.lock(); running = false; condition.signal(); condition.unlock() }

    private func sized(full: Bool) -> RenderSettings {
        condition.lock(); let s = drawableSize; condition.unlock()
        return base.with { $0.width = max(s.x / (full ? 1 : previewScale), 16); $0.height = max(s.y / (full ? 1 : previewScale), 16) }
    }
    private func preview(_ r: Renderer) throws {
        let s = sized(full: false)
        if r.settings.width != s.width || r.settings.height != s.height { try r.setSettings(s) }
        try r.setCamera(camera)
    }

    private func main() {
        let renderer: Renderer
        do { renderer = try Renderer(settings: RenderSettings(width: 64, height: 64)) } catch { report(nil, "\(error)"); return }
        var loaded = false, failed: String?
        while true {
            condition.lock()
            while running, pending.isEmpty, !loaded || (renderer.sampleCount >= target && !needsPresent) { condition.wait() }
            guard running else { condition.unlock(); return }
            // Only the newest state matters, but every posted change must still run in order.
            let work = pending; pending = []
            let present = needsPresent; needsPresent = false
            let moving = Date().timeIntervalSince(lastMotion) < 0.25
            condition.unlock()
            autoreleasepool {
                do {
                    for w in work { try w(renderer); if renderer.triangleCount > 0 { loaded = true; failed = nil } }
                    guard loaded else { return }
                    if !moving, renderer.settings.width != sized(full: true).width { try renderer.setSettings(sized(full: true)) }
                    try step(renderer, moving: moving, force: present)
                } catch { failed = "\(error)"; if renderer.triangleCount == 0 { loaded = false } }
            }
            report(renderer, failed)
        }
    }

    private func step(_ r: Renderer, moving: Bool, force: Bool) throws {
        let start = Date()
        if r.sampleCount < target { try r.render(samples: r.sampleCount + (moving || r.sampleCount < 8 ? 1 : 4)) }
        let n = r.sampleCount
        // Denoising costs as much as many samples, so refresh only when the count has doubled.
        let filter = denoise && !moving && n >= 8
        guard !filter || force || n.nonzeroBitCount == 1 || n % 256 == 0 else { return }
        guard let drawable = layer.nextDrawable() else { return }
        try r.drawInteractive(into: drawable.texture, samples: 0, development, denoise: filter, present: drawable)
        if moving {     // keep orbiting fluid by trading resolution for speed
            let t = Date().timeIntervalSince(start)
            if t > 0.09 { previewScale = min(previewScale + 1, 6) } else if t < 0.03 { previewScale = max(previewScale - 1, 1) }
        }
    }
    private func report(_ r: Renderer?, _ error: String?) {
        onStatus?(Status(samples: r?.sampleCount ?? 0, target: target, size: SIMD2(r?.settings.width ?? 0, r?.settings.height ?? 0), error: error))
    }
}
