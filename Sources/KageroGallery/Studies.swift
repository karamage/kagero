import Foundation
import Kagero
import simd

/// Scenes generated entirely from code; they need no downloads.
extension Gallery {
    static let studies: [GalleryScene] = [
        GalleryScene("whisky", "Cut glass, ice and whisky: nested dielectrics") {
            $0.development = Development().with { $0.exposure = .auto(-0.2); $0.toneMap = .agxPunchy; $0.bloom = 0.05; $0.grain = 0.2 }
            $0.maxDepth = 48; $0.indirectClamp = 30
        } make: {
            var rng = SeededRandom(seed: 11)
            // Out-of-focus bar lights behind the glass.
            let bulbs = (0..<70).map { _ -> Object in
                let warm = RGB.blackbody(rng.float(1900...3100)), p = Vec3(rng.float(-1.25...1.25), rng.float(0.03...0.62), rng.float(-2.9...(-1.7)))
                return Object(.sphere(radius: rng.float(0.020...0.038), segments: 24), .light(warm, intensity: rng.float(5...16))).position(p)
            }
            let ice = Material.glass(ior: 1.31, abbe: 0).with { $0.mediumPriority = 1; $0.roughness = 0 }
            return Scene {
                Camera(from: Vec3(0, 0.115, 0.46), lookingAt: Vec3(0, 0.048, 0), focalLength: 62, fStop: 4, focusOn: Vec3(0, 0.05, 0.036)).with { $0.apertureBlades = 0; $0.catEye = 0.35 }
                Environment.constant(RGB(0.010, 0.012, 0.018))
                bulbs
                Object(.plane(width: 0.35, depth: 0.7), .light(.blackbody(5200), intensity: 9)).rotation(degrees: -90, axis: Vec3(0, 0, 1)).rotation(degrees: 25).position(-0.55, 0.30, -0.25)
                Object(.plane(width: 0.12, depth: 0.6), .light(.blackbody(3400), intensity: 10)).rotation(degrees: 90, axis: Vec3(0, 0, 1)).rotation(degrees: -20).position(0.5, 0.25, -0.15)
                Object(.box(size: Vec3(3, 0.04, 0.9), bevel: 0.004), Material().with {
                    $0.baseColor = .srgb(0x5A3420); $0.pattern = .wood(dark: .srgb(0x24110A), scale: 5); $0.roughness = 0.5; $0.coat = 0.7; $0.coatRoughness = 0.16; $0.bump = 0.01
                }).position(0, -0.02, -0.02)
                Object(Glassware.tumbler(), .glass(ior: 1.54, abbe: 0))
                Object(Glassware.tumblerLiquid(level: 0.050), .liquid(RGB(0.90, 0.40, 0.055), depth: 0.055, ior: 1.36).with { $0.abbeNumber = 0 })
                Object(Glassware.iceCube(size: 0.031, seed: 1), ice).rotation(degrees: 24, axis: Vec3(1, 0.3, 0.2)).rotation(degrees: 20).position(-0.012, 0.043, 0.006)
                Object(Glassware.iceCube(size: 0.029, seed: 5), ice).rotation(degrees: -31, axis: Vec3(0.2, 0.4, 1)).position(0.0155, 0.047, -0.009)
            }
        },
        GalleryScene("diamonds", "Brilliant-cut diamonds with real dispersion") {
            $0.development = Development().with { $0.exposure = .auto(-0.5); $0.toneMap = .agxPunchy; $0.bloom = 0.05 }
            $0.maxDepth = 40; $0.indirectClamp = 60
        } make: {
            var rng = SeededRandom(seed: 4)
            let cut = Mesh.brilliantCut()
            let spots = (0..<26).map { i -> Object in
                let a = Float(i) * 2.39996, r = 1.0 + 0.5 * rng.float(), y = rng.float(1.2...3.0)
                return Object(.sphere(radius: rng.float(0.04...0.10), segments: 24), .light(.blackbody(rng.float(4200...7500)), intensity: 90)).position(cosf(a) * r * 1.9, y, sinf(a) * r * 1.9)
            }
            func stone(_ x: Float, _ z: Float, _ s: Float, _ turn: Float) -> Object {
                // Rest on the pavilion facet: tilted until girdle and culet touch the ground.
                let tilt = atanf(0.431 / 0.5) * 180 / .pi
                return Object(cut, .diamond).position(0, 0.431, 0).rotation(degrees: turn * 0.4).rotation(degrees: -tilt, axis: Vec3(0, 0, 1)).rotation(degrees: turn).scale(s).position(x, 0.001, z)
            }
            return Scene {
                Camera(from: Vec3(0, 1.55, 3.6), lookingAt: Vec3(0.02, 0.27, 0.05), focalLength: 48, fStop: 0.9, focusOn: Vec3(0, 0.3, 0.35))
                Environment.constant(RGB(0.014, 0.016, 0.022))
                spots
                Object(.plane(width: 1.6, depth: 1.6), .light(.gray(1), intensity: 5)).rotation(degrees: 180, axis: Vec3(1, 0, 0)).position(-1.4, 3.2, -0.6)
                Object(.disk(radius: 30), Material().with { $0.baseColor = .gray(0.018); $0.roughness = 0.16; $0.imperfections = 0.15; $0.imperfectionScale = 2 })
                stone(-0.78, 0.10, 1.0, 250); stone(0.55, 0.05, 1.15, 285); stone(-0.05, -1.25, 0.95, 200); stone(-0.12, 0.92, 0.52, 262); stone(1.45, -0.75, 0.70, 310); stone(-1.65, -0.85, 0.75, 230); stone(1.18, 0.90, 0.38, 275)
            }
        },
        GalleryScene("ocean", "Open sea at sunset, 2.6 million triangles, spectral sky") {
            $0.development = Development().with { $0.exposure = .auto(-0.35); $0.toneMap = .agxPunchy; $0.bloom = 0.08; $0.grain = 0.15 }
            $0.maxDepth = 8
        } make: {
            Scene {
                Camera(from: Vec3(0, 2.1, 0), lookingAt: Vec3(0, 1.62, -10), focalLength: 32)
                Environment.sky(Sky(sunElevation: 3.4, sunAzimuth: 7, turbidity: 1.4).with { $0.altitude = 0.002; $0.groundAlbedo = RGB(0.02, 0.03, 0.04) })
                Object(Ocean.mesh(columns: 1100, rows: 1200, wind: 8.5), Material().with { $0.baseColor = RGB(0.004, 0.020, 0.028); $0.roughness = 0.035; $0.ior = 1.334 })
            }
        },
        GalleryScene("cornell", "The Cornell box") {
            $0.development = Development().with { $0.exposure = .auto(0.3); $0.vignette = 0; $0.bloom = 0.01 }
        } make: {
            let white = Material.matte(.gray(0.73)), red = Material.matte(RGB(0.63, 0.065, 0.05)), green = Material.matte(RGB(0.14, 0.45, 0.091))
            return Scene {
                Camera(from: Vec3(0, 1, 5.6), lookingAt: Vec3(0, 1, 0), focalLength: 50)
                Environment.black
                Object(.plane(width: 2, depth: 2), white)
                Object(.plane(width: 2, depth: 2), white).rotation(degrees: 180, axis: Vec3(1, 0, 0)).position(0, 2, 0)
                Object(.plane(width: 2, depth: 2), white).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position(0, 1, -1)
                Object(.plane(width: 2, depth: 2), red).rotation(degrees: -90, axis: Vec3(0, 0, 1)).position(-1, 1, 0)
                Object(.plane(width: 2, depth: 2), green).rotation(degrees: 90, axis: Vec3(0, 0, 1)).position(1, 1, 0)
                Object(.plane(width: 0.5, depth: 0.5), .light(.blackbody(4000), intensity: 14)).rotation(degrees: 180, axis: Vec3(1, 0, 0)).position(0, 1.995, 0)
                Object(.box(size: Vec3(0.6, 1.2, 0.6), bevel: 0.004), .metal(.silver, roughness: 0.09)).rotation(degrees: 17).position(-0.35, 0.6, -0.3)
                Object(.sphere(radius: 0.32, segments: 256), .glass(ior: 1.52, abbe: 40)).position(0.42, 0.32, 0.32)
            }
        },
        GalleryScene("materials", "Material study: metals, glass, wax, paint, velvet, soap film") {
            $0.development = Development().with { $0.exposure = .auto(0.1); $0.toneMap = .agxPunchy }
            $0.maxDepth = 32
        } make: {
            let materials: [Material] = [
                .metal(.gold, roughness: 0.18), .metal(.copper, roughness: 0.32).with { $0.anisotropy = 0.8 }, .glass(ior: 1.52, abbe: 35),
                .subsurface(RGB(0.92, 0.42, 0.24), radius: RGB(0.22, 0.07, 0.03), roughness: 0.22), .carPaint(.srgb(0x7A0E1C)),
                .velvet(.srgb(0x1C3A70)), .plastic(.srgb(0x1E7A4C), roughness: 0.18), .soapFilm(thickness: 380),
                Material().with { $0.baseColor = .gray(0.86); $0.pattern = .marble(veins: .gray(0.12), amount: 0.9, scale: 2.2); $0.roughness = 0.12; $0.coat = 0.5 },
                .glass(ior: 1.45, abbe: 0).with { $0.scattering = RGB(3, 3.4, 4); $0.absorptionColor = RGB(0.96, 0.98, 0.95); $0.absorptionDepth = 0.5; $0.roughness = 0.12 },
            ]
            return Scene {
                Camera(from: Vec3(0, 5.2, 10.5), lookingAt: Vec3(0, 0.55, -0.05), focalLength: 46, fStop: 1.2)
                Environment.constant(RGB(0.05, 0.055, 0.065))
                Object(.plane(width: 4, depth: 3), .light(.gray(1), intensity: 7)).rotation(degrees: 180, axis: Vec3(1, 0, 0)).rotation(degrees: 40, axis: Vec3(0, 0, 1)).position(-5, 5.5, 1)
                Object(.plane(width: 1, depth: 6), .light(.blackbody(4500), intensity: 6)).rotation(degrees: 90, axis: Vec3(0, 0, 1)).position(6.5, 3, -1)
                Object(.plane(width: 60, depth: 60), Material().with { $0.baseColor = .gray(0.42); $0.pattern = .concrete(dark: .gray(0.24), polish: 0.6, scale: 1.4); $0.roughness = 0.45; $0.bump = 0.03 })
                for (i, m) in materials.enumerated() { Object(.sphere(radius: 0.72, segments: 256), m).position(Float(i % 5) * 1.75 - 3.5, 0.72, i < 5 ? -1.0 : 0.95) }
            }
        },
    ]
}

/// Deep-water waves: a directional sum of trochoidal components on a grid that follows the view.
enum Ocean {
    static func mesh(columns: Int, rows: Int, wind: Float) -> Mesh {
        struct Wave { var d: Vec2, k, amplitude, phase: Float }
        var rng = SeededRandom(seed: 21), waves = [Wave]()
        let count = 130
        for i in 0..<count {
            let t = (Float(i) + rng.float()) / Float(count), length = 42 * powf(0.10 / 42, t), k = 2 * .pi / length
            let kp = 9.81 / (wind * wind) * 0.72, s = 0.0081 / (2 * k * k * k) * expf(-1.25 * (kp / k) * (kp / k))
            let dk = k * logf(42 / 0.10) / Float(count)
            let spread = (rng.float(-1...1) + rng.float(-1...1)) * 0.75 * (0.5 + t), a = 0.35 + spread
            waves.append(Wave(d: Vec2(sinf(a), -cosf(a)), k: k, amplitude: sqrtf(2 * s * dk), phase: rng.float(0...(2 * .pi))))
        }
        let near: Float = 1.6, far: Float = 9000, w = columns + 1
        var p = [Vec3](repeating: Vec3(), count: w * (rows + 1)), n = p
        p.withUnsafeMutableBufferPointer { p in n.withUnsafeMutableBufferPointer { n in
            let (p, n) = (UncheckedPointer(p), UncheckedPointer(n))
            DispatchQueue.concurrentPerform(iterations: rows + 1) { r in
                let v = Float(r) / Float(rows), z = near * powf(far / near, powf(v, 1.35)), spacing = z * logf(far / near) / Float(rows) * 1.6
                for c in 0...columns {
                    let x = (Float(c) / Float(columns) - 0.5) * 1.7 * (z + 3), q = Vec2(x, -z)
                    var o = Vec3(), slope = Vec2()
                    for wave in waves {
                        // Fade components the grid cannot resolve.
                        let fade = simd_clamp(2 - spacing * wave.k * 0.9, 0, 1)
                        if fade <= 0 { continue }
                        let a = wave.amplitude * fade, ph = simd_dot(wave.d, q) * wave.k + wave.phase, s = sinf(ph), cs = cosf(ph)
                        o.y += a * cs; o.x -= wave.d.x * a * s * 0.8; o.z -= wave.d.y * a * s * 0.8
                        slope -= wave.d * (wave.k * a * s)
                    }
                    p.base[r * w + c] = Vec3(x + o.x, o.y, -z + o.z)
                    n.base[r * w + c] = simd_normalize(Vec3(-slope.x, 1, -slope.y))
                }
            }
        } }
        var indices = [UInt32](); indices.reserveCapacity(columns * rows * 6)
        for r in 0..<UInt32(rows) { for c in 0..<UInt32(columns) {
            let a = r * UInt32(w) + c, b = a + UInt32(w)
            indices += [a, a + 1, b, a + 1, b + 1, b]
        } }
        return Mesh(positions: p, normals: n, indices: indices)
    }
    private struct UncheckedPointer: @unchecked Sendable { let base: UnsafeMutableBufferPointer<Vec3>; init(_ b: UnsafeMutableBufferPointer<Vec3>) { base = b } }
}
