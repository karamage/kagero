import Foundation
import Kagero
import simd

/// Architecture: a house of concrete, glass and wood, and a vaulted stone cloister.
extension Gallery {
    static let buildings: [GalleryScene] = [
        GalleryScene("villa", "A concrete and glass house at dusk, with a pool", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.2); $0.toneMap = .agxPunchy; $0.bloom = 0.05 }
            $0.maxDepth = 12; $0.indirectClamp = 12
        } make: { try villa() },
        GalleryScene("cloister", "Sunlight through the arcade of a vaulted cloister", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.1); $0.toneMap = .agxPunchy; $0.bloom = 0.05 }
            $0.maxDepth = 10; $0.indirectClamp = 12
        } make: { try cloister() },
    ]

    /// A bevelled box between two corners, textured at real size.
    private static func block(_ a: Vec3, _ b: Vec3, _ m: Material, bevel: Float = 0.006, tile: Float = 3) -> Object {
        Object(.box(size: simd_abs(b - a), bevel: bevel, segments: 2, uvPerUnit: 1 / tile), m).position((a + b) / 2)
    }

    private static func villa() throws -> Scene {
        let concrete = try Assets.surface("concrete_wall_008").with { $0.baseColor = RGB(0.90, 0.88, 1.12) }
        let oak = try Assets.surface("oak_veneer_01").with { $0.roughness = 0.9 }
        let cedar = try Assets.surface("oak_veneer_01").with { $0.baseColor = RGB(0.62, 0.40, 0.25); $0.roughness = 1 }
        let paving = try Assets.surface("concrete_wall_008").with { $0.baseColor = RGB(0.72, 0.76, 0.82); $0.roughness = 0.8 }
        let plaster = try Assets.surface("white_plaster_02", normal: 0.4)
        let steel = Material().with { $0.baseColor = .gray(0.02); $0.roughness = 0.38; $0.metallic = 0.3 }
        let pane = Material.glass(ior: 1.52, abbe: 0, tint: .gray(1)).with { $0.thinWalled = true; $0.baseColor = RGB(0.93, 0.97, 0.96) }
        let poolTile = Material().with { $0.baseColor = RGB(0.42, 0.66, 0.70); $0.pattern = .tiles(grout: .gray(0.55), width: 0.05, scale: 8); $0.roughness = 0.2 }
        let glow = Material.light(.blackbody(2900), intensity: 26)

        var parts = [Object]()
        func add(_ x0: Float, _ y0: Float, _ z0: Float, _ x1: Float, _ y1: Float, _ z1: Float, _ m: Material, bevel: Float = 0.006, tile: Float = 3) {
            parts.append(block(Vec3(x0, y0, z0), Vec3(x1, y1, z1), m, bevel: bevel, tile: tile))
        }
        // Terrace around the pool, laid in slabs.
        func pave(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, _ columns: Int, _ rows: Int) {
            let w = (x1 - x0) / Float(columns), d = (z1 - z0) / Float(rows)
            for i in 0..<columns { for j in 0..<rows {
                let x = x0 + Float(i) * w, z = z0 + Float(j) * d
                add(x, -0.10, z, x + w - 0.008, 0.10, z + d - 0.008, paving, bevel: 0.004)
            } }
        }
        pave(-10.8, 0.2, 10.8, 2.4, 12, 2); pave(-10.8, 2.4, -7.4, 6.4, 2, 3); pave(3.8, 2.4, 10.8, 6.4, 4, 3); pave(-10.8, 6.4, 10.8, 7.5, 12, 1)
        // Pool: water between x -7.2...3.6, z 2.6...6.2.
        add(-7.2, -1.7, 2.6, 3.6, -1.6, 6.2, poolTile); add(-7.4, -1.7, 2.6, -7.2, 0.06, 6.2, poolTile); add(3.6, -1.7, 2.6, 3.8, 0.06, 6.2, poolTile)
        add(-7.4, -1.7, 2.4, 3.8, 0.06, 2.6, poolTile); add(-7.4, -1.7, 6.2, 3.8, 0.06, 6.4, poolTile)
        parts.append(Object(.plane(width: 10.8, depth: 3.6), .water(RGB(0.45, 0.80, 0.84), depth: 3, waves: 0.010, scale: 2.2)).position(-1.8, 0.0, 4.4))
        for x: Float in [-5.4, -1.8, 1.8] { parts.append(Object(.sphere(radius: 0.09, segments: 24), .light(RGB(0.75, 0.95, 1), intensity: 60)).position(x, -0.8, 2.62)) }

        // Ground floor.
        add(-8, -0.1, -8, 8, 0.15, 0.2, concrete)
        add(-7.9, 0.15, -7.9, 7.9, 0.17, 0.1, oak, tile: 1.6)
        add(-8, 0.15, -8, -4.6, 3.1, -0.2, concrete)
        add(-4.6, 0.15, -8, 8, 3.1, -7.8, plaster); add(7.8, 0.15, -8, 8, 3.1, -3.2, concrete)
        add(-9.2, 3.1, -8.4, 8.6, 3.48, 1.9, concrete)
        // Upper floor, shifted and clad in cedar boards.
        add(-3.2, 3.48, -7.6, 9.6, 3.62, 0.9, oak, tile: 1.6)
        for k in 0..<30 { add(-3.2 + Float(k) * 0.145, 3.48, 0.80, -3.2 + Float(k) * 0.145 + 0.137, 6.55, 0.84, cedar, bevel: 0.004, tile: 1.3) }
        for k in 0..<58 { add(-3.24, 3.48, -7.6 + Float(k) * 0.145, -3.2, 6.55, -7.6 + Float(k) * 0.145 + 0.137, cedar, bevel: 0.004, tile: 1.3) }
        add(-3.2, 3.6, -7.6, 9.6, 6.55, -7.45, plaster); add(1.15, 3.6, -7.6, 1.3, 6.55, 0.8, plaster); add(9.45, 3.6, -7.6, 9.6, 6.55, 0.9, concrete)
        add(-4.4, 6.55, -8.4, 10.6, 6.88, 2.0, concrete)
        // Glazing with slender steel frames.
        func glaze(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ z: Float, _ n: Int) {
            for k in 0...n { let x = x0 + (x1 - x0) * Float(k) / Float(n); add(x - 0.03, y0, z - 0.06, x + 0.03, y1, z + 0.06, steel, bevel: 0.003) }
            add(x0, y0, z - 0.06, x1, y0 + 0.06, z + 0.06, steel, bevel: 0.003); add(x0, y1 - 0.06, z - 0.06, x1, y1, z + 0.06, steel, bevel: 0.003)
            parts.append(Object(.plane(width: x1 - x0, depth: y1 - y0), pane).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position((x0 + x1) / 2, (y0 + y1) / 2, z))
        }
        glaze(-4.6, 8, 0.15, 3.1, -0.2, 6); glaze(1.3, 9.45, 3.62, 6.55, 0.4, 4)
        parts.append(Object(.plane(width: 3, depth: 2.95), pane).rotation(degrees: 90, axis: Vec3(1, 0, 0)).rotation(degrees: 90).position(7.9, 1.62, -1.7))
        // Balustrade.
        parts.append(Object(.plane(width: 8.1, depth: 1.0), pane).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position(5.4, 4.02, 1.75))
        add(1.3, 4.50, 1.72, 9.5, 4.54, 1.78, steel, bevel: 0.004)
        // Warm light: recessed strips, a pendant and a floor lamp.
        for x: Float in [-3, -0.6, 1.8, 4.2, 6.6] { add(x - 0.55, 3.075, -4.05, x + 0.55, 3.098, -3.95, glow, bevel: 0); add(x - 0.4, 3.075, -6.6, x + 0.4, 3.098, -6.5, glow, bevel: 0) }
        for x: Float in [2.6, 4.6, 6.6, 8.6] { add(x - 0.4, 6.52, -3.05, x + 0.4, 6.548, -2.95, glow, bevel: 0) }
        for x: Float in [-7.6, -5.8, 5, 7.6] { parts.append(Object(.disk(radius: 0.05, segments: 24), glow).rotation(degrees: 180, axis: Vec3(1, 0, 0)).position(x, 3.095, 1.1)) }
        parts.append(Object(.sphere(radius: 0.20, segments: 48), .light(.blackbody(2700), intensity: 9)).position(3.2, 1.95, -3.2))
        add(3.196, 2.15, -3.204, 3.204, 3.1, -3.196, steel, bevel: 0)
        // Furniture.
        add(1.9, 0.86, -3.9, 4.5, 0.92, -2.8, cedar, tile: 1.3)
        for (x, z) in [(2.0, -3.8), (4.4, -3.8), (2.0, -2.9), (4.4, -2.9)] as [(Float, Float)] { add(x - 0.03, 0.17, z - 0.03, x + 0.03, 0.86, z + 0.03, steel) }
        let sofa = Material.velvet(RGB(0.30, 0.31, 0.33))
        add(-3.6, 0.35, -4.6, -0.6, 0.62, -3.6, sofa, bevel: 0.07); add(-3.6, 0.55, -4.8, -0.6, 1.02, -4.5, sofa, bevel: 0.08); add(-3.75, 0.35, -4.7, -3.45, 0.82, -3.6, sofa, bevel: 0.07); add(-0.75, 0.35, -4.7, -0.45, 0.82, -3.6, sofa, bevel: 0.07)
        add(-3.9, 0.17, -5.0, 0.0, 0.18, -1.6, .velvet(RGB(0.62, 0.58, 0.50)))
        add(-2.2, 1.0, -7.79, -0.2, 2.4, -7.75, .matte(RGB(0.55, 0.20, 0.10))); add(5.2, 0.17, -7.75, 7.6, 2.5, -7.35, cedar, tile: 1.3)

        let chair = try Assets.model("ArmChair_01").grounded(), plant = Flora.leafy(try Assets.model("potted_plant_01")).grounded()
        let trees = [Flora.leafy(try Assets.model("island_tree_01"), translucency: 0.45).rooted(), Flora.leafy(try Assets.model("tree_small_02"), translucency: 0.45).rooted()]
        let shrubs = Flora.leafy(try Assets.model("shrub_02"), translucency: 0.4).variants, eye = Vec2(-7.6, 14.5)
        func lawn(_ x: Float, _ z: Float) -> Bool { !(x > -11 && x < 11 && z > -8.6 && z < 7.6) }
        var soil = Material().with { $0.baseColor = .gray(0.6); $0.roughness = 0.95 }
        soil.baseColorTexture = try Assets.surface("forrest_ground_01").baseColorTexture
        soil.landscape = Landscape().with { $0.meadowTexture = soil.baseColorTexture; $0.meadowTint = RGB(0.5, 0.65, 0.3); $0.textureSize = 3; $0.relief = 0.2 }
        let hills = Mesh.view(from: Vec3(-3, 0, 24), toward: Vec3(0.2, 0, -1), fieldOfView: 120, near: 2, far: 3500, columns: 500, rows: 500) { x, z in
            -0.03 + 55 * simd_smoothstep(60, 900, -z) * (1 + 0.8 * Noise.fbm(Vec3(x / 260, 0, z / 260), octaves: 5))
        }
        return Scene {
            Camera(from: Vec3(eye.x, 1.55, eye.y), lookingAt: Vec3(0.55, 2.55, 0), focalLength: 25, fStop: 8)
            Environment.sky(Sky(sunElevation: 3.2, sunAzimuth: -72, turbidity: 1.5))
            Clouds(coverage: 0.42).with { $0.cirrus = 0.9; $0.base = 1900; $0.offset = Vec2(15000, 4000) }
            Haze(visibility: 45)
            Model(parts)
            Object(hills, soil)
            chair.rotation(degrees: 215).position(0.9, 0.17, -2.4)
            plant.scale(1.4).position(-4.1, 0.17, -1.2)
            plant.scale(1.7).rotation(degrees: 80).position(8.9, 0.10, 1.0)
            Flora.meadow(Flora.grassPatches(count: 5, blades: 6500, height: 0.035...0.075, width: 0.0028), patchSize: 1, from: eye, toward: 0.45, halfAngle: 1.0, near: 0.4, far: 46, seed: 4) { rng, x, z in
                lawn(x, z) ? .planted(at: Vec3(x, -0.03, z), turn: rng.float(0...360), scale: rng.float(0.95...1.1)) : nil
            }
            Flora.scatter(shrubs, count: 130, seed: 5) { rng in
                let x = rng.float(-20...22), z = rng.float(-15...(-9))
                return .planted(at: Vec3(x, 0, z), turn: rng.float(0...360), scale: rng.float(0.9...1.7))
            }
            Flora.scatter([trees[1], trees[1], trees[0]], count: 420, seed: 6) { rng in
                let x = rng.float(-130...150), z = -14 - 170 * powf(rng.float(), 1.6)
                return .planted(at: Vec3(x, 55 * simd_smoothstep(60, 900, -z) - 0.2, z), follow: 0, turn: rng.float(0...360), scale: rng.float(1.8...3.4))
            }
            trees[0].scale(1.75).rotation(degrees: 130).position(-11.6, -0.05, 1.0)
            trees[1].scale(1.7).rotation(degrees: 40).position(12.6, -0.05, 3.2)
        }
    }

    // MARK: Cloister

    /// Wall panel above a round arch: everything between the arch and a flat top.
    private static func arch(width: Float, radius: Float, top: Float, depth: Float, tile: Float) -> Mesh {
        var xs = [-width / 2, -radius]
        let n = 40
        for k in 1..<n { xs.append(-radius * cosf(Float(k) / Float(n) * .pi)) }
        xs += [radius, width / 2]
        let under = xs.map { abs($0) < radius ? sqrtf(max(radius * radius - $0 * $0, 0)) : 0 }
        var p = [Vec3](), n0 = [Vec3](), t = [Vec2](), i = [UInt32]()
        func quad(_ q: [Vec3], _ n: [Vec3], _ uv: [Vec2]) {
            let b = UInt32(p.count), g = simd_cross(q[1] - q[0], q[2] - q[0])
            p += q; n0 += n; t += uv.map { $0 / tile }
            i += simd_dot(g, n[0]) > 0 ? [b, b + 1, b + 2, b, b + 2, b + 3] : [b, b + 2, b + 1, b, b + 3, b + 2]
        }
        var run: Float = 0
        for k in 0..<xs.count - 1 {
            let (a, b, ya, yb) = (xs[k], xs[k + 1], under[k], under[k + 1])
            for s: Float in [-1, 1] {
                let z = s * depth / 2, m = Vec3(0, 0, s)
                quad([Vec3(a, ya, z), Vec3(b, yb, z), Vec3(b, top, z), Vec3(a, top, z)], [m, m, m, m], [Vec2(a, -ya), Vec2(b, -yb), Vec2(b, -top), Vec2(a, -top)])
            }
            func inward(_ x: Float, _ y: Float) -> Vec3 { abs(a + b) / 2 < radius ? simd_normalize(Vec3(-x, -y, 0) + Vec3(0, -1e-4, 0)) : Vec3(0, -1, 0) }
            let l = simd_distance(Vec2(a, ya), Vec2(b, yb))
            quad([Vec3(a, ya, -depth / 2), Vec3(b, yb, -depth / 2), Vec3(b, yb, depth / 2), Vec3(a, ya, depth / 2)], [inward(a, ya), inward(b, yb), inward(b, yb), inward(a, ya)],
                 [Vec2(run, 0), Vec2(run + l, 0), Vec2(run + l, depth), Vec2(run, depth)])
            run += l
        }
        return Mesh(positions: p, normals: n0, uvs: t, indices: i)
    }

    private static func cloister() throws -> Scene {
        let stone = try Assets.surface("large_sandstone_blocks", normal: 1).with { $0.baseColor = RGB(1.9, 1.75, 1.55) }
        let smooth = try Assets.surface("white_plaster_02").with { $0.baseColor = RGB(0.86, 0.76, 0.62) }
        let carved = Material().with { $0.baseColor = RGB(0.56, 0.47, 0.36); $0.pattern = .concrete(dark: RGB(0.40, 0.33, 0.25), polish: 0.3, scale: 5); $0.roughness = 0.75; $0.bump = 0.004; $0.diffuseRoughness = 0.5 }
        let floor = try Assets.surface("cobblestone_floor_08").with { $0.baseColor = RGB(0.9, 0.86, 0.80); $0.roughness = 0.75 }
        let bay: Float = 3.6, walk: Float = 4.2, spring: Float = 2.75, bays = 11, crown: Float = 1.8
        // Column with an Attic base and a flared capital.
        let shaft: Float = 0.155
        var profile: [Vec2] = [Vec2(0, 0.55), Vec2(0.25, 0.55), Vec2(0.25, 0.60)]
        for k in 0...8 { let a = Float(k) / 8 * .pi - .pi / 2; profile.append(Vec2(0.215 + 0.035 * cosf(a), 0.635 + 0.035 * sinf(a))) }
        profile += [Vec2(0.200, 0.685), Vec2(0.192, 0.71)]
        for k in 0...8 { let a = Float(k) / 8 * .pi - .pi / 2; profile.append(Vec2(0.185 + 0.022 * cosf(a), 0.735 + 0.022 * sinf(a))) }
        profile += [Vec2(shaft + 0.012, 0.775)]
        for k in 0...12 { let v = Float(k) / 12; profile.append(Vec2(shaft + 0.008 * (1 - v) - 0.012 * v * v, 0.79 + v * 1.50)) }
        for k in 0...6 { let a = Float(k) / 6 * .pi - .pi / 2; profile.append(Vec2(shaft + 0.018 * cosf(a), 2.315 + 0.018 * sinf(a))) }
        for k in 0...14 { let v = Float(k) / 14; profile.append(Vec2(shaft + 0.02 * v + 0.115 * v * v * v, 2.34 + v * 0.27)) }
        profile += [Vec2(0.30, 2.62), Vec2(0, 2.62)]
        let column = Mesh.lathe(profile, segments: 96, smoothAngle: 32)
        let panel = arch(width: bay, radius: bay / 2 - 0.30, top: crown + 0.75, depth: 0.5, tile: 2.2)
        // Groin vault: the higher of two crossing barrels.
        let vault = Mesh.parametric(columns: 96, rows: 96) { u, v in
            let x = (u - 0.5) * 2, z = (v - 0.5) * 2
            return Vec3(x * walk / 2, crown * max(sqrtf(max(1 - x * x, 0)), sqrtf(max(1 - z * z, 0))), z * bay / 2)
        }
        vault.uvs = vault.positions.map { Vec2($0.x, $0.z) / 2.4 }
        func rib(_ a: Vec2, _ b: Vec2, _ r: Float) -> Mesh {
            .tube(radius: r, sides: 14, segments: 48) { t in
                let q = a + (b - a) * t, s = t * 2 - 1
                return Vec3(q.x, crown * sqrtf(max(1 - s * s, 0)) - r * 0.4, q.y)
            }
        }
        let w = walk / 2, d = bay / 2
        let diagonals = [rib(Vec2(-w, -d), Vec2(w, d), 0.075), rib(Vec2(w, -d), Vec2(-w, d), 0.075)], transverse = rib(Vec2(-w, -d), Vec2(w, -d), 0.11)
        let boss = Mesh.sphere(radius: 0.15, segments: 48)

        var parts = [Object]()
        for k in -1..<bays {
            let z = -(Float(k) + 0.5) * bay
            parts.append(Object(panel, stone).position(0, spring, 0).rotation(degrees: 90).position(-w - 0.2, 0, z))
            parts.append(Object(vault, smooth).position(0, spring, z))
            for m in diagonals + [transverse] { parts.append(Object(m, carved).position(0, spring, z)) }
            parts.append(Object(boss, carved).scale(Vec3(1, 0.45, 1)).position(0, spring + crown - 0.05, z))
            // Twin columns on the open side, half columns against the wall.
            for x: Float in [-w - 0.36, -w - 0.04] { parts.append(Object(column, carved).position(x, 0, z - d)) }
            parts.append(block(Vec3(-w - 0.62, 2.62, z - d - 0.32), Vec3(-w + 0.22, spring, z - d + 0.32), carved, bevel: 0.015))
            parts.append(Object(column, carved).position(w - 0.02, 0, z - d))
            parts.append(block(Vec3(w - 0.32, 2.62, z - d - 0.30), Vec3(w + 0.2, spring, z - d + 0.30), carved, bevel: 0.015))
        }
        let length = Float(bays) * bay
        parts.append(block(Vec3(-w - 0.62, 0, -length), Vec3(-w + 0.22, 0.55, 4), stone, bevel: 0.02, tile: 2.2))
        parts.append(block(Vec3(w, 0, -length), Vec3(w + 0.5, spring + crown + 0.6, 6), stone, bevel: 0, tile: 2.6))
        parts.append(block(Vec3(-w - 0.6, spring + crown + 0.12, -length), Vec3(w + 0.5, spring + crown + 0.8, 6), stone, bevel: 0))
        parts.append(block(Vec3(-w - 0.7, -0.2, -length), Vec3(w + 0.5, 0, 6), floor, bevel: 0, tile: 2.0))
        // The end wall has a doorway onto the light.
        parts.append(Object(arch(width: walk + 1.2, radius: 0.95, top: 4, depth: 0.5, tile: 2.2), stone).position(0, 2.0, -length))
        for s: Float in [-1, 1] { parts.append(block(Vec3(s * 0.95, 0, -length - 0.25), Vec3(s * 2.8, 2.0, -length + 0.25), stone, bevel: 0.01, tile: 2.2)) }
        parts.append(block(Vec3(w - 0.55, 0, -length), Vec3(w + 0.1, 0.55, 4), carved, bevel: 0.02))          // bench
        // Opposite wing across the garden.
        parts.append(block(Vec3(-26, 0, -length - 8), Vec3(-25, 5.4, 12), stone, bevel: 0, tile: 2.6))

        let trees = [Flora.leafy(try Assets.model("island_tree_01"), translucency: 0.45).rooted(), Flora.leafy(try Assets.model("island_tree_02"), translucency: 0.45).rooted()]
        let shrubs = Flora.leafy(try Assets.model("shrub_02"), translucency: 0.4).variants
        let sod = Flora.grassPatches(count: 4, size: 1.5, blades: 6000, height: 0.05...0.12, width: 0.004, seed: 8)
        return Scene {
            Camera(from: Vec3(0.75, 1.55, 3.2), lookingAt: Vec3(-0.35, 1.72, -8), focalLength: 24, fStop: 8)
            Environment.sky(Sky(sunElevation: 33, sunAzimuth: -62, turbidity: 1.3))
            Fog(bounds: Bounds(min: Vec3(-w - 0.7, 0, -length), max: Vec3(w, 4.6, 6)), scattering: .gray(0.010), anisotropy: 0.6)
            Model(parts)
            Object(.plane(width: 200, depth: 200), .matte(RGB(0.09, 0.10, 0.04))).position(0, -0.12, 0)
            Flora.scatter(sod, count: 2600, seed: 9) { rng in .planted(at: Vec3(rng.float(-25...(-2.9)), -0.12, rng.float(-45...6)), turn: rng.float(0...360), scale: rng.float(0.9...1.2)) }
            Flora.scatter(shrubs, count: 46, seed: 10) { rng in .planted(at: Vec3(rng.float(-24...(-8)), -0.12, rng.float(-44...2)), turn: rng.float(0...360), scale: rng.float(0.35...0.7)) }
            for (k, p) in [Vec3(-9.5, -0.12, -8), Vec3(-15, -0.12, -19), Vec3(-9, -0.12, -31)].enumerated() { trees[k % 2].scale(1.3).rotation(degrees: Float(k) * 110).position(p) }
        }
    }
}
