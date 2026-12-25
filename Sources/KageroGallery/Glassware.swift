import Foundation
import Kagero
import simd

/// Procedural tableware used by several scenes.
enum Glassware {
    /// A heavy tumbler with a faceted lower half. Outer radius 41 mm, height 92 mm, base 14 mm.
    static func tumbler(facets: Int = 16) -> Mesh {
        let outer: Float = 0.041, inner: Float = 0.0375, height: Float = 0.092, base: Float = 0.014, lip: Float = 0.00175
        var profile = [Vec2(0, 0.0015), Vec2(outer * 0.55, 0.001), Vec2(outer * 0.80, 0)]
        for k in 1...10 { let a = Float(k) / 10 * .pi / 2; profile.append(Vec2(outer * 0.80 + 0.0075 * sinf(a), 0.0075 - 0.0075 * cosf(a))) }
        for k in 1...70 { let t = Float(k) / 70; profile.append(Vec2(outer * 0.80 + 0.0075 + (outer * 0.2 - 0.0075) * (1 - powf(1 - t, 2)), 0.0075 + (height - lip - 0.0075) * t)) }
        for k in 1...10 { let a = Float(k) / 10 * .pi; profile.append(Vec2(outer - lip + lip * cosf(a), height - lip + lip * sinf(a))) }
        for k in 1...24 { let t = Float(k) / 24; profile.append(Vec2(inner - 0.0015 * t, height - lip - (height - lip - base - 0.008) * t)) }
        for k in 1...12 { let a = Float(k) / 12 * .pi / 2; profile.append(Vec2(inner - 0.0015 - 0.008 + 0.008 * cosf(a), base + 0.008 - 0.008 * sinf(a))) }
        profile.append(Vec2(0, base))
        let m = Mesh.lathe(profile, segments: 480, smoothAngle: 60)
        // Press flat facets into the outside of the lower part only.
        let p = m.positions.map { q -> Vec3 in
            let r = sqrtf(q.x * q.x + q.z * q.z)
            guard r > outer * 0.82, q.y > 0.004, q.y < 0.060 else { return q }
            let fade = min(1, (0.060 - q.y) / 0.004) * min(1, (q.y - 0.004) / 0.004)
            guard r > inner + 0.0005 || q.y < base else { return q }
            let a = atan2f(q.z, q.x), step = 2 * Float.pi / Float(facets), local = a - (a / step).rounded() * step
            let flat = min(r, (outer * 0.968) / cosf(local))
            let k = 1 + (flat / r - 1) * fade
            return Vec3(q.x * k, q.y, q.z * k)
        }
        return Mesh(positions: p, uvs: m.uvs, indices: m.indices).weldingNormals(tolerance: 1e-4)
    }

    /// Liquid filling the tumbler. It overlaps the wall slightly; medium priorities sort out the interface.
    static func tumblerLiquid(level: Float) -> Mesh {
        let inner: Float = 0.0378, base: Float = 0.0138
        var profile = [Vec2(0, base), Vec2(0.029, base)]
        for k in 1...12 { let a = Float(k) / 12 * .pi / 2; profile.append(Vec2(0.029 + 0.0076 * sinf(a), base + 0.0082 - 0.0082 * cosf(a))) }
        profile.append(Vec2(inner, level + 0.0012))
        for k in 1...10 { let t = Float(k) / 10; profile.append(Vec2(inner - 0.0006 - 0.004 * t, level + 0.0012 * powf(1 - t, 2.5))) }
        profile.append(Vec2(0, level))
        return .lathe(profile, segments: 256, smoothAngle: 50)
    }

    static func iceCube(size: Float, seed: Float) -> Mesh {
        let box = Mesh.box(size: Vec3(repeating: size), bevel: size * 0.5, segments: 48)
        // Start from a sphere-like grid and pull it back towards a melted cube.
        let p = box.positions.map { q -> Vec3 in
            let n = simd_normalize(q), m = simd_abs(n), s = powf(powf(m.x, 7) + powf(m.y, 7) + powf(m.z, 7), 1 / 7)
            let r = size * 0.5 / s
            let dents: Float = 0.035 * Noise.fbm(n * 2.2 + seed, octaves: 3), grain: Float = 0.006 * Noise.fbm(n * 9 + seed, octaves: 2)
            return n * (r * (1 + dents + grain))
        }
        return Mesh(positions: p, uvs: box.uvs, indices: box.indices).weldingNormals(tolerance: 1e-4)
    }

    static func wineGlass() -> Mesh {
        var p: [Vec2] = [Vec2(0, 0), Vec2(0.030, 0), Vec2(0.0335, 0.0006), Vec2(0.0340, 0.0012), Vec2(0.0332, 0.0018)]
        for k in 1...14 { let t = Float(k) / 14; p.append(Vec2(0.0332 - 0.0292 * powf(t, 0.75), 0.0018 + 0.0065 * powf(t, 2.6))) }
        for k in 1...16 { let t = Float(k) / 16; p.append(Vec2(0.0040 - 0.0004 * sinf(t * .pi), 0.0083 + 0.082 * t)) }
        func bowl(_ t: Float) -> Vec2 { Vec2(0.0418 * powf(sinf(min(t * 1.18, 1.0) * .pi / 2), 0.62) * (t > 0.62 ? 1 - 0.24 * powf((t - 0.62) / 0.38, 1.7) : 1), 0.0923 + 0.108 * t) }
        for k in 1...60 { let t = powf(Float(k) / 60, 1.6); p.append(bowl(t) + Vec2(max(0.0038 * (1 - t * 14), 0), 0)) }
        let rim = bowl(1)
        for k in 1...6 { let a = Float(k) / 6 * .pi; p.append(Vec2(rim.x - 0.0005 + 0.0005 * cosf(a), rim.y + 0.0005 * sinf(a))) }
        for k in stride(from: 59, through: 1, by: -1) { let t = powf(Float(k) / 60, 1.6), b = bowl(t); p.append(Vec2(max(b.x - 0.0010, 0.0004), b.y + 0.0012 * (1 - t))) }
        p.append(Vec2(0, 0.0938))
        return .lathe(p, segments: 256, smoothAngle: 60)
    }
    static func wine(fill: Float = 0.42) -> Mesh {
        func bowl(_ t: Float) -> Vec2 { Vec2(0.0418 * powf(sinf(min(t * 1.18, 1.0) * .pi / 2), 0.62), 0.0923 + 0.108 * t) }
        var p = [Vec2(0, 0.0934)]
        for k in 1...50 { let t = fill * powf(Float(k) / 50, 1.6), b = bowl(t); p.append(Vec2(max(b.x - 0.0006, 0.0004), b.y + 0.0008 * (1 - t))) }
        let top = p.last!
        for k in 1...8 { let t = Float(k) / 8; p.append(Vec2(top.x - 0.004 * t, top.y - 0.0011 * (1 - powf(1 - t, 2.5)))) }
        p.append(Vec2(0, top.y - 0.0011))
        return .lathe(p, segments: 256, smoothAngle: 60)
    }
}
