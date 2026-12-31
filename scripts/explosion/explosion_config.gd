class_name ExplosionConfig extends Resource
## Grid and clock of one explosion system. Charges are separate resources.

## The solver refreshes its tile topology once per frame (or every topology_interval_steps) and keeps a one-tile
## dilation band, so the field may not travel further than this between refreshes.
const BAND_CELLS := 8.0
## Cells of the band a preset must leave unused, so a field at the clamp never lands on the band's last cell.
const BAND_MARGIN_CELLS := 1.0
## Shortest curl-noise wavelength in cells, and the tile edge it may not be a multiple of.
const TURBULENCE_MIN_CELLS := 5.0
const TILE_CELLS := float(FireTilePool.TILE)
## Seconds over which confinement fades in once the detonation pulse has ended.
const VORTICITY_RAMP_S := 0.3

@export_range(0.05, 40.0, 0.01) var cell_size_m := 0.2
## Multiplies the solver's buoyancy. A stand-in: the Boussinesq form g(1 - Ta/T) caps the acceleration at g where a light gas exceeds it.
@export_range(1.0, 2.0, 0.01) var buoyancy_factor := 1.0
@export_range(5, 120, 1) var simulation_hz := 60
@export_range(1, 4, 1) var max_substeps_per_frame := 2
## Substeps between tile topology refreshes within a frame; 0 refreshes once per frame.
@export_range(0, 4, 1) var topology_interval_steps := 0
@export_range(5.0, 1000.0, 0.5) var velocity_clamp_mps := 45.0
@export_range(0.05, 20.0, 0.05) var keep_speed_mps := 0.5
## Resident tile capacity: 2048 or 4096 (the large atlas needs 16 KB of compute shared memory, else the solver falls back).
@export_range(2048, 4096, 2048) var pool_slots := 2048
## Tiles the keep bars may fill before they rise and new tiles are refused; 0 uses the whole pool. The rest is held back for new blast seeds.
@export_range(0, 4096, 1) var soft_budget_tiles := 0
## Largest factor the keep bars rise to while the soft budget runs short; under spam the thin smoke tail is released first. The shipped ramp tops out at 8.
@export_range(1.0, 1000.0, 1.0) var relief_max := FireGpuSolver.TILE_RELIEF_MAX
## Multiplies the cut-offs that keep a tile resident; above 1 the faint smoke tail is released sooner.
@export_range(1.0, 1000.0, 0.5) var tile_keep_scale := 1.0
## Dimensionless confinement applied outside the source spheres of running pulses only; inside them it is off, at 8 it carves terraces into the fireball.
@export_range(0.0, 50.0, 0.1) var vorticity_strength := 0.0
## Emissivity factor of the gas absorption eps rho / 4 of the P-1 radiation: 1 / metric scale, so coarse cells keep their optical depth.
@export_range(0.0, 1.0, 0.001) var radiation_coefficient := 1.0
## Absorption of soot at mass fraction 1, per real metre; the renderer and the radiation model both read it.
@export_range(0.001, 20.0, 0.001) var soot_absorption_per_m := 4.5
## Soot mass fraction that keeps a tile resident, times tile_keep_scale; the render draws no soot below that bar.
@export_range(0.00001, 0.01, 0.00001) var soot_keep_fraction := 0.001
## Half-life of the soot in cells cooler than 500 K with a free tile pool; the smoke thins out in proportion and the render draws none below the tile keep bar.
@export_range(0.5, 300.0, 0.5) var soot_half_life_s := 5.0
## Half-life once no tile slot is free; the decay rate blends between the two as the pool fills.
@export_range(0.5, 300.0, 0.5) var pressed_soot_half_life_s := 5.0
## Curl-noise disturbance, scaled by |u - wind|^2 / wavelength up to the buoyant acceleration of flame gas: dimensionless, 0 disables it. Acts outside the source spheres of running pulses, slow dust sources excepted, ramped in after a reset.
@export_range(0.0, 2.0, 0.01) var turbulence_strength := 0.0
@export_range(0.1, 500.0, 0.05) var turbulence_wavelength_m := 1.0
## Window of face temperature the disturbance acts in: zero at both edges, peak in the middle.
@export_range(250.0, 4000.0, 10.0) var turbulence_band_lo_k := 500.0
@export_range(250.0, 4000.0, 10.0) var turbulence_band_hi_k := 1800.0
## Wavelength of the lobes on a source sphere's front as a share of its final radius, never under 4 cells; 0 keeps 4 cells. The pressure projection filters out lobes much shorter than the sphere, which leaves a smooth drum.
@export_range(0.0, 2.0, 0.05) var lobe_radius_share := 0.0
## Time the noise pattern takes to drift one wavelength.
@export_range(0.05, 10.0, 0.05) var turbulence_evolution_s := 0.5
## Temperature the camera renders at half its saturation, the emission following the visible band of the blackbody.
@export_range(500.0, 4000.0, 10.0) var exposure_temperature_k := 1700.0
## Upward-velocity damping layer standing in for the tropopause: damping ramps from 0 at lid_base_m to lid_damping_per_s at lid_base_m + lid_thickness_m (world height); 0 disables it.
@export_range(0.0, 5000.0, 1.0) var lid_base_m := 0.0
@export_range(1.0, 2000.0, 1.0) var lid_thickness_m := 80.0
@export_range(0.0, 20.0, 0.05) var lid_damping_per_s := 0.0
## Scalar MacCormack values outside their source bounds revert to semi-Lagrangian (Selle 2008); off clamps them.
@export var scalar_limiter_reverts := false
## Render-time billow detail; its reset_s is the period of the lattices that ride the flow.
@export var billow := FireBillowConfig.new()


## One octave at the wavelength, two when half of it still spans TURBULENCE_MIN_CELLS.
func turbulence_octaves() -> int:
	return 2 if turbulence_wavelength_m * 0.5 / cell_size_m >= TURBULENCE_MIN_CELLS else 1


func buoyancy_m_s2(gravity_m_s2: float) -> float:
	return gravity_m_s2 * buoyancy_factor


## Cells a field moving at [param speed_mps] crosses in one frame's substeps.
func band_cells(speed_mps: float) -> float:
	return FireGpuSolver.band_cells(speed_mps, float(simulation_hz), max_substeps_per_frame, topology_interval_steps, cell_size_m)


func validate() -> String:
	if cell_size_m <= 0.0:
		return "cell_size_m must be positive"
	if buoyancy_factor < 1.0 or buoyancy_factor > 2.0:
		return "buoyancy_factor must be within 1 and 2"
	if simulation_hz < 5:
		return "simulation_hz must be at least 5"
	if max_substeps_per_frame < 1:
		return "max_substeps_per_frame must be at least 1"
	if pool_slots != FireTilePool.NSLOTS and pool_slots != FireTilePool.NSLOTS_LARGE:
		return "pool_slots must be 2048 or 4096"
	if velocity_clamp_mps <= 0.0 or keep_speed_mps <= 0.0:
		return "velocity_clamp_mps and keep_speed_mps must be positive"
	if soft_budget_tiles < 0 or soft_budget_tiles > pool_slots:
		return "soft_budget_tiles must be within 0 and pool_slots"
	if relief_max < 1.0:
		return "relief_max must be at least 1"
	if band_cells(velocity_clamp_mps) + BAND_MARGIN_CELLS > BAND_CELLS:
		return "velocity_clamp_mps crosses %.1f cells per frame, tile band is %d with %d to spare" % [
			band_cells(velocity_clamp_mps), int(BAND_CELLS), int(BAND_MARGIN_CELLS)]
	if lid_damping_per_s < 0.0 or lid_base_m < 0.0:
		return "lid_damping_per_s and lid_base_m must not be negative"
	if lid_damping_per_s > 0.0 and lid_thickness_m <= 0.0:
		return "lid_thickness_m must be positive when the lid is on"
	if soot_keep_fraction <= 0.0:
		return "soot_keep_fraction must be positive"
	if soot_half_life_s <= 0.0:
		return "soot_half_life_s must be positive"
	if pressed_soot_half_life_s <= 0.0 or pressed_soot_half_life_s > soot_half_life_s:
		return "pressed_soot_half_life_s must be positive and at most soot_half_life_s"
	if billow == null:
		return "billow is required"
	var billow_error := billow.validate()
	if billow_error != "":
		return "billow: " + billow_error
	if exposure_temperature_k < 500.0:
		return "exposure_temperature_k must be at least 500"
	if soot_absorption_per_m <= 0.0 or radiation_coefficient < 0.0:
		return "soot_absorption_per_m must be positive and radiation_coefficient not negative"
	if turbulence_strength > 0.0:
		var cells := turbulence_wavelength_m / cell_size_m
		if cells < TURBULENCE_MIN_CELLS:
			return "turbulence_wavelength_m is %.1f cells, at least %d needed" % [cells, int(TURBULENCE_MIN_CELLS)]
		var tiles := maxf(roundf(cells / TILE_CELLS), 1.0)
		if absf(cells - tiles * TILE_CELLS) < 0.1 * tiles * TILE_CELLS:
			return "turbulence_wavelength_m is %.1f cells, within 10%% of a multiple of the %d-cell tile" % [
				cells, int(TILE_CELLS)]
		if turbulence_band_hi_k <= turbulence_band_lo_k:
			return "turbulence_band_hi_k must exceed turbulence_band_lo_k"
		if turbulence_evolution_s <= 0.0:
			return "turbulence_evolution_s must be positive"
	return ""
