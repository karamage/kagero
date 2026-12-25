import Foundation
import Kagero
import KageroGallery
import simd

let usage = """
kagero — a spectral path tracer for Apple GPUs

USAGE
  kagero render <scene | model file> [options]
  kagero list                     Show the built-in scenes
  kagero info <model file>        Describe a model
  kagero bench                    Measure throughput on this machine

  Models can be glTF, GLB, OBJ, USD, USDZ, PLY, STL or Alembic.

OPTIONS
  -o, --output <file>       png, jpg, tiff or exr             [renders/<name>.png]
  -s, --size <WxH>          Image size                        [1280x720]
  -n, --spp <count>         Samples per pixel                 [256]
  -d, --denoise             Filter remaining noise
      --time <seconds>      Stop early after this long
      --exposure <stops>    Exposure compensation
      --tonemap <name>      agx, punchy, aces, neutral, none
      --white-balance <K>   Temperature rendered as neutral
      --bloom <0...1>       Lens glare amount
      --depth <count>       Maximum path length
      --clamp <value>       Indirect clamp, 0 = unbiased
      --layer <name>        beauty, albedo, normal, depth
      --16bit               16 bits per channel for PNG / TIFF

  For model files
      --hdri <file>         .hdr or .exr environment          [procedural sky]
      --rotate-env <deg>    Turn the environment
      --azimuth <deg>       Camera angle around the model     [35]
      --elevation <deg>     Camera angle above the horizon    [18]
      --focal <mm>          Focal length                      [70]
      --fstop <n>           Aperture                          [pinhole]
      --floor               Stand the model on a neutral floor
"""

struct CLIError: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

struct Options {
    private var values: [String: String] = [:]
    private(set) var positional: [String] = []
    private static let aliases = ["-o": "--output", "-s": "--size", "-n": "--spp", "-d": "--denoise"]
    private static let switches: Set = ["--denoise", "--16bit", "--floor"]
    private static let known: Set = ["--output", "--size", "--spp", "--time", "--exposure", "--tonemap", "--white-balance", "--bloom", "--depth", "--clamp", "--layer",
                                     "--hdri", "--rotate-env", "--azimuth", "--elevation", "--focal", "--fstop"]
    init(_ args: [String]) throws {
        var i = 0
        while i < args.count {
            let a = Options.aliases[args[i]] ?? args[i]
            if Options.switches.contains(a) { values[a] = "1" }
            else if Options.known.contains(a) {
                guard i + 1 < args.count else { throw CLIError("\(a) needs a value") }
                i += 1; values[a] = args[i]
            } else if a.hasPrefix("-") { throw CLIError("unknown option \(a)") }
            else { positional.append(a) }
            i += 1
        }
    }
    func string(_ k: String) -> String? { values[k] }
    func flag(_ k: String) -> Bool { values[k] != nil }
    func float(_ k: String) throws -> Float? {
        guard let v = values[k] else { return nil }
        guard let f = Float(v), f.isFinite else { throw CLIError("\(k): '\(v)' is not a number") }
        return f
    }
    func int(_ k: String, min: Int = 1) throws -> Int? {
        guard let v = values[k] else { return nil }
        guard let n = Int(v), n >= min else { throw CLIError("\(k): expected a whole number of at least \(min), got '\(v)'") }
        return n
    }
}

func say(_ s: String, terminator: String = "\n") { FileHandle.standardError.write(Data((s + terminator).utf8)) }

func modelScene(_ path: String, _ o: Options) throws -> Scene {
    let model = try Model(contentsOf: URL(fileURLWithPath: path)).grounded(), size = model.bounds.radius
    let environment: Environment = try o.string("--hdri").map { .hdri(URL(fileURLWithPath: $0), rotation: try o.float("--rotate-env") ?? 0) } ?? .sky(Sky(sunElevation: 40, sunAzimuth: 140))
    let scene = Scene { model; environment }
    scene.frame(azimuth: try o.float("--azimuth") ?? 35, elevation: try o.float("--elevation") ?? 18, focalLength: try o.float("--focal") ?? 70, fStop: try o.float("--fstop") ?? .infinity)
    if o.flag("--floor") { scene.objects.append(Object(.disk(radius: size * 60), .matte(.gray(0.45)))) }
    return scene
}

func render(_ o: Options) throws {
    guard let target = o.positional.first else { throw CLIError("render needs a scene name or a model file; try 'kagero list'") }
    var settings = RenderSettings(width: 1280, height: 720), dev = Development()
    if let s = o.string("--size") {
        let p = s.lowercased().split(separator: "x").compactMap { Int($0) }
        guard p.count == 2, p.allSatisfy({ (1...16384).contains($0) }) else { throw CLIError("--size expects something like 1920x1080") }
        settings.width = p[0]; settings.height = p[1]
    }
    // Reject a bad destination before spending minutes on the image.
    let name = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
    let output = URL(fileURLWithPath: o.string("--output") ?? "renders/\(name).png")
    guard ["png", "jpg", "jpeg", "tif", "tiff", "exr"].contains(output.pathExtension.lowercased()) else { throw CLIError("--output must end in png, jpg, tiff or exr") }

    let start = Date(), scene: Scene
    if let g = Gallery.scene(named: target) {
        dev = g.development; settings.maxDepth = g.maxDepth; settings.indirectClamp = g.indirectClamp
        scene = try g.make()
    } else if FileManager.default.fileExists(atPath: target) { scene = try modelScene(target, o) }
    else { throw CLIError("'\(target)' is neither a built-in scene nor a file") }

    if let d = try o.int("--depth") { settings.maxDepth = d }
    if let c = try o.float("--clamp") { settings.indirectClamp = c }
    if let e = try o.float("--exposure") {
        switch dev.exposure { case .auto(let b): dev.exposure = .auto(b + e); case .manual(let b): dev.exposure = .manual(b + e) }
    }
    if let b = try o.float("--bloom") { dev.bloom = b }
    if let k = try o.float("--white-balance") { dev.whiteBalance = k }
    if let t = o.string("--tonemap") {
        let names: [String: ToneMap] = ["agx": .agx, "punchy": .agxPunchy, "aces": .aces, "neutral": .neutral, "none": .none]
        guard let m = names[t] else { throw CLIError("unknown tone map '\(t)'") }
        dev.toneMap = m
    }

    let renderer = try Renderer(settings: settings)
    try renderer.load(scene)
    say("\(renderer.device.name) · \(renderer.triangleCount) triangles · \(settings.width)x\(settings.height) · ready in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    let samples = try o.int("--spp") ?? 256, limit = try o.float("--time").map(Double.init) ?? .infinity, interactive = isatty(2) == 1
    try renderer.render(samples: samples) { p in
        if interactive {
            let rate = Double(p.samples) / max(p.elapsed, 1e-3)
            say("\r\u{1B}[K  \(p.samples)/\(samples) spp · \(String(format: "%.1f", rate)) spp/s · \(Int(Double(samples - p.samples) / rate)) s left", terminator: "")
        }
        return p.elapsed < limit
    }
    if interactive { say("") }

    if let l = o.string("--layer"), l != "beauty" {
        let layers: [String: Renderer.Layer] = ["albedo": .albedo, "normal": .normal, "depth": .depth]
        guard let layer = layers[l] else { throw CLIError("unknown layer '\(l)'") }
        let image = try renderer.linearImage(layer)
        if output.pathExtension.lowercased() == "exr" { try ImageFile.writeEXR(image, to: output) } else { try ImageFile.writeDisplay(image, to: output) }
    } else { try renderer.write(to: output, dev, denoise: o.flag("--denoise"), sixteenBit: o.flag("--16bit")) }
    say("\(output.path) · \(renderer.sampleCount) spp · \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
}

func info(_ path: String) throws {
    let m = try Model(contentsOf: URL(fileURLWithPath: path)), b = m.bounds
    print("\(m.objects.count) objects, \(m.objects.reduce(0) { $0 + $1.mesh.triangleCount }) triangles")
    print(String(format: "bounds (%.3f %.3f %.3f) ... (%.3f %.3f %.3f)", b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z))
    for (i, o) in m.objects.enumerated() {
        let b = Model([o]).bounds, c = b.center, s = b.size
        print(String(format: "%3d  %7d tris  centre (%.3f %.3f %.3f)  size (%.3f %.3f %.3f)  transmission %.0f", i, o.mesh.triangleCount, c.x, c.y, c.z, s.x, s.y, s.z, o.material.transmission))
    }
}

func bench() throws {
    let renderer = try Renderer(settings: RenderSettings(width: 1280, height: 720))
    print("\(renderer.device.name), 1280x720")
    for g in Gallery.all where !g.needsAssets {
        try renderer.setSettings(renderer.settings.with { $0.maxDepth = g.maxDepth })
        try renderer.load(g.make())
        try renderer.render(samples: 2)                         // warm-up, also calibrates the batch size
        let first = renderer.sampleCount, t = Date()
        try renderer.render(samples: 4096) { _ in Date().timeIntervalSince(t) < 5 }
        let rate = Double(renderer.sampleCount - first) / Date().timeIntervalSince(t)
        print(g.name.padding(toLength: 16, withPad: " ", startingAt: 0) + String(format: "%8.1f spp/s %8.1f Mpaths/s", rate, rate * 1280 * 720 / 1e6))
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    switch args.first {
    case "render": try render(Options(Array(args.dropFirst())))
    case "list":
        for g in Gallery.all { print("  " + g.name.padding(toLength: 16, withPad: " ", startingAt: 0) + g.summary + (g.needsAssets ? "  [assets]" : "")) }
        print("\nScenes marked [assets] need scripts/fetch_assets.py to be run once.")
    case "info":
        guard args.count == 2 else { throw CLIError("info needs a model file") }
        try info(args[1])
    case "bench": try bench()
    case nil, "help", "-h", "--help": print(usage)
    default: throw CLIError("unknown command '\(args[0])'; see 'kagero help'")
    }
} catch {
    say("error: \(error)")
    exit(1)
}
