import Foundation
import Kagero
import simd

/// Plants shared by the outdoor scenes.
enum Flora {
    static let grassGreen = Material.leaf(RGB(0.105, 0.175, 0.028), translucency: 0.45).with { $0.roughness = 0.68; $0.ior = 1.3 }
    static let grassYoung = Material.leaf(RGB(0.19, 0.26, 0.045), translucency: 0.5).with { $0.roughness = 0.68; $0.ior = 1.3 }
    static let grassStraw = Material.leaf(RGB(0.36, 0.29, 0.13), translucency: 0.3).with { $0.roughness = 0.75; $0.ior = 1.3 }

    /// Patches mixing fresh, young and dry blades.
    static func grassPatches(count: Int, size: Float = 1, blades: Int, height: ClosedRange<Float>, width: Float = 0.0035, seed: UInt64 = 1) -> [Model] {
        (0..<UInt64(count)).map { k in
            let s = seed * 100 + k * 3
            return Model {
                Object(.grass(size: size, blades: blades * 6 / 10, height: height, width: width, seed: s), grassGreen)
                Object(.grass(size: size, blades: blades * 3 / 10, height: height, width: width, seed: s + 1), grassYoung)
                Object(.grass(size: size, blades: blades / 10, height: height.lowerBound...(height.upperBound * 1.25), width: width * 0.7, bend: 0.5, seed: s + 2), grassStraw)
            }
        }
    }

    struct Bloom { var petals: Mesh, color: RGB, center: RGB, centerSize: Float, height: ClosedRange<Float>, tilt: Float }
    static let daisy = Bloom(petals: .petals(count: 19, length: 0.017, width: 0.0050, inner: 0.25, cup: 0.10, layers: 2), color: RGB(0.84, 0.87, 0.93), center: RGB(0.80, 0.48, 0.03), centerSize: 0.0065, height: 0.22...0.42, tilt: 22)
    static let buttercup = Bloom(petals: .petals(count: 5, length: 0.012, width: 0.013, inner: 0.05, cup: 0.55), color: RGB(0.86, 0.60, 0.02), center: RGB(0.60, 0.50, 0.05), centerSize: 0.0035, height: 0.24...0.46, tilt: 18)
    static let gentian = Bloom(petals: .petals(count: 7, length: 0.015, width: 0.010, inner: 0.08, cup: 0.45), color: RGB(0.16, 0.13, 0.62), center: RGB(0.55, 0.52, 0.35), centerSize: 0.0028, height: 0.16...0.32, tilt: 25)
    static let poppy = Bloom(petals: .petals(count: 5, length: 0.030, width: 0.040, inner: 0.02, cup: 0.55, ragged: 0.15), color: RGB(0.78, 0.055, 0.018), center: RGB(0.03, 0.03, 0.025), centerSize: 0.0055, height: 0.34...0.58, tilt: 20)

    static func flowers(_ b: Bloom, variants: Int, seed: UInt64) -> [Model] {
        var rng = SeededRandom(seed: seed)
        return (0..<variants).map { _ in
            let h = rng.float(b.height), lean = Vec3(rng.float(-0.16...0.16), 0, rng.float(-0.16...0.16)) * h, top = Vec3(0, h, 0) + lean
            let head = Transform.translation(top) * .rotation(degrees: rng.float(0...b.tilt), axis: Vec3(rng.float(-1...1), 0, rng.float(-1...1) + 0.01)) * .scale(Vec3(repeating: rng.float(0.8...1.15)))
            return Model {
                Object(.tube(radius: 0.0014, taper: 0.7) { t in Vec3(lean.x * t * t, h * t, lean.z * t * t) }, grassGreen)
                Object(b.petals, .leaf(b.color, translucency: 0.4).with { $0.roughness = 0.55 }).applying(head)
                Object(.sphere(radius: b.centerSize, segments: 16), .matte(b.center)).scale(Vec3(1, 0.55, 1)).applying(head)
            }
        }
    }

    /// Leaves let light through; the scans do not say so.
    static func leafy(_ m: Model, translucency: Float = 0.4, tint: RGB = .gray(1)) -> Model {
        m.mapMaterials { m in m.usesAlpha ? m.with { $0.translucency = translucency; $0.baseColor = m.baseColor * tint; $0.roughness = max(m.roughness, 0.5) } : m }
    }

    /// Lays patches of grass side by side over the part of a meadow the camera can see. Overlapping
    /// patches would look no denser but take far longer to trace.
    static func meadow(_ patches: [Model], patchSize: Float, from eye: Vec2, toward heading: Float, halfAngle: Float, near: Float, far: Float, seed: UInt64, _ place: (inout SeededRandom, Float, Float) -> Transform?) -> [Scatter] {
        var rng = SeededRandom(seed: seed), lists = [[Transform]](repeating: [], count: patches.count)
        let step = patchSize * 0.84, n = Int(far / step) + 1
        for i in -n...n { for j in -n...n {
            let p = Vec2(Float(i) + rng.float(-0.12...0.12), Float(j) + rng.float(-0.12...0.12)) * step, d = simd_length(p)
            var turn = atan2f(p.x, -p.y) - heading
            turn -= (turn / (2 * .pi)).rounded() * 2 * .pi
            guard d >= near, d < far, abs(turn) < halfAngle + patchSize / max(d, patchSize), let t = place(&rng, eye.x + p.x, eye.y + p.y) else { continue }
            lists[Int(rng.next() % UInt64(patches.count))].append(t)
        } }
        return zip(patches, lists).filter { !$1.isEmpty }.map { Scatter($0, at: $1) }
    }

    /// Fills an area with copies of `models`. `place` rejects a candidate by returning nil.
    static func scatter(_ models: [Model], count: Int, seed: UInt64, _ place: (inout SeededRandom) -> Transform?) -> [Scatter] {
        var rng = SeededRandom(seed: seed), lists = [[Transform]](repeating: [], count: models.count)
        for _ in 0..<count { if let t = place(&rng) { lists[Int(rng.next() % UInt64(models.count))].append(t) } }
        return zip(models, lists).filter { !$1.isEmpty }.map { Scatter($0, at: $1) }
    }
}
