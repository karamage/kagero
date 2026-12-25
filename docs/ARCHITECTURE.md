# How Kagero works

[Web version](https://karamage.github.io/kagero/architecture/) · [Gallery](https://karamage.github.io/kagero/) · [README](../README.md) · [日本語](../README.ja.md)

## From scene to pixels

1. `Scene` is a plain Swift description: meshes, materials, a camera, an environment.
2. `GPUScene` flattens it into shared vertex and index pools, one Metal acceleration structure per unique mesh, one instance structure on top, and alias tables for sampling lights.
3. `Renderer` dispatches the `pathTrace` kernel in bands sized to take about a tenth of a second, so long renders do not freeze the desktop. If macOS aborts a band anyway because the GPU is busy, it is traced again; each pixel counts its own samples, so a repeated band cannot bias the image.
4. `Film` accumulates even and odd samples separately, denoises, and develops the image.

## Shaders without a toolchain

`Sources/Kagero/Shaders` is copied into the bundle as text. At start-up `ShaderLibrary` concatenates the files in name order and
compiles them, so building needs neither Xcode nor the Metal compiler. The same source gets one `static_assert` per struct shared with Swift,
generated from `MemoryLayout`, so a layout mismatch stops the program instead of corrupting the picture.

Function constants describe which features a scene uses (glass, fog, subsurface, patterns, cut-outs). Unused branches are compiled out.

| File | Contents |
|---|---|
| `00_Common` | shared structs, frames, ray offsets |
| `01_Sampling` | Sobol' points, warps, alias tables |
| `02_Spectrum` | wavelengths, RGB to spectrum, spectrum to RGB |
| `03_Microfacet`, `04_BSDF` | Fresnel, GGX, the layered surface model |
| `05_Patterns` | procedural marble, wood, concrete, tiles |
| `06_Scene` | intersection, material evaluation, light sampling |
| `06_Weather` | clouds and aerial perspective |
| `07_PathTracer` | the integrator |
| `08_Precompute` | spectral fit, albedo tables, atmosphere |
| `09_Post` | denoiser, glare, tone mapping |

## Spectral rendering

A path carries four wavelengths, spaced evenly through the distribution of visual sensitivity. When it refracts through a dispersive
medium the four would take different directions, so three are dropped and the first continues with four times the weight.

RGB inputs become smooth spectra through the sigmoid polynomials of Jakob and Hanika. Their coefficient table is usually shipped as data;
here a Newton solver with an analytic Jacobian fits all 98,304 entries on the GPU in a few milliseconds. The observer curves, the D65 white and the XYZ matrix
are derived from the same fit, so white stays exactly white.

## Sampling

Each random decision draws from its own Owen-scrambled Sobol' pair. The second Sobol' dimension normally needs a 32-step loop. Its generator matrix is
Pascal's triangle modulo 2, which is a superset XOR over the bits of the index, and that takes five shift-and-mask steps.

Even and odd samples use independent sequences. Their difference is an honest noise estimate, which the denoiser relies on.

## Surfaces

`prepareBSDF` computes how much energy each layer reflects for the current view direction, using a table of directional albedos. Lower layers receive the remainder,
which keeps a white surface white at any roughness. The same numbers set the probabilities of sampling each lobe.

Solids of glass or liquid may overlap. Each path keeps a small stack of the media it is inside, and the one with the highest `mediumPriority` decides which interfaces
exist. That is why the whisky mesh can poke slightly into the tumbler and still render without an air gap.

## Landscapes

**Clouds.** A tiling weather map, a height profile and Worley noise define the density. A camera ray walks through it and stops at a random optical depth, so one sample
shades one point. A volume of optical depths towards the sun, built once, supplies distant self-shadowing and the shadows on the ground. Rays other than camera rays and
sharp reflections see the clouds baked into the environment map. That keeps light sampling exact: the map that is sampled is the map that is hit.

**Air.** An infinitely long column of air has the colour of the horizon, so haze blends towards that colour by its spectral transmittance and distant land meets the sky without a seam.
One shadow ray at a random depth darkens the part of the haze that mountains or clouds keep from the sun.

**Terrain.** `Heightfield.eroded` alternates uplift with river incision, solved implicitly from the outlets upwards, on grids from 128 samples a side to the final resolution.

**Leaves.** Cut-outs are resolved inside a single traversal with an intersection query. Each candidate is kept with a probability equal to its opacity. Instance masks let shadow rays test
solid geometry first.

**Water.** Light sampling looks straight through surfaces marked `clearShadows`. Paths that leave the water by refraction keep the sampling weight of the vertex below, converted to the unrefracted
direction, so the two strategies still sum to one. The white-bed furnace test checks this.

## Denoising

A joint non-local-means filter compares 5×5 patches in a 15×15 window, guided by albedo, normals and depth. Each half of the samples is filtered with weights measured
on the other half (Rousselle et al. 2012). Colour is divided by albedo first, so textures stay sharp.

## Adding things

- **A material parameter**: add it to `Material`, pack it in `GPUScene.convert`, mirror it in `MaterialData`, use it in `04_BSDF.metal`, and add a furnace test.
- **A gallery scene**: append a `GalleryScene` in `Sources/KageroGallery`. The CLI, viewer and benchmark pick it up.
