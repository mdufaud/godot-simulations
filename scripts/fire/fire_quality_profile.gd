class_name FireQualityProfile
extends SimQualityProfile
## Quality tiers for the fire demo. Every tier states every key, render_scale
## and the atlas size included, so moving between tiers never inherits a value
## from the previous one.
##
## pool_budget_tiles is the atlas size: 2048 is the base atlas every tier but
## Ultra ships on, 4096 doubles the field textures and needs 16 KB of compute
## shared memory for the coarse solve. It is the only key whose apply rebuilds
## GPU resources, so it comes last in values().
##
## catchup_steps is the substep budget a frame may spend catching the simulation
## clock up. It is the largest single lever measured on the 760M: the solver
## runs the whole grid loop once per substep, and a slow frame asks for MORE
## substeps than a fast one. Every tier below Ultra caps it and lets the
## temporal interpolation cover the difference.
##
## pressure_iterations counts dispatches of the projection. Measured at 2048
## resident tiles, the block Gauss-Seidel plus tile-level coarse solve at 32
## passes leaves a residual of 0.015 where the old solver left 0.087 at 64.
##
## advection_mode 2 corrects the scalars with MacCormack and leaves the
## velocity on plain semi-Lagrangian. Measured at 2048 tiles it is 5.1 ms
## against 8.8 for the full correction and 0 for none, and it holds the plume at
## 2118 K / 9.07 total reaction where dropping the correction entirely gives
## 1984 K / 7.05.

const SIMULATION_RATES_HZ := [5, 10, 15, 30, 60, 120]
const MSAA_MODES := [Viewport.MSAA_DISABLED, Viewport.MSAA_2X, Viewport.MSAA_4X]
const MSAA_NAMES := ["Off", "2x", "4x"]

const PRESSURE_ITERATIONS := {Tier.LOW: 16, Tier.MEDIUM: 24, Tier.HIGH: 32, Tier.ULTRA: 64}
const ADVECTION_MODE := {Tier.LOW: 2, Tier.MEDIUM: 0, Tier.HIGH: 0, Tier.ULTRA: 0}
const VORTICITY_MODE := {Tier.LOW: 0, Tier.MEDIUM: 0, Tier.HIGH: 0, Tier.ULTRA: 0}
## Medium: full vorticity every other step costs the same as Reduced (only the
## uploaded strength differs) and keeps the plume from rising as a pillar.
const VORTICITY_INTERVAL := {Tier.LOW: 2, Tier.MEDIUM: 2, Tier.HIGH: 1, Tier.ULTRA: 1}
## Low: semi-Lagrangian velocity damps the eddies confinement exists to put
## back, so the tier triples the strength: at 8 a 6 m/s crosswind left a laminar
## wedge with straight edges. Off left a laminar pillar.
const VORTICITY_STRENGTH := {Tier.LOW: 24.0, Tier.MEDIUM: 8.0, Tier.HIGH: 8.0, Tier.ULTRA: 8.0}
const SIMULATION_HZ := {Tier.LOW: 30, Tier.MEDIUM: 30, Tier.HIGH: 30, Tier.ULTRA: 30}
const TEMPORAL := {Tier.LOW: false, Tier.MEDIUM: false, Tier.HIGH: false, Tier.ULTRA: false}
const CATCHUP_STEPS := {Tier.LOW: 1, Tier.MEDIUM: 2, Tier.HIGH: 3, Tier.ULTRA: 4}
## Droplet SPH substeps: the fixed count, and the floor of the adaptive range. The
## droplets carry no pressure force, so the only bound is the CFL one: a droplet
## must move under 0.4 h = 0.1 m per substep (substep = 1/60 s over the count). The
## fastest droplet is the 20 m/s jet slider ceiling falling from nozzle height,
## about 21 m/s, which needs 4; the default jet peaks at 12.5 m/s, which needs 3.
## Adaptive tiers raise the count by that same bound, up to 16.
const WATER_SUBSTEPS := {Tier.LOW: 3, Tier.MEDIUM: 3, Tier.HIGH: 4, Tier.ULTRA: 4}
const WATER_ADAPTIVE := {Tier.LOW: true, Tier.MEDIUM: true, Tier.HIGH: true, Tier.ULTRA: false}
const WATER_CAP := {Tier.LOW: 8192, Tier.MEDIUM: 12288, Tier.HIGH: 16384, Tier.ULTRA: 16384}
## Low: a 1.25 march step costs nothing measurable at render scale 0.5 and
## halves the crosshatch. Ultra: below the old Reference step, paid for by the
## 4096-slot atlas the machine cannot exhaust. Medium: a 1.0 step keeps the static blue-noise
## grain off the half-res upsample's 1.5 tent.
const MARCH_STEP_CELLS := {Tier.LOW: 1.25, Tier.MEDIUM: 1.0, Tier.HIGH: 1.0, Tier.ULTRA: 0.5}
const MARCH_BUDGET_STEPS := {Tier.LOW: 128, Tier.MEDIUM: 192, Tier.HIGH: 280, Tier.ULTRA: 384}
const MARCH_DISTANCE_M := {Tier.LOW: 40.0, Tier.MEDIUM: 56.0, Tier.HIGH: 72.0, Tier.ULTRA: 96.0}
const WATER_SCALE := {Tier.LOW: 0.4, Tier.MEDIUM: 0.55, Tier.HIGH: 0.8, Tier.ULTRA: 1.0}
## Low: the 0.5 render scale is the setup the 0-0.3 % frame-miss measurement
## at 30 fps was taken on, on the 760M, where the full 2048 pool missed 78-80 %.
const RENDER_SCALE := {Tier.LOW: 0.5, Tier.MEDIUM: 1.0, Tier.HIGH: 1.0, Tier.ULTRA: 1.0}
## Anti-aliasing is worth ~2.4 ms on the heavy scenario (4x 17.16 ms GPU, 2x
## 16.17, off 14.73), about the whole vorticity stage; Ultra takes the top rung.
const MSAA := {
	Tier.LOW: Viewport.MSAA_DISABLED,
	Tier.MEDIUM: Viewport.MSAA_2X,
	Tier.HIGH: Viewport.MSAA_4X,
	Tier.ULTRA: Viewport.MSAA_4X,
}
const VOLUME_HALF := {Tier.LOW: true, Tier.MEDIUM: true, Tier.HIGH: false, Tier.ULTRA: false}
## Low: MacCormack on the scalars and the turbulence both widen the resident
## set, and the 1536 soft tile budget is what pays for them.
const TILE_KEEP_SCALE := {Tier.LOW: 2.0, Tier.MEDIUM: 1.0, Tier.HIGH: 1.0, Tier.ULTRA: 1.0}
const TILE_BUDGET_TILES := {Tier.LOW: 1536, Tier.MEDIUM: 0, Tier.HIGH: 0, Tier.ULTRA: 0}
const POOL_BUDGET_TILES := {
	Tier.LOW: FireTilePool.NSLOTS,
	Tier.MEDIUM: FireTilePool.NSLOTS,
	Tier.HIGH: FireTilePool.NSLOTS,
	Tier.ULTRA: FireTilePool.NSLOTS_LARGE,
}


static func values(tier: int) -> Dictionary:
	return {
		pressure_iterations = PRESSURE_ITERATIONS[tier],
		advection_mode = ADVECTION_MODE[tier],
		vorticity_mode = VORTICITY_MODE[tier],
		vorticity_interval = VORTICITY_INTERVAL[tier],
		vorticity_strength = VORTICITY_STRENGTH[tier],
		simulation_hz = SIMULATION_HZ[tier],
		temporal = TEMPORAL[tier],
		catchup_steps = CATCHUP_STEPS[tier],
		water_substeps = WATER_SUBSTEPS[tier],
		water_adaptive = WATER_ADAPTIVE[tier],
		water_cap = WATER_CAP[tier],
		march_step_cells = MARCH_STEP_CELLS[tier],
		march_budget_steps = MARCH_BUDGET_STEPS[tier],
		march_distance_m = MARCH_DISTANCE_M[tier],
		water_scale = WATER_SCALE[tier],
		render_scale = RENDER_SCALE[tier],
		msaa = MSAA[tier],
		volume_half = VOLUME_HALF[tier],
		tile_keep_scale = TILE_KEEP_SCALE[tier],
		tile_budget_tiles = TILE_BUDGET_TILES[tier],
		pool_budget_tiles = POOL_BUDGET_TILES[tier],
	}
