import simd

// Mirrors of the structs in Shaders/00_Common.metal. `ShaderLibrary` compares the sizes
// with what the Metal compiler reports, so a mismatch fails loudly at start-up.

struct GPUVertex {
    var px, py, pz: Float
    var nx, ny, nz: Float
    var u, v: Float
    var tx, ty, tz, tw: Float
}

struct GPUInstance {
    var toWorld: (Vec4, Vec4, Vec4)
    var normalToWorld: (Vec4, Vec4, Vec4)
    var vertexOffset, indexOffset, material, lightOffset: UInt32
}

struct GPUMaterial {
    var baseColor = Vec4(1, 1, 1, 1)
    var emission = Vec4(0, 0, 0, -1)
    var surface = Vec4(0.5, 0, 1.5, 0)
    var coat = Vec4(0, 0, 1.5, 0)
    var sheen = Vec4(0, 0, 0, 0.3)
    var subsurface = Vec4()
    var absorption = Vec4(1, 1, 1, 0)
    var scattering = Vec4()
    var film = Vec4()
    var detail = Vec4(1, 0, 0, 1)
    var patternColor = Vec4()
    var uvTransform = Vec4(1, 1, 0, 0)
    var textures = SIMD4<Int32>(repeating: -1)
    var extra = SIMD4<Int32>(-1, 0, 0, 0)
    var flags = SIMD4<UInt32>()
    var landscape = Vec4()
}

struct GPULight {
    var p0Material: Vec4        // material index stored as bits
    var e1Area: Vec4
    var e2Pdf: Vec4
}

struct AliasEntry {
    var threshold: Float
    var alias: UInt32
    var pdf: Float
}

struct RenderParams {
    var camPos = Vec4(), camRight = Vec4(), camUp = Vec4(), camForward = Vec4()
    var lens = Vec4(0, 0, 0, 1)
    var frame = SIMD4<UInt32>()
    var limits = SIMD4<UInt32>()
    var lightPick = Vec4()
    var env = Vec4()
    var envDist = SIMD4<UInt32>()
    var sunDir = Vec4(0, 1, 0, 2)
    var sunRadiance = Vec4()
    var fogMin = Vec4(), fogMax = Vec4(), fogScatter = Vec4(), fogAbsorb = Vec4()
    var background = Vec4()
    var misc = Vec4(1, 1, 0, 0)
    var haze = Vec4(0, 0, 1200, 0)
    var cloudLayer = Vec4(), cloudDomain = Vec4(1, 0, 0, 0), cirrus = Vec4()
    var cloudSun = Vec4(), cloudSky = Vec4(), cloudGround = Vec4()
}

struct PostParams {
    var size = SIMD4<UInt32>()
    var grade = Vec4(1, 1, 1, 0)
    var lens = Vec4()
    var whiteBalance: (Vec4, Vec4, Vec4) = (Vec4(1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, 1, 0))
}

struct SkyParams {
    var sunDir = Vec4(), ground = Vec4(), observer = Vec4()
    var toRGB: (Vec4, Vec4, Vec4) = (Vec4(), Vec4(), Vec4())
}

struct DenoiseParams {
    var size = SIMD2<UInt32>()
    var window: Int32 = 7, patch: Int32 = 2
    var strength: Float = 0.6, sigmaNormal: Float = 0.08, sigmaAlbedo: Float = 0.02, pad: Float = 0
}

enum MaterialFlag {
    static let thinWalled: UInt32 = 1, twoSidedEmission: UInt32 = 2, hasAlpha: UInt32 = 4, flatShading: UInt32 = 8, clearShadows: UInt32 = 16
}
let noIndex = UInt32.max

/// Walker's alias method for O(1) sampling of discrete distributions.
func makeAliasTable(_ weights: [Float]) -> [AliasEntry] {
    let n = weights.count
    let sum = weights.reduce(0.0) { $0 + Double($1) }
    guard n > 0, sum > 0 else { return (0..<max(n, 1)).map { AliasEntry(threshold: 1, alias: UInt32($0), pdf: 1 / Float(max(n, 1))) } }
    var table = [AliasEntry](repeating: AliasEntry(threshold: 1, alias: 0, pdf: 0), count: n)
    var scaled = [Double](repeating: 0, count: n)
    var small = [Int](), large = [Int]()
    small.reserveCapacity(n); large.reserveCapacity(n)
    for i in 0..<n {
        let p = Double(weights[i]) / sum
        table[i].pdf = Float(p); table[i].alias = UInt32(i)
        scaled[i] = p * Double(n)
        if scaled[i] < 1 { small.append(i) } else { large.append(i) }
    }
    while let s = small.last, let l = large.last {
        small.removeLast()
        table[s].threshold = Float(scaled[s]); table[s].alias = UInt32(l)
        scaled[l] -= 1 - scaled[s]
        if scaled[l] < 1 { large.removeLast(); small.append(l) }
    }
    return table
}
