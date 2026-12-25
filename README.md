<div align="center">

# Kagero 陽炎

**A spectral path tracer for Apple GPUs, written in Swift and Metal.**<br>
No dependencies. No Xcode. `swift run` and look at light.

[Website & Gallery](https://karamage.github.io/kagero/) · [日本語](README.ja.md) · [How it works](docs/ARCHITECTURE.md)

![Mountain stream in morning light with clear water, mossy boulders and ferns rendered in Kagero](docs/images/river.jpg)

</div>

Kagero traces wavelengths, not RGB triplets. Glass splits light because its refractive index
varies with wavelength, gold is yellow because of its measured refractive index, and the sunset is red because
of what the atmosphere removes from it.

| | |
|:--:|:--:|
| ![Alps: eroded peaks, 65,000 trees, volumetric clouds and aerial haze rendered in Kagero](docs/images/alps.jpg) `alps` | ![Meadow: poppies and daisies backlit by evening sun rendered in Kagero](docs/images/meadow.jpg) `meadow` |
| ![Villa: modern concrete and glass house at dusk with pool rendered in Kagero](docs/images/villa.jpg) `villa` | ![Cloister: sunlight through a vaulted stone arcade rendered in Kagero](docs/images/cloister.jpg) `cloister` |
| ![Still life: fruit, brass goblet and wine glass in window light rendered in Kagero](docs/images/still-life.jpg) `still-life` | ![Chess: marble chess set with macro depth of field and nine-blade bokeh rendered in Kagero](docs/images/chess.jpg) `chess` |
| ![Bust: marble bust with random-walk subsurface scattering rendered in Kagero](docs/images/bust.jpg) `bust` | ![Whisky: cut glass tumbler, ice and whisky with nested dielectrics rendered from code](docs/images/whisky.jpg) `whisky` — no assets, all code |
| ![Ocean: open sea at sunset with 2.6 million triangles and spectral sky rendered from code](docs/images/ocean.jpg) `ocean` — no assets, all code | ![Clouds: volumetric fair-weather cumulus over a plain rendered from code](docs/images/clouds.jpg) `clouds` — no assets, all code |
| ![Interior: morning sunlight through a dusty room with volumetric fog rendered in Kagero](docs/images/interior.jpg) `interior` | ![Diamonds: brilliant-cut diamonds with real spectral dispersion rendered from code](docs/images/diamonds.jpg) `diamonds` — no assets, all code |

Every picture here was rendered by `kagero render <scene> -d` with more samples, on an M1 with 8 GPU cores. Nothing was retouched.

## Try it

You need an Apple silicon Mac with macOS 14 or later and the Command Line Tools (`xcode-select --install`).

```sh
swift run -c release KageroViewer ocean          # explore interactively
swift run -c release kagero render whisky -d     # render to renders/whisky.png
swift run -c release kagero render model.glb --hdri studio.hdr --fstop 2.8 -n 512 -d
```

`kagero list` shows the built-in scenes. The ones marked `[assets]` use CC0 scans from
[Poly Haven](https://polyhaven.com); fetch them once with `scripts/fetch_assets.py`.

In the viewer, drag to orbit, shift-drag to pan, scroll to dolly, click to focus, and drop a model onto the window to open it.

## Use it as a library

```swift
.package(url: "https://github.com/karamage/kagero", branch: "main")
```

```swift
import Kagero

let scene = Scene {
    Camera(from: Vec3(0, 1.2, 4), lookingAt: Vec3(0, 0.5, 0), focalLength: 50, fStop: 1.4)
    Environment.sky(Sky(sunElevation: 12, turbidity: 2))

    Object(.plane(width: 20, depth: 20), .matte(.gray(0.4)))
    Object(.sphere(radius: 0.5), .glass(abbe: 35)).position(-0.6, 0.5, 0)
    for i in 0..<5 {
        Object(.box(size: Vec3(0.2, 0.2, 0.2), bevel: 0.01), .metal(.copper, roughness: 0.2))
            .rotation(degrees: Float(i) * 15).position(0.6, 0.1 + Float(i) * 0.2, 0)
    }
}

let renderer = try Renderer(settings: RenderSettings(width: 1920, height: 1080))
try renderer.load(scene)
try renderer.render(samples: 512)
try renderer.write(to: URL(fileURLWithPath: "out.png"), denoise: true)
```

Landscapes use the same vocabulary:

```swift
let land = Heightfield.eroded(resolution: 1024, size: 24_000, peak: 2_600) { x, z in
    simd_smoothstep(1_000, 8_000, simd_length(Vec2(x, z)))      // where the mountains rise
}
let scene = Scene {
    Camera(from: Vec3(0, 250, 1_500), lookingAt: Vec3(0, 900, -6_000), focalLength: 28)
    Environment.sky(Sky(sunElevation: 27, sunAzimuth: 68))
    Clouds(coverage: 0.5)
    Haze(visibility: 110)
    Object(land.mesh(), .matte(.gray(0.3)))
    Scatter(tree, at: positions.map { .planted(at: $0, turn: 0, scale: 1) })
}
```

Cameras take focal lengths, f-numbers and focus distances. Materials are plain structs: `.gold.with { $0.roughness = 0.4 }`.

## What is inside

**Light transport** — hero-wavelength spectral path tracing · next-event estimation with multiple importance sampling · Owen-scrambled Sobol' sampling · nested dielectrics with priorities · absorbing and scattering interiors · fog · random-walk subsurface scattering

**Materials** — anisotropic GGX with multiple-scattering compensation · measured gold, silver, copper and aluminium · dispersion from Abbe numbers · thin-film interference · clear coat · sheen · energy-preserving Oren–Nayar · procedural marble, wood, concrete and tiles

**Outdoors** — volumetric cumulus and cirrus that shade the land · aerial perspective with the shadows of mountains in it · terrain eroded by simulated rivers · slope- and altitude-aware rock, meadow and snow · translucent leaves · clear water with sunlit beds · curved grass blades, flowers, and instancing for tens of billions of triangles

**Light sources** — mesh lights · HDRI importance sampling · a spectral sky with Rayleigh, Mie, ozone and multiple scattering

**Camera and darkroom** — thin lens with polygonal irises, cat's-eye and anamorphic bokeh · metered exposure · AgX, ACES and Khronos Neutral · glare, vignetting, grain, white balance

**Files** — reads glTF/GLB with PBR extensions, OBJ, USD(Z), PLY, STL, HDR, EXR · writes PNG (8/16 bit), JPEG, TIFF, EXR

## Is it correct?

The test suite compares renders with known answers instead of stored screenshots:

| Test | Expected |
|---|---|
| Square light over a Lambertian floor | numerical integral, within 2% |
| White metal, plastic, dusty and scattering spheres in a white furnace | invisible, within 3–4% |
| Clear and dispersive glass in a furnace | invisible, within 1% and 3% |
| Light through an absorbing sphere | Beer–Lambert law |
| Radiance through a lens | (1 − 0.04)² plus inter-reflections |
| White river bed under clear water | invisible, within 3% |
| Black land beyond the visibility limit | the colour of the horizon, within 5% |
| RGB → spectrum → RGB | identity, within 0.012 for light and 0.02 for surfaces |

Run it with `scripts/test.sh`.

## Performance

`kagero bench` on an Apple M1 (8 GPU cores) at 1280×720, full path depth:

| Scene | Samples per pixel per second | Million paths per second |
|:--|--:|--:|
| `clouds` | 27.2 | 25.1 |
| `ocean` | 19.2 | 17.7 |
| `cornell` | 7.9 | 7.3 |
| `diamonds` | 4.5 | 4.2 |
| `whisky` | 3.7 | 3.4 |
| `materials` | 2.3 | 2.1 |

## Limits worth knowing

- Caustics from small, bright lights through glass converge slowly; there is no bidirectional or photon-based method yet.
- Rough glass loses a few percent of energy at high roughness, and film over coloured metal is an approximation.
- Water with `clearShadows` lets light in along a straight line and approximates the bright net of caustics from the curvature of its waves.
- Clouds approximate high orders of scattering (Wrenninge's octaves). Reflections other than sharp ones see them at a fixed resolution and from one viewpoint.
- Dense forests are slow: expect 100,000 to 300,000 paths per second on an M1, against several million indoors.
- Brass uses approximate optical constants.
- The default indirect clamp trades a little energy for fewer fireflies. `--clamp 0` turns it off.
- glTF skins, morph targets, sparse accessors and Draco compression are not supported. There is no motion blur.

## Credits

Built on published work by Jakob & Hanika (spectral upsampling), Wilkie et al. (hero wavelengths), Burley (hashed Owen scrambling),
Dupuy & Benyoub (visible normal sampling), Turquin (multiple scattering), Portsmouth, Kutz & Hill (EON diffuse), Chiang et al. (subsurface),
Hillaire (atmosphere), Wrenninge et al. (cloud scattering), Schneider (cloud shapes), Braun & Willett (erosion), Rousselle et al. (denoising) and Troy Sobotka (AgX). Scanned models, textures and environments are CC0 from Poly Haven.

MIT licensed.
