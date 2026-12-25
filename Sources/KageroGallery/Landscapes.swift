import Foundation
import Kagero
import simd

/// Mountains, meadows, rivers and the weather above them.
extension Gallery {
    static let landscapes: [GalleryScene] = [
        GalleryScene("clouds", "Fair-weather cumulus over a plain") {
            $0.development = Development().with { $0.exposure = .auto(0.55); $0.toneMap = .agxPunchy; $0.bloom = 0.03 }
            $0.maxDepth = 6
        } make: {
            Scene {
                Camera(from: Vec3(0, 700, 0), lookingAt: Vec3(0, 716, -100), focalLength: 40)
                Environment.sky(Sky(sunElevation: 38, sunAzimuth: 70, turbidity: 0.8))
                Clouds(coverage: 0.5).with { $0.offset = Vec2(26000, 0) }
                Haze(visibility: 90)
                Object(.plane(width: 160000, depth: 160000), .matte(RGB(0.10, 0.14, 0.05)))
            }
        },
        GalleryScene("alps", "A lake below eroded peaks: 65,000 trees, meadow, clouds and haze", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.35); $0.toneMap = .agxPunchy; $0.bloom = 0.03 }
            $0.maxDepth = 6
        } make: { try alps() },
        GalleryScene("river", "A mountain stream in morning light: clear water, moss and ferns", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.2); $0.toneMap = .agxPunchy; $0.bloom = 0.05 }
            $0.maxDepth = 7
        } make: { try river() },
        GalleryScene("meadow", "Poppies and daisies against the evening sun", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.1); $0.toneMap = .agxPunchy; $0.bloom = 0.07 }
            $0.maxDepth = 8
        } make: { try meadow() },
    ]

    private static func river() throws -> Scene {
        @Sendable func centre(_ z: Float) -> Float { 1.9 * sinf(z * 0.105 + 0.5) + 1.1 * sinf(z * 0.047) - 0.9 }
        @Sendable func ground(_ x: Float, _ z: Float) -> Float {
            let s = abs(x - centre(z)) - 2.5 - 0.9 * Noise.fbm(Vec3(x / 5, 0, z / 5), octaves: 3), n = Noise.fbm(Vec3(x / 7, 3, z / 7), octaves: 5)
            let bed = -0.42 + 0.30 * Noise.fbm(Vec3(x / 2.2, 8, z / 2.2), octaves: 4)
            let bank = 0.45 * simd_smoothstep(-0.2, 1.4, s) + 0.16 * max(s, 0) + 0.006 * max(s, 0) * max(s, 0) + 0.9 * n * simd_smoothstep(0, 4, s)
            return bed + (bank - bed) * simd_smoothstep(-1.5, 0.5, s)
        }
        func up(_ x: Float, _ z: Float) -> Vec3 { simd_normalize(Vec3(ground(x - 0.2, z) - ground(x + 0.2, z), 0.4, ground(x, z - 0.2) - ground(x, z + 0.2))) }
        let eye = Vec3(centre(4.5) + 0.2, 0.95, 4.5), view = Vec3(centre(-14) - eye.x, -1.0, -18.5)
        let land = Mesh.view(from: eye + Vec3(0, 0, 6), toward: Vec3(0, 0, -1), fieldOfView: 118, near: 1.5, far: 130, columns: 1000, rows: 1000, ground)
        var soil = Material().with { $0.baseColor = RGB(0.85, 0.85, 0.85); $0.roughness = 0.9 }
        soil.baseColorTexture = try Assets.surface("river_small_rocks").baseColorTexture
        let floor = try Assets.surface("forrest_ground_01").baseColorTexture
        soil.landscape = Landscape().with { $0.meadowTexture = floor; $0.meadowTint = RGB(0.85, 0.95, 0.70); $0.textureSize = 2.2; $0.shoreLine = 0.12; $0.relief = 0.5 }

        let stones = try Assets.model("rock_moss_set_01").variants + Assets.model("rock_moss_set_02").variants
        let big = Flora.scatter(stones, count: 420, seed: 5) { rng in
            let z = rng.float(-60...1.5), side: Float = rng.float() < 0.5 ? -1 : 1, x = centre(z) + side * (rng.float() < 0.25 ? rng.float(0...2) : rng.float(2...6))
            guard simd_length(Vec2(x - eye.x, z - eye.z)) > 3.2 else { return nil }
            return .planted(at: Vec3(x, ground(x, z) - 0.10, z), normal: up(x, z), turn: rng.float(0...360), scale: rng.float(0.16...0.62))
        }
        let pebbles = Flora.scatter(stones, count: 9000, seed: 6) { rng in
            let z = 4 - 40 * powf(rng.float(), 1.5), x = centre(z) + rng.float(-3.6...3.6)
            return .planted(at: Vec3(x, ground(x, z) - 0.015, z), normal: up(x, z), turn: rng.float(0...360), scale: 0.02 + 0.09 * powf(rng.float(), 3))
        }
        func bank(_ rng: inout SeededRandom, _ near: Float, _ far: Float, _ length: Float, _ scale: ClosedRange<Float>, sink: Float = 0.03, follow: Float = 0.6) -> Transform? {
            let z = 5 - length * powf(rng.float(), 1.2), side: Float = rng.float() < 0.5 ? -1 : 1, x = centre(z) + side * rng.float(near...far), h = ground(x, z)
            guard h > 0.10, simd_length(Vec2(x - eye.x, z - eye.z)) > 1.6 else { return nil }
            return .planted(at: Vec3(x, h - sink, z), normal: up(x, z), follow: follow, turn: rng.float(0...360), scale: rng.float(scale))
        }
        let ferns = Flora.leafy(try Assets.model("fern_02"), translucency: 0.5, tint: RGB(0.95, 1.05, 0.75)).variants
        let shrubs = Flora.leafy(try Assets.model("shrub_02"), translucency: 0.45).variants
        let small = Flora.leafy(try Assets.model("periwinkle_plant"), translucency: 0.45).variants + Flora.leafy(try Assets.model("celandine_01"), translucency: 0.45).variants
        let grass = Flora.grassPatches(count: 5, size: 0.6, blades: 900, height: 0.08...0.30, seed: 6)
        let firs = Flora.leafy(try Assets.model("fir_sapling_medium"), translucency: 0.3).variants
        let broadleaf = [Flora.leafy(try Assets.model("tree_small_02"), translucency: 0.5, tint: RGB(1.05, 1.1, 0.8)).rooted(), Flora.leafy(try Assets.model("island_tree_02"), translucency: 0.5, tint: RGB(1.0, 1.15, 0.8)).rooted()]

        return Scene {
            Camera(from: eye, lookingAt: eye + view, focalLength: 27, fStop: 8, focusOn: eye + simd_normalize(view) * 6)
            Environment.sky(Sky(sunElevation: 44, sunAzimuth: 82, turbidity: 1.0))
            Fog(bounds: Bounds(min: Vec3(-60, -2, -130), max: Vec3(60, 16, 12)), scattering: .gray(0.0009), anisotropy: 0.62)
            Object(land, soil)
            Object(.plane(width: 60, depth: 180), .water(RGB(0.42, 0.72, 0.62), depth: 1.6, waves: 0.075, scale: 3.6)).position(0, 0.02, -40)
            big; pebbles
            Flora.scatter(ferns, count: 1500, seed: 11) { bank(&$0, 2.7, 16, 60, 0.45...1.15) }
            Flora.scatter(shrubs, count: 260, seed: 12) { bank(&$0, 4.2, 22, 70, 0.4...1.0) }
            Flora.scatter(small, count: 4200, seed: 13) { bank(&$0, 2.3, 9, 35, 0.6...1.3) }
            Flora.scatter(grass, count: 5200, seed: 14) { bank(&$0, 2.2, 12, 45, 0.7...1.3) }
            Flora.scatter(firs, count: 250, seed: 15) { bank(&$0, 6.5, 32, 110, 1.6...3.0, sink: 0.2, follow: 0) }
            Flora.scatter(broadleaf, count: 62, seed: 16) { bank(&$0, 4.6, 24, 85, 1.5...2.6, sink: 0.15, follow: 0) }
        }
    }

    private static func meadow() throws -> Scene {
        @Sendable func ground(_ x: Float, _ z: Float) -> Float {
            1.3 * Noise.fbm(Vec3(x / 40, 0, z / 40), octaves: 4) + 0.06 * Noise.fbm(Vec3(x / 1.5, 4, z / 1.5), octaves: 3) + 26 * simd_smoothstep(60, 700, -z) * (1 + Noise.fbm(Vec3(x / 300, 1, z / 300), octaves: 4))
        }
        func up(_ x: Float, _ z: Float) -> Vec3 { simd_normalize(Vec3(ground(x - 0.4, z) - ground(x + 0.4, z), 0.8, ground(x, z - 0.4) - ground(x, z + 0.4))) }
        let eye = Vec3(0, ground(0, 0) + 0.46, 0), flat = Vec2(0, 0)
        let land = Mesh.view(from: eye + Vec3(0, 0, 3), toward: Vec3(0, 0, -1), fieldOfView: 70, near: 1, far: 2500, columns: 700, rows: 900, ground)
        var soil = Material().with { $0.baseColor = RGB(0.5, 0.45, 0.35); $0.roughness = 0.95 }
        soil.baseColorTexture = try Assets.surface("forrest_ground_01").baseColorTexture
        soil.landscape = Landscape().with { $0.meadowTexture = soil.baseColorTexture; $0.meadowTint = RGB(0.45, 0.62, 0.22); $0.textureSize = 3; $0.relief = 0.4 }
        func sod(_ rng: inout SeededRandom, _ x: Float, _ z: Float) -> Transform? {
            .planted(at: Vec3(x, ground(x, z) - 0.01, z), normal: up(x, z), follow: 0.9, turn: rng.float(0...360), scale: rng.float(0.9...1.2))
        }
        func flower(_ far: Float, _ scale: ClosedRange<Float>, _ salt: Float) -> (inout SeededRandom) -> Transform? {
            { rng in
                let d = 0.75 + far * powf(rng.float(), 0.62), a = rng.float(-0.42...0.42), x = d * sinf(a), z = -d * cosf(a)
                guard Noise.fbm(Vec3(x * 0.55, salt, z * 0.55), octaves: 3) > rng.float(-0.35...0.15) else { return nil }
                return .planted(at: Vec3(x, ground(x, z), z), normal: up(x, z), follow: 0.3, turn: rng.float(0...360), scale: rng.float(scale))
            }
        }
        let trees = [Flora.leafy(try Assets.model("tree_small_02"), translucency: 0.5).rooted(), Flora.leafy(try Assets.model("island_tree_01"), translucency: 0.5).rooted(), Flora.leafy(try Assets.model("island_tree_02"), translucency: 0.5).rooted()]
        return Scene {
            Camera(from: eye, lookingAt: eye + Vec3(0.02, 0.045, -1), focalLength: 62, fStop: 3.2).with { $0.focusDistance = 1.75; $0.catEye = 0.4 }
            Environment.sky(Sky(sunElevation: 11, sunAzimuth: 9, turbidity: 1.6))
            Clouds(coverage: 0.3).with { $0.cirrus = 0.8; $0.offset = Vec2(9000, 2000) }
            Haze(visibility: 24)
            Object(land, soil)
            Flora.meadow(Flora.grassPatches(count: 6, blades: 2600, height: 0.16...0.46), patchSize: 1, from: flat, toward: 0, halfAngle: 0.42, near: 0.35, far: 26, seed: 2, sod)
            Flora.meadow(Flora.grassPatches(count: 4, size: 2.5, blades: 6000, height: 0.25...0.50, width: 0.008, seed: 3), patchSize: 2.5, from: flat, toward: 0, halfAngle: 0.42, near: 25.5, far: 150, seed: 3, sod)
            Flora.scatter(Flora.flowers(Flora.poppy, variants: 14, seed: 31), count: 1500, seed: 32, flower(24, 0.9...1.2, 0))
            Flora.scatter(Flora.flowers(Flora.daisy, variants: 12, seed: 33), count: 2600, seed: 34, flower(22, 1.0...1.5, 5))
            Flora.scatter(Flora.flowers(Flora.gentian, variants: 8, seed: 35), count: 900, seed: 36, flower(16, 1.0...1.5, 9))
            Flora.scatter(trees, count: 210, seed: 37) { rng in
                let d = rng.float(110...420), a = rng.float(-0.42...0.42), x = d * sinf(a), z = -d * cosf(a)
                return abs(a - 0.12) < 0.05 ? nil : .planted(at: Vec3(x, ground(x, z) - 0.2, z), follow: 0, turn: rng.float(0...360), scale: rng.float(1.8...3.6))
            }
        }
    }

    private static func alps() throws -> Scene {
        let eye = Vec2(0, 9000), lake = Vec2(120, 8250)
        // Signed distance to the shore, wobbled by noise.
        @Sendable func shore(_ x: Float, _ z: Float) -> Float {
            let q = Vec2(x - lake.x, z - lake.y) / Vec2(900, 700)
            return (simd_length(q) - 1) * 750 + 90 * Noise.fbm(Vec3(x / 260, 0, z / 260), octaves: 4) + 10 * Noise.fbm(Vec3(x / 24, 5, z / 24), octaves: 3)
        }
        let land = Heightfield.eroded(resolution: 2048, size: 24000, peak: 2600, seed: 5) { x, z in
            let d = simd_length(Vec2(x - lake.x, (z - lake.y) * 1.1)), sides = simd_smoothstep(300, 5200, abs(x + 0.15 * (z - 8000)))
            return simd_smoothstep(900, 7500, d) * (0.42 + 0.58 * sides + 0.4 * simd_smoothstep(6000, 11000, d))
        }
        let ground: @Sendable (Float, Float) -> Float = { x, z in
            let s = shore(x, z)
            let bank = s < 0 ? -16 * simd_smoothstep(0, 160, -s) - 0.3 : min(0.055 * s, 40) + min(s * 0.03, 1) * (2.4 * Noise.fbm(Vec3(x / 45, 0, z / 45), octaves: 4) + 0.25 * Noise.fbm(Vec3(x / 3, 2, z / 3), octaves: 3))
            return land.smoothHeight(x, z) * simd_smoothstep(-50, 700, s) + bank
        }
        func up(_ x: Float, _ z: Float, _ e: Float) -> Vec3 { simd_normalize(Vec3(ground(x - e, z) - ground(x + e, z), 2 * e, ground(x, z - e) - ground(x, z + e))) }

        let y = ground(eye.x, eye.y) + 1.55, view = Vec3(-0.06, 0.085, -1)
        let foreground = Mesh.view(from: Vec3(eye.x, y, eye.y), toward: view, fieldOfView: 80, near: 1.2, far: 2600, columns: 1000, rows: 1100, ground)
        let mountains = Mesh.view(from: Vec3(eye.x, y, eye.y), toward: view, fieldOfView: 80, near: 2550, far: 20000, columns: 1500, rows: 2300, ground)
        var rock = Material().with { $0.baseColor = RGB(0.60, 0.76, 1.0); $0.roughness = 0.9 }
        rock.baseColorTexture = try Assets.surface("rock_face_03").baseColorTexture
        rock.landscape = Landscape().with {
            $0.meadowTexture = rock.baseColorTexture; $0.meadowTint = RGB(0.42, 0.60, 0.20)
            $0.snowLine = 1750; $0.meadowLine = 1500; $0.textureSize = 45; $0.shoreLine = 0.3
        }

        // Forest up to the tree line, thinning into the meadows.
        let firs = Flora.leafy(try Assets.model("fir_sapling_medium"), translucency: 0.25, tint: RGB(0.80, 0.85, 0.75)).variants
        let forest = Flora.scatter(firs, count: 260_000, seed: 3) { rng in
            let d = 90 * powf(6500 / 90, rng.float(0...1).squareRoot()), a = rng.float(-0.72...0.72), x = eye.x + d * sinf(a), z = eye.y - d * cosf(a)
            let h = ground(x, z), n = up(x, z, 12), s = shore(x, z)
            guard h > 1.2, s > 6, n.y > 0.66, h < 1350 + 250 * Noise.value(Vec3(x, 0, z) / 300) else { return nil }
            let density = Noise.fbm(Vec3(x, 0, z) / 420, octaves: 4) + simd_smoothstep(20, 400, h) * 0.5 + 0.35 * simd_smoothstep(250, 900, abs(x - 60)) - 0.10
            guard density > rng.float(0.0...0.35) else { return nil }
            return .planted(at: Vec3(x, h - 0.3, z), turn: rng.float(0...360), scale: rng.float(1.5...3.4) * (1 - 0.35 * simd_smoothstep(700, 1400, h)))
        }

        // Meadow at the photographer's feet.
        let fine = Flora.grassPatches(count: 5, blades: 4200, height: 0.10...0.36), broad = Flora.grassPatches(count: 4, size: 2.5, blades: 9000, height: 0.14...0.38, width: 0.0075, seed: 2)
        func sod(_ rng: inout SeededRandom, _ x: Float, _ z: Float) -> Transform? {
            shore(x, z) > 0.7 ? .planted(at: Vec3(x, ground(x, z) - 0.01, z), normal: up(x, z, 0.6), follow: 0.9, turn: rng.float(0...360), scale: rng.float(0.95...1.1)) : nil
        }
        func meadow(_ rng: inout SeededRandom, near: Float, far: Float, sink: Float = 0.01, scale: ClosedRange<Float>) -> Transform? {
            let d = near + (far - near) * powf(rng.float(), 0.6), a = rng.float(-0.72...0.72), x = eye.x + d * sinf(a), z = eye.y - d * cosf(a)
            guard shore(x, z) > 0.7 else { return nil }
            return .planted(at: Vec3(x, ground(x, z) - sink, z), normal: up(x, z, 0.4), follow: 0.8, turn: rng.float(0...360), scale: rng.float(scale))
        }
        let grass = Flora.meadow(fine, patchSize: 1, from: eye, toward: 0, halfAngle: 0.66, near: 0, far: 22, seed: 4, sod)
            + Flora.meadow(broad, patchSize: 2.5, from: eye, toward: 0, halfAngle: 0.66, near: 21.5, far: 170, seed: 5, sod)
        let blooms = [(Flora.daisy, 5200), (Flora.buttercup, 6500), (Flora.gentian, 3000)].enumerated().flatMap { k, b in
            Flora.scatter(Flora.flowers(b.0, variants: 7, seed: UInt64(k) + 9), count: b.1, seed: UInt64(k) + 20) { rng in
                guard let t = meadow(&rng, near: 1.2, far: 42, scale: 0.9...1.35) else { return nil }
                let p = t.point(Vec3())
                return Noise.fbm(p * 0.35 + Float(k) * 9, octaves: 3) > rng.float(-0.25...0.25) ? t : nil
            }
        }
        let rocks = try Assets.model("rock_moss_set_01").variants + Assets.model("rock_moss_set_02").variants
        let boulders = Flora.scatter(rocks, count: 260, seed: 8) { rng in
            let d = rng.float(9...160), a = rng.float(-0.7...0.7), x = eye.x + d * sinf(a), z = eye.y - d * cosf(a), s = shore(x, z)
            guard abs(s) < 9 || rng.float() < 0.10 else { return nil }
            return .planted(at: Vec3(x, ground(x, z) - 0.12, z), normal: up(x, z, 1), turn: rng.float(0...360), scale: rng.float(0.25...1.0))
        }

        return Scene {
            Camera(from: Vec3(eye.x, y, eye.y), lookingAt: Vec3(eye.x, y, eye.y) + view * 20, focalLength: 26, fStop: 11).with { $0.focusDistance = 9 }
            Environment.sky(Sky(sunElevation: 27, sunAzimuth: 68, turbidity: 0.55))
            Clouds(coverage: 0.52).with { $0.base = 2100; $0.thickness = 1700; $0.offset = Vec2(4000, 21000); $0.cirrus = 0.5 }
            Haze(visibility: 110)
            Object(foreground, rock)
            Object(mountains, rock)
            Object(land.mesh(columns: 500, rows: 500), rock).position(0, -45, 0)      // casts shadows from outside the view
            Object(.plane(width: 3200, depth: 2600), .water(RGB(0.30, 0.62, 0.58), depth: 4, waves: 0.012, scale: 1.6)).position(lake.x, 0, lake.y)
            forest
            grass
            blooms
            boulders
        }
    }
}
