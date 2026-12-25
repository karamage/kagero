import Foundation
import Testing
import simd
@testable import Kagero
@testable import KageroGallery

@Suite("Building blocks") struct UnitTests {
    @Test func aliasTableReproducesItsDistribution() {
        let w: [Float] = [1, 0, 3, 0.5, 7, 2], t = makeAliasTable(w), n = Float(w.count)
        var p = [Float](repeating: 0, count: w.count)
        for (i, e) in t.enumerated() { p[i] += e.threshold / n; p[Int(e.alias)] += (1 - e.threshold) / n }
        for i in w.indices { #expect(abs(p[i] - w[i] / 13.5) < 1e-5); #expect(abs(t[i].pdf - w[i] / 13.5) < 1e-6) }
        #expect(makeAliasTable([0, 0]).allSatisfy { $0.pdf == 0.5 })
    }

    @Test func whitePointIsExact() {
        let white = SpectralData.xyzToRGB * SpectralData.whiteXYZ
        #expect(simd_reduce_max(simd_abs(white - 1)) < 1e-9)
        #expect(abs(SpectralData.whiteXYZ.y - 1) < 1e-9)
    }
    @Test func blackbodyColours() {
        #expect(RGB.blackbody(2700).x > RGB.blackbody(2700).z * 2)
        #expect(RGB.blackbody(12000).z > RGB.blackbody(12000).x)
        let m = ColorScience.whiteBalance(kelvin: 3200) * SIMD3<Double>(RGB.blackbody(3200))
        #expect(simd_reduce_max(simd_abs(m / m.y - 1)) < 1e-3)
    }

    static let solids: [(String, Mesh, Float)] = [
        ("sphere", .sphere(radius: 1, segments: 128), 4 * .pi / 3), ("box", .box(size: Vec3(1, 2, 3), bevel: 0), 6), ("rounded box", .box(size: Vec3(1, 1, 1), bevel: 0.001), 1),
        ("cylinder", .cylinder(radius: 0.5, height: 2, bevel: 0), .pi / 2), ("torus", .torus(radius: 1, tube: 0.3), 2 * .pi * .pi * 0.09),
    ]
    /// The signed volume checks both watertightness and outward orientation.
    @Test(arguments: 0..<solids.count) func primitivesAreClosedAndOutwardFacing(i: Int) {
        let (name, m, expected) = Self.solids[i]
        #expect(abs(volume(m) - expected) < expected * 0.01, "\(name): \(volume(m)) vs \(expected)")
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let k = (0..<3).map { Int(m.indices[t + $0]) }
            let g = simd_cross(m.positions[k[1]] - m.positions[k[0]], m.positions[k[2]] - m.positions[k[0]])
            if simd_length(g) > 1e-7 { #expect(simd_dot(g, m.normals[k[0]] + m.normals[k[1]] + m.normals[k[2]]) > 0, "\(name) triangle \(t / 3)") }
        }
    }
    @Test func brilliantCutIsClosed() {
        let m = Mesh.brilliantCut()
        #expect(volume(m) > 0.1 && volume(m) < 0.2, "\(volume(m))")
        // Sum of area vectors vanishes for a closed surface.
        var s = Vec3()
        for t in stride(from: 0, to: m.indices.count, by: 3) { let k = (0..<3).map { m.positions[Int(m.indices[t + $0])] }; s += simd_cross(k[1] - k[0], k[2] - k[0]) }
        #expect(simd_length(s) < 1e-4)
    }
    func volume(_ m: Mesh) -> Float {
        stride(from: 0, to: m.indices.count, by: 3).reduce(0) { s, t in
            let k = (0..<3).map { m.positions[Int(m.indices[t + $0])] }
            return s + simd_dot(k[0], simd_cross(k[1], k[2])) / 6
        }
    }

    @Test func radianceFilesDecode() throws {
        func file(_ body: [UInt8], _ size: String) -> Data { Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n\(size)\n".utf8) + Data(body) }
        let flat = try ImageFile.readRadiance(file([128, 64, 32, 129], "-Y 1 +X 1"), name: "t")
        #expect(simd_distance(flat[0, 0], Vec4(1, 0.5, 0.25, 1)) < 1e-6)
        let rle = try ImageFile.readRadiance(file([2, 2, 0, 8, 136, 128, 136, 128, 8, 128, 128, 128, 128, 128, 128, 128, 128, 136, 129], "-Y 1 +X 8"), name: "t")
        #expect(rle.pixels.allSatisfy { simd_distance($0, Vec4(1, 1, 1, 1)) < 1e-6 })
        for bad: [UInt8] in [[], [2, 2, 0, 8, 255, 1], [2, 2, 0, 8, 0, 0], [2, 2, 0, 8, 100, 1]] {
            #expect(throws: KageroError.self) { try ImageFile.readRadiance(file(bad, "-Y 1 +X 8"), name: "bad") }
        }
        #expect(throws: KageroError.self) { try ImageFile.readRadiance(Data("nonsense".utf8), name: "bad") }
    }

    private func gltf(_ json: String) throws -> Model {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kagero-\(UUID().uuidString).gltf")
        try Data(json.utf8).write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        return try Model(contentsOf: url)
    }
    @Test func gltfTriangleWithExtensions() throws {
        let p: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0], i: [UInt16] = [0, 1, 2]
        let data = p.withUnsafeBytes { Data($0) } + i.withUnsafeBytes { Data($0) }
        func doc(_ extra: String = "", count: Int = 3) -> String { """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"translation":[0,0,5],"children":[1]},{"mesh":0,"scale":[2,2,2]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":\(count),"type":"VEC3"},{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}],
         "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6}],
         "buffers":[{"byteLength":42,"uri":"data:application/octet-stream;base64,\(data.base64EncodedString())"}],
         "materials":[{"pbrMetallicRoughness":{"metallicFactor":0,"roughnessFactor":0.1},"extensions":{"KHR_materials_transmission":{"transmissionFactor":1},"KHR_materials_ior":{"ior":1.7},"KHR_materials_volume":{"thicknessFactor":1}}}]\(extra)}
        """ }
        let o = try #require(try gltf(doc()).objects.first)
        #expect(o.mesh.triangleCount == 1 && o.material.ior == 1.7 && o.material.transmission == 1 && !o.material.thinWalled)
        #expect(simd_distance(o.transform.point(Vec3(1, 0, 0)), Vec3(2, 0, 5)) < 1e-6)
        #expect(throws: KageroError.self) { try gltf(doc(count: 9999)) }
        #expect(throws: KageroError.self) { try gltf(doc(#","extensionsRequired":["KHR_draco_mesh_compression"]"#)) }
        #expect(throws: KageroError.self) { try gltf("{}") }
    }

    @Test func erosionCarvesDrainedMountains() {
        let peak: Float = 1500, f = Heightfield.eroded(resolution: 256, size: 9000, peak: peak, seed: 3) { x, z in simd_smoothstep(4400, 2500, simd_length(Vec2(x, z))) }
        #expect(f.heights.allSatisfy { $0.isFinite })
        #expect((0.3 * peak...2.5 * peak).contains(f.heights.max()!))
        // Running water leaves almost no pits: nearly every inner cell has a lower neighbour.
        let n = f.resolution; var pits = 0, inner = 0
        for r in 1..<n - 1 { for c in 1..<n - 1 where f.heights[r * n + c] > 30 {
            inner += 1; let h = f.heights[r * n + c]
            if (-1...1).allSatisfy({ j in (-1...1).allSatisfy { i in (i == 0 && j == 0) || f.heights[(r + j) * n + c + i] >= h } }) { pits += 1 }
        } }
        #expect(inner > 1000 && Float(pits) < 0.01 * Float(inner), "\(pits) pits in \(inner) cells")
        #expect(f.mesh(columns: 40, rows: 40).normals.allSatisfy { $0.y > 0 })
    }

    @Test func variantsAreSeparatedAndRooted() {
        let a = Object(.box(size: Vec3(1, 2, 1))).position(5, 3, 0), trunk = Object(.box(size: Vec3(1, 1, 1))).position(-4, 1, 2)
        let v = Model([a, trunk, trunk]).variants
        #expect(v.map(\.objects.count) == [1, 2])
        for m in v { #expect(abs(m.bounds.min.y) < 1e-5 && abs(m.bounds.center.x) < 1e-3 && abs(m.bounds.center.z) < 1e-3) }
        let grass = Mesh.grass(blades: 50); #expect(grass.triangleCount == 50 * 9 && grass.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
    }

    @Test func modelIOFormatsLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kagero-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let obj = dir.appendingPathComponent("quad.obj"), usd = dir.appendingPathComponent("quad.usda")
        try Data("mtllib q.mtl\nv 0 0 0\nv 2 0 0\nv 2 1 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\nusemtl red\nf 1/1 2/2 3/3 4/4\n".utf8).write(to: obj)
        try Data("newmtl red\nKd 0.8 0.1 0.1\n".utf8).write(to: dir.appendingPathComponent("q.mtl"))
        try Data("#usda 1.0\ndef Mesh \"q\" {\n int[] faceVertexCounts = [4]\n int[] faceVertexIndices = [0,1,2,3]\n point3f[] points = [(0,0,0),(2,0,0),(2,1,0),(0,1,0)]\n}\n".utf8).write(to: usd)
        for url in [obj, usd] {
            let m = try Model(contentsOf: url), b = m.bounds
            #expect(m.objects.reduce(0) { $0 + $1.mesh.triangleCount } == 2, "\(url.lastPathComponent)")
            #expect(simd_distance(b.size, Vec3(2, 1, 0)) < 1e-5)
            #expect(abs(abs(m.objects[0].mesh.normals[0].z) - 1) < 1e-4)
        }
        let c = try Model(contentsOf: obj).objects[0].material.baseColor
        #expect(c.x > c.y * 3, "material colour was not read: \(c)")
        #expect(throws: KageroError.self) { try Model(contentsOf: dir.appendingPathComponent("missing.obj")) }
        #expect(throws: KageroError.self) { try Model(contentsOf: dir.appendingPathComponent("q.mtl")) }
    }

    @Test func builderAndModifiers() {
        let s = Scene {
            Camera(position: Vec3(1, 2, 3), target: Vec3())
            for i in 0..<3 { Object(.box(), .gold).scale(2).position(Float(i), 0, 0) }
            if true { Fog(bounds: Bounds(min: Vec3(), max: Vec3(1, 1, 1)), scattering: .gray(0.1)) }
        }
        #expect(s.objects.count == 3 && s.fog != nil && s.camera.position == Vec3(1, 2, 3))
        #expect(s.objects[2].transform.point(Vec3(0.5, 0, 0)) == Vec3(3, 0, 0))
    }
    @Test func groundedModelsTouchTheFloorAfterRotation() {
        let m = Model([Object(.sphere(radius: 1), Material())]).rotation(degrees: 45, axis: Vec3(1, 0, 1)).position(3, 7, 1).grounded()
        #expect(abs(m.bounds.min.y) < 1e-5 && abs(m.bounds.max.y - 2) < 1e-3 && abs(m.bounds.center.x) < 1e-5)
    }
    @Test func lensProjectsLikeAPhotographerExpects() {
        var p = RenderParams()
        Camera(position: Vec3(0, 0, 10), target: Vec3(), focalLength: 50, fStop: 2).write(to: &p, width: 300, height: 200)
        #expect(abs(p.camPos.w - 0.0125) < 1e-7)            // 25 mm pupil
        #expect(abs(p.camRight.w - 0.36) < 0.003 && abs(p.camUp.w - 0.24) < 0.002)
        #expect(p.camForward.w == 10)
    }
}

@Suite("Rendering", .serialized) struct RenderingTests {
    private func demo() -> Scene {
        Scene {
            Camera(position: Vec3(0, 1.2, 4), target: Vec3(0, 0.5, 0)); Environment.sky(Sky())
            Object(.plane(width: 10, depth: 10), .matte(.gray(0.5))); Object(.sphere(radius: 0.5), .plastic(.srgb(0xC04020))).position(0, 0.5, 0)
        }
    }
    @Test func rendersAreDeterministic() throws {
        func image() throws -> [Vec4] {
            let r = try Renderer(settings: RenderSettings(width: 48, height: 32)); try r.load(demo()); try r.render(samples: 8); return try r.linearImage().pixels
        }
        #expect(try image() == image())
    }
    @Test func denoiserReducesErrorWithoutBias() throws {
        let r = try Renderer(settings: RenderSettings(width: 160, height: 100)); try r.load(demo())
        try r.render(samples: 2048); let reference = try r.linearImage()
        try r.reset(); try r.render(samples: 16)
        let noisy = try r.linearImage(), clean = try r.linearImage(denoise: true)
        func error(_ a: FloatImage) -> Float {
            var sum: Float = 0
            for (p, q) in zip(a.pixels, reference.pixels) {
                let x: Vec4 = p / (p + 1), y: Vec4 = q / (q + 1)
                sum += simd_length_squared(x - y)
            }
            return sum
        }
        func mean(_ a: FloatImage) -> Float { a.pixels.reduce(0) { $0 + $1.y } / Float(a.pixels.count) }
        #expect(error(clean) < error(noisy) * 0.5, "\(error(clean)) vs \(error(noisy))")
        #expect(abs(mean(clean) / mean(reference) - 1) < 0.03)
    }
    @Test func skyBehavesLikeTheSky() throws {
        func zenith(_ elevation: Float) throws -> RGB {
            let r = try Renderer(settings: RenderSettings(width: 4, height: 4))
            try r.load(Scene { Camera(position: Vec3(0, 1, 0), target: Vec3(0, 2, 0.01)); Environment.sky(Sky(sunElevation: elevation)); Object(.sphere(radius: 0.01)).position(0, -5, 0) })
            try r.render(samples: 256); let p = try r.linearImage()[1, 1]; return RGB(p.x, p.y, p.z)
        }
        let noon = try zenith(50), dusk = try zenith(2)
        #expect(noon.z > noon.x * 1.8, "the noon sky is blue: \(noon)")
        #expect(luminance(noon) > luminance(dusk) * 4)
    }
    @Test func allLayersAndFormatsWrite() throws {
        let r = try Renderer(settings: RenderSettings(width: 32, height: 20)); try r.load(demo()); try r.render(samples: 4)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kagero-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for ext in ["png", "jpg", "tiff", "exr"] { try r.write(to: dir.appendingPathComponent("x.\(ext)"), denoise: true) }
        let exr = try ImageFile.readLinear(dir.appendingPathComponent("x.exr")), direct = try r.linearImage(denoise: true)
        #expect(exr.width == 32 && exr.height == 20)
        #expect(simd_distance(exr[16, 10], direct[16, 10]) < 0.01)
        #expect(throws: KageroError.self) { try r.write(to: dir.appendingPathComponent("x.gif")) }
        for l in [Renderer.Layer.albedo, .normal, .depth] { #expect(try r.linearImage(l).pixels.contains { $0.x > 0 }) }
    }
    @Test func invalidScenesAreRejected() throws {
        let r = try Renderer(settings: RenderSettings(width: 8, height: 8))
        #expect(throws: KageroError.self) { try r.render(samples: 1) }
        #expect(throws: KageroError.self) { try r.load(Scene()) }
        #expect(throws: KageroError.self) { try r.load(Scene { Object(.sphere()).scale(0) }) }
    }
}
