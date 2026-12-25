import Foundation
import simd

/// Terrain on a square grid centred on the origin. Row 0 lies at -Z. Heights are in metres.
public final class Heightfield {
    /// Samples per side.
    public let resolution: Int
    /// Edge length in metres.
    public let size: Float
    public var heights: [Float]

    public init(resolution: Int, size: Float, heights: [Float]) {
        precondition(resolution >= 2 && heights.count == resolution * resolution, "a height field needs resolution^2 heights")
        self.resolution = resolution; self.size = size; self.heights = heights
    }
    /// Samples a function of world x and z in parallel.
    public convenience init(resolution: Int, size: Float, _ f: @Sendable (Float, Float) -> Float) {
        self.init(resolution: resolution, size: size, heights: Self.sample(resolution, size, f))
    }

    static func sample(_ n: Int, _ size: Float, _ f: @Sendable (Float, Float) -> Float) -> [Float] {
        [Float](unsafeUninitializedCapacity: n * n) { b, count in
            let p = Shared(b.baseAddress!), step = size / Float(n - 1)
            DispatchQueue.concurrentPerform(iterations: n) { r in
                for c in 0..<n { p.p[r * n + c] = f(Float(c) * step - size / 2, Float(r) * step - size / 2) }
            }
            count = n * n
        }
    }
    struct Shared<T>: @unchecked Sendable { let p: UnsafeMutablePointer<T>; init(_ p: UnsafeMutablePointer<T>) { self.p = p } }

    public var cell: Float { size / Float(resolution - 1) }

    /// Bilinear height; positions outside the field use its edge.
    public func height(_ x: Float, _ z: Float) -> Float {
        let limit = Float(resolution - 1), u = simd_clamp((x / size + 0.5) * limit, 0, limit - 0.001), v = simd_clamp((z / size + 0.5) * limit, 0, limit - 0.001)
        let c = Int(u), r = Int(v), fu = u - Float(c), fv = v - Float(r), i = r * resolution + c
        let a = heights[i] + (heights[i + 1] - heights[i]) * fu, b = heights[i + resolution] + (heights[i + resolution + 1] - heights[i + resolution]) * fu
        return a + (b - a) * fv
    }
    public func normal(_ x: Float, _ z: Float) -> Vec3 {
        let e = cell
        return simd_normalize(Vec3(height(x - e, z) - height(x + e, z), 2 * e, height(x, z - e) - height(x, z + e)))
    }
    public func edit(_ f: @Sendable (Float, Float, Float) -> Float) {
        let old = self
        heights = Self.sample(resolution, size) { x, z in f(x, z, old.height(x, z)) }
    }

    /// Mountains shaped by the balance of uplift and rivers.
    ///
    /// Each step raises the land, finds where water would run, and lets it cut down in proportion to
    /// the area it drains (Braun & Willett, "A very efficient O(n), implicit and parallel method to solve
    /// the stream power equation", 2013). Starting on a coarse grid and refining gives long valleys
    /// and fine gullies at a fraction of the cost. `uplift` returns 0...1 for a world position.
    public static func eroded(resolution: Int, size: Float, peak: Float, seed: UInt64 = 1, maxSlope: Float = 1.15, uplift: @Sendable @escaping (Float, Float) -> Float) -> Heightfield {
        var n = 128
        while n * 2 <= resolution { n *= 2 }
        var levels = [n]
        while n > 128 { n /= 2; levels.insert(n, at: 0) }
        let offset = Vec3(Float(seed % 997) * 7.31, 3.7, Float(seed % 991) * 5.17)
        var field = Heightfield(resolution: levels[0], size: size) { x, z in
            peak * 0.02 * (1 + Noise.fbm(Vec3(x, 0, z) * (14 / size) + offset, octaves: 5)) * uplift(x, z)
        }
        for (level, n) in levels.enumerated() {
            if level > 0 {      // refine, and add roughness for new gullies to follow
                let coarse = field, amplitude = coarse.cell * 0.10
                field = Heightfield(resolution: n, size: size) { x, z in
                    coarse.smoothHeight(x, z) + amplitude * Noise.fbm(Vec3(x, 0, z) / (coarse.cell * 2) + offset, octaves: 2) * min(uplift(x, z) * 3, 1)
                }
            }
            let rise = sample(n, size) { x, z in
                max(uplift(x, z), 0) * (0.82 + 0.36 * Noise.fbm(Vec3(x, 0, z) * (9 / size) + offset + 40, octaves: 4))
            }
            // Hard and soft rock hold different slopes, which breaks up otherwise even faces.
            let hardness = sample(n, size) { x, z in
                maxSlope * (1 + 0.55 * Noise.fbm(Vec3(x, 0, z) / 900 + offset + 80, octaves: 5) + 0.35 * abs(Noise.value(Vec3(x, 0, z) / 260 + offset)))
            }
            field.erode(rise: rise, hardness: hardness, peak: peak, steps: [150, 60, 30, 16, 9, 6][min(level, 5)]
        )
        }
        if field.resolution != resolution {
            let source = field
            field = Heightfield(resolution: resolution, size: size) { x, z in source.smoothHeight(x, z) }
        }
        return field
    }

    /// Catmull-Rom interpolation, free of the creases bilinear refinement would leave.
    public func smoothHeight(_ x: Float, _ z: Float) -> Float {
        let n = resolution, limit = Float(n - 1), u = simd_clamp((x / size + 0.5) * limit, 0, limit - 0.001), v = simd_clamp((z / size + 0.5) * limit, 0, limit - 0.001)
        let c = Int(u), r = Int(v), a = u - Float(c), b = v - Float(r)
        func w(_ t: Float) -> Vec4 { Vec4(((-0.5 * t + 1) * t - 0.5) * t, (1.5 * t - 2.5) * t * t + 1, ((-1.5 * t + 2) * t + 0.5) * t, (0.5 * t - 0.5) * t * t) }
        let wu = w(a), wv = w(b)
        var sum: Float = 0
        for j in 0..<4 {
            let row = min(max(r + j - 1, 0), n - 1) * n
            var s = Vec4()
            for i in 0..<4 { s[i] = heights[row + min(max(c + i - 1, 0), n - 1)] }
            sum += wv[j] * simd_dot(s, wu)
        }
        return sum
    }

    private func erode(rise: [Float], hardness: [Float], peak: Float, steps: Int) {
        let n = resolution, count = n * n, dx = cell, cellArea = dx * dx
        // Units are chosen so that ridges settle near `peak`: slope = uplift / (k * sqrt(area)).
        let dt: Float = 1, uplift = peak * 0.02, k = uplift / peak * 5.2 / sqrtf(1 + size / 12000)
        var receiver = [Int32](repeating: 0, count: count), distance = [Float](repeating: 1, count: count)
        var order = [Int32](repeating: 0, count: count), area = [Float](repeating: 0, count: count), pending = [UInt8](repeating: 0, count: count)
        let ring = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
        let offsets = ring.map { $0.1 * n + $0.0 }, lengths = ring.map { ($0.0 != 0 && $0.1 != 0 ? 1.41421356 : 1) * dx }
        heights.withUnsafeMutableBufferPointer { h in receiver.withUnsafeMutableBufferPointer { rec in distance.withUnsafeMutableBufferPointer { dist in
            order.withUnsafeMutableBufferPointer { order in area.withUnsafeMutableBufferPointer { area in pending.withUnsafeMutableBufferPointer { pending in
                let H = Shared(h.baseAddress!), R = Shared(rec.baseAddress!), D = Shared(dist.baseAddress!)
                for _ in 0..<steps {
                    DispatchQueue.concurrentPerform(iterations: n) { r in
                        for c in 0..<n {
                            let i = r * n + c
                            R.p[i] = Int32(i)
                            if r == 0 || c == 0 || r == n - 1 || c == n - 1 { continue }
                            var best: Float = 0
                            for j in 0..<8 {
                                let s = (H.p[i] - H.p[i + offsets[j]]) / lengths[j]
                                if s > best { best = s; R.p[i] = Int32(i + offsets[j]); D.p[i] = lengths[j] }
                            }
                        }
                    }
                    // Topological order from the ridges down (Kahn), accumulating drained area.
                    for i in 0..<count { pending[i] = 0; area[i] = cellArea }
                    for i in 0..<count where Int(rec[i]) != i { pending[Int(rec[i])] += 1 }
                    var head = 0, tail = 0
                    for i in 0..<count where pending[i] == 0 { order[tail] = Int32(i); tail += 1 }
                    while head < tail {
                        let i = Int(order[head]), r = Int(rec[i]); head += 1
                        if r == i { continue }
                        area[r] += area[i]; pending[r] -= 1
                        if pending[r] == 0 { order[tail] = Int32(r); tail += 1 }
                    }
                    // Implicit update from the outlets up.
                    for q in stride(from: tail - 1, through: 0, by: -1) {
                        let i = Int(order[q]), r = Int(rec[i])
                        let lifted = h[i] + dt * uplift * rise[i]
                        if r == i { h[i] = pending[i] == 0 && (i < n || i >= count - n || i % n == 0 || i % n == n - 1) ? h[i] : lifted; continue }
                        let f = k * dt * sqrtf(area[i]) / dist[i]
                        h[i] = min((lifted + f * h[r]) / (1 + f), h[r] + hardness[i] * dist[i])      // landslides cap the slope
                    }
                }
            } } }
        } } }
    }

    /// Triangle mesh of a rectangular part of the field.
    public func mesh(columns: Int? = nil, rows: Int? = nil, in region: Bounds? = nil) -> Mesh {
        let lo = region?.min ?? Vec3(repeating: -size / 2), hi = region?.max ?? Vec3(repeating: size / 2)
        return Mesh.grid(columns ?? resolution - 1, rows ?? resolution - 1, { self.smoothHeight($0, $1) }) { u, v in Vec2(lo.x + (hi.x - lo.x) * u, lo.z + (hi.z - lo.z) * v) }
    }

}

public extension Mesh {
    /// Ground seen from a point: rows and columns grow with distance, so the grass at the viewer's
    /// feet and the far peaks get equally small triangles on screen. `fieldOfView` is in degrees.
    static func view(from eye: Vec3, toward direction: Vec3, fieldOfView: Float, near: Float, far: Float, columns: Int, rows: Int, _ height: @Sendable (Float, Float) -> Float) -> Mesh {
        let f = simd_normalize(Vec2(direction.x, direction.z)), side = Vec2(-f.y, f.x), half = tanf(fieldOfView * .pi / 360)
        return grid(columns, rows, height) { u, v in
            let d = near * powf(far / near, 1 - v)
            let across: Float = (u * 2 - 1) * half * (d + near * 2)
            return Vec2(eye.x, eye.z) + f * d + side * across
        }
    }

    /// Height field over any layout of ground points, evaluated in parallel.
    internal static func grid(_ columns: Int, _ rows: Int, _ height: @Sendable (Float, Float) -> Float, _ place: @Sendable (Float, Float) -> Vec2) -> Mesh {
        let w = columns + 1, count = w * (rows + 1)
        var p = [Vec3](repeating: Vec3(), count: count), n = p, t = [Vec2](repeating: Vec2(), count: count), indices = [UInt32](repeating: 0, count: columns * rows * 6)
        p.withUnsafeMutableBufferPointer { p in t.withUnsafeMutableBufferPointer { t in indices.withUnsafeMutableBufferPointer { i in
            let P = Heightfield.Shared(p.baseAddress!), T = Heightfield.Shared(t.baseAddress!), I = Heightfield.Shared(i.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: rows + 1) { r in
                for c in 0..<w {
                    let q = place(Float(c) / Float(columns), Float(r) / Float(rows)), k = r * w + c
                    P.p[k] = Vec3(q.x, height(q.x, q.y), q.y); T.p[k] = q
                    if r < rows, c < columns {
                        let a = UInt32(k), b = a + UInt32(w), o = (r * columns + c) * 6
                        I.p[o] = a; I.p[o + 1] = b; I.p[o + 2] = a + 1; I.p[o + 3] = a + 1; I.p[o + 4] = b; I.p[o + 5] = b + 1
                    }
                }
            }
        } } }
        // Normals from neighbouring vertices, so shading matches the resolution of the mesh.
        p.withUnsafeMutableBufferPointer { p in n.withUnsafeMutableBufferPointer { n in
            let P = Heightfield.Shared(p.baseAddress!), N = Heightfield.Shared(n.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: rows + 1) { r in
                for c in 0..<w {
                    let k = r * w + c, dx = P.p[c < columns ? k + 1 : k] - P.p[c > 0 ? k - 1 : k], dz = P.p[r < rows ? k + w : k] - P.p[r > 0 ? k - w : k]
                    let g = simd_cross(dz, dx)
                    N.p[k] = simd_length_squared(g) > 0 ? simd_normalize(g.y < 0 ? -g : g) : Vec3(0, 1, 0)
                }
            }
        } }
        return Mesh(positions: p, normals: n, uvs: t, indices: indices)
    }
}
