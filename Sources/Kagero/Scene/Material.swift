import Foundation
import simd

/// Procedural patterns evaluated on the GPU in object space.
public enum Pattern: Sendable, Equatable {
    case checker(RGB, scale: Float)
    /// `veins` is the vein colour; `amount` controls how strongly they show.
    case marble(veins: RGB, amount: Float, scale: Float)
    case wood(dark: RGB, scale: Float)
    /// `polish` lowers the roughness of worn areas.
    case concrete(dark: RGB, polish: Float, scale: Float)
    case ripples(scale: Float)
    case tiles(grout: RGB, width: Float, scale: Float)
    /// Small waves on a stream or a pool; `phase` moves them in time. Use with `bump`.
    case water(phase: Float, scale: Float)
}

/// Natural ground whose cover follows slope and altitude. `baseColorTexture` supplies the rock.
public struct Landscape {
    public var meadowTexture: Texture?
    public var meadowTint: RGB = .gray(1)
    /// Altitudes in metres.
    public var snowLine: Float = .infinity
    public var meadowLine: Float = .infinity
    /// Nothing grows below this altitude: beaches and river beds stay bare.
    public var shoreLine: Float = -.infinity
    /// Size of one texture repeat in metres.
    public var textureSize: Float = 12
    /// Strength of the procedural relief between the mesh resolution and the texture.
    public var relief: Float = 1
    public init() {}
    public func with(_ change: (inout Landscape) -> Void) -> Landscape { var l = self; change(&l); return l }
}

/// A physically based surface. Every parameter is plain data, so materials can be
/// built from the presets and adjusted with ordinary property access.
public struct Material {
    // Base
    public var baseColor: RGB = .gray(0.8)
    public var baseColorTexture: Texture?
    public var roughness: Float = 0.5
    public var metallic: Float = 0
    /// glTF packing: G = roughness, B = metallic. Multiplies the scalars above.
    public var metallicRoughnessTexture: Texture?
    /// Single-channel roughness; multiplies `roughness`.
    public var roughnessTexture: Texture?
    /// 0 is Lambertian, 1 is very dusty (energy-preserving Oren-Nayar).
    public var diffuseRoughness: Float = 0
    /// -1...1, stretches highlights along the tangent.
    public var anisotropy: Float = 0
    /// Replaces the metallic colour with a measured complex refractive index, tinted by `baseColor`.
    public var measuredMetal: MeasuredMetal?

    // Dielectric
    public var ior: Float = 1.5
    /// Abbe number; lower disperses more (BK7 = 64, dense flint = 30, diamond = 55). Zero disables dispersion.
    public var abbeNumber: Float = 0
    public var transmission: Float = 0
    /// A sheet without thickness such as a window pane or a soap film.
    public var thinWalled = false
    /// Lets light reach whatever lies below the surface by a straight line, with absorption and
    /// focused waves, instead of leaving it to chance. Meant for rivers, pools and lakes.
    public var clearShadows = false
    /// Colour of white light after travelling `absorptionDepth` through the interior.
    public var absorptionColor: RGB = .gray(1)
    public var absorptionDepth: Float = 0
    /// Interior scattering coefficient per unit length (milk, smoke, cloudy resin).
    public var scattering: RGB = .gray(0)
    public var scatteringAnisotropy: Float = 0
    /// Resolves overlapping interiors: the higher value wins (ice in a drink, liquid in a glass).
    public var mediumPriority: Int = 0

    // Layers
    public var coat: Float = 0
    public var coatRoughness: Float = 0
    public var coatIOR: Float = 1.5
    public var sheenColor: RGB = .gray(0)
    public var sheenRoughness: Float = 0.3
    public var subsurface: Float = 0
    /// Mean free path per colour channel, in scene units.
    public var subsurfaceRadius = RGB(1, 0.35, 0.2) * 0.01
    /// Interference film thickness in nanometres; zero disables it.
    public var filmThickness: Float = 0
    public var filmIOR: Float = 1.33
    /// 0...1: swirls of uneven thickness on thin-walled films, at the scale of `imperfectionScale`.
    public var filmVariation: Float = 0

    /// 0...1: share of the diffuse light that leaves on the far side of a leaf, petal or paper.
    public var translucency: Float = 0
    public var landscape: Landscape?

    // Emission and detail
    public var emission: RGB = .gray(0)
    public var emissionTexture: Texture?
    public var emitsBothSides = false
    public var normalTexture: Texture?
    public var normalScale: Float = 1
    public var opacity: Float = 1
    /// `nil` treats texture alpha as coverage; otherwise a hard cut-off.
    public var alphaCutoff: Float?
    public var usesAlpha = false
    public var uvScale = Vec2(1, 1)
    public var uvOffset = Vec2(0, 0)
    public var pattern: Pattern?
    public var bump: Float = 0
    /// Adds uneven smudges to the roughness; 0.2...0.6 is usually enough.
    public var imperfections: Float = 0
    /// Spatial frequency of the smudges when no pattern is set.
    public var imperfectionScale: Float = 4
    public var flatShading = false

    public init() {}

    /// Returns a modified copy: `.gold.with { $0.roughness = 0.4 }`.
    public func with(_ change: (inout Material) -> Void) -> Material { var m = self; change(&m); return m }
}

public extension Material {
    static func matte(_ color: RGB, roughness: Float = 0.9) -> Material {
        Material().with { $0.baseColor = color; $0.roughness = roughness; $0.diffuseRoughness = 0.4 }
    }
    static func plastic(_ color: RGB, roughness: Float = 0.25) -> Material { Material().with { $0.baseColor = color; $0.roughness = roughness } }
    static func metal(_ metal: MeasuredMetal, roughness: Float = 0.12) -> Material {
        Material().with { $0.measuredMetal = metal; $0.metallic = 1; $0.baseColor = .gray(1); $0.roughness = roughness }
    }
    static var gold: Material { .metal(.gold) }
    static var silver: Material { .metal(.silver, roughness: 0.08) }
    static var copper: Material { .metal(.copper) }
    static var chrome: Material { Material().with { $0.metallic = 1; $0.baseColor = RGB(0.549, 0.556, 0.554); $0.roughness = 0.01 } }
    static func glass(ior: Float = 1.5168, abbe: Float = 64.2, tint: RGB = .gray(1), tintDepth: Float = 0) -> Material {
        Material().with {
            $0.baseColor = .gray(1); $0.transmission = 1; $0.roughness = 0; $0.ior = ior; $0.abbeNumber = abbe
            $0.absorptionColor = tint; $0.absorptionDepth = tintDepth
        }
    }
    static var diamond: Material { .glass(ior: 2.4175, abbe: 55.3) }
    static func liquid(_ color: RGB, depth: Float, ior: Float = 1.333) -> Material {
        .glass(ior: ior, abbe: 55.8, tint: color, tintDepth: depth).with { $0.mediumPriority = -1 }
    }
    /// Water for rivers and pools. `color` is what remains of white light after `depth` metres.
    static func water(_ color: RGB = RGB(0.42, 0.72, 0.70), depth: Float = 3, waves: Float = 0.05, scale: Float = 3, phase: Float = 0) -> Material {
        .liquid(color, depth: depth).with {
            $0.abbeNumber = 0; $0.clearShadows = true; $0.mediumPriority = 0
            $0.pattern = .water(phase: phase, scale: scale); $0.bump = waves
        }
    }
    static func leaf(_ color: RGB, translucency: Float = 0.45) -> Material {
        Material().with { $0.baseColor = color; $0.roughness = 0.45; $0.translucency = translucency }
    }
    static func soapFilm(thickness: Float = 420) -> Material {
        .glass(ior: 1.33, abbe: 0).with { $0.thinWalled = true; $0.filmThickness = thickness; $0.filmIOR = 1.33; $0.filmVariation = 0.7; $0.imperfectionScale = 1.5 }
    }
    static func carPaint(_ color: RGB) -> Material {
        Material().with { $0.baseColor = color; $0.metallic = 0.6; $0.roughness = 0.35; $0.coat = 1; $0.coatRoughness = 0.01 }
    }
    static func velvet(_ color: RGB) -> Material {
        Material().with { $0.baseColor = color; $0.roughness = 0.95; $0.sheenColor = simd_min(color * 1.6 + 0.12, .gray(1)); $0.sheenRoughness = 0.35; $0.diffuseRoughness = 0.8 }
    }
    static func light(_ color: RGB, intensity: Float) -> Material {
        Material().with { $0.baseColor = .gray(0); $0.roughness = 1; $0.emission = color * intensity }
    }
    static func subsurface(_ color: RGB, radius: RGB, roughness: Float = 0.35) -> Material {
        Material().with { $0.baseColor = color; $0.subsurface = 1; $0.subsurfaceRadius = radius; $0.roughness = roughness }
    }
}
