import Foundation
import simd

public typealias Vec2 = SIMD2<Float>
public typealias Vec3 = SIMD3<Float>
public typealias Vec4 = SIMD4<Float>

/// An affine transform, applied right to left like the matrices it wraps.
public struct Transform: Equatable, Sendable {
    public var matrix: simd_float4x4

    public init(_ matrix: simd_float4x4) { self.matrix = matrix }
    public static let identity = Transform(matrix_identity_float4x4)

    public static func translation(_ t: Vec3) -> Transform {
        var m = matrix_identity_float4x4
        m.columns.3 = Vec4(t, 1)
        return Transform(m)
    }
    public static func scale(_ s: Vec3) -> Transform { Transform(simd_float4x4(diagonal: Vec4(s, 1))) }
    public static func rotation(degrees: Float, axis: Vec3) -> Transform {
        Transform(simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: simd_normalize(axis))))
    }
    public static func * (a: Transform, b: Transform) -> Transform { Transform(a.matrix * b.matrix) }

    public func point(_ p: Vec3) -> Vec3 { let q = matrix * Vec4(p, 1); return Vec3(q.x, q.y, q.z) }
    public func vector(_ v: Vec3) -> Vec3 { let q = matrix * Vec4(v, 0); return Vec3(q.x, q.y, q.z) }

    /// The upper 3x3 block.
    public var linear: simd_float3x3 {
        let c = matrix.columns
        return simd_float3x3(Vec3(c.0.x, c.0.y, c.0.z), Vec3(c.1.x, c.1.y, c.1.z), Vec3(c.2.x, c.2.y, c.2.z))
    }
}

/// Axis-aligned bounding box.
public struct Bounds: Equatable, Sendable {
    public var min = Vec3(repeating: .infinity)
    public var max = Vec3(repeating: -.infinity)
    public init() {}
    public init(min: Vec3, max: Vec3) { self.min = min; self.max = max }
    public mutating func extend(_ p: Vec3) { min = simd_min(min, p); max = simd_max(max, p) }
    public mutating func extend(_ b: Bounds) { min = simd_min(min, b.min); max = simd_max(max, b.max) }
    public var isEmpty: Bool { min.x > max.x }
    public var center: Vec3 { (min + max) * 0.5 }
    public var size: Vec3 { max - min }
    public var radius: Float { simd_length(size) * 0.5 }
}

/// Small deterministic generator for scattering objects reproducibly.
public struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func float(_ range: ClosedRange<Float> = 0...1) -> Float { Float.random(in: range, using: &self) }
}

/// Value noise helpers for building geometry on the CPU.
public enum Noise {
    static func hash(_ x: Int32, _ y: Int32, _ z: Int32) -> Float {
        var h = UInt32(bitPattern: x) &* 73_856_093 ^ UInt32(bitPattern: y) &* 19_349_663 ^ UInt32(bitPattern: z) &* 83_492_791
        h ^= h >> 16; h = h &* 0x7feb_352d; h ^= h >> 15; h = h &* 0x846c_a68b; h ^= h >> 16
        return Float(h) * 2.3283064e-10 * 2 - 1
    }
    public static func value(_ p: Vec3) -> Float {
        let f = p.rounded(.down), t: Vec3 = p - f
        let slope: Vec3 = t * 6 - 15, poly: Vec3 = t * slope + 10
        let u: Vec3 = t * t * t * poly
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        func plane(_ z: Int32) -> Float {
            lerp(lerp(hash(x, y, z), hash(x &+ 1, y, z), u.x), lerp(hash(x, y &+ 1, z), hash(x &+ 1, y &+ 1, z), u.x), u.y)
        }
        return lerp(plane(z), plane(z &+ 1), u.z)
    }
    public static func fbm(_ p: Vec3, octaves: Int = 5) -> Float {
        var a: Float = 0.5, s: Float = 0, q = p
        for _ in 0..<octaves { s += a * value(q); q = q * 2.03 + 17.1; a *= 0.5 }
        return s
    }
}
