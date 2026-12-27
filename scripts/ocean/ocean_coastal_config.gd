class_name OceanCoastalConfig
extends Resource
## The shallow water simulated near a coast: it is the water shown there.

const DEFAULT_MACRO_STEP_S := 1.0 / 30.0
const DEFAULT_OFFSHORE_DEPTH_M := 16.0
const DEFAULT_GRAVITY_M_S2 := 9.81
const DEFAULT_DRY_DEPTH_M := 0.002
const MAX_SUPPORTED_GRID := 640
## Wind over which a coast shows the whitecaps of the near foam field, none to full.
const COAST_WHITECAP_WIND_ONSET_M_S := 7.0
const COAST_WHITECAP_WIND_FULL_M_S := 13.0

@export var domain_m := 256.0
@export var grid_sizes_cells: Array[int] = [192, 384, 384, 384]
@export var selected_resolution_cells := 384
@export var bathymetry_elevation_m := PackedFloat32Array()
@export var offshore_depth_m := DEFAULT_OFFSHORE_DEPTH_M
## Off, the window ends in walls.
@export var open_boundaries_enabled := true
@export var macro_step_s := DEFAULT_MACRO_STEP_S
@export var max_substeps_per_render := 24
## Elapsed time the clock may still owe; past it, it jumps to the display time.
@export var max_backlog_s := 0.3
## Ring held to the drawn waves.
@export var sponge_width_m := 32.0
@export var gravity_m_s2 := DEFAULT_GRAVITY_M_S2
@export var dry_depth_m := DEFAULT_DRY_DEPTH_M
@export var foam_retention_s := 20.0
@export var relaxation_rate_hz := 4.0
@export var relaxation_ramp_s := 8.0
## Quadratic drag coefficient of the simulated swash (field uprush values are near 0.007).
@export var drag_coefficient := 0.007
@export var infiltration_rate_m_s := 0.003
@export var infiltration_film_m := 0.02


func validate() -> String:
	for positive: String in ["domain_m", "offshore_depth_m", "macro_step_s", "gravity_m_s2", "dry_depth_m",
			"sponge_width_m", "foam_retention_s", "relaxation_rate_hz", "relaxation_ramp_s"]:
		var value: float = get(positive)
		if not is_finite(value) or value <= 0.0:
			return "%s must be finite and positive" % positive
	for free: String in ["drag_coefficient", "infiltration_rate_m_s", "infiltration_film_m"]:
		var value: float = get(free)
		if not is_finite(value) or value < 0.0:
			return "%s must be finite and non-negative" % free
	if sponge_width_m > domain_m * 0.5:
		return "sponge_width_m must be no wider than half the domain"
	if max_substeps_per_render <= 0:
		return "max_substeps_per_render must be positive"
	if not is_finite(max_backlog_s) or max_backlog_s < macro_step_s:
		return "max_backlog_s must be finite and at least one macro step"
	if grid_sizes_cells.size() != 4:
		return "grid_sizes_cells needs one size for each quality tier"
	for size in grid_sizes_cells:
		if size <= 0 or size > MAX_SUPPORTED_GRID or size % 8 != 0:
			return "grid_sizes_cells must be positive, divisible by 8, and no more than %d" % MAX_SUPPORTED_GRID
	if not grid_sizes_cells.has(selected_resolution_cells):
		return "selected_resolution_cells is not in the active grid sizes"
	if bathymetry_elevation_m.size() != selected_resolution_cells * selected_resolution_cells:
		return "bathymetry_elevation_m length does not match selected_resolution_cells"
	for elevation in bathymetry_elevation_m:
		if not is_finite(elevation):
			return "bathymetry_elevation_m contains a non-finite elevation"
	return ""


func resolution_cells(tier: int) -> int:
	return grid_sizes_cells[tier]
