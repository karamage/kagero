import Foundation
import Testing
import simd
@testable import Kagero

/// One renderer per test keeps them independent; the images are tiny.
private func average(_ scene: Scene, samples: Int = 1024, size: Int = 8, depth: Int = 64, center: Bool = true) throws -> RGB {
    let r = try Renderer(settings: RenderSettings(width: size, height: size).with { $0.indirectClamp = 0; $0.maxDepth = depth; $0.filterRadius = 0 })
    try r.load(scene)
    try r.render(samples: samples)
    let p = try r.linearImage().pixels.reduce(Vec4(), +) / Float(size * size)
    return RGB(p.x, p.y, p.z)
}
private func isClose(_ a: RGB, _ b: RGB, _ tolerance: Float) -> Bool { simd_reduce_max(simd_abs(a - b)) <= tolerance }

/// Looks straight at the middle of a unit sphere, narrow enough to stay on it.
private func furnace(_ m: Material, color: RGB = .gray(1), samples: Int = 1024, focalLength: Float = 120) throws -> RGB {
    try average(Scene {
        Camera(position: Vec3(0, 0, 5), target: Vec3(), focalLength: focalLength)
        Environment.constant(color)
        Object(.sphere(radius: 1, segments: 256), m)
    }, samples: samples)
}

@Suite("Physics", .serialized) struct PhysicsTests {
    /// Radiance of a Lambertian floor below a square light, against numerical integration.
    @Test func areaLightMatchesAnalyticIrradiance() throws {
        let rho: Float = 0.6, le: Float = 5, h: Float = 2, side: Float = 1.5
        var e: Double = 0; let n = 400
        for i in 0..<n { for j in 0..<n {
            let x = (Double(i) + 0.5) / Double(n) * Double(side) - Double(side) / 2, z = (Double(j) + 0.5) / Double(n) * Double(side) - Double(side) / 2
            let d2 = x * x + z * z + Double(h * h)
            e += Double(h * h) / (d2 * d2) * Double(side * side) / Double(n * n)
        } }
        let expected = Float(e) * le * rho / .pi
        let got = try average(Scene {
            Camera(position: Vec3(3, 1, 0), target: Vec3(), focalLength: 2000)
            Environment.black
            Object(.plane(width: 50, depth: 50), Material().with { $0.baseColor = .gray(rho); $0.roughness = 1; $0.ior = 1.0001 })
            Object(.plane(width: side, depth: side), .light(.gray(1), intensity: le)).rotation(degrees: 180, axis: Vec3(1, 0, 0)).position(0, h, 0)
        })
        #expect(isClose(got, .gray(expected), expected * 0.02), "got \(got), expected \(expected)")
    }

    @Test(arguments: [Float(0), 0.1, 0.3, 0.6, 1]) func whiteMetalConservesEnergy(roughness: Float) throws {
        let c = try furnace(Material().with { $0.baseColor = .gray(1); $0.metallic = 1; $0.roughness = roughness })
        #expect(isClose(c, .gray(1), 0.03), "roughness \(roughness): \(c)")
    }
    @Test(arguments: [Float(0), 0.2, 0.5, 1]) func whiteDielectricConservesEnergy(roughness: Float) throws {
        let c = try furnace(Material().with { $0.baseColor = .gray(1); $0.roughness = roughness })
        #expect(isClose(c, .gray(1), 0.04), "roughness \(roughness): \(c)")
    }
    @Test func dustySurfaceConservesEnergy() throws {
        let c = try furnace(Material().with { $0.baseColor = .gray(1); $0.roughness = 1; $0.diffuseRoughness = 1 })
        #expect(isClose(c, .gray(1), 0.04), "\(c)")
    }
    @Test func clearGlassIsInvisibleInFurnace() throws {
        #expect(isClose(try furnace(.glass(abbe: 0)), .gray(1), 0.01))
        #expect(isClose(try furnace(.glass(abbe: 30), samples: 4096), .gray(1), 0.03), "dispersion must not change the mean")
    }
    @Test func roughGlassLosesLittleEnergy() throws {
        let c = try furnace(.glass(abbe: 0).with { $0.roughness = 0.2 })
        #expect(c.x > 0.95 && c.x < 1.02, "\(c)")
    }
    @Test func subsurfaceApproachesItsAlbedo() throws {
        let color = RGB(0.8, 0.5, 0.3)
        let c = try furnace(Material().with { $0.baseColor = color; $0.subsurface = 1; $0.subsurfaceRadius = .gray(0.01); $0.ior = 1.0001; $0.roughness = 1 }, samples: 4096)
        #expect(isClose(c, color, 0.06), "\(c)")
    }
    @Test func scatteringMediumConservesEnergy() throws {
        let c = try furnace(.glass(abbe: 0).with { $0.scattering = .gray(2) }, samples: 2048)
        #expect(isClose(c, .gray(1), 0.04), "\(c)")
    }
    @Test func beerLambertAbsorption() throws {
        // Straight through the centre of a sphere of index ~1: the path length is 2.
        let tint = RGB(0.7, 0.5, 0.3)
        let c = try furnace(.glass(ior: 1.0005, abbe: 0, tint: tint, tintDepth: 2), focalLength: 3000)
        #expect(isClose(c, tint, 0.03), "\(c)")
    }

    /// RGB -> spectrum -> RGB must be the identity for light and for reflectance.
    @Test(arguments: [RGB(1, 1, 1), RGB(0.9, 0.2, 0.1), RGB(0.1, 0.6, 0.2), RGB(0.05, 0.1, 0.7), RGB(0.02, 0.02, 0.03), RGB(0.8, 0.7, 0.1)])
    func colorsSurviveSpectralRoundTrip(color: RGB) throws {
        let light = try average(Scene {
            Camera(position: Vec3(0, 0, 5), target: Vec3(0, 0, 6)); Environment.constant(color); Object(.sphere(radius: 0.1))
        }, samples: 4096)
        #expect(isClose(light, color, 0.012), "light \(light) vs \(color)")
        let surface = try furnace(Material().with { $0.baseColor = color; $0.roughness = 1; $0.ior = 1.0001 }, samples: 4096)
        #expect(isClose(surface, color, 0.02), "surface \(surface) vs \(color)")
    }

    /// A lens cannot change radiance, only lose some to reflection: (1 - 0.04)^2 plus inter-reflections.
    @Test func radianceIsConservedThroughALens() throws {
        let c = try average(Scene {
            Camera(position: Vec3(0, 0, -8), target: Vec3(), focalLength: 3000)
            Environment.black
            Object(.sphere(radius: 1, segments: 256), .glass(ior: 1.5, abbe: 0))
            Object(.plane(width: 6, depth: 6), .light(.gray(1), intensity: 1)).rotation(degrees: -90, axis: Vec3(1, 0, 0)).position(0, 0, 4)
        })
        #expect(abs(c.x - 0.923) < 0.01, "\(c)")
    }
    @Test func glassInvertsTheWorldBehindIt() throws {
        let r = try Renderer(settings: RenderSettings(width: 64, height: 64)), upper = RGB(1, 0, 0), lower = RGB(0, 0, 1)
        let w = 64, h = 32
        try r.load(Scene {
            Camera(position: Vec3(0, 0, 5), target: Vec3(), focalLength: 100)
            Environment(.pixels((0..<w * h).map { $0 / w < h / 2 ? upper : lower }, width: w, height: h))
            Object(.sphere(radius: 1, segments: 256), .glass(ior: 1.5, abbe: 0))
        })
        try r.render(samples: 64)
        let image = try r.linearImage()
        #expect(image[32, 12].z > image[32, 12].x, "the top of the sphere should show the lower half")
        #expect(image[32, 52].x > image[32, 52].z)
    }

    @Test func shadowsAreCast() throws {
        func floor(_ blocker: Bool) throws -> Float {
            try average(Scene {
                Camera(position: Vec3(6, 1, 0), target: Vec3(), focalLength: 1500); Environment.black
                Object(.plane(width: 50, depth: 50), .matte(.gray(0.5)))
                Object(.sphere(radius: 0.1), .light(.gray(1), intensity: 100)).position(0, 4, 0)
                if blocker { Object(.sphere(radius: 0.8), .matte(.gray(0.1))).position(0, 2, 0) }
            }).x
        }
        let open = try floor(false), blocked = try floor(true)
        #expect(open > 0.01 && blocked < open * 0.05, "open \(open), blocked \(blocked)")
    }

    /// Coarse meshes start shadow rays off the surface; those rays must still stop short of the light.
    @Test func coarseMeshesAreNotShadowedByTheirOwnLight() throws {
        func image(_ segments: Int) throws -> [Vec4] {
            let r = try Renderer(settings: RenderSettings(width: 32, height: 32)); try r.load(Scene {
                Camera(position: Vec3(0, 0, 5), target: Vec3(), focalLength: 150); Environment.black
                Object(.sphere(radius: 1, segments: segments), .matte(.gray(0.5), roughness: 1))
                Object(.plane(width: 1, depth: 1), .light(.gray(1), intensity: 20)).rotation(degrees: -90, axis: Vec3(1, 0, 0)).position(0, 1.2, 3)
            })
            try r.render(samples: 256); return try r.linearImage().pixels
        }
        for (a, b) in zip(try image(24), try image(256)) { #expect(abs(a.x / b.x - 1) < 0.15, "coarse \(a.x), fine \(b.x)") }
    }

    // MARK: Outdoors

    /// Light reaches the bed in a straight line but leaves by refraction. Both halves must balance.
    @Test func clearWaterOverWhiteBedIsInvisible() throws {
        let r = try Renderer(settings: RenderSettings(width: 16, height: 16).with { $0.maxDepth = 200; $0.indirectClamp = 0 }); try r.load(Scene {
            Camera(position: Vec3(0, 6, 3), target: Vec3(), focalLength: 200); Environment.constant(.gray(1))
            Object(.plane(width: 4000, depth: 4000), .matte(.gray(1), roughness: 1).with { $0.ior = 1.0001; $0.diffuseRoughness = 0 }).position(0, -1, 0)
            Object(.plane(width: 4000, depth: 4000), .water(.gray(1), depth: 0, waves: 0))
        })
        try r.render(samples: 512)
        let p = try r.linearImage().pixels, mean = p.reduce(0) { $0 + $1.y } / Float(p.count)
        #expect(abs(mean - 1) < 0.03, "furnace reads \(mean) \(mean > 1 ? "too bright" : "too dark")")
    }

    @Test func leavesGlowWhenLitFromBehind() throws {
        func image(_ translucency: Float) throws -> Vec4 {
            let r = try Renderer(settings: RenderSettings(width: 8, height: 8)); try r.load(Scene {
                Camera(position: Vec3(0, 0, 3), target: Vec3(), focalLength: 200); Environment.black
                Object(.plane(width: 2, depth: 2), .leaf(RGB(0.1, 0.3, 0.05), translucency: translucency)).rotation(degrees: 90, axis: Vec3(1, 0, 0))
                Object(.plane(width: 1, depth: 1), .light(.gray(1), intensity: 10)).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position(0, 0, -2)
            })
            try r.render(samples: 256); return try r.linearImage().pixels[36]
        }
        let opaque = try image(0), leaf = try image(0.5)
        #expect(opaque.y < 1e-4)
        #expect(leaf.y > 0.02 && leaf.y > leaf.x * 1.5 && leaf.x > leaf.z)
    }

    @Test func distantLandFadesIntoTheSky() throws {
        let sky = Environment.sky(Sky(sunElevation: 40, sunAzimuth: 90))
        func image(_ wall: Bool) throws -> Vec4 {
            let r = try Renderer(settings: RenderSettings(width: 8, height: 8)); try r.load(Scene {
                Camera(position: Vec3(0, 50, 0), target: Vec3(0, 50.8, -40), focalLength: 400); sky; Haze(visibility: 2)
                Object(.plane(width: 40000, depth: 8000), .matte(.gray(0))).rotation(degrees: 90, axis: Vec3(1, 0, 0)).position(0, wall ? 0 : -9000, -30000)
            })
            try r.render(samples: 64); return try r.linearImage().pixels[36]
        }
        let land = try image(true), clear = try image(false)
        for c in 0..<3 { #expect(abs(land[c] / clear[c] - 1) < 0.05, "land \(land), sky \(clear)") }
    }

    @Test func cloudsShadeTheGround() throws {
        func ground(_ coverage: Float?) throws -> Float {
            let r = try Renderer(settings: RenderSettings(width: 16, height: 16)); try r.load(Scene {
                Camera(position: Vec3(0, 20, 0), target: Vec3(0, 0, -1), focalLength: 50); Environment.sky(Sky(sunElevation: 50))
                if let coverage { Clouds(coverage: coverage) }
                Object(.plane(width: 100, depth: 100), .matte(.gray(0.5)))
            })
            try r.render(samples: 64); let p = try r.linearImage().pixels; return p.reduce(0) { $0 + $1.y } / Float(p.count)
        }
        let clear = try ground(nil), overcast = try ground(1)
        #expect(overcast < clear * 0.5 && overcast > clear * 0.02, "clear \(clear), overcast \(overcast)")
        #expect(throws: KageroError.self) {
            try Renderer(settings: RenderSettings(width: 8, height: 8)).load(Scene { Environment.constant(.gray(1)); Clouds(); Object(.sphere()) })
        }
    }

    @Test func scatteredCopiesMatchObjects() throws {
        let mesh = Mesh.sphere(radius: 0.4, segments: 32), paint = Material.plastic(RGB(0.8, 0.2, 0.1)), at = [Vec3(-1, 0, 0), Vec3(1, 0.3, -1)]
        func image(@SceneBuilder _ content: () -> [SceneElement]) throws -> [Vec4] {
            let r = try Renderer(settings: RenderSettings(width: 32, height: 24)); let s = Scene(content); s.camera = Camera(position: Vec3(0, 0, 6), target: Vec3()); try r.load(s)
            try r.render(samples: 16); return try r.linearImage().pixels
        }
        let a = try image { for p in at { Object(mesh, paint).position(p) } }, b = try image { Scatter(Model([Object(mesh, paint)]), at: at.map { .translation($0) }) }
        for (x, y) in zip(a, b) { #expect(simd_reduce_max(abs(x - y)) < 1e-4) }
    }

    @Test func fogScattersAndConserves() throws {
        let b = Bounds(min: .init(repeating: -2), max: .init(repeating: 2))
        let c = try average(Scene {
            Camera(position: Vec3(0, 0, 8), target: Vec3(), focalLength: 200); Environment.constant(.gray(1))
            Fog(bounds: b, scattering: .gray(0.4)); Object(.sphere(radius: 0.001))
        })
        #expect(isClose(c, .gray(1), 0.03), "\(c)")
    }
}
