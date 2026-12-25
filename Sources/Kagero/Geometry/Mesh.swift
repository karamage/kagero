import Foundation
import simd

/// Indexed triangle geometry. Counter-clockwise triangles face outwards.
public final class Mesh {
    public var positions: [Vec3]
    public var normals: [Vec3]
    public var uvs: [Vec2]
    public var indices: [UInt32]

    /// Missing normals are computed (area-weighted, smooth); missing UVs are zero.
    public init(positions: [Vec3], normals: [Vec3] = [], uvs: [Vec2] = [], indices: [UInt32]) {
        self.positions = positions
        self.indices = indices
        self.uvs = uvs.count == positions.count ? uvs : [Vec2](repeating: Vec2(), count: positions.count)
        self.normals = normals
        if normals.count != positions.count { recomputeNormals() }
    }

    public var triangleCount: Int { indices.count / 3 }

    public var bounds: Bounds {
        var b = Bounds()
        for p in positions { b.extend(p) }
        return b
    }

    public func recomputeNormals() {
        var n = [Vec3](repeating: Vec3(), count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let g = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            n[a] += g; n[b] += g; n[c] += g
        }
        normals = n.map { simd_length_squared($0) > 0 ? simd_normalize($0) : Vec3(0, 1, 0) }
    }

    /// Splits every vertex so that each triangle is flat (cut gems, faceted metal).
    public func faceted() -> Mesh {
        var p = [Vec3](), n = [Vec3](), t = [Vec2]()
        for i in stride(from: 0, to: indices.count - 2, by: 3) {
            let k = (0..<3).map { Int(indices[i + $0]) }
            let g = simd_cross(positions[k[1]] - positions[k[0]], positions[k[2]] - positions[k[0]])
            guard simd_length_squared(g) > 0 else { continue }
            for j in k { p.append(positions[j]); n.append(simd_normalize(g)); t.append(uvs[j]) }
        }
        return Mesh(positions: p, normals: n, uvs: t, indices: (0..<UInt32(p.count)).map { $0 })
    }

    /// Moves every vertex along its normal and refreshes the normals.
    public func displaced(_ height: (Vec3, Vec3) -> Float) -> Mesh {
        let p = zip(positions, normals).map { $0 + $1 * height($0, $1) }
        return Mesh(positions: p, uvs: uvs, indices: indices)
    }

    /// Merges transformed copies into one mesh.
    public static func merged(_ parts: [(Mesh, Transform)]) -> Mesh {
        var p = [Vec3](), n = [Vec3](), t = [Vec2](), i = [UInt32]()
        for (m, x) in parts {
            let base = UInt32(p.count), nm = x.linear.inverse.transpose, flip = x.linear.determinant < 0
            p += m.positions.map(x.point); n += m.normals.map { simd_normalize(nm * $0) }; t += m.uvs
            for k in stride(from: 0, to: m.indices.count - 2, by: 3) {
                i += [m.indices[k] + base, m.indices[k + (flip ? 2 : 1)] + base, m.indices[k + (flip ? 1 : 2)] + base]
            }
        }
        return Mesh(positions: p, normals: n, uvs: t, indices: i)
    }

    /// Per-vertex tangents following the texture's u direction (w = handedness, +Y-up normal maps).
    func tangents() -> [Vec4] {
        var tan = [Vec3](repeating: Vec3(), count: positions.count), bit = tan
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let i = (Int(indices[t]), Int(indices[t + 1]), Int(indices[t + 2]))
            let e1 = positions[i.1] - positions[i.0], e2 = positions[i.2] - positions[i.0]
            var d1 = uvs[i.1] - uvs[i.0], d2 = uvs[i.2] - uvs[i.0]
            d1.y = -d1.y; d2.y = -d2.y
            let det = d1.x * d2.y - d2.x * d1.y
            guard abs(det) > 1e-20 else { continue }
            let area = simd_length(simd_cross(e1, e2)), s: Float = det < 0 ? -1 : 1
            var tg = (e1 * d2.y - e2 * d1.y) * s, bt = (e2 * d1.x - e1 * d2.x) * s
            tg = simd_length_squared(tg) > 0 ? simd_normalize(tg) * area : tg
            bt = simd_length_squared(bt) > 0 ? simd_normalize(bt) * area : bt
            for k in [i.0, i.1, i.2] { tan[k] += tg; bit[k] += bt }
        }
        return (0..<positions.count).map { k in
            let n = normals[k]
            var t = tan[k] - n * simd_dot(n, tan[k])
            guard simd_length_squared(t) > 1e-20 else { return Vec4(0, 0, 0, 1) }
            t = simd_normalize(t)
            return Vec4(t, simd_dot(simd_cross(n, t), bit[k]) < 0 ? -1 : 1)
        }
    }
}
