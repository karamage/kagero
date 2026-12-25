import Foundation
import Kagero
import simd

/// Scenes built from CC0 scans, aiming to pass for photographs.
extension Gallery {
    static let photographs: [GalleryScene] = [
        GalleryScene("chess", "Chess set, macro lens, evening light", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.65); $0.toneMap = .agxPunchy; $0.whiteBalance = 4500; $0.grain = 0.2 }
        } make: {
            let table = try Assets.surface("wood_table_001", roughness: 0.8)
            let set = Chess.play(try Assets.model("chess_set"), Chess.opening)
            return try Scene {
                Camera(from: Vec3(-0.50, 0.17, 0.10), lookingAt: Vec3(0.02, 0.022, -0.01), focalLength: 46, fStop: 4, focusOn: Vec3(-0.03, 0.05, 0.0)).with { $0.apertureBlades = 9; $0.catEye = 0.4 }
                try Environment.hdri(Assets.hdri("lythwood_room"), rotation: 200)
                set
                Object(.plane(width: 3, depth: 3, uvPerUnit: 1), table).position(0, -0.0005, 0)
            }
        },
        GalleryScene("still-life", "Fruit, brass and wine in window light, after the Dutch masters", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(-0.35); $0.toneMap = .agxPunchy; $0.whiteBalance = 5600; $0.grain = 0.3; $0.vignette = 1 }
            $0.maxDepth = 24
        } make: {
            let bowl = try Assets.model("wooden_bowl_01"), pears = try Assets.model("food_pears_asian_01"), pomegranate = try Assets.model("food_pomegranate_01")
            let lemon = try Assets.model("lemon"), goblets = try Assets.model("brass_goblets"), vase = try Assets.model("ceramic_vase_01"), lime = try Assets.model("food_lime_01")
            let table = try Assets.surface("wood_table_001", roughness: 0.75), plaster = try Assets.surface("white_plaster_02").with { $0.baseColor = RGB(0.30, 0.26, 0.21); $0.uvScale = Vec2(2, 2) }
            return Scene {
                Camera(from: Vec3(0.02, 0.30, 1.35), lookingAt: Vec3(0.02, 0.150, 0), focalLength: 56, fStop: 4, focusOn: Vec3(0, 0.1, 0.10)).with { $0.apertureBlades = 8 }
                Environment.constant(RGB(0.02, 0.024, 0.03))
                // A tall window to the left.
                Object(.plane(width: 1.1, depth: 1.3), .light(.blackbody(6200), intensity: 16)).rotation(degrees: -90, axis: Vec3(0, 0, 1)).rotation(degrees: -20).position(-1.5, 0.75, 0.55)
                Object(.box(size: Vec3(2.4, 0.05, 0.9), bevel: 0.004), table.with { $0.uvScale = Vec2(0.6, 1.4) }).position(0, -0.025, 0)
                Object(.plane(width: 6, depth: 4), plaster).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position(0, 1, -0.75)
                bowl.position(-0.05, 0, -0.02)
                pears.scale(1.1).position(-0.05, 0.050, -0.01)
                pomegranate.rotation(degrees: 25, axis: Vec3(0, 0, 1)).grounded().position(0.19, 0, 0.13)
                lemon.rotation(degrees: 90, axis: Vec3(0, 0, 1)).rotation(degrees: 35).grounded().position(-0.235, 0, 0.19)
                lime.rotation(degrees: 80, axis: Vec3(1, 0, 0)).rotation(degrees: 50).grounded().position(0.085, 0, 0.19)
                vase.position(-0.33, 0, -0.16)
                Model([goblets.objects[0]]).grounded().position(0.37, 0, -0.10)
                Object(Glassware.wineGlass(), .glass(ior: 1.52, abbe: 60)).position(0.235, 0, -0.03)
                Object(Glassware.wine(), .liquid(RGB(0.42, 0.015, 0.02), depth: 0.022, ior: 1.345)).position(0.235, 0, -0.03)
            }
        },
        GalleryScene("camera", "Vintage camera on a walnut desk", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(-0.4); $0.toneMap = .agxPunchy; $0.grain = 0.2 }
        } make: {
            let camera = try Assets.model("Camera_01"), table = try Assets.surface("wood_table_001", roughness: 0.6), watch = try Assets.model("vintage_pocket_watch")
            return try Scene {
                Camera(from: Vec3(0.17, 0.125, 0.44), lookingAt: Vec3(0.0, 0.030, 0.045), focalLength: 50, fStop: 4.5, focusOn: Vec3(0.02, 0.036, 0.07)).with { $0.apertureBlades = 9; $0.catEye = 0.5 }
                try Environment.hdri(Assets.hdri("comfy_cafe"), rotation: 60)
                camera
                watch.rotation(degrees: -90, axis: Vec3(1, 0, 0)).grounded().rotation(degrees: -28).position(0.105, 0, 0.135)
                Object(.plane(width: 3, depth: 3, uvPerUnit: 1.2), table)
            }
        },
        GalleryScene("bust", "Marble bust with subsurface scattering", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(-1.2); $0.toneMap = .agx; $0.contrast = 1.1; $0.grain = 0.2 }
        } make: {
            let bust = try Assets.model("marble_bust_01").mapMaterials { $0.with { $0.subsurface = 0.7; $0.subsurfaceRadius = RGB(0.004, 0.003, 0.0022) } }
            return Scene {
                Camera(from: Vec3(0.55, 0.40, 1.35), lookingAt: Vec3(0.0, 0.265, 0), focalLength: 58, fStop: 2.8, focusOn: Vec3(0.02, 0.36, 0.1))
                Environment.constant(RGB(0.012, 0.014, 0.018))
                Object(.plane(width: 0.7, depth: 1.2), .light(.blackbody(4600), intensity: 22)).rotation(degrees: -90, axis: Vec3(0, 0, 1)).rotation(degrees: -35).position(-1.1, 0.75, 0.8)
                Object(.plane(width: 0.25, depth: 1.2), .light(.blackbody(9000), intensity: 14)).rotation(degrees: 90, axis: Vec3(0, 0, 1)).rotation(degrees: 35).position(0.9, 0.6, -0.8)
                bust
                Object(.cylinder(radius: 0.21, height: 0.06, bevel: 0.004), .matte(.gray(0.035), roughness: 0.4).with { $0.imperfections = 0.5 }).position(0, -0.03, 0)
                Object(.plane(width: 8, depth: 8), .matte(.gray(0.05))).position(0, -0.06, 0)
                Object(.plane(width: 40, depth: 6), .matte(RGB(0.10, 0.11, 0.125))).rotation(degrees: 90, axis: Vec3(1, 0, 0)).rotation(degrees: 22).position(-0.8, 1.5, -2.2)
            }
        },
        GalleryScene("interior", "Morning sun through a dusty room", needsAssets: true) {
            $0.development = Development().with { $0.exposure = .auto(0.75); $0.toneMap = .agxPunchy; $0.whiteBalance = 5900; $0.bloom = 0.06; $0.grain = 0.2 }
            $0.maxDepth = 24; $0.indirectClamp = 8
        } make: {
            let chair = try Assets.model("ArmChair_01"), plant = try Assets.model("potted_plant_01"), table = try Assets.model("WoodenTable_01"), tea = try Assets.model("tea_set_01")
            let floor = try Assets.surface("herringbone_parquet", roughness: 0.75), wall = try Assets.surface("white_plaster_02").with { $0.baseColorTexture = nil; $0.baseColor = RGB(0.74, 0.71, 0.64); $0.normalScale = 0.6 }
            let w: Float = 4.6, d: Float = 5.0, h: Float = 2.9                 // room, x = -w/2 carries the windows
            let frame = Material.plastic(.gray(0.78), roughness: 0.4)
            func panel(_ size: Vec3, _ at: Vec3) -> Object { Object(.box(size: size, bevel: 0.002), wall.with { $0.uvScale = Vec2(1.5, 1.5) }).position(at) }
            let windows: [Float] = [-1.15, 0.65], ww: Float = 1.15, sill: Float = 0.75, head: Float = 2.45, x = -w / 2 - 0.1
            return Scene {
                Camera(from: Vec3(1.75, 1.35, 2.35), lookingAt: Vec3(-0.70, 0.84, -1.0), focalLength: 29, fStop: 8)
                Environment.sky(Sky(sunElevation: 27, sunAzimuth: -68, turbidity: 1.6))
                Fog(bounds: Bounds(min: Vec3(-w / 2, 0, -d / 2), max: Vec3(w / 2, h, d / 2)), scattering: .gray(0.010), anisotropy: 0.55)
                Object(.plane(width: w + 1, depth: d + 1, uvPerUnit: 0.55), floor)
                panel(Vec3(w + 0.6, 0.1, d + 0.6), Vec3(0, h + 0.05, 0))                 // ceiling
                panel(Vec3(w + 0.6, h, 0.1), Vec3(0, h / 2, -d / 2 - 0.05))              // back
                panel(Vec3(w + 0.6, h, 0.1), Vec3(0, h / 2, d / 2 + 0.05))               // behind the camera
                panel(Vec3(0.1, h, d + 0.6), Vec3(w / 2 + 0.05, h / 2, 0))               // right
                panel(Vec3(0.2, sill, d + 0.2), Vec3(x, sill / 2, 0))                    // window wall
                panel(Vec3(0.2, h - head, d + 0.2), Vec3(x, (h + head) / 2, 0))
                panel(Vec3(0.2, head - sill, d / 2 + windows[0] - ww / 2), Vec3(x, (head + sill) / 2, (-d / 2 + windows[0] - ww / 2) / 2))
                panel(Vec3(0.2, head - sill, windows[1] - windows[0] - ww), Vec3(x, (head + sill) / 2, (windows[0] + windows[1]) / 2))
                panel(Vec3(0.2, head - sill, d / 2 - windows[1] - ww / 2), Vec3(x, (head + sill) / 2, (d / 2 + windows[1] + ww / 2) / 2))
                for z in windows {
                    Object(.box(size: Vec3(0.32, 0.04, ww + 0.14), bevel: 0.006), frame).position(x + 0.08, sill, z)
                    for k in 0...2 { Object(.box(size: Vec3(0.05, head - sill, k == 1 ? 0.035 : 0.06), bevel: 0.004), frame).position(x, (head + sill) / 2, z + (Float(k) - 1) * (ww / 2 - 0.02)) }
                    for k in 0...3 { Object(.box(size: Vec3(0.045, k == 0 || k == 3 ? 0.06 : 0.03, ww), bevel: 0.004), frame).position(x, sill + 0.03 + (head - sill - 0.06) * Float(k) / 3, z) }
                }
                for (z, s) in [(-d / 2 + 0.012, Vec3(w, 0.11, 0.024))] { Object(.box(size: s, bevel: 0.004), frame).position(0, 0.055, z) }
                Object(.box(size: Vec3(0.024, 0.11, d), bevel: 0.004), frame).position(-w / 2 + 0.012, 0.055, 0)
                chair.rotation(degrees: 48).position(-0.95, 0, -1.25)
                plant.scale(1.15).position(-1.72, 0.016, -2.0)
                table.scale(0.7).rotation(degrees: 12).position(0.55, 0, -1.0)
                Model([tea.objects[5], tea.objects[9]]).position(0.347, 0, -0.063).rotation(degrees: 30).position(0.45, 0.385, -0.98)
                Model([tea.objects[1]]).position(-0.153, 0, -0.048).rotation(degrees: -40).position(0.72, 0.385, -0.96)
                // A framed print on the back wall.
                Object(.box(size: Vec3(0.86, 1.10, 0.03), bevel: 0.004), .plastic(.srgb(0x2A211B), roughness: 0.35)).position(0.35, 1.62, -d / 2 + 0.015)
                Object(.box(size: Vec3(0.78, 1.02, 0.004), bevel: 0), .matte(.srgb(0xE9E2D3))).position(0.35, 1.62, -d / 2 + 0.031)
                for (k, color) in [UInt32(0xC98B4A), 0x3F5A57, 0xB4583A].enumerated() {
                    Object(.disk(radius: 0.26 - 0.055 * Float(k)), .matte(.srgb(color))).rotation(degrees: 90, axis: Vec3(1, 0, 0)).scale(Vec3(1, 1.25, 1))
                        .position(0.35 + 0.05 * Float(k), 1.66 - 0.09 * Float(k), -d / 2 + 0.0335 + 0.0004 * Float(k))
                }
            }
        },
    ]
}

/// Moves pieces of the scanned chess set by board square.
enum Chess {
    typealias Square = (file: Int, rank: Int)
    /// An early middlegame, arranged for the camera rather than for the players.
    static let opening: [(from: Square, to: Square)] = [
        ((3, 1), (3, 3)), ((3, 6), (3, 4)), ((1, 0), (2, 2)), ((6, 7), (5, 5)), ((2, 0), (6, 4)), ((4, 6), (4, 5)), ((5, 1), (5, 2)), ((0, 6), (0, 5)),
    ]
    static func play(_ set: Model, _ moves: [(from: Square, to: Square)]) -> Model {
        let step: Float = 0.058
        func centre(_ s: Square) -> Vec3 { Vec3(-0.203 + step * Float(s.file), 0, -0.203 + step * Float(s.rank)) }
        var out = set
        for m in moves {
            let a = centre(m.from), b = centre(m.to)
            for i in out.objects.indices {
                let box = Model([out.objects[i]]).bounds, c = box.center
                guard box.size.x < 0.06, abs(c.x - a.x) < step * 0.42, abs(c.z - a.z) < step * 0.42 else { continue }
                out.objects[i] = out.objects[i].position(b - a)
            }
        }
        return out
    }
}
