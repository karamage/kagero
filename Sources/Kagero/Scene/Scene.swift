import Foundation
import simd

/// Anything that can appear in the `Scene { ... }` builder.
public protocol SceneElement { func add(to scene: Scene) }

@resultBuilder
public enum SceneBuilder {
    public static func buildExpression(_ e: SceneElement) -> [SceneElement] { [e] }
    public static func buildExpression(_ e: [SceneElement]) -> [SceneElement] { e }
    public static func buildBlock(_ parts: [SceneElement]...) -> [SceneElement] { parts.flatMap { $0 } }
    public static func buildOptional(_ e: [SceneElement]?) -> [SceneElement] { e ?? [] }
    public static func buildEither(first e: [SceneElement]) -> [SceneElement] { e }
    public static func buildEither(second e: [SceneElement]) -> [SceneElement] { e }
    public static func buildArray(_ e: [[SceneElement]]) -> [SceneElement] { e.flatMap { $0 } }
}

/// One placed mesh. Instances sharing a `Mesh` share its acceleration structure.
public struct Object: SceneElement {
    public var mesh: Mesh
    public var material: Material
    public var transform: Transform

    public init(_ mesh: Mesh, _ material: Material = Material(), transform: Transform = .identity) {
        self.mesh = mesh; self.material = material; self.transform = transform
    }
    public func add(to scene: Scene) { scene.objects.append(self) }

    // Modifiers apply in the order they are written.
    public func position(_ x: Float, _ y: Float, _ z: Float) -> Object { applying(.translation(Vec3(x, y, z))) }
    public func position(_ p: Vec3) -> Object { applying(.translation(p)) }
    public func rotation(degrees: Float, axis: Vec3 = Vec3(0, 1, 0)) -> Object { applying(.rotation(degrees: degrees, axis: axis)) }
    public func scale(_ s: Float) -> Object { applying(.scale(Vec3(repeating: s))) }
    public func scale(_ s: Vec3) -> Object { applying(.scale(s)) }
    public func applying(_ t: Transform) -> Object { var o = self; o.transform = t * transform; return o }
}

/// A group of objects, typically loaded from a file.
public struct Model: SceneElement {
    public var objects: [Object]
    public init(_ objects: [Object]) { self.objects = objects }
    public init(@SceneBuilder _ content: () throws -> [SceneElement]) rethrows {
        let s = Scene(); try content().forEach { $0.add(to: s) }
        objects = s.objects
    }
    public func add(to scene: Scene) { scene.objects += objects }

    /// Exact world-space bounds. (Transforming each mesh's box would overestimate rotated objects.)
    public var bounds: Bounds {
        var b = Bounds()
        for o in objects { for p in o.mesh.positions { b.extend(o.transform.point(p)) } }
        return b
    }
    public func position(_ x: Float, _ y: Float, _ z: Float) -> Model { applying(.translation(Vec3(x, y, z))) }
    public func position(_ p: Vec3) -> Model { applying(.translation(p)) }
    public func rotation(degrees: Float, axis: Vec3 = Vec3(0, 1, 0)) -> Model { applying(.rotation(degrees: degrees, axis: axis)) }
    public func scale(_ s: Float) -> Model { applying(.scale(Vec3(repeating: s))) }
    public func applying(_ t: Transform) -> Model { Model(objects.map { $0.applying(t) }) }
    public func mapMaterials(_ f: (Material) -> Material) -> Model { Model(objects.map { var o = $0; o.material = f(o.material); return o }) }
    /// Moves the model so that its bounding box rests on y = 0, centred on the origin.
    public func grounded() -> Model { let b = bounds; return position(-b.center.x, -b.min.y, -b.center.z) }
}

/// Many copies of a model, such as a forest or a meadow. Copies share geometry and materials,
/// so each costs under 200 bytes.
public struct Scatter: SceneElement {
    public var model: Model
    public var transforms: [Transform]
    public init(_ model: Model, at transforms: [Transform]) { self.model = model; self.transforms = transforms }
    public func add(to scene: Scene) { scene.scatters.append(self) }
}

/// A camera described the way a photographer would. Scene units are metres.
public struct Camera: SceneElement {
    public var position: Vec3
    public var target: Vec3
    public var up = Vec3(0, 1, 0)
    /// Millimetres.
    public var focalLength: Float = 50
    public var sensorWidth: Float = 36
    /// Aperture; `.infinity` is a pinhole with everything in focus.
    public var fStop: Float = .infinity
    /// Distance to the focal plane along the view axis. `nil` focuses on the target.
    public var focusDistance: Float?
    /// Fewer than three blades gives a round iris.
    public var apertureBlades = 0
    public var bladeRotation: Float = 15
    /// 0...1: how strongly the lens barrel clips off-axis bokeh into cat's eyes.
    public var catEye: Float = 0
    /// 1 is spherical; 2 gives the oval bokeh of cinema anamorphics.
    public var anamorphicSqueeze: Float = 1

    public init(position: Vec3, target: Vec3, focalLength: Float = 50, fStop: Float = .infinity, focusDistance: Float? = nil) {
        self.position = position; self.target = target; self.focalLength = focalLength
        self.fStop = fStop; self.focusDistance = focusDistance
    }
    public init(from position: Vec3, lookingAt target: Vec3, focalLength: Float = 50, fStop: Float = .infinity, focusOn point: Vec3? = nil) {
        self.init(position: position, target: target, focalLength: focalLength, fStop: fStop)
        if let point { focusDistance = simd_dot(point - position, simd_normalize(target - position)) }
    }
    public func with(_ change: (inout Camera) -> Void) -> Camera { var c = self; change(&c); return c }
    public func add(to scene: Scene) { scene.camera = self }

    func write(to p: inout RenderParams, width: Int, height: Int) {
        let f = simd_normalize(target - position)
        let reference = abs(simd_dot(f, simd_normalize(up))) > 0.9999 ? Vec3(0, 0, -1) : up
        let r = simd_normalize(simd_cross(f, reference)), u = simd_cross(r, f)
        let focal = focalLength * 1e-3
        let focus = max(focusDistance ?? simd_length(target - position), focal * 1.05)
        // Thin-lens image distance, so close focusing narrows the view like a real lens.
        let image = fStop.isFinite ? focal * focus / (focus - focal) : focal
        let halfW = sensorWidth * 0.5e-3 / image
        p.camPos = Vec4(position, fStop.isFinite ? focal / (2 * fStop) : 0)
        p.camRight = Vec4(r, halfW)
        p.camUp = Vec4(u, halfW * Float(height) / Float(width))
        p.camForward = Vec4(f, focus)
        p.lens = Vec4(Float(apertureBlades), bladeRotation * .pi / 180, catEye, anamorphicSqueeze)
    }
}

/// Light arriving from infinitely far away.
public struct Environment: SceneElement {
    public enum Kind {
        case constant(RGB)
        case image(URL)
        case sky(Sky)
        /// Equirectangular linear RGB, top row first.
        case pixels([RGB], width: Int, height: Int)
    }
    public var kind: Kind
    public var intensity: Float = 1
    /// Degrees around the vertical axis.
    public var rotation: Float = 0
    /// Shown to the camera instead of the environment itself.
    public var background: RGB?

    public init(_ kind: Kind, intensity: Float = 1, rotation: Float = 0, background: RGB? = nil) {
        self.kind = kind; self.intensity = intensity; self.rotation = rotation; self.background = background
    }
    public static func hdri(_ url: URL, intensity: Float = 1, rotation: Float = 0, background: RGB? = nil) -> Environment {
        Environment(.image(url), intensity: intensity, rotation: rotation, background: background)
    }
    public static func sky(_ sky: Sky, intensity: Float = 1) -> Environment { Environment(.sky(sky), intensity: intensity) }
    public static func constant(_ color: RGB) -> Environment { Environment(.constant(color)) }
    public static var black: Environment { .constant(.gray(0)) }
    public func add(to scene: Scene) { scene.environment = self }
}

/// Clear-sky atmosphere computed spectrally: Rayleigh, Mie and ozone with multiple scattering.
public struct Sky {
    /// Degrees above the horizon.
    public var sunElevation: Float
    /// Degrees, 0 = -Z, increasing towards +X.
    public var sunAzimuth: Float
    /// Aerosol density: 0.3 mountain air, 1 clear, 5 hazy.
    public var turbidity: Float = 1
    public var ozone: Float = 1
    public var groundAlbedo = RGB(0.18, 0.17, 0.15)
    /// Observer height above sea level in kilometres.
    public var altitude: Float = 0.05
    /// Angular diameter in degrees; larger values soften shadows (the real sun is 0.533).
    public var sunSize: Float = 0.533
    public var showsSun = true

    public init(sunElevation: Float = 35, sunAzimuth: Float = 30, turbidity: Float = 1) {
        self.sunElevation = sunElevation; self.sunAzimuth = sunAzimuth; self.turbidity = turbidity
    }
    public func with(_ change: (inout Sky) -> Void) -> Sky { var s = self; change(&s); return s }
    public var sunDirection: Vec3 {
        let e = sunElevation * .pi / 180, a = sunAzimuth * .pi / 180
        return Vec3(cosf(e) * sinf(a), sinf(e), -cosf(e) * cosf(a))
    }
}

/// A box of homogeneous haze.
public struct Fog: SceneElement {
    public var bounds: Bounds
    /// Scattering coefficient per metre.
    public var scattering: RGB
    public var absorption: RGB = .gray(0)
    /// -1...1; positive values scatter forwards, giving glowing light shafts.
    public var anisotropy: Float = 0.5
    public init(bounds: Bounds, scattering: RGB, anisotropy: Float = 0.5) {
        self.bounds = bounds; self.scattering = scattering; self.anisotropy = anisotropy
    }
    public func add(to scene: Scene) { scene.fog = self }
}

/// Cumulus clouds with an optional veil of cirrus. They shade the land below. Needs `Environment.sky`.
public struct Clouds: SceneElement {
    /// 0...1: how much of the sky they fill.
    public var coverage: Float
    /// Altitude of the flat undersides and the greatest height above them, in metres.
    public var base: Float = 1400
    public var thickness: Float = 1900
    /// Extinction per metre.
    public var density: Float = 0.06
    /// 0...1: how strongly the edges are carved.
    public var erosion: Float = 0.5
    /// 0...1.
    public var cirrus: Float = 0.3
    public var seed: UInt32 = 0
    /// Shifts the pattern horizontally, in metres.
    public var offset = Vec2(0, 0)
    public init(coverage: Float = 0.45) { self.coverage = coverage }
    public func with(_ change: (inout Clouds) -> Void) -> Clouds { var c = self; change(&c); return c }
    public func add(to scene: Scene) { scene.clouds = self }
}

/// Air that turns distant land blue and carries the shadows of mountains and clouds.
public struct Haze: SceneElement {
    /// Kilometres at which contrast falls to 2%. Clear mountain air reaches 150, a summer day 30.
    public var visibility: Float
    /// Height in metres over which the dust thins out.
    public var layerHeight: Float = 1200
    public var groundLevel: Float = 0
    /// Strength of the blue molecular scattering; 1 is physical.
    public var molecules: Float = 1
    public init(visibility: Float = 60) { self.visibility = visibility }
    public func with(_ change: (inout Haze) -> Void) -> Haze { var h = self; change(&h); return h }
    public func add(to scene: Scene) { scene.haze = self }
}

/// Everything the renderer needs to know about the world.
public final class Scene {
    public var camera = Camera(position: Vec3(0, 1, 5), target: Vec3())
    public var environment = Environment.constant(.gray(1))
    public var objects: [Object] = []
    public var scatters: [Scatter] = []
    public var fog: Fog?
    public var clouds: Clouds?
    public var haze: Haze?

    public init() {}
    public init(@SceneBuilder _ content: () throws -> [SceneElement]) rethrows { try content().forEach { $0.add(to: self) } }

    /// Exact for `objects`; scattered copies contribute the corners of their model's box.
    public var bounds: Bounds {
        var b = Model(objects).bounds
        for s in scatters {
            let m = s.model.bounds
            for t in s.transforms { for i in 0..<8 { b.extend(t.point(Vec3(i & 1 == 0 ? m.min.x : m.max.x, i & 2 == 0 ? m.min.y : m.max.y, i & 4 == 0 ? m.min.z : m.max.z))) } }
        }
        return b
    }

    /// Places the camera so that the whole scene is visible.
    public func frame(azimuth: Float = 35, elevation: Float = 18, focalLength: Float = 70, fStop: Float = .infinity, margin: Float = 1.15) {
        let b = bounds
        guard !b.isEmpty else { return }
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        let direction = Vec3(sinf(a) * cosf(e), sinf(e), cosf(a) * cosf(e))
        let half = atanf(36 * 0.5 / focalLength * 0.62)
        camera = Camera(position: b.center + direction * (b.radius * margin / sinf(half)), target: b.center, focalLength: focalLength, fStop: fStop)
    }
}
