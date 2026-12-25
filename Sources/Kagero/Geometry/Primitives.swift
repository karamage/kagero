import Foundation
import simd

public extension Mesh {
    /// Grid surface from a parametric function. `u` runs along columns, `v` along rows.
    static func parametric(columns: Int, rows: Int, _ f: (Float, Float) -> Vec3) -> Mesh {
        var p = [Vec3](), t = [Vec2](), i = [UInt32]()
        p.reserveCapacity((columns + 1) * (rows + 1)); i.reserveCapacity(columns * rows * 6)
        for r in 0...rows { for c in 0...columns {
            let u = Float(c) / Float(columns), v = Float(r) / Float(rows)
            p.append(f(u, v)); t.append(Vec2(u, v))
        } }
        let w = UInt32(columns + 1)
        for r in 0..<UInt32(rows) { for c in 0..<UInt32(columns) {
            let a = r * w + c
            i += [a, a + w, a + 1, a + 1, a + w, a + w + 1]
        } }
        return Mesh(positions: p, uvs: t, indices: i)
    }

    static func sphere(radius: Float = 1, segments: Int = 128) -> Mesh {
        let m = parametric(columns: segments, rows: segments / 2) { u, v in
            let phi = u * 2 * .pi, theta = v * .pi
            return Vec3(cosf(phi) * sinf(theta), cosf(theta), -sinf(phi) * sinf(theta)) * radius
        }
        m.normals = m.positions.map { simd_normalize($0) }
        return m
    }

    /// Horizontal rectangle facing +Y, centred on the origin.
    static func plane(width: Float = 1, depth: Float = 1, uvPerUnit: Float? = nil) -> Mesh {
        let x = width / 2, z = depth / 2
        let s = uvPerUnit.map { Vec2(width, depth) * $0 } ?? Vec2(1, 1)
        return Mesh(positions: [Vec3(-x, 0, -z), Vec3(-x, 0, z), Vec3(x, 0, z), Vec3(x, 0, -z)],
                    normals: [Vec3](repeating: Vec3(0, 1, 0), count: 4),
                    uvs: [Vec2(0, 0), Vec2(0, s.y), s, Vec2(s.x, 0)], indices: [0, 1, 2, 0, 2, 3])
    }

    static func disk(radius: Float = 1, segments: Int = 96) -> Mesh {
        var p = [Vec3()], t = [Vec2(0.5, 0.5)], i = [UInt32]()
        for k in 0...segments {
            let a = Float(k) / Float(segments) * 2 * .pi
            p.append(Vec3(cosf(a), 0, -sinf(a)) * radius); t.append(Vec2(cosf(a), sinf(a)) * 0.5 + 0.5)
            if k > 0 { i += [0, UInt32(k), UInt32(k + 1)] }
        }
        return Mesh(positions: p, normals: [Vec3](repeating: Vec3(0, 1, 0), count: p.count), uvs: t, indices: i)
    }

    /// Box with rounded edges. Real objects never have perfectly sharp corners, and the
    /// highlight along a bevel is one of the strongest cues of realism.
    /// `uvPerUnit` repeats textures at a fixed real size instead of stretching them over each face.
    static func box(size: Vec3 = Vec3(1, 1, 1), bevel: Float = 0.02, segments: Int = 4, uvPerUnit: Float? = nil) -> Mesh {
        let r = min(bevel, simd_reduce_min(size) / 2), n = r > 0 ? max(segments, 1) : 0
        let inner = size / 2 - r
        // Per-axis samples: the bevel angles at both ends of a flat span.
        var ring: [(offset: Float, side: Float)] = []
        if n == 0 { ring = [(0, -1), (0, 1)] } else {
            for k in 0...n { ring.append((-tanf((1 - Float(k) / Float(n)) * .pi / 4), -1)) }
            for k in 0...n { ring.append((tanf(Float(k) / Float(n) * .pi / 4), 1)) }
        }
        var p = [Vec3](), nr = [Vec3](), t = [Vec2](), i = [UInt32]()
        for axis in 0..<3 { for sign: Float in [-1, 1] {
            let ua = (axis + 1) % 3, va = (axis + 2) % 3, base = UInt32(p.count)
            for a in ring { for b in ring {
                var dir = Vec3(), core = Vec3()
                dir[axis] = sign; dir[ua] = a.offset; dir[va] = b.offset
                core[axis] = sign * inner[axis]; core[ua] = a.side * inner[ua]; core[va] = b.side * inner[va]
                let nn = simd_normalize(dir), q = core + nn * r
                p.append(q); nr.append(nn); 
                if let k = uvPerUnit {      // keep v vertical on walls so that courses of stone lie flat
                    t.append((axis == 0 ? Vec2(q.z, -q.y) : axis == 1 ? Vec2(q.x, q.z) : Vec2(q.x, -q.y)) * k)
                } else { t.append(Vec2(q[ua] / size[ua] + 0.5, q[va] / size[va] + 0.5)) }
            } }
            let w = UInt32(ring.count)
            for y in 0..<w - 1 { for x in 0..<w - 1 {
                let a = base + y * w + x, b = a + 1, c = a + w, d = c + 1
                i += sign > 0 ? [a, c, b, b, c, d] : [a, b, c, b, d, c]
            } }
        } }
        return Mesh(positions: p, normals: nr, uvs: t, indices: i)
    }

    static func torus(radius: Float = 1, tube: Float = 0.3, segments: Int = 160, tubeSegments: Int = 64) -> Mesh {
        parametric(columns: segments, rows: tubeSegments) { u, v in
            let a = u * 2 * .pi, b = -v * 2 * .pi, r = radius + tube * cosf(b)
            return Vec3(r * cosf(a), tube * sinf(b), -r * sinf(a))
        }.weldingNormals()
    }

    /// Surface of revolution around +Y. The profile lists (radius, height) from bottom to top
    /// along the outside; closed shapes simply continue back down the inside.
    static func lathe(_ profile: [Vec2], segments: Int = 192, smoothAngle: Float = 40) -> Mesh {
        var p = [Vec3](), n = [Vec3](), t = [Vec2](), i = [UInt32]()
        let seg = (0..<profile.count - 1).map { k -> Vec2 in
            let d = profile[k + 1] - profile[k]
            return simd_length_squared(d) > 0 ? simd_normalize(Vec2(d.y, -d.x)) : Vec2(1, 0)
        }
        let limit = cosf(smoothAngle * .pi / 180)
        for k in 0..<profile.count - 1 {
            func blend(_ j: Int) -> Vec2 {
                guard j >= 0, j < seg.count, simd_dot(seg[j], seg[k]) > limit else { return seg[k] }
                return simd_normalize(seg[j] + seg[k])
            }
            let ends = [(profile[k], blend(k - 1)), (profile[k + 1], blend(k + 1))], base = UInt32(p.count)
            for (row, e) in ends.enumerated() { for s in 0...segments {
                let u = Float(s) / Float(segments), a = u * 2 * .pi, c = cosf(a), d = -sinf(a)
                p.append(Vec3(e.0.x * c, e.0.y, e.0.x * d)); n.append(Vec3(e.1.x * c, e.1.y, e.1.x * d))
                t.append(Vec2(u, 1 - Float(k + row) / Float(profile.count - 1)))
            } }
            let w = UInt32(segments + 1)
            for s in 0..<UInt32(segments) {
                let a = base + s, b = a + 1, c = a + w, d = c + 1
                if profile[k].x > 1e-7 { i += [a, b, d] }
                if profile[k + 1].x > 1e-7 { i += [a, d, c] }
            }
        }
        return Mesh(positions: p, normals: n, uvs: t, indices: i)
    }

    static func cylinder(radius: Float = 0.5, height: Float = 1, bevel: Float = 0.01, segments: Int = 160) -> Mesh {
        let h = height / 2, b = min(bevel, min(radius, h))
        var profile = [Vec2(0, -h)]
        for k in 0...6 { let a = Float(k) / 6 * .pi / 2; profile.append(Vec2(radius - b + b * sinf(a), -h + b - b * cosf(a))) }
        for k in 0...6 { let a = Float(k) / 6 * .pi / 2; profile.append(Vec2(radius - b + b * cosf(a), h - b + b * sinf(a))) }
        return lathe(profile + [Vec2(0, h)], segments: segments)
    }

    /// Height field over a rectangle; `height` receives world x and z.
    static func terrain(width: Float, depth: Float, columns: Int, rows: Int, height: (Float, Float) -> Float) -> Mesh {
        parametric(columns: columns, rows: rows) { u, v in
            let x = (u - 0.5) * width, z = (v - 0.5) * depth
            return Vec3(x, height(x, z), z)
        }
    }

    /// A round brilliant cut with near-Tolkowsky proportions (girdle diameter 1).
    static func brilliantCut() -> Mesh {
        let table: Float = 0.565 / 2, girdle: Float = 0.5, crown: Float = 0.150, pavilion: Float = 0.431, edge: Float = 0.018
        func ring(_ r: Float, _ y: Float, _ count: Int, _ phase: Float) -> [Vec3] {
            (0..<count).map { let a = (Float($0) + phase) / Float(count) * 2 * .pi; return Vec3(r * cosf(a), y, -r * sinf(a)) }
        }
        var p = [Vec3](), i = [UInt32]()
        func tri(_ a: Vec3, _ b: Vec3, _ c: Vec3) {     // the stone is convex: orient away from its centre
            let out = simd_dot(simd_cross(b - a, c - a), (a + b + c) / 3 - Vec3(0, -0.1, 0)) > 0
            i += (0..<3).map { UInt32(p.count + $0) }; p += out ? [a, b, c] : [a, c, b]
        }
        let t = ring(table, edge + crown, 8, 0), star = ring(0.392, edge + crown * 0.61, 8, 0.5)
        let top = ring(girdle, edge, 16, 0), bottom = ring(girdle, 0, 16, 0)
        let lower = ring(girdle * 0.23, -pavilion * 0.77, 8, 0.5), culet = Vec3(0, -pavilion, 0), centre = Vec3(0, edge + crown, 0)
        for k in 0..<8 {
            let n = (k + 1) % 8, g0 = 2 * k, g1 = 2 * k + 1, g2 = (2 * k + 2) % 16
            tri(centre, t[k], t[n])
            tri(t[k], star[k], t[n])
            tri(star[k], t[k], top[g0]); tri(t[n], star[k], top[g2])
            tri(star[k], top[g0], top[g1]); tri(star[k], top[g1], top[g2])
            for (a, b) in [(g0, g1), (g1, g2)] { tri(top[a], bottom[a], bottom[b]); tri(top[a], bottom[b], top[b]) }
            tri(bottom[g0], lower[k], bottom[g1]); tri(bottom[g1], lower[k], bottom[g2])
            tri(bottom[g0], culet, lower[k]); tri(lower[k], culet, bottom[g2])
        }
        return Mesh(positions: p, uvs: [], indices: i).faceted()
    }

    /// Averages normals of coincident vertices so that seams disappear.
    func weldingNormals(tolerance: Float = 1e-5) -> Mesh {
        var sums: [SIMD3<Int32>: Vec3] = [:]
        let scale = 1 / (max(tolerance, 1e-7) * max(bounds.radius, 1e-6))
        let keys = positions.map { SIMD3<Int32>(($0 * scale).rounded(.toNearestOrEven)) }
        for (k, n) in zip(keys, normals) { sums[k, default: Vec3()] += n }
        normals = keys.enumerated().map { let s = sums[$1]!; return simd_length_squared(s) > 1e-12 ? simd_normalize(s) : normals[$0] }
        return self
    }
}
