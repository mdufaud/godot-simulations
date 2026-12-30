# Physics Playground

A collection of 20 real-time simulation and rendering demos built in Godot 4.7
(Forward+ renderer, Jolt physics). Most run their solver on the GPU through
`RenderingDevice` compute shaders.

## Requirements

- **Godot 4.7** — Forward+ renderer, so a Vulkan/D3D12-capable GPU is required.
  The Compatibility renderer will not work: it exposes no `RenderingDevice`.
- **Python 3** — only to fetch the Poly Haven assets (standard library only, no pip install).
- **SCons and a C++ compiler** — only to build the optional native kernels.

## Setup

Clone with the `godot-cpp` submodule, build (which also fetches the assets, see
[Assets](#assets), and imports them), then open the project:

```bash
git clone --recursive <url> physics-test
cd physics-test
make
make run
```

Run `make` again after each pull: it syncs the submodule, rebuilds what changed and
re-imports. `make run` opens the main menu; use `make GODOT=/path/to/godot` for another binary.

`native/build.sh` builds `addons/physics_native/bin/` (the first build compiles
`godot-cpp` and takes a few minutes), runs `tools/fetch_assets.py` when the
assets are missing, and imports so Godot registers the extension and the assets. Without it, Godot logs `GDExtension dynamic library not found` and
the smoke, fractal, planet and ambient fluid demos do not work; pass `template_release`
before a release export.

`tools/fetch_assets.py` alone re-fetches and imports. An unimported asset fails
with `has no resource loaders`. Skipping the fetch leaves `ocean_demo` without its rocks, and the river and
smoke demos without their Poly Haven ground textures and sky.

## Demos

Launched from the main menu (`scenes/main_menu.tscn`).

| Demo | Technique |
|------|-----------|
| SSR Physics Demo | Screen-space reflections + Jolt rigid bodies |
| FFT Ocean | Tessendorf FFT — JONSWAP/TMA spectrum, Stockham IFFT, 3 cascades, Jacobian foam, clipmap mesh |
| River | Authored GPU shallow-water flow over terrain + waterfall curtain, spray and mist |
| Fire Simulation | Sparse GPU Arrhenius combustion grid + volume raymarch |
| Wildfire | Cheap game fire (RDR2 model): GPUParticles3D flame and smoke cells from the Fire-X atlas, fire-lit smoke on higher tiers |
| N-Body Gallery | GPU DKD leapfrog gravity, test particles and analytic effects + additive point sprites |
| Grass Simulation | Multimesh LOD + wind |
| Parallax Mapping | Cone-relaxed parallax occlusion + per-light self-shadowing |
| Fluid Simulation | 65K-particle GPU PBF/SPH fluid + screen-space surfacing |
| Mixwell 2D Mixing | Mixwell (SIGGRAPH 2026) randomized-displacement-field fluid brushes + progressive path-traced preview |
| 2D Fractal Explorer | 10 fractal types, deep-zoom perturbation, progressive refinement |
| 3D Fractal Explorer | 5 distance-estimated fractals, sphere tracing |
| Tornado Simulation | Analytic wind field + volumetric raymarch + rigid-body debris |
| Water & Stone | Multi-material heightfield: sediment transport, rainfall, snow, erosion and uplift; dig/pour/smooth/water/pack brushes, throwable balls |
| Cloth in the Wind | GPU vertex block descent cloth with AVBD inextensible edges and its own CPU gust wind (the tornado coupling is conceptual) |
| Soft Bodies | GPU vertex block descent on tetrahedral lattices (stable Neo-Hookean), vertex-triangle contact between bodies, two-way Jolt coupling; grab, drop, press, throw |
| Voronoi Destruction | Voronoi pre-fracture + Jolt sleep islands |
| Ambient Fluid Rigid Body | Padilla et al. 2026: Kirchhoff added mass from an offline source-panel BEM, per-face separated surface pressure and skin friction, Algorithm 2 integration (CPU + native kernels) driving Jolt bodies |
| Non-Euclidean Lab | Camera-mapped portals, traversal continuity + recursive visibility |
| Procedural Planet | GPU marching cubes over a ridged-FBM density field + raymarched Rayleigh atmosphere, with SPH fluid colliding against the live density field under radial gravity |
| Smoke Simulation | GPU stable fluids on a MAC grid: MacCormack advection, buoyancy, vorticity confinement, multigrid V-cycle pressure, optional leapfrog flow maps, voxelized mesh obstacles + Jolt bodies, self-shadowed volume raymarch |

## Layout

```
scenes/      Demo scenes + main menu + shared UI
scripts/
  autoload/  GameManager — scene registry, settings, scene switching
  demos/     One controller per demo
  ui/        SimMenu — the in-demo settings panel
  camera/    OrbitCamera, FreeFlyCamera
  core/      Shared compute infrastructure
  player/    FpsWalker
  ocean/     OceanSolver, OceanClipmap, cloud deck builder
  grass/     Grass multimesh builder
  fractal_3d/ Fractal distance estimator
  tornado/   Tornado wind field and debris pool
  cloth/ nbody/ terrain/ destruction/   Per-simulation solvers
  fluid/     FluidSystem, PBF/SPH solvers, screen-space renderer
shaders/     .gdshader (visual) and .comp (compute) sources
resources/   Meshes, materials, themes — rocks/ is fetched, not committed
tools/       Asset fetch script
```

Adding a demo means appending a `{key, title, icon, category, scene}` entry to
`GameManager.DEMOS`; the menu builds its buttons from that array. See `CLAUDE.md`
for the architecture every simulation is expected to follow.

## Reusing a core

Reusable simulation code lives under `scripts/<topic>/`. Demo controllers should
only assemble the core, camera, presentation and `SimMenu`; showcase-only helpers
may stay under `scripts/demos/<topic>/`. Compute sources are raw `.comp` files, so
export presets must include `*.comp`. They require the Forward+ renderer with a
Vulkan-capable device; Compatibility does not provide `RenderingDevice`.

| Topic | Reusable scripts | Required compute sources |
|---|---|---|
| SSR | `scripts/ssr/` | — |
| Ocean | `scripts/ocean/` | `shaders/ocean/*.comp` |
| Fire | `scripts/fire/` | `shaders/fire/*.comp`, `shaders/fire/sparse/*.comp` |
| N-Body | `scripts/nbody/` | `shaders/nbody/*.comp` |
| Grass | `scripts/grass/` | — |
| Parallax | `scripts/parallax/` | — |
| Fluid | `scripts/fluid/` | `shaders/fluid/*.comp` |
| 2D Fractal | `scripts/fractal/` | — |
| 3D Fractal | `scripts/fractal_3d/` | — |
| Tornado | `scripts/tornado/` | — |
| Water & Stone (terrain) | `scripts/terrain/` | `shaders/terrain/*.comp` |
| Cloth | `scripts/cloth/` | `shaders/cloth/*.comp` |
| Soft bodies | `scripts/softbody/` | `shaders/softbody/*.comp` |
| Destruction | `scripts/destruction/` | — |
| Non-Euclidean | `scripts/non_euclidean/` | — |
| Planet | `scripts/planet/` | `shaders/planet/*.comp` |

For a new host, instantiate the topic core, assign its typed config and scene
references, call `start()`, forward user parameters through its public API, then
call `stop()` before freeing it. Pure CPU helpers such as `FractalDE`,
`VoronoiFracture`, `TornadoWindField` and `ClothWind` have no scene or GPU
dependency and can be tested headless.

## Assets

The Poly Haven rock models (`boulder_01`, `rock_face_02`,
`namaqualand_boulder_03`, `namaqualand_cliff_01`) are **CC0** and weigh ~44 MB, so
they are gitignored and downloaded on demand by `tools/fetch_assets.py` instead of
being committed. The script pulls the 2k glTF variant from the Poly Haven API,
skips files already present, and is safe to re-run.
