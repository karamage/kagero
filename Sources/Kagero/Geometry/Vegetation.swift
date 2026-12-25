import Foundation
import simd

public extension Mesh {
    /// A square patch of individually curved grass blades growing from y = 0. Real geometry needs no
    /// alpha masks, which keeps it fast to trace; scatter a few variants to cover a meadow.
    static func grass(size: Float = 1, blades: Int = 2400, height: ClosedRange<Float> = 0.10...0.32, width: Float = 0.0035, bend: Float = 0.7, clumping: Float = 0.6, seed: UInt64 = 1) -> Mesh {
        var rng = SeededRandom(seed: seed), p = [Vec3](), n = [Vec3](), t = [Vec2](), i = [UInt32]()
        let segments = 5, offset = Float(seed % 1000) * 3.1
        p.reserveCapacity(blades * (segments * 2 + 1)); i.reserveCapacity(blades * segments * 6)
        for _ in 0..<blades {
            var root = Vec3(rng.float(-0.5...0.5) * size, 0, rng.float(-0.5...0.5) * size)
            let tuft = Vec3((root.x * 9).rounded(), 0, (root.z * 9).rounded()) / 9
            root += (tuft - root) * clumping * rng.float()
            let vigour = 0.65 + 0.7 * (0.5 + 0.5 * Noise.value(root * 5 + offset))
            let h = rng.float(height) * vigour, a = rng.float(0...(2 * .pi)), lean = rng.float(0.1...1) * bend * h
            let away = simd_length(root - tuft) > 1e-4 ? simd_normalize(root - tuft) : Vec3()
            let direction = simd_normalize(Vec3(cosf(a), 0, sinf(a)) + away * 0.8 + Vec3(1e-4, 0, 0)), side = Vec3(-direction.z, 0, direction.x)
            let w = width * rng.float(0.6...1.4), base = UInt32(p.count), twist = rng.float(-0.6...0.6)
            for s in 0...segments {
                let v = Float(s) / Float(segments), taper = (1 - powf(v, 2.2)) * (0.75 + 0.5 * v)
                let c = root + direction * (lean * v * v) + Vec3(0, h * (v - 0.28 * v * v * lean / h), 0)
                let tangent = simd_normalize(direction * (2 * lean * v) + Vec3(0, h * (1 - 0.56 * v * lean / h), 0))
                let across = simd_normalize(side + direction * (twist * v)), normal = simd_normalize(simd_cross(tangent, across))
                if s == segments { p.append(c); n.append(normal); t.append(Vec2(0.5, 0)) } else {
                    // Normals fan outwards a little, like the fold along a real blade.
                    p += [c - across * w * taper, c + across * w * taper]
                    n += [simd_normalize(normal - across * 0.45), simd_normalize(normal + across * 0.45)]
                    t += [Vec2(0, 1 - v), Vec2(1, 1 - v)]
                }
            }
            for s in 0..<UInt32(segments) {
                let k = base + s * 2
                i += s == UInt32(segments - 1) ? [k, k + 1, k + 2] : [k, k + 1, k + 2, k + 1, k + 3, k + 2]
            }
        }
        return Mesh(positions: p, normals: n, uvs: t, indices: i)
    }

    /// A ring of cupped petals facing +Y. `cup` lifts the tips; `layers` adds inner rings.
    static func petals(count: Int, length: Float, width: Float, inner: Float = 0.1, cup: Float = 0.2, layers: Int = 1, ragged: Float = 0.1, seed: UInt64 = 1) -> Mesh {
        var rng = SeededRandom(seed: seed), parts = [(Mesh, Transform)]()
        for layer in 0..<layers { for k in 0..<count {
            let scale = 1 - 0.18 * Float(layer), l = length * scale * rng.float((1 - ragged)...(1 + ragged)), w = width * rng.float((1 - ragged)...(1 + ragged))
            let lift = cup * (1 + 0.6 * Float(layer)) * rng.float(0.7...1.3)
            let m = Mesh.parametric(columns: 6, rows: 8) { u, v in
                let x = (u - 0.5) * 2, spread = sinf(min(v * 1.25 + 0.12, 1) * .pi / 2) * sqrtf(max(1 - powf(v, 5), 0))
                let tip = 0.06 * cosf(x * .pi) * v
                return Vec3(x * w * 0.5 * spread, lift * l * (v * v + 0.35 * x * x * v), inner * length + l * (v + tip))
            }
            let turn = (Float(k) + 0.5 * Float(layer) + rng.float(-0.12...0.12)) / Float(count) * 360
            parts.append((m, .rotation(degrees: turn, axis: Vec3(0, 1, 0))))
        } }
        return merged(parts)
    }

    /// A tube following a curve, for stems and cables.
    static func tube(radius: Float, taper: Float = 1, sides: Int = 6, segments: Int = 10, _ path: (Float) -> Vec3) -> Mesh {
        parametric(columns: sides, rows: segments) { u, v in
            let t = 1 - v, c = path(t), e: Float = 0.01, d = simd_normalize(path(min(t + e, 1)) - path(max(t - e, 0)))
            let x = simd_normalize(simd_cross(abs(d.x) > 0.9 ? Vec3(0, 0, 1) : Vec3(1, 0, 0), d)), y = simd_cross(d, x), a = -u * 2 * .pi
            return c + (x * cosf(a) + y * sinf(a)) * radius * (1 + (taper - 1) * t)
        }.weldingNormals()
    }
}

public extension Model {
    /// Files of plants and rocks often line up several variants. This returns one centred,
    /// grounded model per variant, relying on each having its own node transform.
    var variants: [Model] {
        var groups = [[Object]]()
        for o in objects {
            if let last = groups.last?.last, last.transform == o.transform { groups[groups.count - 1].append(o) } else { groups.append([o]) }
        }
        return groups.map { Model($0).rooted() }
    }
    /// Moves the lowest part of the model to the origin, so that trees stand on their trunks
    /// even when the crown leans to one side.
    func rooted() -> Model {
        let b = bounds, limit = b.min.y + b.size.y * 0.04
        var sum = Vec3(), count: Float = 0
        for o in objects { for p in o.mesh.positions { let q = o.transform.point(p); if q.y < limit { sum += q; count += 1 } } }
        return position(-sum.x / max(count, 1), -b.min.y, -sum.z / max(count, 1))
    }
}

public extension Transform {
    /// Stands something upright on a slope: a turn about the vertical, then a partial lean towards `normal`.
    static func planted(at p: Vec3, normal: Vec3 = Vec3(0, 1, 0), follow: Float = 1, turn: Float, scale: Float) -> Transform {
        let up = simd_normalize(Vec3(0, 1, 0) * (1 - follow) + normal * follow)
        let lean = Transform(simd_float4x4(simd_quatf(from: Vec3(0, 1, 0), to: up)))
        return .translation(p) * lean * .rotation(degrees: turn, axis: Vec3(0, 1, 0)) * .scale(Vec3(repeating: scale))
    }
}
