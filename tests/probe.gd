extends "res://tests/test_case.gd"

## The project's single probe entry point: every probe is a `_run_<name>`
## method here, dispatched by tests/probe.sh (setsid + timeout + group kill on
## an isolated virtual Wayland display) or directly by the GPU phase of
## tests/run_tests.sh. `tests/probe.sh list` prints the names. Only
## tornado_boot_look (frame-driven) and fps (boots its scene here) dispatch
## outside the _run_<name> convention.

const TextureReadback := preload("res://scripts/core/texture_readback.gd")
const GRASS_HEIGHTMAP := preload("res://resources/grass/grass_heightmap.tres")
const OceanParameterProbe := preload("res://tests/ocean_parameter_probe.gd")
const OceanCoastalProbe := preload("res://tests/ocean_coastal_probe.gd")
const OceanBreakerProbe := preload("res://tests/ocean_breaker_probe.gd")
const WaterfallField := preload("res://scripts/demos/river/river_waterfall_landscape.gd")
const SlopeLandscape := preload("res://scripts/demos/river/river_slope_landscape.gd")
const CascadeField := preload("res://scripts/demos/river/river_cascade_landscape.gd")
const SweSolver := preload("res://addons/river_swe/river_swe_solver.gd")

# fluid_foam / fluid_tier frame guards: sim normally advances 60 steps per
# wall second; allow a 4x slowdown before the guard cuts the wait.
const GUARD_FRAMES_PER_SECOND := 240.0

# river_cascade: steepest drawn surface edge along the flow within a brink's bend (45 degrees).
const BRINK_FOLD_SLOPE := 1.0
# river_wet_ground: share of the ground under visible water that the scenery still draws above it.
const WET_GROUND_MISMATCH := 0.005
const WET_GROUND_SHADER := "res://tests/river_wet_ground.gdshader"

# fluid_foam
const WARM_SIM := 2.0
const COHORT := 2000
const COHORT_LIFE := 1.0
const COHORT_RADIUS := 6.0
const INJECT_CHECK_SIM := 0.034 # ~2 frames: cohort must exist before aging kills it
const RESIDUE_SIM := 2.0
const INJECT_MIN_ALIVE := 1800
const PASS_MAX_ALIVE := 1000

# fluid_resize
const FLU3_OUT_DIR := "res://tmp/flu3"
const FLU3_SETTLE_FRAMES := 240

# fluid_tier
const TIER_DEMO := "res://scenes/fluid_demo.tscn"
const TIER_INIT_TIMEOUT_MS := 30000
const TIER_SOAK_SIM := 1.0

# fractal_policy
const POLICY_W := 1280
const POLICY_H := 720
const POLICY_LN10 := 2.302585092994046
const POLICY_OUT_DIR := "res://tmp/policy"
const POLICY_NOTCHES := 12
const POLICY_NOTCH_FRAMES := 12

# fractal_zoom
const VIEW_BASE := 1.75
const BAILOUT2 := 65536.0
const VIEW_W := 1280
const VIEW_H := 720
const SAMPLE_STEP := 12
const JULIA_RE := -0.7269
const JULIA_IM := 0.1889

# grass
const GRASS_SAMPLE_FRAMES := 120
const TIER_DENSITY := 0.7 # GrassQualityProfile MEDIUM, the tier the probe pins
const DENSITY_KEY := "🌿 Grass Properties/Density"

# mixopt
const CHURN_FRAMES := 120
const MAX_IDLE_BUILDS := 2

# tornado_boot_look
const GROUND_SHADER_PATH := "res://shaders/tornado/tornado_ground.gdshader"

# fps
const TIER_NAMES := ["low", "medium", "high", "ultra"]

# foam_convergence
const CONV_SAMPLE_FRAMES := [60, 180, 600, 1800, 3600]
const FIXED_DT := 1.0 / 30.0

var _probe := ""
var _extra: PackedStringArray = []

# tornado_boot_look (_process polling) and fps (_initialize boot)
var _frames := 0
var _demo: Node = null

# fps
var _scene_path := ""
var _tier := -1
var _seconds := 5.0
var _size := Vector2i(1920, 1080)
var _warmup := 90
var _fps_bodies := 0
var _fps_medium := -1
var _fps_settle_seconds := 0.0
var _fps_params: Dictionary = {}
var _fps_profile := false

# fractal_policy
var _fails := 0

# fractal_zoom
var _targets: Array = []


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		push_error("probe: missing name; run tests/probe.sh list")
		quit(1)
		return
	_probe = args[0]
	_extra = args.slice(1)
	match _probe:
		"tornado_boot_look":
			_demo = (load("res://scenes/tornado_demo.tscn") as PackedScene).instantiate()
			root.add_child(_demo)
		"fps":
			if not _fps_parse_args():
				return
			var packed := load(_scene_path) as PackedScene
			if packed == null:
				push_error("FPS PROBE FAIL: cannot load %s" % _scene_path)
				quit(1)
				return
			root.size = _size
			_demo = packed.instantiate()
			root.add_child(_demo)
			call_deferred("_run_fps")
		_:
			var method := "_run_" + _probe
			if not has_method(method):
				push_error("probe: unknown name %s; run tests/probe.sh list" % _probe)
				quit(1)
				return
			call_deferred(method)


func _process(_delta: float) -> bool:
	if _probe != "tornado_boot_look":
		return false
	_frames += 1
	if _frames < 3:
		return false
	_check_boot_look()
	_finish("tornado_boot_look")
	return true


func _boot_frames(count: int) -> void:
	for i in count:
		await process_frame


func _run_nbody_numeric() -> void:
	await _boot_frames(2)
	var solver := NBodySolver.new()
	solver.particle_count = 1
	solver.tex_width = 1
	solver.substeps = 1
	solver.dt = 0.1
	solver.gravity_constant = 1.0
	solver.softening = 0.1
	solver.attractor_softening = 0.04
	solver.disk_mass = 0.0
	solver.escape_radius = 100.0
	solver.config.self_gravity_max_particles = 2
	solver.set_seed(PackedFloat32Array([2.0, 0.0, 0.0, 0.0]),
		PackedFloat32Array([0.0, 1.0, 0.0, 0.0]))
	solver.set_attractors([{
		pos = Vector3.ZERO, vel = Vector3.ZERO, mass = 0.5, radius = 0.2,
	}])
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: solver failed to initialize")
		await _nbody_free_render(solver)
		_finish("nbody_numeric")
		return
	var state := await _nbody_sample(solver)
	_check(state.has("texture") and state.texture.size() == 4
		and is_equal_approx(state.texture[0], 2.0),
		"nbody_numeric: init did not publish the seed position texture")
	if state.has("positions"):
		_check(is_equal_approx(state.positions[0], 2.0),
			"nbody_numeric: init changed the seeded x position")

	var static_source: Array = [{
		pos = Vector3.ZERO, vel = Vector3.ZERO, mass = 0.5, radius = 0.2,
	}]
	var expected_half := Vector3(2.0, 0.05, 0.0)
	var pull := -expected_half * (0.5 / pow(expected_half.length_squared()
		+ solver.attractor_softening * solver.attractor_softening, 1.5))
	var expected_velocity := Vector3(0.0, 1.0, 0.0) + pull * 0.1
	var expected_position := expected_half + expected_velocity * 0.05
	await _nbody_step(solver, 0.1, [static_source, static_source, static_source])
	state = await _nbody_sample(solver)
	if state.has("positions") and state.has("velocities"):
		var actual_position := Vector3(state.positions[0], state.positions[1],
			state.positions[2])
		var actual_velocity := Vector3(state.velocities[0], state.velocities[1],
			state.velocities[2])
		_check(actual_position.distance_to(expected_position) < 1e-5,
			"nbody_numeric: test-particle DKD position differs from midpoint-force result")
		_check(actual_velocity.distance_to(expected_velocity) < 1e-5,
			"nbody_numeric: test-particle DKD velocity differs from midpoint-force result")

	await _nbody_free_render(solver)
	solver.set_seed(PackedFloat32Array([0.0, 0.0, 0.0, 0.0]),
		PackedFloat32Array([0.0, 0.0, 0.0, 0.0]))
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: moving-source solver failed to initialize")
		await _nbody_free_render(solver)
		_finish("nbody_numeric")
		return
	var moving_source: Array = [
		{pos = Vector3(-2.0, 0.0, 0.0), vel = Vector3(4.0, 0.0, 0.0), mass = 0.0, radius = 0.5},
		{pos = Vector3.ZERO, vel = Vector3(4.0, 0.0, 0.0), mass = 0.0, radius = 0.5},
		{pos = Vector3(2.0, 0.0, 0.0), vel = Vector3(4.0, 0.0, 0.0), mass = 0.0, radius = 0.5},
	]
	solver.attractor_softening = 0.04
	var moving_timeline: Array = [[moving_source[0]], [moving_source[1]], [moving_source[2]]]
	await _nbody_step(solver, 1.0, moving_timeline)
	state = await _nbody_sample(solver)
	if state.has("positions"):
		var absorbed_position := Vector3(state.positions[0], state.positions[1],
			state.positions[2])
		_check(absorbed_position.length() > 1.0,
			"nbody_numeric: particle crossed a moving absorb sphere without respawning")

	await _nbody_free_render(solver)
	solver.particle_count = 2
	solver.tex_width = 2
	solver.dt = 0.01
	solver.self_gravity = true
	solver.set_attractors([])
	solver.set_seed(PackedFloat32Array([-1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0]),
		PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]))
	var pair_pull: float = 2.0 / pow(4.0 + solver.softening * solver.softening, 1.5)
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: self-gravity solver failed to initialize")
	else:
		var empty_source: Array = []
		await _nbody_step(solver, 0.01, [empty_source, empty_source, empty_source])
		state = await _nbody_sample(solver)
		if state.has("positions") and state.has("velocities"):
			var expected_vx := pair_pull * 0.01
			var expected_x := -1.0 + expected_vx * 0.005
			_check(absf(state.velocities[0] - expected_vx) < 1e-6
				and absf(state.positions[0] - expected_x) < 1e-6,
				"nbody_numeric: pair-force barrier/DKD result differs from two-body reference")
	await _nbody_free_render(solver)
	solver.gravity_constant = 2.0
	solver.set_seed(
		PackedFloat32Array([-1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0]),
		PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]))
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: scaled-G pair solver failed to initialize")
	else:
		await _nbody_step(solver, 0.01, [[], [], []])
		state = await _nbody_sample(solver)
		if state.has("positions") and state.has("velocities"):
			var expected_scaled_vx := pair_pull * 2.0 * 0.01
			var expected_scaled_x := -1.0 + expected_scaled_vx * 0.005
			_check(absf(state.velocities[0] - expected_scaled_vx) < 1e-6
				and absf(state.positions[0] - expected_scaled_x) < 1e-6,
				"nbody_numeric: pair-force integration did not scale with G")
	await _nbody_free_render(solver)

	# With Plummer softening the self term has r = 0, so it contributes no force.
	solver.particle_count = 1
	solver.tex_width = 1
	solver.substeps = 1
	solver.dt = 0.1
	solver.softening = 0.1
	solver.gravity_constant = 2.0
	solver.escape_radius = 100.0
	solver.disk_mass = 0.0
	solver.self_gravity = true
	solver.set_attractors([])
	solver.set_seed(PackedFloat32Array([5.0, 0.0, 0.0, 1.0]),
		PackedFloat32Array([1.0, 2.0, 0.0, 0.0]))
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: self-force solver failed to initialize")
	else:
		await _nbody_step(solver, 0.1, [[], [], []])
		state = await _nbody_sample(solver)
		if state.has("positions") and state.has("velocities"):
			_check(absf(state.positions[0] - 5.1) < 1e-6
				and absf(state.velocities[0] - 1.0) < 1e-6
				and absf(state.velocities[1] - 2.0) < 1e-6,
				"nbody_numeric: softened one-particle self-force must be zero")
	await _nbody_free_render(solver)

	# Pairwise re-emissions use the initial frame seed and the substep salt. Replays
	# from the same seed match, while the second swallowed substep gets a new sample.
	solver.substeps = 2
	solver.dt = 0.001
	solver.gravity_constant = 1.0
	solver.random_seed = 7
	solver.respawn_mode = 0
	solver.disk_r_min = 2.0
	solver.disk_r_max = 4.0
	solver.disk_thickness = 0.3
	solver.dispersion = 0.0
	solver.escape_radius = 1000.0
	var absorber: Dictionary = {
		pos = Vector3.ZERO, vel = Vector3.ZERO, mass = 0.0, radius = 100.0,
	}
	solver.set_attractors([absorber])
	var respawn_seed_pos := PackedFloat32Array([0.0, 0.0, 0.0, 1.0])
	var respawn_seed_vel := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	solver.set_seed(respawn_seed_pos, respawn_seed_vel)
	RenderingServer.call_on_render_thread(solver.init_render)
	var pair_respawn_two := PackedFloat32Array()
	var pair_respawn_replay := PackedFloat32Array()
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: pairwise respawn solver failed to initialize")
	else:
		await _nbody_step(solver, 0.001, [[absorber], [absorber], [absorber],
			[absorber], [absorber]])
		state = await _nbody_sample(solver)
		pair_respawn_two = state.get("positions", PackedFloat32Array())
	await _nbody_free_render(solver)
	solver.set_seed(respawn_seed_pos, respawn_seed_vel)
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: pairwise replay solver failed to initialize")
	else:
		await _nbody_step(solver, 0.001, [[absorber], [absorber], [absorber],
			[absorber], [absorber]])
		state = await _nbody_sample(solver)
		pair_respawn_replay = state.get("positions", PackedFloat32Array())
		_check(pair_respawn_two == pair_respawn_replay,
			"nbody_numeric: same frame seed must reproduce pairwise respawns")
	await _nbody_free_render(solver)
	solver.substeps = 1
	solver.set_seed(respawn_seed_pos, respawn_seed_vel)
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: single-substep respawn solver failed to initialize")
	else:
		await _nbody_step(solver, 0.001, [[absorber], [absorber], [absorber]])
		state = await _nbody_sample(solver)
		var pair_respawn_one: PackedFloat32Array = state.get(
			"positions", PackedFloat32Array())
		_check(pair_respawn_two.size() == 4 and pair_respawn_one.size() == 4
			and Vector3(pair_respawn_two[0], pair_respawn_two[1], pair_respawn_two[2])
				.distance_to(Vector3(pair_respawn_one[0], pair_respawn_one[1],
					pair_respawn_one[2])) > 1e-4,
			"nbody_numeric: pairwise respawns in successive substeps must use distinct salts")
	await _nbody_free_render(solver)

	solver.substeps = NBodySolver.MAX_SUBSTEPS
	solver.particle_count = 2
	solver.tex_width = 2
	solver.gravity_constant = 1.0
	solver.random_seed = 0
	solver.self_gravity = true
	var circular_speed := sqrt(2.0 / pow(4.0 + solver.softening * solver.softening, 1.5))
	var orbit_step_count := NBodySolver.MAX_SUBSTEPS * 4
	var orbit_step_dt := TAU / (circular_speed * float(orbit_step_count))
	solver.dt = orbit_step_dt
	solver.set_seed(
		PackedFloat32Array([-1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0]),
		PackedFloat32Array([0.0, circular_speed, 0.0, 0.0,
			0.0, -circular_speed, 0.0, 0.0]))
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: circular-orbit solver failed to initialize")
	else:
		var orbit_samples: Array = []
		for _sample in NBodySolver.MAX_SUBSTEPS * 2 + 1:
			orbit_samples.append([])
		for _orbit_chunk in 4:
			await _nbody_step(solver, orbit_step_dt, orbit_samples)
		state = await _nbody_sample(solver)
		if state.has("positions") and state.has("velocities"):
			var relative_position := Vector3(state.positions[0] - state.positions[4],
				state.positions[1] - state.positions[5],
				state.positions[2] - state.positions[6])
			var first_velocity := Vector3(state.velocities[0], state.velocities[1],
				state.velocities[2])
			var second_velocity := Vector3(state.velocities[4], state.velocities[5],
				state.velocities[6])
			var total_energy := 0.5 * (first_velocity.length_squared()
				+ second_velocity.length_squared()) - 1.0 / sqrt(
				relative_position.length_squared() + solver.softening * solver.softening)
			var initial_energy := circular_speed * circular_speed - 1.0 / sqrt(
				4.0 + solver.softening * solver.softening)
			var angular_momentum := relative_position.cross(
				first_velocity - second_velocity).z
			print("NBODY ORBIT energy=%.8f initial=%.8f angular=%.8f initial_angular=%.8f" % [
				total_energy, initial_energy, angular_momentum, 4.0 * circular_speed])
			_check(absf((total_energy - initial_energy) / initial_energy) < 1e-3,
				"nbody_numeric: DKD energy drift exceeded 0.1% over one circular orbit")
			_check(absf(absf(angular_momentum) - 4.0 * circular_speed) < 1e-5,
				"nbody_numeric: central pair force failed to conserve angular momentum")
	await _nbody_free_render(solver)
	await _test_nbody_firework_output()
	_finish("nbody_numeric")


## The smoke demo boots on its stored preset and tier without any harness, and
## every preset, tier and lane action reaches the same consistent state.
func _run_smoke_boot() -> void:
	var demo = (load("res://scenes/smoke_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	if not await _smoke_ready(demo):
		_check(false, "smoke_boot: boot scene never became ready")
		_finish("smoke_boot")
		return
	var boot_preset := clampi(int(demo.menu.stored_value("Scene", "Preset", 0)), 0,
		demo.PRESETS.size() - 1)
	_check(demo.preset_idx == boot_preset, "smoke_boot: booted on preset %d, stored %d" % [
		demo.preset_idx, boot_preset])
	_smoke_check_state(demo, "boot")
	for index in demo.PRESETS.size():
		demo.apply_preset(index)
		_check(await _smoke_ready(demo), "smoke_boot: preset %d never became ready" % index)
		_smoke_check_state(demo, "preset %d" % index)
	for tier in SmokeQualityProfile.tier_count():
		demo.set_quality_profile(tier)
		_check(await _smoke_ready(demo), "smoke_boot: tier %d never became ready" % tier)
		_smoke_check_state(demo, "tier %d" % tier)
	demo.set_quality_profile(SmokeQualityProfile.default_tier())
	_check(await _smoke_ready(demo), "smoke_boot: default tier never became ready")
	var lights_before: int = demo.props.volume_lights().size()
	demo.throw_flare()
	demo.scene_action()
	demo.set_paused(true)
	await _boot_frames(3)
	demo.set_paused(false)
	demo.set_emitters_on(false)
	demo.set_emitters_on(true)
	_check(demo.props._flares.size() == 1, "smoke_boot: throw spawned %d flares" % [
		demo.props._flares.size()])
	_check(demo.props.volume_lights().size() == lights_before + 1,
		"smoke_boot: the thrown flare added no light to the smoke")
	_check(demo.solver.source_count() > 0, "smoke_boot: no source reached the solver")
	demo.next_preset()
	_check(await _smoke_ready(demo), "smoke_boot: next preset never became ready")
	demo.reset_scene()
	_check(await _smoke_ready(demo), "smoke_boot: reset never became ready")
	_smoke_check_state(demo, "after actions")
	print("SMOKE BOOT presets=%d tiers=%d failures=%d" % [demo.PRESETS.size(),
		SmokeQualityProfile.tier_count(), _failures])
	demo.queue_free()
	await process_frame
	_finish("smoke_boot")


## Vortex cannon at Medium (or tier=N), fixed 1/60 s frames: Poisson residual,
## kinetic energy, the strongest vortex and per-stage GPU ms. Extra key=value
## arguments go through set_quality_value, so a solver variant runs on the same scene.
func _run_smoke_metrics() -> void:
	var demo = (load("res://scenes/smoke_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var tier := SmokeQualityProfile.Tier.MEDIUM
	var frames := 361
	var overrides := {}
	var air := {}
	for arg in _extra:
		var pair: PackedStringArray = str(arg).split("=", true, 1)
		if pair.size() != 2:
			continue
		if pair[0] == "tier":
			tier = pair[1].to_int()
		elif pair[0] == "seconds":
			frames = int(pair[1].to_float() * 60.0) + 1
		elif pair[0] in ["vorticity_confinement", "velocity_decay_hz"]:
			air[pair[0]] = pair[1].to_float()
		else:
			overrides[pair[0]] = str_to_var(pair[1])
	if not await _smoke_ready(demo):
		_check(false, "smoke_metrics: scene never became ready")
		_finish("smoke_metrics")
		return
	demo.set_capture_fixed_delta(1.0 / 60.0)
	demo.set_quality_profile(tier)
	demo.apply_preset(2)
	for key in overrides:
		demo.set_quality_value(key, overrides[key])
	for key in air:
		demo.solver.config.set(key, air[key])
	_check(await _smoke_ready(demo), "smoke_metrics: vortex cannon never became ready")
	demo.solver.profiling = true
	var solver: SmokeSolver = demo.solver
	var dims := solver.grid_dims()
	var cell_m := solver.config.cell_size_m()
	var totals := {}
	var samples := 0
	for frame in frames:
		await process_frame
		if frame >= 60 and frame % 30 == 0:
			var timings: Dictionary = solver.get_timings()
			for key in timings:
				totals[key] = totals.get(key, 0.0) + float(timings[key])
			samples += 1
		if frame >= 120 and frame % 60 == 0:
			var curl := solver.read_field("curl")
			var best := 0.0
			var best_cell := 0
			var enstrophy := 0.0
			for cell in curl.size() / 4:
				var w := curl[cell * 4 + 3]
				enstrophy += w * w
				if w > best:
					best = w
					best_cell = cell
			var at := Vector3i(best_cell % dims.x, (best_cell / dims.x) % dims.y,
				best_cell / (dims.x * dims.y))
			var residual := _smoke_residual(solver, dims, cell_m)
			var kinetic := _smoke_kinetic(solver)
			_check(is_finite(residual) and is_finite(kinetic) and is_finite(enstrophy),
				"smoke_metrics: non-finite field at frame %d" % frame)
			print("SMOKE METRICS t=%.1fs residual=%.5f ke=%.2f enstrophy=%.0f max_curl=%.2f at=%s pos=%s" % [
				frame / 60.0, residual, kinetic, enstrophy * pow(cell_m, 3), best, at,
				solver.config.domain_origin_m + (Vector3(at) + Vector3.ONE * 0.5) * cell_m])
	var line := PackedStringArray()
	for key in totals:
		line.append("%s=%.3f" % [key, totals[key] / maxi(samples, 1)])
	line.sort()
	print("SMOKE METRICS dims=%s ms %s" % [dims, " ".join(line)])
	demo.queue_free()
	await process_frame
	_finish("smoke_metrics")


## Cloth demo at Medium (or tier=N), all sheets, 4 s (seconds=): structural strain
## (max and 99th percentile of |edge| / rest - 1), NaN, GPU ms summed over the sheets. iterations=, substeps= and inextensible=0|1 override the tier.
func _run_cloth_metrics() -> void:
	var demo = (load("res://scenes/cloth_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var tier := ClothQualityProfile.Tier.MEDIUM
	var seconds := 4.0
	var overrides := {}
	for arg in _extra:
		var pair: PackedStringArray = str(arg).split("=", true, 1)
		if pair.size() != 2:
			continue
		match pair[0]:
			"tier":
				tier = pair[1].to_int()
			"seconds":
				seconds = pair[1].to_float()
			_:
				overrides[pair[0]] = pair[1].to_int()
	await _boot_frames(10)
	demo.quality.set_tier(tier)
	for solver: ClothSolver in demo.solvers:
		solver.iterations = overrides.get("iterations", solver.iterations)
		solver.substeps = overrides.get("substeps", solver.substeps)
		solver.inextensible = overrides.get("inextensible", int(solver.inextensible)) == 1
	await _sim_seconds(seconds)
	var strains := PackedFloat32Array()
	var finite := true
	for solver: ClothSolver in demo.solvers:
		var out: Array[PackedFloat32Array] = [PackedFloat32Array()]
		var done := Semaphore.new()
		RenderingServer.call_on_render_thread(func() -> void:
			out[0] = solver._rd.buffer_get_data(solver._buffers["positions"]).to_float32_array()
			done.post())
		done.wait()
		var p := out[0]
		for y in solver.grid_h:
			for x in solver.grid_w:
				var i := (y * solver.grid_w + x) * 4
				var a := Vector3(p[i], p[i + 1], p[i + 2])
				finite = finite and a.is_finite()
				if x + 1 < solver.grid_w:
					strains.append(a.distance_to(Vector3(p[i + 4], p[i + 5], p[i + 6]))
						/ solver.rest_spacing - 1.0)
				if y + 1 < solver.grid_h:
					var j := i + solver.grid_w * 4
					strains.append(a.distance_to(Vector3(p[j], p[j + 1], p[j + 2]))
						/ solver.rest_spacing - 1.0)
	strains.sort()
	var stages := {}
	for solver: ClothSolver in demo.solvers:
		var t: Dictionary = solver.get_timings()
		for key in t:
			stages[key] = stages.get(key, 0.0) + float(t[key])
	print("CLOTH METRICS inextensible=%s tier=%d %dx%d strain max=%.4f p99=%.4f ms=%s" % [
		demo.solvers[0].inextensible,
		demo.quality.effective, demo.solvers[0].substeps, demo.solvers[0].iterations,
		strains[-1], strains[int(strains.size() * 0.99)], stages])
	_check(finite, "cloth_metrics: positions not finite")
	demo.queue_free()
	await process_frame
	_finish("cloth_metrics")

func _softbody_ready(demo) -> bool:
	return await _smoke_ready(demo)


func _softbody_active(demo) -> int:
	var count := 0
	for body in demo.solver.body_count():
		count += 1 if demo.solver.is_body_active(body) else 0
	return count


func _softbody_check_state(demo, label: String) -> void:
	var preset: SoftBodyPreset = demo.PRESETS[demo.preset_idx]
	var config: SoftBodyConfig = demo.solver.config
	var values: Dictionary = SoftBodyQualityProfile.values(demo.quality.effective)
	_check(config != preset.config and config.poisson_ratio == preset.config.poisson_ratio
		and config.density_kg_m3 == preset.config.density_kg_m3
		and config.damping_s == preset.config.damping_s
		and config.stiffness_scale == preset.config.stiffness_scale,
		"softbody_boot %s: running config differs from the preset's material" % label)
	_check(config.lattice_cell_m == values.lattice_cell_m and config.substeps == values.substeps
		and config.iterations == values.iterations and config.max_bodies == values.max_bodies,
		"softbody_boot %s: running config differs from tier %d" % [label, demo.quality.effective])
	_check(demo.solver.body_count() == config.max_bodies
		and _softbody_active(demo) == preset.bodies.size(),
		"softbody_boot %s: %d bodies, %d active, preset has %d" % [label,
			demo.solver.body_count(), _softbody_active(demo), preset.bodies.size()])
	_check(demo.bodies.is_bound(), "softbody_boot %s: renderer not bound" % label)
	_check(is_equal_approx(demo.softbody_menu._stiffness.value, config.stiffness_scale)
		and is_equal_approx(demo.softbody_menu._poisson.value, config.poisson_ratio),
		"softbody_boot %s: material sliders differ from the config" % label)
	_check(demo.softbody_menu._press.visible == demo.props.press_available(),
		"softbody_boot %s: press action visible without a press" % label)


func _softbody_finite(demo) -> bool:
	var positions: PackedFloat32Array = demo.solver.read_positions()
	for value in positions:
		if not is_finite(value):
			return false
	return not positions.is_empty()


func _run_softbody_boot() -> void:
	var demo = (load("res://scenes/softbody_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	if not await _softbody_ready(demo):
		_check(false, "softbody_boot: boot scene never became ready")
		_finish("softbody_boot")
		return
	var boot_preset := clampi(int(demo.menu.stored_value("Scene", "Preset", 0)), 0,
		demo.PRESETS.size() - 1)
	_check(demo.preset_idx == boot_preset, "softbody_boot: booted on preset %d, stored %d" % [
		demo.preset_idx, boot_preset])
	_softbody_check_state(demo, "boot")
	for index in demo.PRESETS.size():
		demo.apply_preset(index)
		_check(await _softbody_ready(demo), "softbody_boot: preset %d never became ready" % index)
		_softbody_check_state(demo, "preset %d" % index)
	for tier in SoftBodyQualityProfile.tier_count():
		demo.set_quality_profile(tier)
		_check(await _softbody_ready(demo), "softbody_boot: tier %d never became ready" % tier)
		_softbody_check_state(demo, "tier %d" % tier)
	demo.set_quality_profile(SoftBodyQualityProfile.default_tier())
	_check(await _softbody_ready(demo), "softbody_boot: default tier never became ready")
	demo.apply_preset(3)
	_check(await _softbody_ready(demo), "softbody_boot: press preset never became ready")
	var active: int = _softbody_active(demo)
	demo.drop_body()
	demo.throw_ball()
	demo.rock_rain()
	demo.set_press(true)
	demo.set_material("stiffness_scale", 2.0)
	demo.set_paused(true)
	await _boot_frames(3)
	demo.set_paused(false)
	await _boot_frames(60)
	_check(_softbody_active(demo) == active + 1, "softbody_boot: drop activated %d bodies" % [
		_softbody_active(demo) - active])
	_check(demo.props.dynamic_count() == 1 + demo.ROCKS_PER_RAIN,
		"softbody_boot: throw and rocks made %d rigid bodies" % demo.props.dynamic_count())
	_check(demo.solver.config.stiffness_scale == 2.0, "softbody_boot: stiffness slider lost")
	_check(_softbody_finite(demo), "softbody_boot: positions not finite after the actions")
	demo.next_preset()
	_check(await _softbody_ready(demo), "softbody_boot: next preset never became ready")
	demo.reset_scene()
	_check(await _softbody_ready(demo), "softbody_boot: reset never became ready")
	_softbody_check_state(demo, "after actions")
	print("SOFTBODY BOOT presets=%d tiers=%d failures=%d" % [demo.PRESETS.size(),
		SoftBodyQualityProfile.tier_count(), _failures])
	demo.queue_free()
	await process_frame
	_finish("softbody_boot")


## Rock rain at Medium (or tier=N), in step with Jolt: a ball dropped on the slab
## comes to rest carried by the jelly, a grabbed vertex follows the pointer, drops
## stack up, and per-stage GPU ms.
func _run_softbody_actions() -> void:
	var demo = (load("res://scenes/softbody_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var tier := SoftBodyQualityProfile.Tier.MEDIUM
	for arg in _extra:
		var pair: PackedStringArray = str(arg).split("=", true, 1)
		if pair.size() == 2 and pair[0] == "tier":
			tier = pair[1].to_int()
	if not await _softbody_ready(demo):
		_check(false, "softbody_actions: scene never became ready")
		_finish("softbody_actions")
		return
	demo.set_quality_profile(tier)
	demo.apply_preset(4)
	_check(await _softbody_ready(demo), "softbody_actions: rock rain never became ready")
	demo.props.clear_dynamic()
	demo.solver.profiling = true
	await _boot_frames(60)
	var ball_origin := Vector3(-0.4, 0.55, -0.3)
	demo.props.throw_ball(ball_origin, Vector3.ZERO)
	var ball: RigidBody3D = demo.props._dynamic[-1]
	var slot: int = demo.props._bodies.find(ball)
	var lowest := INF
	var fastest := 0.0
	var lift_sum := 0.0
	var samples := 0
	for i in 120:
		await _boot_frames(2)
		var r: PackedFloat32Array = demo.solver.reactions()
		lowest = minf(lowest, ball.global_position.y)
		if i >= 60:
			fastest = maxf(fastest, ball.linear_velocity.length())
			lift_sum += r[slot * 6 + 1] if r.size() > slot * 6 + 1 else 0.0
			samples += 1
	var lift := lift_sum / maxf(samples, 1.0)
	var weight := ball.mass * 9.8
	print("SOFTBODY ACTIONS ball lowest y=%.3f late speed<=%.3f mean push=%.1f N weight=%.1f N" % [
		lowest, fastest, lift, weight])
	# The slab top sits at 0.35 m: the ball stays in a dent shallower than its radius.
	_check(lowest > 0.35, "softbody_actions: ball sank into the slab")
	# Explicit coupling keeps a small jitter on the jelly; it must stay small.
	_check(fastest < 0.3, "softbody_actions: ball still bouncing at %.2f m/s" % fastest)
	_check(absf(lift - weight) < 0.2 * weight,
		"softbody_actions: jelly pushes %.1f N under a %.1f N ball" % [lift, weight])

	var positions: PackedFloat32Array = demo.solver.read_positions()
	var vertex: int = demo.solver.nearest_vertex(positions, Vector3(0.6, 2.0, 0.4), Vector3.DOWN,
		0.2)
	_check(vertex >= 0, "softbody_actions: no vertex under the grab ray")
	if vertex >= 0:
		var start := Vector3(positions[vertex * 4], positions[vertex * 4 + 1], positions[vertex * 4 + 2])
		var target := start + Vector3(0.0, 0.3, 0.0)
		demo.solver.set_grab(vertex, target)
		await _boot_frames(60)
		positions = demo.solver.read_positions()
		var held := Vector3(positions[vertex * 4], positions[vertex * 4 + 1], positions[vertex * 4 + 2])
		print("SOFTBODY ACTIONS grab %.3f -> %.3f m from target" % [start.distance_to(target),
			held.distance_to(target)])
		_check(held.distance_to(target) < 0.5 * start.distance_to(target),
			"softbody_actions: grabbed vertex did not follow")
		demo.solver.release_grab()
	for i in 3:
		demo.drop_body()
		await _boot_frames(40)
	await _boot_frames(120)
	_check(_softbody_active(demo) == demo.PRESETS[4].bodies.size() + 3,
		"softbody_actions: %d bodies active after 3 drops" % _softbody_active(demo))
	_check(_softbody_finite(demo), "softbody_actions: positions not finite")
	var t: Dictionary = demo.solver.get_timings()
	print("SOFTBODY ACTIONS tier=%d vertices=%d ms total=%.2f predict=%.2f contacts=%.2f vbd=%.2f finalize=%.2f" % [
		demo.quality.effective, demo.solver.vertex_count(), t.get("total", 0.0),
		t.get("predict", 0.0), t.get("contacts", 0.0), t.get("vbd", 0.0), t.get("finalize", 0.0)])
	demo.queue_free()
	await process_frame
	_finish("softbody_actions")


func _smoke_residual(solver: SmokeSolver, dims: Vector3i, cell_m: float) -> float:
	var div_code := solver.read_field("divergence")
	var pressure := solver.read_field("pressure")
	var steps := [1, -1, dims.x, -dims.x, dims.x * dims.y, -dims.x * dims.y]
	var residual_sq := 0.0
	var div_sq := 0.0
	for cell in pressure.size():
		var code := int(div_code[cell * 2 + 1])
		if code >= 512:
			continue
		var total := 0.0
		var count := (code >> 6) & 7
		for bit in 6:
			if code & (1 << bit):
				total += pressure[cell + steps[bit]]
				count += 1
		var div := div_code[cell * 2]
		var r := (total - count * pressure[cell]) / (cell_m * cell_m) - div
		residual_sq += r * r
		div_sq += div * div
	return sqrt(residual_sq / maxf(div_sq, 1e-18))


func _smoke_kinetic(solver: SmokeSolver) -> float:
	var energy := 0.0
	for axis in ["velocity_x", "velocity_y", "velocity_z"]:
		for value in solver.read_field(axis):
			energy += value * value
	return 0.5 * energy * pow(solver.config.cell_size_m(), 3)


func _smoke_ready(demo) -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if demo.capture_ready():
			await _boot_frames(2)
			return true
	return false


func _smoke_check_state(demo, label: String) -> void:
	var preset: SmokePreset = demo.PRESETS[demo.preset_idx]
	var config: SmokeConfig = demo.solver.config
	var values: Dictionary = SmokeQualityProfile.values(demo.quality.effective)
	_check(config != preset.config and config.domain_size_m == preset.config.domain_size_m
		and config.buoyancy_mps2_per_k == preset.config.buoyancy_mps2_per_k
		and config.smoke_weight_mps2 == preset.config.smoke_weight_mps2
		and config.vorticity_confinement == preset.config.vorticity_confinement
		and config.extinction_per_m == preset.config.extinction_per_m
		and config.wind_speed_mps == preset.config.wind_speed_mps,
		"smoke_boot %s: running config differs from the preset's air and look" % label)
	_check(config.grid_cell_budget == values.grid_cell_budget
		and config.pressure_vcycles == values.pressure_vcycles
		and config.march_step_cells == values.march_step_cells
		and config.light_downsample == values.light_downsample
		and config.light_step_cells == values.light_step_cells
		and config.maccormack == values.maccormack
		and config.sim_rate_hz == values.sim_rate_hz,
		"smoke_boot %s: running config differs from tier %d" % [label, demo.quality.effective])
	_check(demo.solver.grid_dims() == config.grid_dims() and demo.volume.is_bound(),
		"smoke_boot %s: solver grid %s, config grid %s" % [label, demo.solver.grid_dims(),
			config.grid_dims()])
	_check(demo.sun.shadow_enabled == values.scene_shadows,
		"smoke_boot %s: sun shadows differ from the tier" % label)
	var occupancy: PackedFloat32Array = demo.solver.read_field("occupancy")
	var solid := 0
	for value in occupancy:
		if value > 0.5:
			solid += 1
	_check(solid > 0, "smoke_boot %s: static props baked no solid cell" % label)
	_check(is_equal_approx(demo.smoke_menu._buoyancy.value, config.buoyancy_mps2_per_k)
		and is_equal_approx(demo.smoke_menu._extinction.value, config.extinction_per_m),
		"smoke_boot %s: menu rows differ from the running config" % label)
	print("SMOKE BOOT %s preset=%d tier=%d grid=%s solid=%d" % [label, demo.preset_idx,
		demo.quality.effective, demo.solver.grid_dims(), solid])


func _run_terrain_hydro() -> void:
	var demo = (load("res://scenes/terrain_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: boot scene did not initialize and bind its surface")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var boot_preset := clampi(int(demo.menu.stored_value("Scene", "Preset", 9)),
		0, demo.PRESETS.size() - 1)
	_check(demo.preset_idx == boot_preset and demo.solver.get_height_tex_rid().is_valid(),
		"terrain_hydro: boot preset differs from the saved scene or has no height texture")
	var boot_grid: float = demo.view.sand_mat.get_shader_parameter("grid_n")
	_check(absf(boot_grid - float(demo.solver.grid_n)) < 0.01,
		"terrain_hydro: boot material grid does not match the solver")
	var boot_snow_enabled: bool = demo._preset.snow_enabled
	_check(demo.solver.snow_enabled == boot_snow_enabled
		and demo.view.sand_mat.get_shader_parameter("snow_enabled") == boot_snow_enabled
		and demo.view.water_mat.get_shader_parameter("snow_enabled") == boot_snow_enabled,
		"terrain_hydro: boot snow state differs across preset, solver and materials")
	_terrain_hydro_check_surface(demo, "boot")
	_check(absf(demo.solver.world_size - demo._preset.world_size_m) < 1e-5
		and absf(float(demo.view.sand_mat.get_shader_parameter("world_size"))
			- demo.solver.world_size) < 1e-5
		and absf(float(demo.view.water_mat.get_shader_parameter("world_size"))
			- demo.solver.world_size) < 1e-5
		and demo.view.sand_mat.get_shader_parameter("height_tex") == demo.height_texture
		and demo.view.water_mat.get_shader_parameter("height_tex") == demo.height_texture
		and demo.view.water_mat.get_shader_parameter("velocity_tex") == demo.velocity_texture
		and demo.solver.get_velocity_tex_rid().is_valid()
		and demo.view.sand_mat.get_shader_parameter("landscape_materials")
		== demo._preset.landscape_materials,
		"terrain_hydro: boot surface/velocity binding or preset material flag is stale")
	demo.set_frozen(true)
	demo.solver.grid_n = 64
	demo.apply_preset(9)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: Mountain preset failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	demo.set_mountain_size(80.0)
	demo.set_mountain_height(14.0)
	demo.regenerate()
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: pending Mountain dimensions failed to regenerate")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(demo.solver.world_size == 80.0 and demo._preset.mountain_height_m == 14.0,
		"terrain_hydro: New terrain did not apply pending size and elevation")
	demo.set_mountain_size(64.0)
	demo.set_mountain_height(12.0)
	demo.set_mountain_density(2.4)
	demo.set_mountain_ruggedness(0.46)
	demo.set_mountain_valley_width(0.16)
	demo.set_mountain_valley_depth(0.72)
	demo.set_mountain_ridge_irregularity(0.12)
	demo.set_mountain_surface_detail(1.0)
	var alpine_seed := 8675309
	demo.generate_alpine(alpine_seed)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: default-size Alpine failed to initialize and bind")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(demo.preset_idx == 9 and demo.solver.world_size == 64.0
		and demo._preset.mountain_height_m == 12.0,
		"terrain_hydro: Mountain did not restore its 64 m by 12 m defaults")
	_check(demo.solver.rain_rate_m_s == 0.0 and demo.solver.uplift_rate_m_s == 0.0
		and demo.solver.uplift_mode == TerrainConfig.UpliftMode.NONE,
		"terrain_hydro: Mountain rain or uplift was enabled by default")
	_check(not demo.drying_enabled and demo.solver.infiltration_rate_m_s == 0.0
		and not demo.rain_enabled and demo.solver.rain_rate_m_s == 0.0
		and not demo.erosion_running and demo.solver.erosion_rate == 0.0,
		"terrain_hydro: Mountain drying, rain or erosion was enabled by default")
	_check(demo._preset.landscape_materials
		and demo.view.sand_mat.get_shader_parameter("landscape_materials")
		and demo.view.water.visible
		and demo.view.water_mat.get_shader_parameter("landscape_water")
		and not demo.view.sand_mat.get_shader_parameter("snow_enabled")
		and not demo.view.water_mat.get_shader_parameter("snow_enabled")
		and not demo.solver.snow_enabled
		and demo.solver.snowfall_rate_m_s == 0.0
		and demo.solver.freeze_rate_m_s == 0.0
		and demo.solver.melt_rate_m_s == 0.0,
		"terrain_hydro: Mountain snow material or climate source was enabled")
	var locked_tool: int = demo.tool_choice
	demo.set_snowfall(0.01)
	demo.set_freeze(0.01)
	demo.set_melt(0.01)
	_check(demo.solver.snowfall_rate_m_s == 0.0
		and demo.solver.freeze_rate_m_s == 0.0
		and demo.solver.melt_rate_m_s == 0.0,
		"terrain_hydro: public snow setters enabled snow in Mountain")
	demo.select_tool(TerrainBrush.SNOW)
	demo.select_tool(TerrainBrush.PACK)
	_check(demo.tool_choice == locked_tool,
		"terrain_hydro: disabled Mountain snow accepted Snow or Pack tool selection")
	var generated_a := await _terrain_hydro_field(demo)
	_check(_terrain_hydro_sums(generated_a).z == 0.0,
		"terrain_hydro: Mountain generation initialized snow")
	_check(not demo.summit_water and demo.solver.summit_sources.is_empty(),
		"terrain_hydro: Mountain regeneration retained summit sources")
	demo.generate_alpine(alpine_seed)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: repeated Alpine generation failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var generated_b := await _terrain_hydro_field(demo)
	_check(generated_a == generated_b,
		"terrain_hydro: public seeded Mountain generation changed for a repeated seed")
	demo.regenerate()
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: random Mountain regeneration failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var random_seed_a: int = demo._mountain_seed
	var random_a := await _terrain_hydro_field(demo)
	demo.regenerate()
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: second random Mountain regeneration failed")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var random_seed_b: int = demo._mountain_seed
	var random_b := await _terrain_hydro_field(demo)
	_check(random_seed_a != random_seed_b and random_a != random_b,
		"terrain_hydro: consecutive New terrain actions did not produce unique random terrain")
	demo.generate_alpine(alpine_seed)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: fixed-seed Mountain restore failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	demo.set_drying(false)
	demo.set_erosion_running(false)
	demo.set_rain_enabled(false)
	demo.set_rain(0.006)
	demo.set_erosion(0.8)
	_check(demo.solver.rain_rate_m_s == 0.0 and demo.solver.erosion_rate == 0.0
		and absf(demo.mountain_rain_rate_m_s - 0.006) < 1e-7
		and absf(demo.mountain_erosion_rate - 0.8) < 1e-7,
		"terrain_hydro: changing disabled Rain/Erosion controls changed live rates")
	demo.set_rain_enabled(true)
	_check(absf(demo.solver.rain_rate_m_s - 0.006) < 1e-7
		and demo.solver.erosion_rate == 0.0,
		"terrain_hydro: Rain toggle did not activate rain independently")
	demo.set_erosion_running(true)
	_check(absf(demo.solver.rain_rate_m_s - 0.006) < 1e-7
		and absf(demo.solver.erosion_rate - 0.8) < 1e-7,
		"terrain_hydro: Erosion toggle changed Rain or failed to restore erosion strength")
	demo.set_erosion(1.2)
	demo.set_rain(0.004)
	_check(absf(demo.solver.rain_rate_m_s - 0.004) < 1e-7
		and absf(demo.solver.erosion_rate - 1.2) < 1e-7,
		"terrain_hydro: Rain/Erosion controls did not update their independent live rates")
	demo.set_erosion_running(false)
	_check(demo.solver.rain_rate_m_s == 0.004 and demo.solver.erosion_rate == 0.0,
		"terrain_hydro: disabling Erosion also changed Rain")
	demo.set_rain_enabled(false)
	_check(demo.solver.rain_rate_m_s == 0.0 and demo.solver.erosion_rate == 0.0,
		"terrain_hydro: disabling Rain changed Erosion")
	var fixed_dt := 1.0 / 60.0
	var fixed_steps := 600
	demo.solver.flow_rate = 0.0
	demo.solver.snow_flow_rate = 0.0
	demo.solver.evap_rate_m_s = 0.0
	demo.solver.infiltration_rate_m_s = 0.0
	demo.solver.uplift_rate_m_s = 0.0
	demo.solver.uplift_mode = TerrainConfig.UpliftMode.NONE
	demo.solver.stochasticity = 0.0
	demo.solver.snowfall_rate_m_s = 0.01
	demo.solver.freeze_rate_m_s = 0.01
	demo.solver.melt_rate_m_s = 0.01
	demo.set_rain(0.0025)
	demo.set_erosion(1.2)
	demo.set_erosion_running(false)
	demo.set_rain_enabled(true)
	# The budgets below are those of a closed domain: no run-off over the edge.
	demo.solver.edge_sill_m = INF
	var rain_start := await _terrain_hydro_field(demo)
	var rain_start_sums := _terrain_hydro_sums(rain_start)
	await _terrain_hydro_steps(demo, fixed_steps, fixed_dt)
	var rain_only := await _terrain_hydro_field(demo)
	var rain_only_sums := _terrain_hydro_sums(rain_only)
	var rain_flux := await _terrain_hydro_flux_stats(demo)
	var expected_rain: float = demo.mountain_rain_rate_m_s * fixed_dt \
		* float(fixed_steps * 64 * 64)
	var rain_gain := rain_only_sums.y - rain_start_sums.y
	_check(absf(rain_gain - expected_rain) < 1e-3 * maxf(expected_rain, 1.0),
		"terrain_hydro: Rain-only water budget differs (%.6f vs %.6f)"
			% [rain_gain, expected_rain])
	_check(absf((rain_only_sums.x + rain_only_sums.w)
		- (rain_start_sums.x + rain_start_sums.w)) < 1e-4
		* maxf(rain_start_sums.x + rain_start_sums.w, 1.0),
		"terrain_hydro: Rain-only run changed total R+A")
	var unchanged_solids := true
	for i in rain_only.size() / 4:
		if rain_only[i * 4] != rain_start[i * 4] or rain_only[i * 4 + 3] != rain_start[i * 4 + 3]:
			unchanged_solids = false
			break
	_check(unchanged_solids, "terrain_hydro: disabled Erosion altered the bed or sediment")
	_check(rain_flux.x > 1e-6 and rain_flux.y > 1e-5,
		"terrain_hydro: Rain-only run did not produce hydraulic flux and water redistribution")
	_check(_terrain_hydro_channel_spread(rain_only, 1) > 1e-5,
		"terrain_hydro: Rain-only water remained a uniform source layer")
	_check(rain_only_sums.z == 0.0,
		"terrain_hydro: disabled Mountain snow source changed the snow channel")
	var before_erosion := await _terrain_hydro_field(demo)
	var before_erosion_flux := await _terrain_hydro_flux_stats(demo)
	demo.set_erosion_running(true)
	var immediate_erosion := await _terrain_hydro_field(demo)
	var immediate_erosion_flux := await _terrain_hydro_flux_stats(demo)
	_check(demo.rain_enabled and demo.solver.rain_rate_m_s == 0.0025
		and demo.erosion_running and demo.solver.erosion_rate == 1.2
		and before_erosion == immediate_erosion and before_erosion_flux == immediate_erosion_flux,
		"terrain_hydro: enabling Erosion changed Rain or the current water/flux fields")
	var water_start_sums := _terrain_hydro_sums(immediate_erosion)
	await _terrain_hydro_steps(demo, fixed_steps, fixed_dt)
	var watered := await _terrain_hydro_field(demo)
	var watered_sums := _terrain_hydro_sums(watered)
	var finite := true
	for value in watered:
		if is_nan(value) or is_inf(value) or value < -1e-6:
			finite = false
			break
	var water_gain := watered_sums.y - water_start_sums.y
	var solid_before := water_start_sums.x + water_start_sums.w
	var solid_after := watered_sums.x + watered_sums.w
	_check(absf(water_gain - expected_rain) < 1e-3 * maxf(expected_rain, 1.0),
		"terrain_hydro: Rain budget changed when Erosion enabled (%.6f vs %.6f)"
			% [water_gain, expected_rain])
	_check(absf(solid_after - solid_before) < 1e-4 * maxf(solid_before, 1.0),
		"terrain_hydro: rain-driven R+A mass drifted (%.6f -> %.6f)"
			% [solid_before, solid_after])
	_check(watered_sums.x < rain_only_sums.x - 1e-5
		and watered_sums.w > rain_only_sums.w + 1e-6,
		"terrain_hydro: enabling Erosion did not transfer Alpine sand into sediment")
	_check(watered_sums.z == 0.0,
		"terrain_hydro: rain or climate created Mountain snow")
	_check(finite, "terrain_hydro: rain-driven erosion produced invalid or negative channels")
	print("TERRAIN HYDRO seed=%d size=%.1f height=%.1f steps=%d rain_gain=%.6f expected=%.6f sand_loss=%.6f sediment_gain=%.6f"
		% [alpine_seed, demo.solver.world_size, demo._preset.mountain_height_m, fixed_steps,
			water_gain, expected_rain, rain_only_sums.x - watered_sums.x,
			watered_sums.w - rain_only_sums.w])
	demo.set_erosion_running(false)
	_check(demo.rain_enabled and demo.solver.rain_rate_m_s == 0.0025
		and demo.solver.erosion_rate == 0.0,
		"terrain_hydro: disabling Erosion also disabled Rain")
	var after_disable := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	await _terrain_hydro_steps(demo, 10, fixed_dt)
	var after_disable_steps := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	var short_rain_expected := 0.0025 * fixed_dt * 10.0 * 64.0 * 64.0
	_check(absf((after_disable_steps.y - after_disable.y) - short_rain_expected) < 1e-4,
		"terrain_hydro: Rain stopped when Erosion was disabled")
	demo.set_rain_enabled(false)
	_check(not demo.erosion_running and demo.solver.erosion_rate == 0.0
		and demo.solver.rain_rate_m_s == 0.0,
		"terrain_hydro: disabling Rain changed Erosion state")
	var after_rain_off := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	await _terrain_hydro_steps(demo, 10, fixed_dt)
	var after_rain_off_steps := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	_check(absf(after_rain_off_steps.y - after_rain_off.y) < 1e-4,
		"terrain_hydro: disabled Rain toggle continued adding water")
	demo.apply_preset(1)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: legacy scene failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(demo.preset_idx == 1 and demo.solver.world_size == 4.0,
		"terrain_hydro: switching back to a legacy preset did not restore its 4 m domain")
	_terrain_hydro_check_surface(demo, "legacy preset")
	demo.regenerate()
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: legacy Reset failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(demo.preset_idx == 1 and demo.solver.world_size == 4.0,
		"terrain_hydro: legacy Reset did not retain the selected legacy scene")
	_terrain_hydro_check_surface(demo, "legacy Reset")
	demo.apply_preset(7)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: Thaw preset failed to initialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var thaw_start := await _terrain_hydro_field(demo)
	var thaw_start_sums := _terrain_hydro_sums(thaw_start)
	_check(demo.solver.snow_enabled and absf(demo.solver.melt_rate_m_s - 0.02) < 1e-6
		and demo.solver.snowfall_rate_m_s == 0.0 and demo.solver.freeze_rate_m_s == 0.0
		and thaw_start_sums.z > 0.0 and demo.view.water.visible,
		"terrain_hydro: Thaw did not restore snow, melt, or legacy water-surface state")
	_terrain_hydro_check_surface(demo, "Thaw")
	demo.solver.rain_rate_m_s = 0.0
	demo.solver.erosion_rate = 0.0
	demo.solver.flow_rate = 0.0
	demo.solver.water_flow_rate = 0.0
	demo.solver.snow_flow_rate = 0.0
	demo.solver.evap_rate_m_s = 0.0
	demo.solver.infiltration_rate_m_s = 0.0
	demo.solver.uplift_rate_m_s = 0.0
	demo.solver.uplift_mode = TerrainConfig.UpliftMode.NONE
	demo.solver.snowfall_rate_m_s = 0.0
	demo.solver.freeze_rate_m_s = 0.0
	demo.solver.melt_rate_m_s = 0.06
	demo.solver.stochasticity = 0.0
	var thaw_before := await _terrain_hydro_field(demo)
	var thaw_before_sums := _terrain_hydro_sums(thaw_before)
	await _terrain_hydro_steps(demo, 180, 1.0 / 60.0)
	var thaw_after := await _terrain_hydro_field(demo)
	var thaw_after_sums := _terrain_hydro_sums(thaw_after)
	var expected_melt := 0.06 * 3.0 * float(demo.solver.grid_n * demo.solver.grid_n)
	var thaw_water_gain := thaw_after_sums.y - thaw_before_sums.y
	var snow_loss := thaw_before_sums.z - thaw_after_sums.z
	var thaw_finite := true
	for value in thaw_after:
		if is_nan(value) or is_inf(value) or value < -1e-6:
			thaw_finite = false
			break
	_check(snow_loss > expected_melt * (1.0 - 1e-3)
		and absf(thaw_water_gain - snow_loss * demo.solver.meltwater_ratio) < expected_melt * 1e-3,
		"terrain_hydro: Thaw melt did not turn its snow into water at the meltwater ratio")
	_check(thaw_finite, "terrain_hydro: Thaw produced invalid or negative channels")
	demo.apply_preset(7)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: normal Thaw preset failed to reinitialize")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(absf(demo.solver.melt_rate_m_s - 0.02) < 1e-6
		and absf(demo.solver.evap_rate_m_s - 0.005) < 1e-6
		and demo.solver.water_flow_rate > 0.0
		and demo.view.water.visible
		and demo.view.water_mat.shader.resource_path.ends_with("terrain_water.gdshader")
		and demo.view.water_mat.get_shader_parameter("height_tex") == demo.height_texture
		and demo.view.water_mat.get_shader_parameter("velocity_tex") == demo.velocity_texture
		and demo.solver.get_velocity_tex_rid().is_valid(),
		"terrain_hydro: Thaw physical water surface lost its live field/velocity or default flow")
	await _terrain_hydro_steps(demo, 900, 1.0 / 60.0)
	var thaw_water := await _terrain_hydro_field(demo)
	var thaw_water_sums := _terrain_hydro_sums(thaw_water)
	var wet_level := _terrain_hydro_wet_level_spread(thaw_water, demo.solver.grid_n, 0.005)
	print("TERRAIN HYDRO thaw water_mean=%.6f snow_mean=%.6f wet_cells=%.0f level_spread=%.6f"
		% [thaw_water_sums.y / float(demo.solver.grid_n * demo.solver.grid_n),
			thaw_water_sums.z / float(demo.solver.grid_n * demo.solver.grid_n), wet_level.x, wet_level.y])
	_check(thaw_water_sums.y > 0.0
		and thaw_water_sums.y < float(demo.solver.grid_n * demo.solver.grid_n) * 0.03
		and thaw_water_sums.z < thaw_start_sums.z * 0.1
		and wet_level.x < float(demo.solver.grid_n * demo.solver.grid_n) * 0.5,
		"terrain_hydro: normal Thaw kept its snow or left a sheet of water over the field")
	demo.apply_preset(4)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: River & delta preset failed after Thaw")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_terrain_hydro_check_surface(demo, "River & delta")
	var river_start := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	_check(river_start.y == 0.0 and demo.auto_water and demo._preset.waters_by_itself(),
		"terrain_hydro: River & delta did not start dry with its automatic water source")
	demo.set_capture_fixed_delta(1.0 / 60.0)
	demo.set_frozen(false)
	for i in 900:
		await process_frame
	demo.set_frozen(true)
	demo.set_capture_fixed_delta(-1.0)
	var river_field := await _terrain_hydro_field(demo)
	var river_sums := _terrain_hydro_sums(river_field)
	var river_count: int = demo.solver.grid_n * demo.solver.grid_n
	var river_peak := 0.0
	var river_downhill := 0.0
	var river_dry := 0
	for i in river_count:
		var water: float = river_field[i * 4 + 1]
		river_peak = maxf(river_peak, water)
		river_downhill += water * ((float(i % demo.solver.grid_n) + 0.5)
			* demo.solver.cell_size() - demo.solver.world_size * 0.5)
		if water < 0.001:
			river_dry += 1
	var river_mean := river_sums.y / float(river_count)
	river_downhill /= maxf(river_sums.y, 1e-6)
	print("TERRAIN HYDRO river water_mean=%.6f water_peak=%.6f downhill=%.6f dry_fraction=%.6f"
		% [river_mean, river_peak, river_downhill, float(river_dry) / float(river_count)])
	_check(river_mean > 0.001 and river_mean < 0.03 and river_peak < 0.25
		and river_downhill > 0.1 and river_dry > river_count / 2,
		"terrain_hydro: normal River & delta flooded the bed or failed to carry water downhill")

	demo.apply_preset(6)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: Avalanche preset failed after River & delta")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	var avalanche_sums := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	_check(demo.solver.snow_enabled and absf(demo.solver.snowfall_rate_m_s - 0.001) < 1e-6
		and demo.solver.melt_rate_m_s == 0.0 and avalanche_sums.z > 0.0,
		"terrain_hydro: Avalanche failed to restore its snowfall and melt settings")
	_terrain_hydro_check_surface(demo, "Avalanche")
	demo.apply_preset(8)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: Squall preset failed after Avalanche")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	await _terrain_hydro_steps(demo, 1, 1.0 / 60.0)
	var squall_sums := _terrain_hydro_sums(await _terrain_hydro_field(demo))
	_check(demo.solver.snow_enabled
		and absf(demo.solver.snowfall_rate_m_s - 0.004) < 1e-6
		and absf(demo.solver.freeze_rate_m_s - 0.0025) < 1e-6
		and demo.solver.melt_rate_m_s == 0.0 and squall_sums.z > 0.0,
		"terrain_hydro: Squall failed to restore its snow and climate settings")
	_terrain_hydro_check_surface(demo, "Squall")
	demo.set_mountain_size(64.0)
	demo.set_mountain_height(12.0)
	demo.set_mountain_density(2.4)
	demo.set_mountain_ruggedness(0.46)
	demo.set_mountain_valley_width(0.16)
	demo.set_mountain_valley_depth(0.72)
	demo.set_mountain_ridge_irregularity(0.12)
	demo.set_mountain_surface_detail(1.0)
	demo.generate_alpine(alpine_seed)
	if not await _terrain_hydro_ready(demo):
		_check(false, "terrain_hydro: restoring Mountain defaults failed")
		demo.queue_free()
		await process_frame
		_finish("terrain_hydro")
		return
	_check(demo.solver.world_size == 64.0 and demo._preset.mountain_height_m == 12.0,
		"terrain_hydro: returning to Mountain did not restore 64 m by 12 m")
	_terrain_hydro_check_surface(demo, "restored Mountain")
	demo.queue_free()
	await process_frame
	_finish("terrain_hydro")


func _terrain_hydro_ready(demo: Node) -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (not demo.solver.initialized or not demo.texture_bound):
		await process_frame
	return demo.solver.initialized and demo.texture_bound


func _terrain_hydro_check_surface(demo: Node, context: String) -> void:
	var landscape: bool = demo._preset.landscape_materials
	_check(demo.view.water.visible
		and demo.view.sand_mat.get_shader_parameter("landscape_materials") == landscape
		and demo.view.water_mat.get_shader_parameter("landscape_water") == landscape
		and demo.view.terrain.material_override == demo.view.sand_mat
		and demo.view.water.material_override == demo.view.water_mat,
		"terrain_hydro: %s water surface/material state differs from its preset" % context)


func _terrain_hydro_wet_level_spread(field: PackedFloat32Array, n: int, min_depth: float) -> Vector2:
	var low := INF
	var high := -INF
	var wet_count := 0.0
	for i in n * n:
		var offset := i * 4
		if field[offset + 1] <= min_depth:
			continue
		var head := field[offset] + field[offset + 1] + field[offset + 2]
		low = minf(low, head)
		high = maxf(high, head)
		wet_count += 1.0
	return Vector2(wet_count, high - low)


func _terrain_hydro_steps(demo: Node, count: int, dt: float) -> void:
	for i in count:
		RenderingServer.call_on_render_thread(demo.solver.step_render.bind(dt))
		await process_frame


func _terrain_hydro_field(demo: Node) -> PackedFloat32Array:
	var data: PackedByteArray = await TextureReadback.new().read_layer(
		demo.solver.get_height_tex_rid(), 0)
	_check(not data.is_empty(), "terrain_hydro: height readback timed out")
	return data.to_float32_array()


func _terrain_hydro_flux_stats(demo: Node) -> Vector2:
	var data: PackedByteArray = await TextureReadback.new().read_layer(
		demo.solver.get_flux_tex_rid(), 0)
	_check(not data.is_empty(), "terrain_hydro: flux readback timed out")
	var flux := data.to_float32_array()
	var total := 0.0
	var peak := 0.0
	for i in flux.size():
		var value := absf(flux[i])
		total += value
		peak = maxf(peak, value)
	return Vector2(total, peak)


func _terrain_hydro_channel_spread(field: PackedFloat32Array, channel: int) -> float:
	var low := INF
	var high := -INF
	for i in field.size() / 4:
		var value: float = field[i * 4 + channel]
		low = minf(low, value)
		high = maxf(high, value)
	return high - low


func _terrain_hydro_sums(field: PackedFloat32Array) -> Vector4:
	var r := 0.0
	var g := 0.0
	var b := 0.0
	var a := 0.0
	for i in field.size() / 4:
		r += field[i * 4]
		g += field[i * 4 + 1]
		b += field[i * 4 + 2]
		a += field[i * 4 + 3]
	return Vector4(r, g, b, a)


func _test_nbody_firework_output() -> void:
	var solver := NBodySolver.new()
	solver.particle_count = 2048
	solver.tex_width = 64
	solver.substeps = 2
	solver.dt = 0.075
	solver.random_seed = 0
	var scene := FireworkScene.new()
	scene.period = 40.0
	scene.rockets = 16.0
	scene.burst_speed = 20.0
	scene.gravity_strength = 3.0
	scene.spread = 50.0
	scene.air_drag = 0.1
	scene.normalize_params()
	scene.apply_defaults(solver)
	var seed := scene.seed(solver.particle_count, solver, solver.random_seed)
	solver.set_seed(seed.positions, seed.velocities)
	RenderingServer.call_on_render_thread(solver.init_render)
	if not await _nbody_wait_initialized(solver):
		_check(false, "nbody_numeric: maximum-firework solver failed to initialize")
		await _nbody_free_render(solver)
		return
	var empty_samples: Array = []
	var axes: Array[Vector3] = []
	for _sample in solver.substeps * 2 + 1:
		empty_samples.append([])
		axes.append(Vector3.UP)
	var constants := solver.make_step_constants(solver.dt, 0.0)
	var packed_samples := solver.pack_attractor_samples(empty_samples, axes)
	RenderingServer.call_on_render_thread(
		solver.step_render.bind(constants, packed_samples)
	)
	await process_frame
	var state := await _nbody_sample(solver)
	var positions: PackedFloat32Array = state.get("positions", PackedFloat32Array())
	var valid_positions := positions.size() == solver.particle_count * 4
	var moved_count := 0
	var bounds := scene.render_bounds(solver, [])
	if valid_positions:
		for i in solver.particle_count:
			var offset := i * 4
			if not is_finite(positions[offset]) or not is_finite(positions[offset + 1]) \
					or not is_finite(positions[offset + 2]):
				valid_positions = false
			var p := Vector3(positions[offset], positions[offset + 1], positions[offset + 2])
			if p.length_squared() > 0.01:
				moved_count += 1
			if p.x < bounds.position.x or p.y < bounds.position.y or p.z < bounds.position.z \
					or p.x > bounds.end.x or p.y > bounds.end.y or p.z > bounds.end.z:
				valid_positions = false
	_check(moved_count > solver.particle_count * 0.9,
		"nbody_numeric: maximum-firework compute must publish analytic positions")
	_check(valid_positions,
		"nbody_numeric: maximum firework positions must stay finite")
	await _nbody_free_render(solver)


func _run_nbody_perf() -> void:
	await _boot_frames(3)
	var adapter := RenderingServer.get_video_adapter_name()
	var has_samples := true
	var p95_by_count: Dictionary = {}
	for count in [4096, 8192, 16384, 32768]:
		var solver := NBodySolver.new()
		solver.particle_count = count
		solver.tex_width = ceili(sqrt(float(count)))
		solver.self_gravity = true
		solver.config.self_gravity_max_particles = count
		solver.substeps = 2
		solver.dt = 0.075
		solver.softening = 0.12
		solver.escape_radius = 1000000.0
		solver.profiling = true
		var positions := PackedFloat32Array()
		var velocities := PackedFloat32Array()
		positions.resize(count * 4)
		velocities.resize(count * 4)
		velocities.fill(0.0)
		for i in count:
			var angle := float(i) * 2.399963229728653
			var radius := 10.0 + 0.1 * sqrt(float(i))
			positions[i * 4] = cos(angle) * radius
			positions[i * 4 + 1] = sin(angle) * radius
			positions[i * 4 + 2] = 0.05 * sin(angle * 0.37)
			positions[i * 4 + 3] = 1.0
		solver.set_seed(positions, velocities)
		solver.set_attractors([])
		RenderingServer.call_on_render_thread(solver.init_render)
		if not await _nbody_wait_initialized(solver):
			_check(false, "nbody_perf: %d-particle solver failed to initialize" % count)
			await _nbody_free_render(solver)
			has_samples = false
			break

		var source_samples: Array = []
		for _sample in solver.substeps * 2 + 1:
			source_samples.append([])
		var timings: Array[float] = []
		var frame_times: Array[float] = []
		var last_timestamp_frame := -1
		var deadline := Time.get_ticks_msec() + 180000
		var sent_steps := 0
		while timings.size() < 20 and Time.get_ticks_msec() < deadline:
			var step_start_usec := Time.get_ticks_usec()
			await _nbody_step(solver, solver.dt, source_samples)
			var frame_ms := float(Time.get_ticks_usec() - step_start_usec) / 1000.0
			sent_steps += 1
			var timing_state := await _nbody_read_perf_timing(solver)
			var timestamp_frame := int(timing_state.get("frame", -1))
			var total_ms := float(timing_state.get("timings", {}).get("total", 0.0))
			if timestamp_frame > last_timestamp_frame and total_ms > 0.0:
				last_timestamp_frame = timestamp_frame
				if sent_steps > 3:
					timings.append(total_ms)
					frame_times.append(frame_ms)
		if timings.size() < 20:
			_check(false, "nbody_perf: only collected %d of 20 samples at %d particles" % [
				timings.size(), count,
			])
			has_samples = false
		else:
			timings.sort()
			var p95_ms := timings[ceili(float(timings.size()) * 0.95) - 1]
			p95_by_count[count] = p95_ms
			frame_times.sort()
			var p95_cpu_wait_ms := frame_times[ceili(float(frame_times.size()) * 0.95) - 1]
			print("NBODY PERF adapter=%s count=%d p95_ms=%.3f p95_cpu_wait_ms=%.3f limit_ms=33 pass=%s samples=%d" % [
				adapter, count, p95_ms, p95_cpu_wait_ms, str(p95_ms <= 33.0), timings.size(),
			])
		await _nbody_free_render(solver)
		if not has_samples:
			break
	if has_samples:
		var ultra_count: int = NBodyQualityProfile.PARTICLE_COUNT[SimQualityProfile.Tier.ULTRA]
		var ultra_p95_ms := float(p95_by_count.get(ultra_count, -1.0))
		_check(ultra_p95_ms > 0.0 and ultra_p95_ms <= 33.0,
			"nbody_perf: selected Ultra count %d p95 is %.3f ms; limit is 33 ms" % [
				ultra_count, ultra_p95_ms,
			])
	_check(has_samples, "nbody_perf: failed to collect all required GPU timing samples")
	_finish("nbody_perf")


func _nbody_read_perf_timing(solver: NBodySolver) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_nbody_perf_timing.bind(solver, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(result.get("done", false), "nbody_perf: GPU timestamp read timed out")
	return result


func _read_nbody_perf_timing(solver: NBodySolver, result: Dictionary) -> void:
	result["frame"] = solver._rd.get_captured_timestamps_frame()
	result["timings"] = GpuTimings.read(solver._rd, "nbody/")
	result["done"] = true


func _nbody_wait_initialized(solver: NBodySolver) -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while not solver.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	return solver.initialized


func _nbody_free_render(solver: NBodySolver) -> void:
	var result := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		result["done"] = true
	)
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(result.get("done", false), "nbody_numeric: solver teardown timed out")


func _nbody_step(solver: NBodySolver, step_dt: float, samples: Array) -> void:
	var axes: Array[Vector3] = []
	for _sample in samples:
		axes.append(Vector3.UP)
	var packed_samples := solver.pack_attractor_samples(samples, axes)
	var constants := solver.make_step_constants(step_dt, 0.0)
	RenderingServer.call_on_render_thread(solver.step_render.bind(constants, packed_samples))
	await process_frame


func _nbody_sample(solver: NBodySolver) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_nbody_state.bind(solver, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(result.get("done", false), "nbody_numeric: GPU readback timed out")
	return result


func _read_nbody_state(solver: NBodySolver, result: Dictionary) -> void:
	result["positions"] = solver._rd.buffer_get_data(solver._buffers["positions"]).to_float32_array()
	result["velocities"] = solver._rd.buffer_get_data(solver._buffers["velocities"]).to_float32_array()
	result["texture"] = solver._rd.texture_get_data(solver._tex_rid, 0).to_float32_array()
	result["done"] = true


func _run_ocean_parameters() -> void:
	await _boot_frames(2)
	await OceanParameterProbe.new().run(self, _check, "parameters")
	_finish("ocean_parameters_gpu")


func _run_ocean_swell() -> void:
	await _boot_frames(2)
	await OceanParameterProbe.new().run(self, _check, "swell")
	_finish("ocean_swell")


func _run_ocean_extremes() -> void:
	await _boot_frames(2)
	await OceanParameterProbe.run(self, _check, "extremes")
	_finish("ocean_extremes")


func _run_ocean_contracts() -> void:
	var empty: Array[float] = []
	var values: Array[float] = [4.0, 1.0, 3.0, 2.0]
	_check(OceanProfiling._median(empty, 7.0) == 7.0
		and OceanProfiling._percentile(empty, 0.95, 7.0) == 7.0
		and OceanProfiling._median(values, 0.0) == 2.5
		and OceanProfiling._percentile(values, 0.95, 0.0) == 4.0
		and values == [4.0, 1.0, 3.0, 2.0], "ocean_contracts: statistics changed")
	var cancelled := TextureReadback.Request.new()
	cancelled.cancel()
	cancelled.complete(PackedByteArray([1]))
	_check(cancelled.cancelled() and not cancelled.pending() and cancelled.data().is_empty(),
		"ocean_contracts: cancelled readback accepted a late callback")
	var expired := TextureReadback.Request.new()
	expired.timeout()
	expired.complete(PackedByteArray([1]))
	_check(expired.timed_out() and expired.data().is_empty(),
		"ocean_contracts: timed out readback accepted a late callback")
	await _boot_frames(2)
	for name in ["calm", "breeze", "swell", "storm"]:
		var path := "res://resources/ocean/presets/%s.tres" % name
		var text := FileAccess.get_file_as_string(path)
		var properties := text.substr(text.find("[resource]") + 10).strip_edges()
		_check(properties.begins_with("script ="),
			"ocean_contracts: %s attaches its script after exported values" % name)
		var preset: OceanPreset = load(path)
		_check(preset.validate().is_empty(), "ocean_contracts: invalid preset %s" % name)
	var fields: Array[PackedFloat32Array] = []
	var displacement: Array[PackedFloat32Array] = []
	for layer in 3:
		var zero := PackedFloat32Array()
		zero.resize(16)
		fields.append(zero.duplicate())
		displacement.append(zero.duplicate())
	var capture := preload("res://scripts/ocean/ocean_capture_metrics.gd")
	for strain in [Vector3(-0.4, 0.5, 0.0), Vector3(-0.5, 0.1, 0.0)]:
		for index in range(0, 16, 4):
			fields[0][index] = strain.x
			fields[0][index + 1] = strain.y
		var measured: Dictionary = capture.measure(displacement, fields, 2,
			PackedFloat32Array([100.0, 20.0, 5.0]), 0.8)
		var expected := 0.0 if strain.x > -0.5 else 0.25
		_check(absf(measured.source_mean - expected) < 0.000001,
			"ocean_contracts: capture source differs from the foam determinant")
		print("OCEAN CONTRACTS source=%.6f expected=%.6f" % [measured.source_mean, expected])
	if RenderingServer.get_rendering_device() == null:
		var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
		root.add_child(demo)
		await _boot_frames(2)
		demo.queue_free()
		await _boot_frames(2)
		_check(not is_instance_valid(demo), "ocean_contracts: unsupported scene did not exit")
	else:
		var result := {"clean": false}
		RenderingServer.call_on_render_thread(func():
			var solver := OceanSolver.new()
			solver._rd = RenderingServer.get_rendering_device()
			var valid := "#version 450\nlayout(local_size_x=1) in;\nvoid main() {}\n"
			var compiled := solver._compile_stage_render("contract_valid", valid)
			solver._buffers["contract_buffer"] = solver._rd.storage_buffer_create(16)
			print("OCEAN CONTRACTS expected_shader_failure")
			var rejected := not solver._compile_stage_render("contract_invalid", "#version 450\n#error Expected failure\n")
			result.clean = compiled and rejected and not solver.initialized \
				and solver._shaders.is_empty() and solver._pipelines.is_empty() \
				and solver._buffers.is_empty()
			solver.free_render()
		)
		await RenderingServer.frame_post_draw
		_check(result.clean, "ocean_contracts: failed compilation leaked GPU resources")
		print("OCEAN CONTRACTS failed_compile_clean=%s" % result.clean)
	_finish("ocean_contracts")


func _record_ocean_metadata(demo: Node, result: Dictionary) -> void:
	result.value = await demo.capture_metadata_async("probe")
	result.done = true


func _record_ocean_rings(demo: Node, result: Dictionary) -> void:
	result.value = await demo.capture_foam_rings()
	result.done = true


func _wait_ocean_capture_ready(demo: Node) -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	return demo.capture_ready()


func _run_ocean_capture() -> void:
	await _boot_frames(2)
	var manager: Node = root.get_node("/root/GameManager")
	var saved_tier: int = manager.get_setting("ocean_quality_profile", OceanQualityProfile.Tier.HIGH)
	manager.settings["ocean_quality_profile"] = OceanQualityProfile.Tier.HIGH \
		if _extra.has("high=1") else OceanQualityProfile.Tier.LOW
	var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	manager.settings["ocean_quality_profile"] = saved_tier
	if not await _wait_ocean_capture_ready(demo):
		_check(false, "ocean_capture: boot did not initialize")
		demo.queue_free()
		_finish("ocean_capture")
		return
	demo.set_capture_fixed_delta(1.0 / 60.0)
	if _extra.has("expected_failure=1"):
		demo.set_frozen(true)
		demo.set_capture_profiling(true)
		demo.set_capture_debug(2)
		var original: Environment = demo.world_env.environment
		var failure := {"done": false, "value": ""}
		_record_ocean_metadata(demo, failure)
		await RenderingServer.frame_post_draw
		var pending: TextureReadback.Request = demo._capture._pending_request
		_check(pending != null and demo._capture._profile_suspended,
			"ocean_capture: timeout injection did not reach GPU readback")
		print("OCEAN CAPTURE expected_readback_timeout")
		pending.timeout()
		var restored: bool = failure.done and demo.world_env.environment == original \
			and not demo._capture.measurement_active and demo.solver.profiling \
			and demo._profiling.capture_enabled and demo._viewport.measure_render_time() \
			and int(demo.surface_mat.get_shader_parameter("debug_view")) == 2
		_check(restored, "ocean_capture: timeout did not restore runtime state")
		print("OCEAN CAPTURE failure_restored=%s" % restored)
		demo.queue_free()
		manager.set_setting("ocean_quality_profile", saved_tier)
		return
	demo.set_frozen(false)
	await RenderingServer.frame_post_draw
	var time_before: float = demo._sim_time
	var frame_before: int = demo.solver._frame
	await demo.warmup_foam(0.2)
	_check(absf(demo._sim_time - time_before - 0.2) < 0.000001
		and demo.solver._frame - frame_before == 12 and not demo._warmup_active,
		"ocean_capture: warmup also dispatched or advanced the normal clock")
	demo.profiler.set_enabled(true)
	demo.set_capture_profiling(true)
	demo.profiler.set_enabled(false)
	_check(demo.solver.profiling and demo._viewport.measure_render_time(),
		"ocean_capture: closing overlay disabled capture profiling")
	await _boot_frames(260)
	var stats: Dictionary = demo._profiling.statistics()
	_check(stats.profile_samples == 240 and stats.frame_ms > 0.0
		and stats.frame_p95_ms >= stats.frame_ms,
		"ocean_capture: sample limit or frame percentiles changed")
	demo.set_frozen(true)
	await _boot_frames(2)
	demo.set_capture_profiling(true)
	demo._profiling.collect_sample()
	var sample_count: int = demo._profiling.statistics().profile_samples
	demo._profiling.collect_sample()
	_check(sample_count == 1 and demo._profiling.statistics().profile_samples == sample_count,
		"ocean_capture: repeated GPU frame was collected twice")
	demo.profiler.set_enabled(true)
	demo.set_capture_profiling(false)
	_check(demo.solver.profiling and demo._viewport.measure_render_time(),
		"ocean_capture: capture disabled active overlay profiling")
	demo.profiler.set_enabled(false)
	_check(not demo.solver.profiling and not demo._viewport.measure_render_time(),
		"ocean_capture: profiling remained active without a user")
	demo.set_capture_profiling(true)
	demo.set_capture_debug(2)
	var environment: Environment = demo.world_env.environment
	var tint_visible: bool = demo.underwater_tint.visible
	var metadata: String = await demo.capture_metadata_async("probe")
	_check(metadata.begins_with("CAPTURE META ") and metadata.contains("measure_version=6")
		and demo.world_env.environment == environment
		and demo.underwater_tint.visible == tint_visible
		and int(demo.surface_mat.get_shader_parameter("debug_view")) == 2
		and not demo._capture.measurement_active and demo.solver.profiling
		and demo._profiling.capture_enabled and demo._viewport.measure_render_time(),
		"ocean_capture: metadata did not restore render or profiling state")
	print("OCEAN CAPTURE samples=240 deduplicated=true restored=true warmup_steps=12")
	var transition := {"done": false, "value": []}
	_record_ocean_rings(demo, transition)
	demo._camera_water = Vector4(10000.0, 0.0, 0.0, 1.0)
	demo._camera_water_valid = true
	demo._update_underwater(demo.main_camera.global_position)
	_check(not demo.underwater_tint.visible, "ocean_capture: measurement showed underwater tint")
	demo._capture.invalidate()
	_check(transition.done and demo.underwater_tint.visible
		and is_equal_approx(environment.fog_density, 0.03),
		"ocean_capture: restoration lost the current underwater state")
	demo._camera_water_valid = false
	demo._update_underwater(demo.main_camera.global_position)
	var replacement := {"done": false, "value": []}
	_record_ocean_rings(demo, replacement)
	var new_environment: Environment = environment.duplicate()
	var new_material: ShaderMaterial = demo.surface_mat.duplicate()
	new_material.set_shader_parameter("debug_view", 3)
	demo.world_env.environment = new_environment
	demo.ocean_mesh.material_override = new_material
	demo._capture.invalidate()
	_check(replacement.done and demo.world_env.environment == new_environment
		and demo.ocean_mesh.material_override == new_material
		and int(new_material.get_shader_parameter("debug_view")) == 3,
		"ocean_capture: restoration overwrote replacement objects")
	demo.world_env.environment = environment
	demo.ocean_mesh.material_override = demo.surface_mat
	demo.set_capture_debug(2)
	var rings_result := {"done": false, "value": []}
	_record_ocean_rings(demo, rings_result)
	_check(demo._capture.measurement_active, "ocean_capture: ring measurement did not start")
	demo.set_quality_profile(OceanQualityProfile.Tier.MEDIUM)
	_check(rings_result.done and rings_result.value.is_empty()
		and demo.world_env.environment == environment
		and not demo._capture.measurement_active
		and int(demo.surface_mat.get_shader_parameter("debug_view")) == 2,
		"ocean_capture: rebuild did not cancel and restore the ring measurement")
	_check(await _wait_ocean_capture_ready(demo), "ocean_capture: rebuild did not initialize")
	var read_result := {"done": false, "value": ""}
	_record_ocean_metadata(demo, read_result)
	await RenderingServer.frame_post_draw
	_check(not read_result.done and demo._capture._profile_suspended,
		"ocean_capture: metadata was not awaiting GPU readback")
	demo.set_quality_profile(OceanQualityProfile.Tier.LOW)
	_check(read_result.done and String(read_result.value).begins_with("CAPTURE FAIL")
		and demo.solver.profiling and demo._profiling.capture_enabled,
		"ocean_capture: rebuild did not settle the pending readback")
	_check(await _wait_ocean_capture_ready(demo), "ocean_capture: second rebuild did not initialize")
	var exit_result := {"done": false, "value": ""}
	_record_ocean_metadata(demo, exit_result)
	await RenderingServer.frame_post_draw
	var retired_capture: OceanCapture = demo._capture
	demo.queue_free()
	await _boot_frames(2)
	_check(not is_instance_valid(demo) and exit_result.done
		and String(exit_result.value).begins_with("CAPTURE FAIL")
		and not retired_capture.measurement_active
		and retired_capture._pending_request == null
		and not retired_capture._metadata_provider.is_valid()
		and ViewportGuard.measured_viewports == 0,
		"ocean_capture: exit left a coroutine, callback or measured viewport behind")
	manager.settings["ocean_quality_profile"] = OceanQualityProfile.Tier.LOW
	var next_demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(next_demo)
	manager.settings["ocean_quality_profile"] = saved_tier
	_check(await _wait_ocean_capture_ready(next_demo), "ocean_capture: reentry did not initialize")
	if next_demo.capture_ready():
		next_demo.set_frozen(true)
		var reentry: String = await next_demo.capture_metadata_async("reentry")
		_check(reentry.begins_with("CAPTURE META ") and not next_demo.solver.profiling,
			"ocean_capture: reentry inherited profiling or capture state")
	next_demo.queue_free()
	await _boot_frames(2)
	manager.set_setting("ocean_quality_profile", saved_tier)
	print("OCEAN CAPTURE rebuild_cancelled=true exit_cancelled=true reentry=true")
	_finish("ocean_capture")


func _run_river_swe() -> void:
	await _boot_frames(2)
	var manager := root.get_node("GameManager")
	var saved_tier: int = manager.get_setting("river_quality_profile")
	manager.set_setting("river_quality_profile", 1)
	var demo: Node = load("res://scenes/river_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready() and demo.river.swe.initialized,
		"river_swe: normal player boot must initialize the full river simulation")
	if not demo.capture_ready():
		demo.queue_free()
		_finish("river_swe")
		return
	var flood_pixel := Vector2i((Vector2(8.431, 0.0) / demo.river.field.domain_m + Vector2.ONE * 0.5)
		* Vector2(demo.river.field.solver_terrain_image.get_size()))
	_check(demo.river.field.solver_terrain_image.get_pixelv(flood_pixel).a < -0.1,
		"river_swe: generated source must retain current on banks that are dry at level zero")
	demo.set_quality_profile(2)
	demo.apply_preset(2)
	demo.set_capture_fixed_delta(1.0 / 60.0)
	await _boot_frames(900)
	demo.set_frozen(true)
	await _boot_frames(3)
	var snapshot: Dictionary = demo.river.swe.solver.snapshot()
	var grid: Vector2i = demo.river.swe.solver.grid
	var bytes: PackedByteArray = await TextureReadback.new().read_layer(snapshot.surface, 0, grid.x * grid.y * 16)
	var terrain_bytes: PackedByteArray = await TextureReadback.new().read_layer(snapshot.terrain, 0, bytes.size())
	var values := bytes.to_float32_array()
	var terrain := terrain_bytes.to_float32_array()
	var max_depth := 0.0
	var max_speed := 0.0
	var max_change := 0.0
	var mean_change := 0.0
	var downstream := 0.0
	var wet_count := 0
	var finite := true
	for value in values:
		finite = finite and is_finite(value)
	for cell in values.size() / 4:
		var i := cell * 4
		max_depth = maxf(max_depth, values[i + 3])
		if values[i + 3] > 0.03:
			max_speed = maxf(max_speed, Vector2(values[i], values[i + 1]).length())
			var change: float = values[i + 2] - terrain[i + 1] - demo.config.water_level_m
			max_change = maxf(max_change, absf(change))
			mean_change += change
			downstream += values[i + 1]
			wet_count += 1
	mean_change /= maxf(wet_count, 1.0)
	_check(finite and max_depth > 0.1 and max_depth < 4.0 and max_speed < 15.0,
		"river_swe: depth and momentum must remain finite and bounded")
	_check(downstream < 0.0 and max_change > 0.02 and absf(mean_change) < 0.15,
		"river_swe: obstacle response must keep the authored mean water level")
	await _boot_frames(12)
	var frozen_bytes: PackedByteArray = await TextureReadback.new().read_layer(snapshot.surface, 0, bytes.size())
	_check(bytes == frozen_bytes and is_zero_approx(demo.river.swe._spray.speed_scale),
		"river_swe: pause must freeze solver and droplets")
	var old_region: Rect2 = demo.river.swe.region_m
	var old_mesh: Mesh = demo.river._surface.mesh
	var old_foam: PackedByteArray = await TextureReadback.new().read_layer(snapshot.foam, 0, bytes.size())
	_check(old_region == Rect2(-demo.river.field.domain_m * 0.5, demo.river.field.domain_m),
		"river_swe: the persistent solver must cover the full field")
	demo.move_capture_camera(Vector3(4.0, 0.0, 0.0))
	demo.orbit._update_transform()
	await _boot_frames(4)
	for distance: float in [8.0, 24.0, 24.5, 56.0, 60.0, 65.0, 12.0]:
		demo.orbit.distance = distance
		demo.orbit._update_transform()
		await _boot_frames(3)
		_check(demo.river.swe.active and demo.river.swe.region_m == old_region
			and demo.river.swe.solver.grid == grid and demo.river._surface.mesh == old_mesh,
			"river_swe: zoom and pan must preserve the solver domain, resolution and water geometry")
	for pitch: float in [-80.0, -20.0, 5.0]:
		demo.orbit.pitch = pitch
		demo.orbit._update_transform()
		await _boot_frames(3)
	demo.set_capture_view("default")
	await _boot_frames(3)
	var returned: PackedByteArray = await TextureReadback.new().read_layer(snapshot.surface, 0, bytes.size())
	var returned_foam: PackedByteArray = await TextureReadback.new().read_layer(snapshot.foam, 0, bytes.size())
	_check(returned == bytes and returned_foam == old_foam,
		"river_swe: a paused camera round trip must leave the entire water surface and foam byte-identical")
	demo.set_quality_profile(0)
	await _boot_frames(3)
	var low_surface: PackedByteArray = await TextureReadback.new().read_layer(snapshot.surface, 0, bytes.size())
	_check(low_surface == bytes and demo.river.swe.active and demo.river.swe.solver.grid == grid,
		"river_swe: render quality must not reset, resize or replace the physics with an impostor")
	demo.orbit.distance = 65.0
	demo.orbit._update_transform()
	var idle_time: float = demo.river.swe.solver.snapshot().time_s
	demo.set_frozen(false)
	await _boot_frames(12)
	_check(float(demo.river.swe.solver.snapshot().time_s) > idle_time + 0.1,
		"river_swe: the full river must keep evolving when the camera is distant in Low quality")
	demo.set_capture_view("default")
	demo.set_quality_profile(1)
	demo.apply_preset(1)
	demo.set_capture_fixed_delta(-1.0)
	await _boot_frames(4)
	demo._menu_builder.crate_action.pressed.emit()
	_check(demo.interactions.crates.size() == 1 and demo.interactions.crates[0].linear_velocity.length() > 5.0,
		"river_swe: native action must throw a physical crate from the player camera")
	var crate: RigidBody3D = demo.interactions.crates[0]
	await physics_frame
	var point := Vector2(RiverLandscape.center_x(0.0) - 2.0, 0.0)
	crate.global_position = Vector3(point.x, RiverLandscape.water_height(point, 0.06) + 0.15, point.y)
	crate.linear_velocity = Vector3.ZERO
	crate.angular_velocity = Vector3.ZERO
	var start_position := crate.global_position
	deadline = Time.get_ticks_msec() + 6000
	while Time.get_ticks_msec() < deadline:
		await physics_frame
	var drift := crate.global_position - start_position
	print("RIVER SWE crate_position=%s velocity=%s samples=%s support=%s frozen=%s mass=%.2f" % [crate.global_position, crate.linear_velocity, crate._samples, crate.last_support_force_n, crate.freeze, crate.mass])
	_check(drift.z < -0.8 and absf(crate.global_position.y - RiverLandscape.water_height(Vector2(crate.global_position.x, crate.global_position.z), 0.06)) < 0.7,
		"river_swe: asynchronous GPU queries must float crates and transport them downstream")
	demo.set_frozen(true)
	await physics_frame
	await physics_frame
	var paused_position := crate.global_position
	for frame in 20:
		await physics_frame
	_check(crate.global_position.is_equal_approx(paused_position), "river_swe: pause must freeze crates")
	demo.set_frozen(false)
	demo._menu_builder.flow_action.pressed.emit()
	_check(not demo.river.swe.enabled and demo.river.water_material.get_shader_parameter("swe_enabled") == false,
		"river_swe: comparison action must restore guided flow")
	demo._menu_builder.crate_action.pressed.emit()
	_check(demo.interactions.crates.size() == 2, "river_swe: crates must also work with guided flow")
	var guided_start := crate.global_position
	deadline = Time.get_ticks_msec() + 2500
	while Time.get_ticks_msec() < deadline:
		await physics_frame
	_check(crate.global_position.z < guided_start.z - 0.2, "river_swe: guided fallback must also advect physical crates")
	demo.set_capture_view("near")
	await _boot_frames(2)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://tmp/river-crates-verify.png")
	demo.reset_river()
	_check(demo.interactions.crates.is_empty(), "river_swe: reset must clear spawned crates")
	demo._menu_builder.flow_action.pressed.emit()
	_check(demo.river.swe.enabled, "river_swe: comparison must restore SWE selection")
	print("RIVER SWE wet=%d depth_max=%.3f speed_max=%.3f height_change=%.3f mean_change=%.3f downstream=%.3f camera_roundtrip_identical=%s crate_drift=%s" % [
		wet_count, max_depth, max_speed, max_change, mean_change, downstream / maxf(wet_count, 1.0), returned == bytes and returned_foam == old_foam, drift])
	await _check_river_queries(demo)
	demo.queue_free()
	await _boot_frames(3)
	await _check_river_flood_and_foam()
	await _check_river_foam_render()
	manager.set_setting("river_quality_profile", saved_tier)
	_finish("river_swe")


func _run_river_waterfall() -> void:
	await _boot_frames(2)
	root.size = Vector2i(960, 600)
	var manager := root.get_node("GameManager")
	manager.set_setting("river_quality_profile", 1)
	var demo := (load("res://scenes/river_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready(), "river_waterfall: river boot must reach its normal ready state")
	if not demo.capture_ready():
		demo.queue_free()
		_finish("river_waterfall")
		return
	demo.set_capture_fixed_delta(1.0 / 60.0)
	var crest := WaterfallField.CREST_Z_M
	for angle: float in [50.0, 90.0]:
		var scene := 2 if angle >= 90.0 else 1
		demo.set_scene(1)
		demo.set_waterfall_angle(angle)
		deadline = Time.get_ticks_msec() + 30000
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		var river: RiverSystem = demo.river
		_check(demo.capture_ready() and river.swe.active and river.waterfall != null and river.field.spills
			and is_equal_approx((river.field as WaterfallField).angle_degrees, angle),
			"river_waterfall: controller must boot the selected waterfall through the live spilling solver")
		if not river.swe.initialized:
			continue
		var field := river.field as WaterfallField
		for point: Vector2 in [Vector2.ZERO, Vector2(0.0, crest), Vector2(WaterfallField.WIDTH_M * 0.5, crest),
				Vector2(0.0, -field.domain_m.y * 0.5), Vector2(0.0, field.domain_m.y * 0.5)]:
			var sample: Color = field.sample(point, river.config.water_level_m)
			_check(Vector4(sample.r, sample.g, sample.b, sample.a).is_finite() and is_finite(field.sample_bed(point))
				and is_finite(field.sample_height(point, river.config.water_level_m)),
				"river_waterfall: edge and transition field samples must stay finite")
		await _boot_frames(150)
		demo.set_frozen(true)
		await _boot_frames(3)
		var status: Dictionary = river.swe.solver.snapshot()
		var books: Dictionary = await _spill_books(status)
		print("RIVER WATERFALL scene=%d %s" % [scene, books.summary])
		_check(books.balanced, "river_waterfall: spilled water must be accounted for: emitted = landed + in flight, and landed = taken by the grid")
		if scene == 2:
			_check(books.emitted > 0 and books.alive > 100, "river_waterfall: the vertical crest must pour as spill particles")
		var grid: Vector2i = river.swe.solver.grid
		var surface_before: PackedByteArray = await TextureReadback.new().read_layer(status.surface, 0, grid.x * grid.y * 16)
		var positions_size := SweSolver.SPILL_CAPACITY * 16
		var drawn_before: PackedByteArray = await TextureReadback.new().read_layer(status.spill_positions, 0, positions_size)
		var finite := true
		for value in surface_before.to_float32_array() + drawn_before.to_float32_array():
			finite = finite and is_finite(value)
		_check(finite, "river_waterfall: GPU surface and drawn spill must remain finite")
		var landing := Vector2(0.0, crest - field.run_m() - 2.0)
		var cell := Vector2i(((landing - river.swe.region_m.position) / river.swe.cell_m).floor())
		var pool_depth := surface_before.decode_float((cell.y * grid.x + cell.x) * 16 + 12)
		print("RIVER WATERFALL scene=%d pool_depth=%.3f" % [scene, pool_depth])
		_check(pool_depth > 0.3, "river_waterfall: the pool below the fall must stay full")
		var time_before := river.simulation_time_s
		await _boot_frames(3)
		status = river.swe.solver.snapshot()
		var surface_after: PackedByteArray = await TextureReadback.new().read_layer(status.surface, 0, surface_before.size())
		var drawn_after: PackedByteArray = await TextureReadback.new().read_layer(status.spill_positions, 0, positions_size)
		_check(is_equal_approx(time_before, river.simulation_time_s) and surface_before == surface_after and drawn_before == drawn_after,
			"river_waterfall: pause must freeze both the pools and the spilled water byte-for-byte")
		demo.set_frozen(false)
		for preset in 4:
			demo.apply_preset(preset)
			demo.set_speed(4.0 if preset % 2 == 0 else 0.0)
			demo.set_level(0.65 if preset % 2 == 0 else -0.2)
			await _boot_frames(90)
			demo.set_frozen(true)
			await _boot_frames(3)
			books = await _spill_books(river.swe.solver.snapshot())
			print("RIVER WATERFALL extreme scene=%d preset=%d %s" % [scene, preset, books.summary])
			_check(books.balanced and books.finite, "river_waterfall: every preset must keep the spill finite and accounted for at control extremes")
			demo.set_frozen(false)
		demo.apply_preset(1)
		demo.reset_river()
		_check(is_zero_approx(river.simulation_time_s), "river_waterfall: reset must restart the runtime clock")
		var generation: int = river.query_generation
		_check(river.submit_body_queries(PackedVector3Array([Vector3(0.0, 2.0, crest)])),
			"river_waterfall: live solver must accept a body batch before scene switching")
		demo.set_scene(0)
		_check(river.query_generation > generation and river.take_query_batch().is_empty(),
			"river_waterfall: reset and scene switching must cancel outstanding asynchronous body queries")
		demo.set_scene(1)
		deadline = Time.get_ticks_msec() + 30000
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		if demo.capture_ready():
			field = demo.river.field as WaterfallField
			var Body := preload("res://addons/river_swe/river_buoyant_body.gd")
			var crate: RigidBody3D = Body.new()
			demo.interactions.add_child(crate)
			demo.interactions.crates.append(crate)
			crate.global_position = Vector3(0.0, demo.config.water_level_m + 6.3, crest + 2.0)
			crate.linear_velocity = Vector3(0.0, 0.0, -demo.config.speed_m_s)
			var reached_ramp := false
			deadline = Time.get_ticks_msec() + 18000
			while Time.get_ticks_msec() < deadline and (crate.global_position.z > crest - field.run_m() - 1.0 or crate.global_position.y > demo.config.water_level_m + 0.7):
				await physics_frame
				reached_ramp = reached_ramp or field.water_zone(Vector2(crate.global_position.x, crate.global_position.z)) == WaterfallField.ZONE_RAMP
			_check((reached_ramp or scene == 2) and crate.global_position.z < crest - field.run_m() - 1.0
				and crate.global_position.y < demo.config.water_level_m + 1.0,
				"river_waterfall: floating body must descend from the upper pool down the ramp into the basin")
			print("RIVER WATERFALL crate scene=%d position=%s velocity=%s support=%s" % [scene, crate.global_position, crate.linear_velocity, crate.last_support_force_n])
			await _boot_frames(180)
			_check(crate.global_position.y > demo.config.water_level_m - 0.3
				and crate.global_position.y < demo.config.water_level_m + 0.7
				and crate.last_support_force_n.y > 100.0,
				"river_waterfall: the descended crate must regain buoyancy and remain afloat in the basin")
			demo.interactions.clear()
			await _boot_frames(2)
	demo.apply_preset(1)
	demo.set_scene(1)
	for angle: float in [20.0, 35.0, 65.0, 80.0, 89.0, 89.9, 90.0]:
		demo.set_waterfall_angle(angle)
		deadline = Time.get_ticks_msec() + 30000
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(demo.capture_ready(), "river_waterfall: changing angle must reach the runtime ready state")
		if not demo.capture_ready():
			continue
		await _boot_frames(180)
		demo.set_frozen(true)
		await _boot_frames(3)
		var books: Dictionary = await _spill_books(demo.river.swe.solver.snapshot())
		print("RIVER WATERFALL angle=%.1f %s" % [angle, books.summary])
		_check(books.balanced and books.finite, "river_waterfall: every supported angle must keep the spill finite and accounted for")
		if tan(deg_to_rad(angle)) > SweSolver.SPILL_SLOPE:
			_check(books.emitted > 0, "river_waterfall: a face steeper than the spill slope must pour as spill particles")
		demo.set_frozen(false)
	demo.queue_free()
	await _boot_frames(2)
	manager.set_setting("river_quality_profile", 1)
	_finish("river_waterfall")


# Spill ledgers of a frozen solver: emitted = deposited + lost + overwritten + in flight, deposited = consumed + pending.
func _spill_landed_units(snapshot: Dictionary) -> float:
	var buffers := {}
	RenderingServer.call_on_render_thread(func() -> void:
		buffers.state = RenderingServer.get_rendering_device().buffer_get_data(snapshot.spill_state, 0, 24))
	while not buffers.has("state"):
		await process_frame
	var state: PackedByteArray = buffers.state
	return float(state.decode_u32(16)) + float(state.decode_u32(20)) * 4294967296.0


func _spill_books(snapshot: Dictionary) -> Dictionary:
	if not snapshot.has("spill_state"):
		return {"balanced": false, "finite": false, "emitted": 0, "alive": 0, "particles": PackedFloat32Array(), "summary": "no spill buffers"}
	var buffers := {}
	RenderingServer.call_on_render_thread(func() -> void:
		var rd := RenderingServer.get_rendering_device()
		buffers.state = rd.buffer_get_data(snapshot.spill_state)
		buffers.deposits = rd.buffer_get_data(snapshot.spill_deposits)
		buffers.particles = rd.buffer_get_data(snapshot.spill_particles))
	while not buffers.has("particles"):
		await process_frame
	var state: PackedByteArray = buffers.state
	var ledger := func(word: int) -> int: return state.decode_u32(word * 4) + (state.decode_u32(word * 4 + 4) << 32)
	var books := {"emitted": ledger.call(2), "deposited": ledger.call(4), "lost": ledger.call(6),
		"overwritten": ledger.call(8), "consumed": ledger.call(10), "pending": 0, "flying": 0, "alive": 0, "finite": true}
	var deposits: PackedInt32Array = buffers.deposits.to_int32_array()
	for i in range(0, deposits.size(), 4):
		books.pending += deposits[i]
	var particles: PackedFloat32Array = buffers.particles.to_float32_array()
	for i in range(0, particles.size(), 12):
		if particles[i + 3] <= 0.0:
			continue
		books.alive += 1
		books.flying += int(particles[i + 3])
		books.finite = books.finite and Vector4(particles[i], particles[i + 1], particles[i + 2], particles[i + 4]).is_finite()
	books.particles = particles
	var emitted: int = books.emitted
	var deposited: int = books.deposited
	var drift := absi(emitted - deposited - books.lost - books.overwritten - books.flying)
	var landing := absi(deposited - books.consumed - books.pending)
	books.balanced = drift <= emitted / 100 and landing <= maxi(deposited / 100, 1) and books.lost + books.overwritten <= emitted / 100
	var unit := SweSolver.SPILL_VOLUME_UNIT_M3
	books.summary = "emitted_m3=%.4f deposited_m3=%.4f consumed_m3=%.4f pending_m3=%.6f flying_m3=%.4f lost_m3=%.6f overwritten_m3=%.6f alive=%d" % [
		emitted * unit, deposited * unit, books.consumed * unit, books.pending * unit, books.flying * unit, books.lost * unit,
		books.overwritten * unit, books.alive]
	return books


func _run_river_rocks() -> void:
	await _boot_frames(2)
	root.size = Vector2i(960, 600)
	var manager := root.get_node("GameManager")
	manager.set_setting("river_quality_profile", 1)
	var demo := (load("res://scenes/river_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	demo.set_capture_fixed_delta(1.0 / 60.0)
	var crest := WaterfallField.CREST_Z_M
	var crest_rock := Vector2(-1.7, crest + demo._scenery.CREST_ROCK_SETBACK_M)
	for angle: float in [50.0, 90.0]:
		var scene := 2 if angle >= 90.0 else 1
		demo.set_scene(1)
		demo.set_waterfall_angle(angle)
		deadline = Time.get_ticks_msec() + 30000
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		var river: RiverSystem = demo.river
		var field: RiverField = river.field
		_check(demo.capture_ready() and river.swe.active and _solver_bed(field, crest_rock) > field.sample_bed(crest_rock) + 0.5,
			"river_rocks: waterfall scenes must boot live with their fall rocks in the solver bed")
		if scene == 2:
			demo.set_capture_view("front")
			await _boot_frames(2)
			var before: int = field.obstacle_meshes.size()
			var centre := root.get_visible_rect().size * 0.5
			var origin: Vector3 = demo.camera.project_ray_origin(centre)
			var aim: Dictionary = demo.camera.get_world_3d().direct_space_state.intersect_ray(
				PhysicsRayQueryParameters3D.create(origin, origin + demo.camera.project_ray_normal(centre) * 200.0))
			demo.drop_rock()
			await _settle_rocks(demo)
			var dropped: MeshInstance3D = field.obstacle_meshes[field.obstacle_meshes.size() - 1]
			var bottom := (dropped.global_transform * dropped.get_aabb()).position.y
			print("RIVER ROCKS aim=%s normal=%s dropped at=%s bottom=%.3f" % [aim.get("position"), aim.get("normal"), dropped.global_position, bottom])
			_check(field.obstacle_meshes.size() > before and demo._scenery.dropped_rocks == 1 and demo._scenery.falling_rocks() == 0,
				"river_rocks: Drop rock must add a boulder under the view centre once it is at rest")
			_check(not aim.is_empty() and absf(aim.normal.y) < 0.5 and bottom < aim.position.y - 1.0,
				"river_rocks: a rock dropped on the cliff face must fall and come to rest below it")
		await _boot_frames(300)
		demo.set_frozen(true)
		await _boot_frames(3)
		var books: Dictionary = await _spill_books(river.swe.solver.snapshot())
		var particles: PackedFloat32Array = books.particles
		var lateral := 0.0
		for i in range(0, particles.size(), 12):
			if particles[i + 3] > 0.0:
				lateral = maxf(lateral, absf(particles[i + 4]))
		print("RIVER ROCKS scene=%d %s max_lateral=%.3f rock_hits=%d" % [scene, books.summary, lateral, river.waterfall.rock_impacts().size()])
		_check(books.balanced and books.finite, "river_rocks: rocks must keep the spill finite and accounted for")
		if scene == 2:
			_check(lateral > 0.2, "river_rocks: water must be deflected sideways by the crest rock as it spills")
		demo.set_frozen(false)
		if scene == 2:
			var clean_ms: float = await _solver_gpu_ms(river)
			for drop: Vector2 in [Vector2(-1.2, 0.25), Vector2(0.9, 0.25), Vector2(0.0, 0.9)]:
				var from := Vector3(drop.x, 30.0, crest + drop.y)
				var hit: Dictionary = demo.camera.get_world_3d().direct_space_state.intersect_ray(
					PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 60.0))
				if not hit.is_empty():
					demo._scenery.add_dropped_rock(hit.position, hit.normal)
			await _settle_rocks(demo)
			var rocks_ms: float = await _solver_gpu_ms(river)
			print("RIVER ROCKS crest drops solver_gpu_ms=%.2f->%.2f" % [clean_ms, rocks_ms])
			_check(clean_ms > 0.0 and rocks_ms < maxf(clean_ms * 2.0, clean_ms + 3.0),
				"river_rocks: rocks dropped on the crest must not multiply the solver GPU cost")
	demo.set_scene(0)
	deadline = Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	await _boot_frames(30)
	var river_field: RiverField = demo.river.field
	var count := river_field.obstacle_meshes.size()
	demo.drop_rock()
	await _settle_rocks(demo)
	var rock: MeshInstance3D = river_field.obstacle_meshes[river_field.obstacle_meshes.size() - 1]
	var center := Vector2(rock.global_position.x, rock.global_position.z)
	var stamped := _solver_bed(river_field, center)
	print("RIVER ROCKS river drop at=%s stamped_bed=%.3f ground=%.3f" % [rock.global_position, stamped, river_field.sample_bed(center)])
	_check(river_field.obstacle_meshes.size() > count and stamped > river_field.sample_bed(center) + 0.2,
		"river_rocks: a rock dropped in the river must be stamped into the live solver bed")
	await _boot_frames(120)
	var river_status: Dictionary = demo.river.swe.solver.snapshot()
	var grid: Vector2i = demo.river.swe.solver.grid
	var river_surface: PackedFloat32Array = (await TextureReadback.new().read_layer(river_status.surface, 0, grid.x * grid.y * 16)).to_float32_array()
	var finite := true
	for value in river_surface:
		finite = finite and is_finite(value)
	_check(finite, "river_rocks: the river must stay finite after a rock lands in it")
	demo.set_scene(2)
	demo.set_fall_rocks(false)
	deadline = Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(_solver_bed(demo.river.field, crest_rock) < demo.river.field.sample_bed(crest_rock) + 0.01
		and demo._scenery.dropped_rocks == 0, "river_rocks: turning the fall rocks off must rebuild a clear waterfall")
	demo.queue_free()
	await _boot_frames(2)
	_finish("river_rocks")


func _solver_bed(field: RiverField, point: Vector2) -> float:
	var cell := Vector2i(((point - field.domain_rect().position) / SweSolver.CELL_M).floor())
	return field.solver_terrain_image.get_pixelv(cell).r


func _settle_rocks(demo: Node) -> void:
	await _boot_frames(2)
	var deadline := Time.get_ticks_msec() + 9000
	while demo._scenery.falling_rocks() > 0 and Time.get_ticks_msec() < deadline:
		await process_frame


func _solver_gpu_ms(river: RiverSystem) -> float:
	river.swe.profiling = true
	await _boot_frames(30)
	var total := 0.0
	for i in 30:
		await process_frame
		total += river.swe.gpu_ms()
	river.swe.profiling = false
	return total / 30.0


func _run_river_shutdown() -> void:
	await _boot_frames(2)
	var manager := root.get_node("GameManager")
	manager.set_setting("river_quality_profile", 3)
	var demo: Node = load("res://scenes/river_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready() and demo.river.swe.active, "river_shutdown: live river must be ready")
	if not demo.capture_ready():
		quit(1)
		return
	if not _extra.is_empty() and _extra[0] == "active":
		print("RIVER SHUTDOWN pending_query=false active=true")
		manager.quit_game()
		return
	demo._menu_builder.crate_action.pressed.emit()
	var solver: RefCounted = demo.river.swe.solver
	var pending := false
	while not pending and Time.get_ticks_msec() < deadline:
		await process_frame
		solver._mutex.lock()
		pending = solver._query_busy
		solver._mutex.unlock()
	_check(pending and demo.interactions.crates.size() == 1,
		"river_shutdown: player crate must have a GPU water query pending at exit")
	if not pending:
		quit(1)
		return
	print("RIVER SHUTDOWN pending_query=true active=true")
	manager.quit_game()


func _run_river_motion() -> void:
	await _boot_frames(2)
	var guided := _extra.size() > 1 and _extra[1] == "guided"
	root.size = Vector2i(906, 574)
	root.get_node("GameManager").set_setting("river_quality_profile", 1)
	var output_dir := "res://tmp/river-motion-probe" if _extra.is_empty() else _extra[0]
	if output_dir.begins_with("res://"):
		output_dir = ProjectSettings.globalize_path(output_dir)
	elif not output_dir.begins_with("/"):
		output_dir = ProjectSettings.globalize_path("res://" + output_dir)
	var error := DirAccess.make_dir_recursive_absolute(output_dir)
	if error != OK:
		push_error("PROBE NOT DONE river_motion: cannot create output directory %s (%s)" % [output_dir, error])
		quit(1)
		return
	var demo := (load("res://scenes/river_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	demo.set_capture_ui(false)
	demo.set_capture_fixed_delta(1.0 / 60.0)
	demo.orbit.target = Vector3(2.0, 1.0, 3.5)
	demo.orbit.distance = 13.0
	demo.orbit.pitch = -70.0
	demo.orbit.yaw = 180.0
	demo.orbit._update_transform()
	var deadline := Time.get_ticks_msec() + 90000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	if not demo.capture_ready() or not demo.river.swe.active:
		push_error("PROBE NOT DONE river_motion: SWE-backed river did not become ready and active")
		quit(1)
		return
	if guided:
		demo._menu_builder.flow_action.pressed.emit()
		if demo.river.swe.active:
			push_error("PROBE NOT DONE river_motion: Flow action did not select guided flow")
			quit(1)
			return
	if not await _river_motion_capture(demo, output_dir, "natural_boot"):
		quit(1)
		return
	while demo.river.simulation_time_s < 7.0 and Time.get_ticks_msec() < deadline:
		await process_frame
	if demo.river.simulation_time_s < 7.0 or not demo.river.swe.initialized:
		push_error("PROBE NOT DONE river_motion: Natural Flow did not reach 7 s with SWE initialized")
		quit(1)
		return
	if not await _river_motion_capture(demo, output_dir, "natural_7s"):
		quit(1)
		return
	demo._menu_builder.preset_option.select(2)
	demo._menu_builder.preset_option.item_selected.emit(2)
	if demo.preset_index != 2 or not demo.river.swe.initialized or demo.river.swe.active == guided:
		push_error("PROBE NOT DONE river_motion: Rapids preset switch changed the selected flow")
		quit(1)
		return
	while demo.river.simulation_time_s < 7.0 and Time.get_ticks_msec() < deadline:
		await process_frame
	if demo.river.simulation_time_s < 7.0:
		push_error("PROBE NOT DONE river_motion: Rapids did not reach 7 s")
		quit(1)
		return
	if not await _river_motion_capture(demo, output_dir, "rapids_7s"):
		quit(1)
		return
	while demo.river.simulation_time_s < 15.0 and Time.get_ticks_msec() < deadline:
		await process_frame
	if demo.river.simulation_time_s < 15.0:
		push_error("PROBE NOT DONE river_motion: Rapids did not reach 15 s")
		quit(1)
		return
	if not await _river_motion_capture(demo, output_dir, "rapids_15s"):
		quit(1)
		return
	var quality_option: OptionButton = demo._menu_builder.quality_option
	for tier: int in [1, 3]:
		if demo.quality.requested != tier:
			quality_option.select(tier)
			quality_option.item_selected.emit(tier)
		if demo.quality.requested != tier or demo.quality.effective != tier or not demo.river.swe.initialized or demo.river.swe.active == guided:
			push_error("PROBE NOT DONE river_motion: quality %s switch changed the selected flow" % demo.quality.label())
			quit(1)
			return
		var quality_name := "medium" if tier == 1 else "ultra"
		for moving: bool in [false, true]:
			demo.orbit.distance = 13.0
			for frame in 180:
				demo.orbit.yaw = 180.0 + (12.0 * sin(float(frame) / 179.0 * TAU) if moving else 0.0)
				demo.orbit._update_transform()
				await process_frame
				if frame % 6 == 5:
					var view_name := "moving" if moving else "fixed"
					if not await _river_motion_capture(demo, output_dir,
						"%s_%s_%03d" % [quality_name, view_name, frame + 1]):
						quit(1)
						return
		if not demo.river.swe.initialized or demo.river.swe.active == guided:
			push_error("PROBE NOT DONE river_motion: selected flow changed during %s camera sequence" % quality_name)
			quit(1)
			return
		demo.orbit.distance = 32.0
		demo.orbit._update_transform()
		await _boot_frames(12)
		if not await _river_motion_capture(demo, output_dir, "%s_far32" % quality_name):
			quit(1)
			return
		demo.orbit.distance = 13.0
		demo.orbit._update_transform()
		await _boot_frames(12)
		if not demo.river.swe.initialized or demo.river.swe.active == guided:
			push_error("PROBE NOT DONE river_motion: selected flow changed after far-camera return at %s" % quality_name)
			quit(1)
			return
		if not await _river_motion_capture(demo, output_dir, "%s_return13" % quality_name):
			quit(1)
			return
	print("PROBE DONE river_motion dir=%s shots=natural_boot,natural_7s,rapids_7s,rapids_15s,medium,ultra" % output_dir)
	demo.queue_free()
	await _boot_frames(2)
	quit(0)


func _river_motion_capture(demo: Node, output_dir: String, name: String) -> bool:
	await RenderingServer.frame_post_draw
	var path := output_dir.path_join(name + ".png")
	var error := root.get_texture().get_image().save_png(path)
	if error != OK:
		push_error("PROBE NOT DONE river_motion: failed to save %s (%s)" % [path, error])
		return false
	print("RIVER MOTION path=%s time=%.3f preset=%d SWE=%s quality=%s TAA=%s distance=%.1f" % [
		path, demo.river.simulation_time_s, demo.preset_index, demo.river.swe.active,
		demo.quality.label(), root.use_taa, demo.orbit.distance])
	return true


func _run_river_foam_render() -> void:
	await _boot_frames(2)
	await _check_river_foam_render()
	_finish("river_foam_render")


func _check_river_foam_render() -> void:
	const SIZE := 256
	const DOMAIN := Vector2(8.0, 8.0)
	const TAU := 6.283185307179586
	var view := SubViewport.new()
	view.size = Vector2i(SIZE, SIZE)
	view.own_world_3d = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	var camera := Camera3D.new()
	view.add_child(camera)
	camera.position = Vector3(0.0, 5.0, 0.0)
	camera.look_at(Vector3.ZERO, Vector3.BACK)
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 1.0 / 0.28
	camera.make_current()
	var shader := Shader.new()
	shader.code = FileAccess.get_file_as_string("res://addons/river_swe/shaders/river_water.gdshader") \
		.replace("depth_draw_always;", "depth_draw_always, unshaded;") \
		.replace("ALPHA = wet_coverage;", "ALBEDO = vec3(foam); EMISSION = vec3(0.0); RADIANCE = vec4(0.0); ALPHA = wet_coverage;")
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("domain_m", DOMAIN)
	material.set_shader_parameter("foam_detail", true)
	material.set_shader_parameter("reflection_enabled", false)
	material.set_shader_parameter("ripple_height_m", 0.0)
	material.set_shader_parameter("swe_region_m", Vector4(-20.0, -20.0, 40.0, 40.0))
	var zero_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	zero_image.fill(Color(0.0, 0.0, 0.0, 1.0))
	var zero_texture := ImageTexture.create_from_image(zero_image)
	material.set_shader_parameter("bed_height_texture", zero_texture)
	material.set_shader_parameter("turbulence_texture", zero_texture)
	material.set_shader_parameter("swe_foam", zero_texture)
	var terrain_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	terrain_image.fill(Color(-1.0, 0.0, 0.0, 1.0))
	material.set_shader_parameter("swe_terrain", ImageTexture.create_from_image(terrain_image))
	var foam_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	foam_image.fill(Color(0.45, 0.0, 0.0, 1.0))
	var foam_texture := ImageTexture.create_from_image(foam_image)
	material.set_shader_parameter("foam_map", foam_texture)
	var pattern_image := Image.create(64, 64, false, Image.FORMAT_RGBAF)
	var noise_image := Image.create(64, 64, false, Image.FORMAT_RGBAF)
	for y in 64:
		for x in 64:
			var u := float(x) * TAU / 64.0
			var v := float(y) * TAU / 64.0
			var filament := clampf(0.5 + 0.32 * sin(3.0 * u + 2.0 * v) + 0.24 * cos(2.0 * u - 5.0 * v)
				+ 0.18 * sin(7.0 * u + v), 0.0, 1.0)
			var noise := clampf(0.5 + 0.22 * sin(2.0 * u + v) + 0.18 * cos(3.0 * u - 2.0 * v), 0.0, 1.0)
			pattern_image.set_pixel(x, y, Color(filament, 0.0, 0.0, 1.0))
			noise_image.set_pixel(x, y, Color(noise, noise, noise, 1.0))
	pattern_image.generate_mipmaps()
	noise_image.generate_mipmaps()
	var pattern_texture := ImageTexture.create_from_image(pattern_image)
	var noise_texture := ImageTexture.create_from_image(noise_image)
	material.set_shader_parameter("foam_filaments", pattern_texture)
	material.set_shader_parameter("foam_bubbles", pattern_texture)
	material.set_shader_parameter("turbulence_texture", noise_texture)
	var surface := MeshInstance3D.new()
	var mesh := PlaneMesh.new()
	mesh.size = DOMAIN
	surface.mesh = mesh
	surface.material_override = material
	view.add_child(surface)
	var field_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	var swe_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	swe_image.fill(Color(0.0, 2.0, 0.0, 1.0))
	var swe_texture := ImageTexture.create_from_image(swe_image)
	var foam_cases: Array[Dictionary] = [
		{"name": "positive_x", "velocity": Vector2(2.0, 0.0), "guide": Vector2.RIGHT, "speed": 2.0, "live": false},
		{"name": "negative_x", "velocity": Vector2(-2.0, 0.0), "guide": Vector2.LEFT, "speed": 2.0, "live": false},
		{"name": "positive_z", "velocity": Vector2(0.0, 2.0), "guide": Vector2.DOWN, "speed": 2.0, "live": false},
		{"name": "double_speed", "velocity": Vector2(4.0, 0.0), "guide": Vector2.RIGHT, "speed": 4.0, "live": false},
		{"name": "live_swe", "velocity": Vector2(0.0, 2.0), "guide": Vector2.RIGHT, "speed": 2.0, "live": true},
		{"name": "live_swe_zero_drive", "velocity": Vector2(0.0, 2.0), "guide": Vector2.RIGHT, "speed": 0.0, "live": true},
	]
	var initial_images: Array[Image] = []
	var moved_images: Array[Image] = []
	var offsets: Array[Vector2] = []
	for test_case: Dictionary in foam_cases:
		var velocity: Vector2 = test_case["velocity"]
		var guide: Vector2 = test_case["guide"]
		var live: bool = test_case["live"]
		field_image.fill(Color(guide.x, guide.y, 0.0, 1.0))
		var field_texture := ImageTexture.create_from_image(field_image)
		material.set_shader_parameter("flow_map", field_texture)
		material.set_shader_parameter("speed_m_s", test_case["speed"])
		material.set_shader_parameter("foam_reference_flow", guide)
		material.set_shader_parameter("swe_enabled", live)
		material.set_shader_parameter("swe_surface", swe_texture if live else zero_texture)
		material.set_shader_parameter("swe_foam", foam_texture if live else zero_texture)
		material.set_shader_parameter("flow_distance_m", 0.0)
		material.set_shader_parameter("simulation_time_s", 0.0)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		initial_images.append(view.get_texture().get_image())
		var distance := float(test_case["speed"]) * 0.05
		material.set_shader_parameter("flow_distance_m", distance)
		material.set_shader_parameter("simulation_time_s", 0.05)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		moved_images.append(view.get_texture().get_image())
		var origin := camera.unproject_position(Vector3.ZERO)
		var endpoint := camera.unproject_position(Vector3(velocity.x * 0.05, 0.0, velocity.y * 0.05))
		offsets.append(endpoint - origin)
	for index in foam_cases.size():
		var offset: Vector2 = offsets[index]
		var aligned_error := 0.0
		var still_error := 0.0
		var samples := 0.0
		for y in range(24, SIZE - 24):
			for x in range(24, SIZE - 24):
				var source := Vector2(x, y) - offset
				var low := Vector2i(floori(source.x), floori(source.y))
				var fraction := source - Vector2(low)
				var a := initial_images[index].get_pixel(low.x, low.y).srgb_to_linear()
				var b := initial_images[index].get_pixel(low.x + 1, low.y).srgb_to_linear()
				var c := initial_images[index].get_pixel(low.x, low.y + 1).srgb_to_linear()
				var d := initial_images[index].get_pixel(low.x + 1, low.y + 1).srgb_to_linear()
				var expected := a.lerp(b, fraction.x).lerp(c.lerp(d, fraction.x), fraction.y).r
				var actual := moved_images[index].get_pixel(x, y).srgb_to_linear().r
				aligned_error += absf(expected - actual)
				still_error += absf(initial_images[index].get_pixel(x, y).srgb_to_linear().r - actual)
				samples += 1.0
		aligned_error /= samples
		still_error /= samples
		_check(offset.length() > 5.0 and aligned_error < 0.04 and aligned_error < still_error * 0.75,
			"river_foam_render: %s foam must translate by the projected local velocity" % foam_cases[index]["name"])
		print("RIVER FOAM %s offset=%s aligned=%.5f stationary=%.5f" % [
			foam_cases[index]["name"], offset, aligned_error, still_error])
	_check(offsets[0].x * offsets[1].x < 0.0 and absf(offsets[3].x - offsets[0].x * 2.0) < 0.01,
		"river_foam_render: reversing direction and doubling speed must reverse and double displacement")
	var circular_image := Image.create(64, 64, false, Image.FORMAT_RGBAF)
	for y in 64:
		for x in 64:
			var point := (Vector2((float(x) + 0.5) / 64.0, (float(y) + 0.5) / 64.0) - Vector2(0.5, 0.5)) * DOMAIN
			var radius := point.length()
			var velocity := Vector2(-point.y, point.x) / maxf(radius, 0.5)
			circular_image.set_pixel(x, y, Color(velocity.x, velocity.y, 0.0, 1.0))
	material.set_shader_parameter("flow_map", ImageTexture.create_from_image(circular_image))
	material.set_shader_parameter("foam_reference_flow", Vector2.RIGHT)
	material.set_shader_parameter("speed_m_s", 2.0)
	material.set_shader_parameter("swe_enabled", false)
	material.set_shader_parameter("swe_surface", zero_texture)
	material.set_shader_parameter("swe_foam", zero_texture)
	material.set_shader_parameter("flow_distance_m", 0.0)
	material.set_shader_parameter("simulation_time_s", 0.0)
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var circular_render := view.get_texture().get_image()
	var circular_error := 0.0
	for y in range(24, SIZE - 24):
		for x in range(24, SIZE - 24):
			circular_error += absf(initial_images[0].get_pixel(x, y).srgb_to_linear().r
				- circular_render.get_pixel(x, y).srgb_to_linear().r)
	circular_error /= float((SIZE - 48) * (SIZE - 48))
	_check(circular_error < 0.01,
		"river_foam_render: newborn foam detail must not fold into circular arcs in a nonuniform guide field")
	print("RIVER FOAM circular_guide_error=%.6f" % circular_error)
	field_image.fill(Color(1.0, 0.0, 0.0, 1.0))
	material.set_shader_parameter("flow_map", ImageTexture.create_from_image(field_image))
	material.set_shader_parameter("foam_reference_flow", Vector2(0.25, 0.0))
	material.set_shader_parameter("swe_enabled", false)
	material.set_shader_parameter("swe_surface", zero_texture)
	material.set_shader_parameter("swe_foam", zero_texture)
	material.set_shader_parameter("flow_distance_m", 0.0)
	material.set_shader_parameter("simulation_time_s", 0.0)
	var means := PackedFloat32Array()
	var contrasts := PackedFloat32Array()
	var cycle_images: Array[Image] = []
	field_image.fill(Color(1.0, 0.0, 0.0, 1.0))
	var field_texture := ImageTexture.create_from_image(field_image)
	material.set_shader_parameter("flow_map", field_texture)
	material.set_shader_parameter("speed_m_s", 2.0)
	material.set_shader_parameter("foam_reference_flow", Vector2(0.25, 0.0))
	material.set_shader_parameter("swe_enabled", false)
	for time: float in [0.0, 0.5, 1.0, 1.5, 2.0]:
		material.set_shader_parameter("flow_distance_m", time * 2.0)
		material.set_shader_parameter("simulation_time_s", time)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var image := view.get_texture().get_image()
		cycle_images.append(image)
		var sum := 0.0
		var squared_sum := 0.0
		for y in SIZE:
			for x in SIZE:
				var value := image.get_pixel(x, y).srgb_to_linear().r
				sum += value
				squared_sum += value * value
		var count := float(SIZE * SIZE)
		means.append(sum / count)
		contrasts.append(sqrt(maxf(squared_sum / count - pow(sum / count, 2.0), 0.0)))
	var baseline_mean := maxf(means[0], 0.0001)
	var min_contrast := contrasts[0]
	var mean_error := 0.0
	for index in range(1, means.size()):
		mean_error = maxf(mean_error, absf(means[index] - means[0]) / baseline_mean)
		min_contrast = minf(min_contrast, contrasts[index])
	_check(means[0] > 0.1 and contrasts[0] > 0.02 and mean_error < 0.05
		and min_contrast > contrasts[0] * 0.8,
		"river_foam_render: local foam advection must preserve coverage and contrast over two seconds")
	var cycle_difference := 0.0
	for y in SIZE:
		for x in SIZE:
			cycle_difference += absf(cycle_images[0].get_pixel(x, y).srgb_to_linear().r
				- cycle_images[3].get_pixel(x, y).srgb_to_linear().r)
	cycle_difference /= float(SIZE * SIZE)
	_check(cycle_difference > 0.05, "river_foam_render: foam must keep travelling across a complete flow cycle")
	print("RIVER FOAM full_cycle_change=%.6f" % cycle_difference)
	var phase_edges := [[1.5 - 0.0001, 1.5 + 0.0001], [0.75 - 0.0001, 0.75 + 0.0001],
		[0.375 - 0.003, 0.375 + 0.003], [1.125 - 0.003, 1.125 + 0.003]]
	for edge: Array in phase_edges:
		var edge_images: Array[Image] = []
		for time: float in edge:
			material.set_shader_parameter("flow_distance_m", time * 2.0)
			material.set_shader_parameter("simulation_time_s", time)
			await RenderingServer.frame_post_draw
			await RenderingServer.frame_post_draw
			edge_images.append(view.get_texture().get_image())
		var edge_error := 0.0
		var delta_s := float(edge[1]) - float(edge[0])
		var offset := camera.unproject_position(Vector3(2.0 * delta_s, 0.0, 0.0)) - camera.unproject_position(Vector3.ZERO)
		for y in range(24, SIZE - 24):
			for x in range(24, SIZE - 24):
				var source := Vector2(x, y) - offset
				var low := Vector2i(floori(source.x), floori(source.y))
				var fraction := source - Vector2(low)
				var a := edge_images[0].get_pixel(low.x, low.y).srgb_to_linear()
				var b := edge_images[0].get_pixel(low.x + 1, low.y).srgb_to_linear()
				var c := edge_images[0].get_pixel(low.x, low.y + 1).srgb_to_linear()
				var d := edge_images[0].get_pixel(low.x + 1, low.y + 1).srgb_to_linear()
				var expected := a.lerp(b, fraction.x).lerp(c.lerp(d, fraction.x), fraction.y).r
				edge_error += absf(expected - edge_images[1].get_pixel(x, y).srgb_to_linear().r)
		edge_error /= float((SIZE - 48) * (SIZE - 48))
		_check(edge_error < 0.01, "river_foam_render: foam transitions must remain continuous after accounting for physical transport")
		print("RIVER FOAM crossing_time=%.6f aligned_change=%.6f" % [float(edge[0]), edge_error])
	var normals_shader := Shader.new()
	normals_shader.code = FileAccess.get_file_as_string("res://addons/river_swe/shaders/river_water.gdshader") \
		.replace("depth_draw_always;", "depth_draw_always, unshaded;") \
		.replace("ALPHA = wet_coverage;", "ALBEDO = NORMAL * 0.5 + 0.5; EMISSION = vec3(0.0); RADIANCE = vec4(0.0); ALPHA = wet_coverage;")
	material.shader = normals_shader
	var normal_image := Image.create(2, 1, false, Image.FORMAT_RGBAF)
	normal_image.set_pixel(0, 0, Color(0.2, 0.5, 1.0, 1.0))
	normal_image.set_pixel(1, 0, Color(0.8, 0.5, 1.0, 1.0))
	material.set_shader_parameter("micro_normal", ImageTexture.create_from_image(normal_image))
	material.set_shader_parameter("foam_detail", false)
	material.set_shader_parameter("foam_enabled", false)
	material.set_shader_parameter("surface_detail", 1.0)
	material.set_shader_parameter("ripple_height_m", 0.18)
	material.set_shader_parameter("flow_map", field_texture)
	var normals: Array[Image] = []
	for distance: float in [1.5 - 0.0001, 1.5 + 0.0001]:
		material.set_shader_parameter("flow_distance_m", distance)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		normals.append(view.get_texture().get_image())
	var normal_jump := 0.0
	for y in SIZE:
		for x in SIZE:
			normal_jump += absf(normals[0].get_pixel(x, y).srgb_to_linear().r
				- normals[1].get_pixel(x, y).srgb_to_linear().r)
	normal_jump /= float(SIZE * SIZE)
	_check(normal_jump < 0.005, "river_foam_render: Ultra water normals must remain continuous when the flow phase wraps")
	print("RIVER FOAM mean_error=%.5f min_contrast=%.5f normal_phase_jump=%.6f" % [mean_error, min_contrast, normal_jump])
	view.queue_free()
	await _boot_frames(2)


func _river_query(river: RiverSystem, points: PackedVector2Array) -> Dictionary:
	if not river.submit_queries(points):
		_check(false, "river_swe: query submission must succeed")
		return {}
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline:
		var batch := river.take_query_batch()
		if not batch.is_empty():
			_check(batch.points == points and batch.values.size() == points.size() * 4,
				"river_swe: queries must preserve order and return exactly four values per point")
			return batch
		await process_frame
	_check(false, "river_swe: query readback must finish before its deadline")
	return {}


func _check_river_queries(demo: Node) -> void:
	var river: RiverSystem = demo.river
	var query_deadline := Time.get_ticks_msec() + 10000
	while demo.interactions._pending and Time.get_ticks_msec() < query_deadline:
		await physics_frame
	_check(not demo.interactions._pending, "river_swe: crate query ownership must drain before direct query checks")
	demo.set_frozen(true)
	river.swe.set_enabled(false)
	var rock: Vector4 = river.field.obstacles[0]
	var bank_x := RiverLandscape.center_x(0.0) + RiverLandscape.half_width(0.0)
	var bank_end := bank_x + 8.0
	for iteration in 28:
		var middle := (bank_x + bank_end) * 0.5
		var depth := river.field.sample_height(Vector2(middle, 0.0), river.config.water_level_m) - river.field.sample_bed(Vector2(middle, 0.0))
		if depth > 0.06:
			bank_x = middle
		else:
			bank_end = middle
	var guided_points := PackedVector2Array([Vector2(bank_x, 0.0), Vector2(rock.x, rock.y),
		Vector2(rock.x, rock.y - rock.z * 2.0), Vector2(100.0, 100.0)])
	var batch := await _river_query(river, guided_points)
	if batch.is_empty():
		return
	_check(absf(batch.values[3] - 0.06) < 0.00001 and batch.values[7] == 0.0
		and batch.values[13] == 0.0 and batch.values[14] == 0.0 and batch.values[15] == 0.0,
		"river_swe: initialized guided queries must preserve shallow depth, dry obstacles and domain bounds")
	var wake_flow := river.field.sample(guided_points[2], river.config.water_level_m)
	_check(absf(batch.values[9] - wake_flow.r * river.config.speed_m_s) < 0.00001
		and absf(batch.values[10] - wake_flow.g * river.config.speed_m_s) < 0.00001,
		"river_swe: guided queries must use the current-level obstacle-deflected flow")
	river.swe.set_enabled(true)
	for tier: int in [1, 2]:
		demo.set_quality_profile(tier)
		await _boot_frames(3)
		var region := river.swe.region_m
		var points := PackedVector2Array([region.get_center(), region.position + Vector2(1.75, 12.0),
			Vector2(RiverLandscape.center_x(region.end.y + 1.0), region.end.y + 1.0)])
		var status := river.swe.solver.snapshot()
		var grid := river.swe.solver.grid
		var bytes := await TextureReadback.new().read_layer(status.surface, 0, grid.x * grid.y * 16)
		var published := RiverField.new()
		published.domain_m = region.size
		published.solver_terrain_image = Image.create_from_data(grid.x, grid.y, false, Image.FORMAT_RGBAF, bytes)
		batch = await _river_query(river, points)
		if batch.is_empty():
			return
		for index in points.size():
			var point := points[index]
			var surface := published._sample_data(point - region.get_center())
			var flow := river.field.sample(point, river.config.water_level_m)
			var height := river.field.sample_height(point, river.config.water_level_m)
			var depth := maxf(height - river.field.sample_bed(point), 0.0) if flow.a > 0.0 else 0.0
			var inside := Rect2(-river.field.domain_m * 0.5, river.field.domain_m).has_point(point)
			var guided := Vector4(height, flow.r * river.config.speed_m_s if inside else 0.0,
				flow.g * river.config.speed_m_s if inside else 0.0, depth if inside else 0.0)
			var live := Vector4(surface.b, surface.r, surface.g, surface.a)
			var weight := 1.0 if index == 0 else (0.5 if index == 1 else 0.0)
			var expected := guided.lerp(live, weight)
			for channel in 4:
				_check(absf(batch.values[index * 4 + channel] - expected[channel]) < 0.0001,
					"river_swe: query blend must match the published surface inside, across and outside the fixed domain")
		if tier == 2:
			var expected: PackedFloat32Array = batch.values
			_check(river.submit_queries(points), "river_swe: snapshot query must be accepted")
			_check(not river.submit_queries(points), "river_swe: pending GPU batch must reject another query")
			var old_level := river.config.water_level_m
			demo.move_capture_camera(Vector3(4.0, 0.0, 0.0))
			demo.orbit._update_transform()
			demo.set_quality_profile(0)
			demo.set_level(old_level + 0.1)
			await _boot_frames(3)
			var deadline := Time.get_ticks_msec() + 10000
			batch = river.take_query_batch()
			while batch.is_empty() and Time.get_ticks_msec() < deadline:
				await process_frame
				batch = river.take_query_batch()
			_check(not batch.is_empty(), "river_swe: camera and quality changes must not strand a GPU batch")
			if not batch.is_empty():
				for index in expected.size():
					_check(absf(batch.values[index] - expected[index]) < 0.0001,
						"river_swe: in-flight query weights and guided values must retain their submission state")
			_check((demo._menu_builder.flow_action.find_child("ActionCaption", true, false) as Label).text == "SWE"
				and river.swe.active, "river_swe: Low must retain the selected live solver")
	print("RIVER SWE queries=guided_and_live snapshot=true camera_independent=true")


func _check_river_flood_and_foam() -> void:
	var river := RiverSystem.new()
	river.config = RiverConfig.new()
	river.config.water_level_m = 0.0
	river.config.foam_amount = 0.0
	river.field = RiverField.new()
	river.field.domain_m = Vector2(24.07, 40.03)
	river.field.solver_terrain_image = Image.create(2, 2, false, Image.FORMAT_RGBAF)
	river.field.solver_terrain_image.fill(Color(0.0, 0.0, 0.0, -1.0))
	river.camera = Camera3D.new()
	root.add_child(river.camera)
	river.scene_world = river.camera.get_world_3d()
	river.compute_available = GpuPreflight.available()
	river.reflection_scale = 0.0
	river.foam_size_px = Vector2i(16, 16)
	river.frozen = true
	river.fixed_delta_s = 1.0 / 60.0
	root.add_child(river)
	river.start()
	var deadline := Time.get_ticks_msec() + 10000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(river.swe.initialized, "river_swe: isolated basin must initialize through RiverSystem.start")
	_check(river.swe.region_m.size == Vector2(river.swe.solver.grid) * river.swe.cell_m,
		"river_swe: custom field UV bounds must match the rounded simulation grid")
	if not river.swe.initialized:
		river.camera.queue_free()
		river.queue_free()
		return
	for count: int in [1, 4, 32]:
		var points := PackedVector2Array()
		points.resize(count)
		points.fill(Vector2.ZERO)
		var batch := await _river_query(river, points)
		if not batch.is_empty():
			_check(batch.values[3] == 0.0, "river_swe: a dry basin must initially have zero depth")
	await _check_river_foam_sources(river)
	var start_time := float(river.swe.solver.snapshot().time_s)
	river.config.water_level_m = 0.06
	river.apply_config(river.config)
	_check(not river.swe._reset, "river_swe: raising the level must preserve accumulated solver state")
	river.frozen = false
	deadline = Time.get_ticks_msec() + 10000
	while float(river.swe.solver.snapshot().time_s) < start_time + 2.0 and Time.get_ticks_msec() < deadline:
		await process_frame
	river.frozen = true
	var flooded := await _river_query(river, PackedVector2Array([Vector2.ZERO]))
	if not flooded.is_empty():
		_check(flooded.values[3] > 0.02 and flooded.values[2] < -0.01,
			"river_swe: a level increase must wet isolated dry cells and restore their driving current without reset")
		print("RIVER SWE flood_depth=%.6f flood_velocity_z=%.6f" % [flooded.values[3], flooded.values[2]])
	await _check_river_foam_rates(river)
	river.swe.set_enabled(true)
	await _boot_frames(3)
	_check(river.swe.active and river.submit_queries(PackedVector2Array([Vector2.ZERO]))
		and not river._query_weights.is_empty(), "river_swe: stop regression must have an outstanding GPU query")
	var cache_hits := ShaderCache._hits
	var cache_misses := ShaderCache._misses
	river.stop()
	_check(river.take_query_batch().is_empty() and river._query_weights.is_empty() and river._query_guided.is_empty(),
		"river_swe: stop must discard all pending query data")
	river.start()
	deadline = Time.get_ticks_msec() + 10000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(river.swe.initialized, "river_swe: restart after a pending GPU query must initialize")
	_check(ShaderCache._hits > cache_hits and ShaderCache._misses == cache_misses,
		"river_swe: restart must reuse cached bytecode without compiling the unchanged shader")
	if river.swe.initialized:
		var restarted := await _river_query(river, PackedVector2Array([Vector2.ZERO]))
		if not restarted.is_empty():
			_check(restarted.values[3] > 0.05, "river_swe: restart must deliver a new water batch without stale query data")
	river.stop()
	river.camera.queue_free()
	river.queue_free()
	await _boot_frames(3)


func _check_river_foam_sources(river: RiverSystem) -> void:
	var original_field := river.field
	var original_config := river.config.duplicate() as RiverConfig
	var source_cases := ["uniform", "transverse_shear", "grade", "convergence", "eddy", "drop"]
	for case_name: String in source_cases:
		river.stop()
		river.field = _river_foam_source_field(case_name)
		river.config.water_level_m = 0.0
		river.config.speed_m_s = 1.0
		river.config.foam_amount = 1.0
		river.config.whitewater_strength = 1.0
		river.frozen = true
		river.start()
		var deadline := Time.get_ticks_msec() + 10000
		while (not river.swe.initialized or river.swe._reset) and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(river.swe.initialized, "river_swe: %s source field must initialize" % case_name)
		if not river.swe.initialized:
			break
		await RenderingServer.frame_post_draw
		var grid := river.swe.solver.grid
		var status: Dictionary = river.swe.solver.snapshot()
		var bytes: PackedByteArray = await TextureReadback.new().read_layer(status.foam, 0, grid.x * grid.y * 16)
		_check(not bytes.is_empty(), "river_swe: %s foam source readback failed" % case_name)
		if bytes.is_empty():
			continue
		var values := bytes.to_float32_array()
		var max_source := 0.0
		var center_source := 0.0
		var away_source := 0.0
		for y in grid.y:
			for x in grid.x:
				var offset := (y * grid.x + x) * 4
				var source: float = values[offset + 1]
				var world_x := (float(x) + 0.5) * river.swe.cell_m - grid.x * river.swe.cell_m * 0.5
				var world_z := (float(y) + 0.5) * river.swe.cell_m - grid.y * river.swe.cell_m * 0.5
				max_source = maxf(max_source, source)
				if absf(world_x) < 0.5 and absf(world_z) < 0.5:
					center_source = maxf(center_source, source)
				elif (absf(world_z) > 2.0 if case_name == "drop" else Vector2(world_x, world_z).length() > 2.0):
					away_source = maxf(away_source, source)
		if case_name in ["convergence", "eddy", "drop"]:
			_check(center_source > 0.01 and away_source < 0.001,
				"river_swe: %s must create localized foam source (center=%.6f away=%.6f)" % [case_name, center_source, away_source])
		else:
			_check(max_source < 0.001,
				"river_swe: %s flow must not create foam source (max=%.6f)" % [case_name, max_source])
		print("RIVER SWE foam_source case=%s max=%.6f center=%.6f away=%.6f" % [case_name, max_source, center_source, away_source])
	river.stop()
	river.field = original_field
	river.config = original_config
	river.start()
	var deadline := Time.get_ticks_msec() + 10000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(river.swe.initialized, "river_swe: original isolated basin must restart after foam source cases")


func _river_foam_source_field(case_name: String) -> RiverField:
	var field := RiverField.new()
	field.domain_m = Vector2(8.0, 8.0)
	var size := Vector2i(64, 64)
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBAF)
	for y in size.y:
		var world_z := (float(y) + 0.5) * 0.125 - 4.0
		for x in size.x:
			var world_x := (float(x) + 0.5) * 0.125 - 4.0
			var transverse := 0.0
			var longitudinal := -1.2
			var height := 0.8
			if case_name == "transverse_shear":
				transverse = 0.25 * world_z
			elif case_name == "grade":
				height += 0.04 * world_z
			elif case_name == "drop":
				height += 0.4 * smoothstep(-0.6, 0.6, world_z)
			elif case_name in ["convergence", "eddy"]:
				var influence := exp(-0.5 * (world_x * world_x + world_z * world_z))
				transverse = -0.8 * (world_z if case_name == "eddy" else world_x) * influence
				longitudinal += 0.8 * (world_x if case_name == "eddy" else -world_z) * influence
			image.set_pixel(x, y, Color(0.0, height, transverse, longitudinal))
	field.solver_terrain_image = image
	return field


func _check_river_foam_rates(river: RiverSystem) -> void:
	river.swe.set_enabled(false)
	river.config.speed_m_s = 1.0
	river.config.foam_amount = 1.0
	river.config.whitewater_strength = 0.0
	var flow_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	flow_image.fill(Color(0.0, 0.0, 0.2, 0.5))
	var flow_texture := ImageTexture.create_from_image(flow_image)
	var noise_image := Image.create(1, 1, false, Image.FORMAT_RGBAF)
	noise_image.fill(Color(0.5, 0.5, 0.5, 1.0))
	var noise_texture := ImageTexture.create_from_image(noise_image)
	for material in river._foam_materials:
		material.set_shader_parameter("flow_map", flow_texture)
		material.set_shader_parameter("turbulence_texture", noise_texture)
	var coverages := PackedFloat32Array()
	for rate: int in [30, 60, 120]:
		river.fixed_delta_s = 1.0 / rate
		river.reset()
		river.frozen = false
		var deadline := Time.get_ticks_msec() + 15000
		while river._reset_frames > 0 and Time.get_ticks_msec() < deadline:
			await process_frame
		var target_time := river.simulation_time_s + 5.0
		while river.simulation_time_s < target_time and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(river.simulation_time_s >= target_time, "river_swe: foam rate trial must simulate five seconds")
		river.frozen = true
		await RenderingServer.frame_post_draw
		var image := river._foam_views[1 - river._foam_index].get_texture().get_image()
		coverages.append(image.get_pixel(8, 8).r)
	_check(coverages[1] > 0.001, "river_swe: foam comparison must have measurable transported coverage")
	for coverage in coverages:
		_check(absf(coverage - coverages[1]) / maxf(coverages[1], 0.000001) < 0.05,
			"river_swe: guided foam coverage must agree within five percent at 30, 60 and 120 FPS")
	print("RIVER SWE foam_30=%.6f foam_60=%.6f foam_120=%.6f" % [coverages[0], coverages[1], coverages[2]])


func _run_ocean_freeze() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	demo.quality.fallback_tier = OceanQualityProfile.Tier.LOW
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready(), "ocean_freeze: ocean did not initialize")
	if not demo.capture_ready():
		demo.queue_free()
		_finish("ocean_freeze")
		return
	var foam: OceanFoamWindow = demo.foam_window
	_check(foam._enabled and foam._ocean_bound, "ocean_freeze: interaction foam is inactive")
	demo.set_frozen(false)
	demo.set_time_scale(1.0)
	await _boot_frames(2)
	var live_material: ShaderMaterial = foam._feedback_materials[(foam._frame - 1) & 1]
	var live_delta := float(live_material.get_shader_parameter("delta"))
	_check(live_delta > 0.0,
		"ocean_freeze: live interaction foam did not advance")
	demo.set_frozen(true)
	await _boot_frames(2)
	var frozen_material: ShaderMaterial = foam._feedback_materials[(foam._frame - 1) & 1]
	_check(is_zero_approx(float(frozen_material.get_shader_parameter("delta"))),
		"ocean_freeze: paused waves still evolve interaction foam")
	demo.set_frozen(false)
	demo.set_time_scale(0.0)
	await _boot_frames(2)
	var paused_material: ShaderMaterial = foam._feedback_materials[(foam._frame - 1) & 1]
	_check(is_zero_approx(float(paused_material.get_shader_parameter("delta"))),
		"ocean_freeze: zero time scale still evolves interaction foam")
	print("OCEAN FREEZE live_delta=%.6f frozen_delta=%.6f paused_delta=%.6f" % [
		live_delta,
		float(frozen_material.get_shader_parameter("delta")),
		float(paused_material.get_shader_parameter("delta"))])
	demo.queue_free()
	await process_frame
	_finish("ocean_freeze")


func _run_ocean_ultra() -> void:
	await _boot_frames(2)
	var setting_key := "ocean_quality_profile"
	var manager: Node = root.get_node("/root/GameManager")
	var saved_tier: int = manager.get_setting(setting_key,
		OceanQualityProfile.Tier.HIGH)
	manager.settings[setting_key] = OceanQualityProfile.Tier.HIGH
	var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	manager.settings[setting_key] = saved_tier
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready(), "ocean_ultra: High boot did not initialize")
	if not demo.capture_ready():
		demo.queue_free()
		_finish("ocean_ultra")
		return
	demo.set_frozen(true)
	await _boot_frames(2)
	var displacement_rid: RID = demo.solver.get_displacement_tex_rid()
	var foam_rid: RID = demo.solver.get_foam_near_tex_rid(0)
	_check(is_zero_approx(float(demo.surface_mat.get_shader_parameter("ultra_detail"))),
		"ocean_ultra: High boot has Ultra surface detail")
	demo.set_quality_profile(OceanQualityProfile.Tier.ULTRA)
	_check(await _wait_ocean_capture_ready(demo), "ocean_ultra: Ultra rebuild did not initialize")
	await RenderingServer.frame_post_draw
	_check(demo.quality.effective == OceanQualityProfile.Tier.ULTRA
		and is_equal_approx(float(demo.surface_mat.get_shader_parameter("ultra_detail")), 1.0),
		"ocean_ultra: Ultra profile did not update the material")
	_check(demo.solver.short_cascade_half_rate,
		"ocean_ultra: Ultra restored the expensive full-rate short cascade")
	_check(demo.solver.initialized and demo.texture_bound
		and demo.solver.get_displacement_tex_rid() != displacement_rid
		and demo.solver.get_foam_near_tex_rid(0) != foam_rid
		and demo.spray._particle_capacity == OceanQualityProfile.SPRAY_CAPACITY[OceanQualityProfile.Tier.ULTRA],
		"ocean_ultra: High to Ultra did not rebuild the physical resource budget")
	displacement_rid = demo.solver.get_displacement_tex_rid()
	foam_rid = demo.solver.get_foam_near_tex_rid(0)
	demo.set_quality_profile(OceanQualityProfile.Tier.HIGH)
	_check(await _wait_ocean_capture_ready(demo), "ocean_ultra: High rebuild did not initialize")
	await RenderingServer.frame_post_draw
	_check(is_zero_approx(float(demo.surface_mat.get_shader_parameter("ultra_detail")))
		and demo.solver.get_displacement_tex_rid() != displacement_rid
		and demo.solver.get_foam_near_tex_rid(0) != foam_rid
		and demo.spray._particle_capacity == OceanQualityProfile.SPRAY_CAPACITY[OceanQualityProfile.Tier.HIGH],
		"ocean_ultra: Ultra to High did not rebuild the physical resource budget")
	manager.set_setting(setting_key, saved_tier)
	demo.queue_free()
	await _boot_frames(2)

	manager.settings[setting_key] = OceanQualityProfile.Tier.ULTRA
	var ultra_demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(ultra_demo)
	manager.settings[setting_key] = saved_tier
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not ultra_demo.capture_ready():
		await process_frame
	_check(ultra_demo.capture_ready(), "ocean_ultra: Ultra boot did not initialize")
	if ultra_demo.capture_ready():
		_check(ultra_demo.quality.effective == OceanQualityProfile.Tier.ULTRA
			and is_equal_approx(float(ultra_demo.surface_mat.get_shader_parameter(
				"ultra_detail")), 1.0),
			"ocean_ultra: direct Ultra boot missed the material setting")
		_check(ultra_demo.solver.short_cascade_half_rate,
			"ocean_ultra: direct Ultra boot missed the efficient cascade cadence")
	ultra_demo.queue_free()
	await process_frame
	print("OCEAN ULTRA physical_budget_rebuilt=true boot_detail=1")
	_finish("ocean_ultra")


func _run_ocean_single_wave() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	demo.quality.fallback_tier = OceanQualityProfile.Tier.LOW
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready(), "ocean_single_wave: ocean did not initialize")
	if not demo.capture_ready():
		demo.queue_free()
		_finish("ocean_single_wave")
		return
	demo.set_frozen(true)
	await _boot_frames(2)
	var solver: OceanSolver = demo.solver
	var n := solver.map_size
	var spectrum := PackedByteArray()
	spectrum.resize(n * n * 16)
	var positive := Vector2i(n / 2 + 3, n / 2 + 4)
	var negative := Vector2i(n / 2 - 3, n / 2 - 4)
	spectrum.encode_float((positive.y * n + positive.x) * 16, 0.5)
	spectrum.encode_float((negative.y * n + negative.x) * 16 + 8, 0.5)
	solver.take_render_refresh_request()
	RenderingServer.call_on_render_thread(func():
		var rd := RenderingServer.get_rendering_device()
		rd.texture_update(solver._spectrum_tex, 0, spectrum)
		var pc := solver._pack_push_constant(0)
		pc.encode_float(60, 0.0)
		var cl := rd.compute_list_begin()
		solver._dispatch(cl, "spectrum_evolve", pc, n / 16, n / 16, 1)
		solver._dispatch(cl, "fft", pc, 1, n, OceanSolver.NUM_SPECTRA)
		solver._dispatch(cl, "transpose", pc, n / 32, n / 32, OceanSolver.NUM_SPECTRA)
		solver._dispatch(cl, "fft", pc, 1, n, OceanSolver.NUM_SPECTRA)
		solver._dispatch(cl, "map_assemble", pc, n / 16, n / 16, 1)
		rd.compute_list_end()
	)
	var derivative_bytes: PackedByteArray = await TextureReadback.new().read_layer(
		solver.get_derivative_tex_rid(), 0, n * n * 8)
	var displacement_bytes: PackedByteArray = await TextureReadback.new().read_layer(
		solver.get_displacement_tex_rid(), 0, n * n * 8)
	if derivative_bytes.is_empty() or displacement_bytes.is_empty():
		_check(false, "ocean_single_wave: GPU readback failed")
		demo.queue_free()
		_finish("ocean_single_wave")
		return
	var derivative := Image.create_from_data(n, n, false, Image.FORMAT_RGBAH, derivative_bytes)
	var displacement := Image.create_from_data(n, n, false, Image.FORMAT_RGBAH, displacement_bytes)
	var crest := derivative.get_pixel(0, 0)
	var trough := derivative.get_pixel(n / 8, 0)
	var crest_divergence := crest.r + crest.g
	var trough_divergence := trough.r + trough.g
	_check(displacement.get_pixel(0, 0).g > 0.9
		and displacement.get_pixel(n / 8, 0).g < -0.9,
		"ocean_single_wave: analytic crest and trough heights are wrong")
	_check(crest_divergence < -0.001 and trough_divergence > 0.001,
		"ocean_single_wave: chop does not compress crests and expand troughs")
	print("OCEAN WAVE crest_divergence=%.6f trough_divergence=%.6f" % [
		crest_divergence, trough_divergence])
	demo.queue_free()
	await process_frame
	_finish("ocean_single_wave")


func _run_fluid_scene_retention() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid == null or
			demo.fluid.renderer == null or not demo.fluid.renderer._tex_bound):
		await process_frame
	var ready: bool = demo.fluid != null and demo.fluid.renderer != null \
		and demo.fluid.renderer._tex_bound
	_check(ready, "fluid_scene_retention: demo did not initialize")
	if not ready:
		demo.queue_free()
		_finish("fluid_scene_retention")
		return
	demo.menu.visible = false
	demo.configure_fluid(FluidSystem.FluidKind.WATER_OIL, FluidSystem.Scenario.BASIN)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and demo.fluid._pending_init:
		await process_frame
	demo._on_material_selected(FluidSystem.FluidKind.WATER)
	_check(demo.fluid.scenario == FluidSystem.Scenario.BASIN,
		"fluid_scene_retention: changing liquid reset the selected scene")
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	_check(not demo.fluid._pending_init and demo.fluid.active_solver.initialized,
		"fluid_scene_retention: solver did not reinitialize")
	print("FLUSCENE scene=%d mode=%d initialized=%s" % [
		int(demo.fluid.scenario), int(demo.fluid.mode),
		str(demo.fluid.active_solver.initialized)])
	demo.queue_free()
	await process_frame
	_finish("fluid_scene_retention")


func _run_ocean_island_spectrum() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "island_spectrum")
	_finish("ocean_island_spectrum")


func _run_ocean_seam() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "seam")
	_finish("ocean_seam")


func _run_ocean_shore_dispersion() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "dispersion")
	_finish("ocean_shore_dispersion")


func _run_ocean_shore_dispersion_2d() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "dispersion_2d")
	_finish("ocean_shore_dispersion_2d")


func _run_ocean_shore_convergence() -> void:
	await _boot_frames(2)
	var anderson_depth := 3 if _extra.has("anderson_depth=3") else 0
	await OceanCoastalProbe.run_dispersive_convergence(self, _check, anderson_depth)
	_finish("ocean_shore_convergence")


func _run_ocean_shore_volume() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "volume")
	_finish("ocean_shore_volume")


func _run_ocean_shore_foam() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "foam")
	_finish("ocean_shore_foam")


func _run_ocean_boundary_phase() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "boundary_phase")
	_finish("ocean_boundary_phase")


func _run_ocean_breaking_diffusion() -> void:
	await _boot_frames(2)
	await OceanCoastalProbe.run(self, _check, "breaking_diffusion")
	_finish("ocean_breaking_diffusion")


func _run_ocean_sph_breaker() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run(self, _check)
	print("BREAKER ACCEPTANCE candidate=sph scope=numerical_particle_state physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_sph_breaker")


func _run_ocean_sph_stiffness() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe._run_resolution(self, _check, 0.12, "sph", 0, 0.0, 400.0)
	print("BREAKER ACCEPTANCE candidate=sph scope=pressure_stiffness physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_sph_stiffness")


func _run_ocean_sph_pressure_conservation() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_sph_pressure_conservation(self, _check)
	_finish("ocean_sph_pressure_conservation")


func _run_ocean_breaker_boot() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_boot(self, _check)
	_finish("ocean_breaker_boot")


func _run_ocean_apic_breaker() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run(self, _check, "apic")
	print("BREAKER ACCEPTANCE candidate=apic scope=numerical_particle_state physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_apic_breaker")


func _run_ocean_apic_rest() -> void:
	await _boot_frames(2)
	for spacing in [0.24, 0.18]:
		await OceanBreakerProbe._run_apic_rest(self, _check, spacing)
	_finish("ocean_apic_rest")


func _run_ocean_apic_surface_projection() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_surface_projection(self, _check)
	_finish("ocean_apic_surface_projection")


func _run_ocean_apic_surface_transport() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_surface_transport(self, _check)
	_finish("ocean_apic_surface_transport")


func _run_ocean_apic_surface_strain() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_surface_strain(self, _check)
	_finish("ocean_apic_surface_strain")


func _run_ocean_apic_geometric_flux_cache() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_geometric_flux_cache(self, _check)
	_finish("ocean_apic_geometric_flux_cache")


func _run_ocean_apic_linear_wave() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_linear_wave(self, _check, not _extra.has("uncoupled=1"), _extra.has("geometric=1"), _extra.has("pressure_planes=1"), 1 if _extra.has("substeps=1") else 3, 1.0 if _extra.has("flip=1") else (0.95 if _extra.has("flip=0.95") else 0.0), _extra.has("geometric_split=1"))
	_finish("ocean_apic_linear_wave")


func _run_ocean_apic_cube_fraction() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_cube_fraction(self, _check)
	_finish("ocean_apic_cube_fraction")


func _run_ocean_apic_amount_transport() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_amount_transport(self, _check, 2 if _extra.has("amount_order=2") else 1)
	_finish("ocean_apic_amount_transport")


func _run_ocean_apic_amount_reconstruction() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_amount_reconstruction(self, _check)
	_finish("ocean_apic_amount_reconstruction")


func _run_ocean_apic_amount_consistency() -> void:
	await _boot_frames(2)
	var ticks := 0 if _extra.has("boot=1") else (30 if _extra.has("ticks=30") else 1)
	await OceanBreakerProbe.run_apic_amount_consistency(self, _check, _extra.has("still_water=1"), ticks,
		_extra.has("advection_only=1"), _extra.has("first_substep=1"))
	_finish("ocean_apic_amount_consistency")


func _run_ocean_apic_surface_wall_barrier() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_surface_wall_barrier(self, _check)
	_finish("ocean_apic_surface_wall_barrier")


func _run_ocean_apic_surface_boot() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_surface_boot(self, _check, _extra.has("amount_surface=1") or _extra.has("geometric=1"), _extra.has("geometric=1"), _extra.has("geometric=1") and _extra.has("grid=0.12"), not _extra.has("rock=0"), 1.0 / 15.0 if _extra.has("slope=15") else 1.0 / 8.0)
	_finish("ocean_apic_surface_boot")


func _run_ocean_island_visual() -> void:
	await _boot_frames(2)
	var old_screen_space_aa := root.screen_space_aa
	var manager := root.get_node("GameManager")
	var old_scene: int = manager.get_setting("ocean_scene_mode", 0)
	var old_quality: int = manager.get_setting("ocean_quality_profile", 2)
	manager.set_setting("ocean_scene_mode", 1)
	manager.set_setting("ocean_quality_profile", 1)
	var demo = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	for frame in 360:
		await process_frame
		if demo.solver.initialized and demo.texture_bound:
			break
	_check(demo.solver.initialized and demo.texture_bound, "island visual: runtime boot failed")
	if demo.solver.initialized and demo.texture_bound:
		_check(demo.current_scene_index == 1 and demo.solver.shore_solver.config.visual_breakers_enabled,
			"island visual: restored boot did not select the hybrid coast")
		_check(demo.surface_mat.get_shader_parameter("shore_visual_breakers_enabled") == true,
			"island visual: renderer was not wired at normal boot")
		_check(root.screen_space_aa == Viewport.SCREEN_SPACE_AA_FXAA,
			"island visual: shoreline antialiasing was not enabled at normal boot")
		_check(demo.solver.foam_near_size == 512, "island visual: Medium foam budget was not applied at boot")
		_check(demo.solver.shore_solver.get_breaker_texture_rid().is_valid()
			and demo.solver.shore_solver.get_contact_texture_rid().is_valid(),
			"island visual: shared crest/contact maps were not created")
		_check(demo.shore_breaker_texture.texture_rd_rid == demo.solver.get_shore_breaker_texture_rid()
			and demo.shore_contact_texture.texture_rd_rid == demo.solver.get_shore_contact_texture_rid()
			and demo.surface_mat.get_shader_parameter("shore_breaker") == demo.shore_breaker_texture
			and demo.island.rock_wet_material.get_shader_parameter("shore_contact") == demo.shore_contact_texture,
			"island visual: runtime consumers did not share crest/contact maps")
		_check(demo.island.rock_wet_material.get_shader_parameter("shore_breaker") == demo.shore_breaker_texture,
			"island visual: runtime consumers did not share crest/contact maps")
		_check(demo.island.terrain_material.get_shader_parameter("shore_breaker") == demo.shore_breaker_texture
			and demo.solver.shore_solver._displacement_rid == demo.solver.get_displacement_tex_rid()
			and demo.solver.shore_solver._velocity_rid == demo.solver.velocity_solver.get_texture_rid(),
			"island visual: normal boot did not bind the shared FFT carrier to the coast and terrain")
		_check(is_equal_approx(demo.surface_mat.get_shader_parameter("shore_blend_width_m"),
			demo.solver.shore_solver.config.surface_blend_width_m()), "island visual: renderer and query blend widths differ")
		_check(demo.surface_mat.get_shader_parameter("shore_depth_blend_m").is_equal_approx(
			demo.solver.shore_solver.config.surface_depth_blend_m()), "island visual: renderer and query depth blends differ")
		var depth: float = demo.solver.water_depth
		demo.set_frozen(true)
		var frozen_time: float = demo._sim_time
		await _boot_frames(4)
		_check(is_equal_approx(demo._sim_time, frozen_time), "island visual: freeze advanced the wave clock")
		for index in 4:
			demo.apply_preset(index)
			var preset: OceanPreset = demo.PRESETS[index]
			_check(is_equal_approx(demo.solver.wind_speed, preset.wind_speed_mps)
				and is_equal_approx(demo.solver.height_gain, preset.height_gain), "island visual: preset amplitude or wind changed")
		demo.set_capture_wind_direction(PI * 0.25)
		await _boot_frames(4)
		_check(demo.surface_mat.get_shader_parameter("wind_direction").is_equal_approx(Vector2.ONE.normalized()),
			"island visual: direction change did not reach the animated crest")
		demo.set_quality_profile(0)
		for frame in 360:
			await process_frame
			if demo.solver.initialized and demo.texture_bound:
				break
		_check(demo.texture_bound and demo.solver.shore_solver.config.visual_breakers_enabled
			and demo.solver.shore_solver.config.selected_resolution_cells == 128, "island visual: Low quality rebuild lost the hybrid coast")
		demo.set_quality_profile(1)
		for frame in 360:
			await process_frame
			if demo.solver.initialized and demo.texture_bound:
				break
		_check(demo.texture_bound and demo.solver.shore_solver.config.selected_resolution_cells == 160,
			"island visual: Medium quality rebuild failed")
		demo.set_frozen(false)
		await _boot_frames(4)
		_check(demo._sim_time > frozen_time and is_equal_approx(demo.time_scale, 1.0), "island visual: resume did not advance real time")
		demo.set_frozen(true)
		demo.set_capture_foam(false)
		_check(demo.surface_mat.get_shader_parameter("foam_feedback_enabled") == false,
			"island visual: foam toggle did not reach the renderer")
		demo.set_scene_mode(0, false)
		for frame in 360:
			await process_frame
			if demo.solver.initialized and demo.texture_bound:
				break
		_check(not demo.solver.shore_enabled and demo.island == null
			and demo.surface_mat.get_shader_parameter("shore_visual_breakers_enabled") == false
			and is_equal_approx(demo.solver.water_depth, depth), "island visual: ocean roundtrip changed depth or retained the fold")
		_check(demo.solver.foam_near_size == 1024, "island visual: ocean roundtrip retained the island foam budget")
		_check(not demo.solver.shore_solver.get_texture_rid().is_valid()
			and not demo.solver.shore_solver.get_foam_texture_rid().is_valid()
			and not demo.solver.shore_solver.get_breaker_texture_rid().is_valid()
			and not demo.solver.shore_solver.get_contact_texture_rid().is_valid()
			and demo.solver.shore_solver.estimate_vram_bytes() == 0, "island visual: shoreline resources survived scene exit")
		print("OCEAN ISLAND VISUAL boot=restored quality=Medium propagation=shallow_water crest=fft_surface foam_transport=fft_velocity presets=checked direction=checked quality_switch=checked freeze_resume=checked foam_toggle=checked roundtrip=checked offshore_depth_m=%.3f" % depth)
	demo.queue_free()
	await _boot_frames(3)
	manager.set_setting("ocean_scene_mode", old_scene)
	manager.set_setting("ocean_quality_profile", old_quality)
	_check(root.screen_space_aa == old_screen_space_aa,
		"island visual: shoreline antialiasing survived scene exit")
	_finish("ocean_island_visual")


func _run_ocean_apic_surface_rest() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_shore_rest(self, _check, "apic", 180.0, true, _extra.has("amount_surface=1"), 2 if _extra.has("amount_order=2") else 1)
	_finish("ocean_apic_surface_rest")


func _run_ocean_apic_surface_breaker() -> void:
	await _boot_frames(2)
	var grid_dx := 0.12 if _extra.has("grid=0.12") else 0.0
	var substeps := 1 if _extra.has("substeps=1") else (3 if _extra.has("substeps=3") else 0)
	var duration_s := 1.0 / 60.0 if _extra.has("first_tick=1") else 8.0
	if _extra.has("duration=3"):
		duration_s = 3.0
	elif _extra.has("duration=6.5"):
		duration_s = 6.5
	var amount_tracking := _extra.has("amount=1")
	var amount_surface := _extra.has("amount_surface=1")
	await OceanBreakerProbe._run_resolution(self, _check, 0.12, "apic", 0, grid_dx, 180.0, true, duration_s, substeps, 1, amount_tracking or amount_surface, amount_surface, 2 if _extra.has("amount_order=2") else 1, 128 if _extra.has("distance_iterations=128") else 64, _extra.has("geometric=1"), 1.0 if _extra.has("flip=1") else (0.5 if _extra.has("flip=0.5") else 0.0), 512 if _extra.has("pressure_iterations=512") else 256, not _extra.has("rock=0"), 1.0 / 15.0 if _extra.has("slope=15") else 1.0 / 8.0, _extra.has("projection_energy=1"))
	print("BREAKER ACCEPTANCE candidate=apic scope=free_surface_boundary physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_apic_surface_breaker")


func _run_ocean_apic_surface_volume() -> void:
	await _boot_frames(2)
	var substeps := 1 if _extra.has("substeps=1") else (3 if _extra.has("substeps=3") else 0)
	var ticks_per_draw := 8 if _extra.has("batch=8") else 1
	var amount_surface := _extra.has("amount_surface=1")
	await OceanBreakerProbe._run_resolution(self, _check, 0.12, "apic", 0, 0.0, 180.0, true, 30.0, substeps, ticks_per_draw, amount_surface, amount_surface, 2 if _extra.has("amount_order=2") else 1, 64, _extra.has("geometric=1"), 1.0 if _extra.has("flip=1") else 0.0, 256, true, 1.0 / 8.0, _extra.has("projection_energy=1"))
	_finish("ocean_apic_surface_volume")


func _run_ocean_apic_surface_timestep() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_timestep(self, _check, true)
	_finish("ocean_apic_surface_timestep")


func _run_ocean_apic_volume_fraction() -> void:
	OceanBreakerProbe.run_apic_volume_fraction_values(_check)
	_finish("ocean_apic_volume_fraction")


func _run_ocean_apic_velocity_support() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_velocity_support(self, _check)
	_finish("ocean_apic_velocity_support")


func _run_ocean_apic_detached_gravity() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_detached_gravity(self, _check)
	_finish("ocean_apic_detached_gravity")


func _run_ocean_apic_thin_film() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_thin_film(self, _check)
	_finish("ocean_apic_thin_film")


func _run_ocean_apic_film_current() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_film_current(self, _check)
	_finish("ocean_apic_film_current")


func _run_ocean_apic_solid_geometry() -> void:
	OceanBreakerProbe.run_apic_solid_geometry(_check)
	_finish("ocean_apic_solid_geometry")


func _run_ocean_apic_dry_cut_cell() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_dry_cut_cell(self, _check)
	await OceanBreakerProbe.run_apic_dry_face_transport(self, _check)
	_finish("ocean_apic_dry_cut_cell")


func _run_ocean_breaker_seed() -> void:
	OceanBreakerProbe.run_seed_geometry(_check)
	_finish("ocean_breaker_seed")


func _run_ocean_apic_shore_rest() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_shore_rest(self, _check)
	_finish("ocean_apic_shore_rest")


func _run_ocean_sph_shore_rest() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_shore_rest(self, _check, "sph", 400.0)
	_finish("ocean_sph_shore_rest")


func _run_ocean_apic_grid() -> void:
	await _boot_frames(2)
	for grid_cell_size_m in [0.18, 0.12]:
		await OceanBreakerProbe._run_resolution(self, _check, 0.12, "apic", 0, grid_cell_size_m)
	print("BREAKER ACCEPTANCE candidate=apic scope=grid_resolution physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_apic_grid")


func _run_ocean_apic_dense() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe._run_resolution(self, _check, 0.06, "apic", 0, 0.12)
	print("BREAKER ACCEPTANCE candidate=apic scope=dense_particle_sampling physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_apic_dense")


func _run_ocean_apic_transfer() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_transfer(self, _check)
	_finish("ocean_apic_transfer")


func _run_ocean_apic_timestep() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_timestep(self, _check)
	_finish("ocean_apic_timestep")


func _run_ocean_apic_wall_slip() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_apic_wall_slip(self, _check)
	_finish("ocean_apic_wall_slip")


func _run_ocean_breaker_incident() -> void:
	await _boot_frames(2)
	OceanBreakerProbe.run_incident_cpu(_check)
	_finish("ocean_breaker_incident")


func _run_ocean_sph_prediction() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_sph_prediction(self, _check)
	_finish("ocean_sph_prediction")


func _run_ocean_sph_density_snapshot() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run_sph_density_snapshot(self, _check)
	_finish("ocean_sph_density_snapshot")


func _run_ocean_apic_scatter() -> void:
	await _boot_frames(2)
	await OceanBreakerProbe.run(self, _check, "apic", 1)
	print("BREAKER ACCEPTANCE candidate=apic p2g_transfer=1 scope=numerical_particle_state physical_overturning=unavailable rendered_performance=unavailable branch_selected=false")
	_finish("ocean_apic_scatter")


func _run_planet_water() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var demo: Node = load("res://scenes/planet_demo.tscn").instantiate()
	root.add_child(demo)
	if not await _planet_water_wait(demo, false):
		demo.queue_free()
		_finish("planet_water")
		return
	var fluid: PlanetFluid = demo._fluid
	fluid.set_gravity(3.4)
	fluid.set_viscosity(0.24)
	fluid.set_slip(0.96)
	fluid.set_pour_fraction(FluidSystem.PLANET_MAX_POUR_FRACTION)
	for button: Button in demo.menu._actions:
		if button.tooltip_text == "Fluid":
			button.button_pressed = true
	if not await _planet_water_wait(demo, true):
		demo.queue_free()
		_finish("planet_water")
		return
	var system: FluidSystem = fluid._system
	var solver := system.sph_solver
	var cell: float = demo.generator.generated_world_size / system.planet_grid_dim
	_check(solver.grid_dims == system.config.grid_dims and
		solver.grid_origin.is_equal_approx(system.config.domain_origin) and
		is_equal_approx(solver.cell_size, cell) and is_equal_approx(solver.h, cell) and
		is_equal_approx(solver.spacing, cell * 0.48), "planet_water: init overwrote planet grid")
	_check(solver.particle_count == 65536 and solver.active_count == 0,
		"planet_water: capacity changed or dry boot activated particles")
	var renderer_id := system.renderer.get_instance_id()
	demo._menu_builder._pour_action.pressed.emit()
	_check(not fluid.can_pour(), "planet_water: pour cooldown was ignored")
	await _boot_frames(120)
	var stats := await _planet_water_stats(system)
	_check(int(stats.get("particles", 0)) == 32768 and int(stats.get("invalid", -1)) == 0
		and int(stats.get("outside", -1)) == 0, "planet_water: maximum pour invalid or outside domain")
	print("PLANET WATER maximum=%s" % stats)
	demo.sun_yaw = 145.0
	await _boot_frames(2)
	var light_direction: Vector3 = system.renderer.composite_material().get_shader_parameter("sun_direction")
	_check(light_direction.distance_to(-demo.sun_light.global_basis.z) < 0.001,
		"planet_water: water highlight did not follow Sun")
	for button: Button in demo.menu._debug_strip.get_children():
		if button.tooltip_text == "Atmosphere":
			button.button_pressed = false
	_check(not demo.atmosphere_quad.visible and
		not bool(system.renderer.composite_material().get_shader_parameter("atmosphere_enabled")),
		"planet_water: atmosphere toggle did not reach water composite")
	demo._menu_builder._reset_action.pressed.emit()
	_check(not fluid.is_ready(), "planet_water: Reset did not gate reinitialization")
	await _planet_water_wait(demo, true)
	_check(system.renderer.get_instance_id() == renderer_id and solver.active_count == 0 and
		is_equal_approx(system.pour_fraction, 0.5) and is_equal_approx(solver.planet_gravity, 3.4) and
		is_equal_approx(solver.viscosity_strength, 0.24) and is_equal_approx(solver.collision_damping, 0.96),
		"planet_water: Reset replaced renderer or lost tuning")
	demo._menu_builder._pour_action.pressed.emit()
	var pour_deadline := Time.get_ticks_msec() + 1000
	while not fluid.can_pour() and Time.get_ticks_msec() < pour_deadline:
		await process_frame
	demo._menu_builder._pour_action.pressed.emit()
	await _boot_frames(120)
	stats = await _planet_water_stats(system)
	_check(solver.active_count == 65536 and int(stats.get("invalid", -1)) == 0 and
		int(stats.get("outside", -1)) == 0, "planet_water: closely spaced pours failed at full capacity")
	print("PLANET WATER full_capacity=%s" % stats)
	demo.orbit_cam.target = Vector3(0, 1000, 0)
	await _boot_frames(2)
	_check(not demo.aim_point().is_finite() and demo._menu_builder._pour_action.disabled,
		"planet_water: missed aim still permits pouring")
	demo.orbit_cam.target = Vector3.ZERO
	await _boot_frames(2)
	demo.set_fluid_enabled(false)
	_check(fluid._system == null, "planet_water: disabling water kept solver alive")
	demo.generator.radius = 18.0
	demo.start_generation()
	demo.generator.radius = 30.0
	await _planet_water_wait(demo, false)
	_check(is_equal_approx(demo.generator.generated_radius, 18.0),
		"planet_water: queued generation read live shape parameters")
	demo._menu_builder._sliders["radius"].value = 25.0
	demo.generator.resolution = 96
	demo.queue_regen()
	demo.set_fluid_enabled(true)
	_check(fluid._system == null, "planet_water: enabled water before field publication")
	await _planet_water_wait(demo, true)
	_check(is_equal_approx(demo.generator.generated_radius, 25.0) and
		demo.generator.generated_resolution == 96 and
		is_equal_approx(fluid._system.planet_radius, 25.0),
		"planet_water: debounced latest shape/resolution or published metadata wrong")
	demo.generator.iso_level = 100.0
	demo.queue_regen()
	await _planet_water_wait(demo, false)
	_check(demo.planet_mesh.mesh == null and fluid._system == null and
		demo._menu_builder._pour_action.disabled, "planet_water: empty field retained old surface or pouring")
	demo.generator.iso_level = 0.0
	demo.apply_preset(0)
	await _planet_water_wait(demo, true)
	system = fluid._system
	fluid.set_gravity(2.6)
	fluid.set_viscosity(0.14)
	fluid.set_slip(0.999)
	fluid.set_pour_fraction(0.15)
	Engine.max_fps = 0
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	for hashed in [false, true]:
		system.set_process(true)
		system.sph_solver.hash_grid_enabled = hashed
		fluid.reset()
		await _planet_water_wait(demo, true)
		system.set_process(false)
		system.set_profiling(true)
		fluid.pour_at(demo.aim_point())
		var frame_times := PackedFloat64Array()
		var gpu_times := PackedFloat64Array()
		for frame in 240:
			var started := Time.get_ticks_usec()
			system._process(1.0 / 60.0)
			await process_frame
			if frame >= 120:
				frame_times.append(float(Time.get_ticks_usec() - started) / 1000.0)
				var timings := system.get_timings()
				if timings.has("total"):
					gpu_times.append(timings.total)
		frame_times.sort()
		gpu_times.sort()
		stats = await _planet_water_stats(system)
		_check(int(stats.get("invalid", -1)) == 0 and int(stats.get("outside", -1)) == 0
			and int(stats.get("particles", 0)) == 9830 and not gpu_times.is_empty(),
			"planet_water: benchmark lost particles, validation, or GPU timings")
		print("PLANET WATER benchmark hash=%s capacity=%d cells=%d frame_median_ms=%.3f gpu_median_ms=%.3f stats=%s" % [
			hashed, system.sph_solver.particle_count, system.sph_solver._grid_cell_count(),
			frame_times[frame_times.size() / 2],
			gpu_times[gpu_times.size() / 2] if not gpu_times.is_empty() else -1.0, stats])
	Engine.max_fps = 60
	demo.apply_preset(4)
	await _planet_water_wait(demo, true)
	system = fluid._system
	for button: Button in demo.menu._debug_strip.get_children():
		if button.tooltip_text == "Atmosphere":
			button.button_pressed = true
	_check(system.planet_field == demo.generator.density_texture()
		and bool(system.renderer.composite_material().get_shader_parameter("interior_enabled")),
		"planet_water: exposed core did not share its field and atmosphere with water")
	var water_air: Vector3 = system.renderer.composite_material().get_shader_parameter("scattering_coefficients")
	var scene_air: Vector3 = demo.view.atmosphere.get_shader_parameter("scattering_coefficients")
	_check(water_air.is_equal_approx(scene_air)
			and water_air.is_equal_approx(demo._atmosphere.params()["scattering_coefficients"])
			and demo._atmosphere.fragmentation_strength > 0.9,
		"planet_water: water retained a different atmosphere around the fragmented shell")
	demo.orbit_cam.yaw = 11.3
	demo.orbit_cam.pitch = -8.4
	await _boot_frames(2)
	demo._menu_builder._pour_action.pressed.emit()
	await _boot_frames(300)
	stats = await _planet_water_stats(system)
	_check(int(stats.get("particles", 0)) == 9830 and int(stats.get("invalid", -1)) == 0
		and int(stats.get("outside", -1)) == 0,
		"planet_water: exposed-core pour invalid or outside its domain")
	print("PLANET WATER exposed_core=%s" % stats)
	demo.queue_free()
	await _boot_frames(2)
	_finish("planet_water")


func _planet_water_wait(demo: Node, water: bool) -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		if demo.capture_ready() and (not water or demo._fluid.is_ready()):
			return true
		await process_frame
	_check(false, "planet_water: runtime did not become ready (water=%s)" % water)
	return false


func _planet_water_stats(system: FluidSystem) -> Dictionary:
	var result := {}
	system.request_validation_stats(result)
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


func _run_fluid_pool() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid == null or
			demo.fluid.renderer == null or not demo.fluid.renderer._tex_bound):
		await process_frame
	_check(demo.fluid != null and demo.fluid.renderer != null and
		demo.fluid.renderer._tex_bound, "fluid_pool: demo did not initialize")
	if _failures > 0:
		demo.queue_free()
		_finish("fluid_pool")
		return
	demo.menu.visible = false
	demo.fluid.set_particle_count(16384)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	var base_count: int = demo.fluid.particle_count
	var initial_count := base_count * FluidSystem.POOL_START_MULTIPLIER
	var capacity := base_count * FluidSystem.POOL_CAPACITY_MULTIPLIER
	_check(demo.fluid.active_solver.particle_count == capacity and
		demo.fluid.active_solver.active_count == initial_count,
		"fluid_pool: Pool did not start at the base count with the 3x add capacity")
	var reference: PackedFloat32Array = demo.fluid.sph_solver._seed_data.duplicate()
	var positions_match := true
	for kind in range(1, FluidSystem.FluidKind.size()):
		demo.configure_fluid(kind, FluidSystem.Scenario.POOL)
		deadline = Time.get_ticks_msec() + 30000
		while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
				not demo.fluid.active_solver.initialized):
			await process_frame
		var seed: PackedFloat32Array = demo.fluid.sph_solver._seed_data
		for i in range(0, 256, 4):
			for axis in 3:
				if not is_equal_approx(seed[i + axis], reference[i + axis]):
					positions_match = false
		if kind == FluidSystem.FluidKind.WATER_OIL:
			var water_phase_count := 0
			var oil_phase_count := 0
			for particle in initial_count:
				if seed[particle * 4 + 3] > 0.5:
					oil_phase_count += 1
				else:
					water_phase_count += 1
			_check(water_phase_count > 0 and oil_phase_count > 0,
				"fluid_pool: Water + Oil did not seed both phases")
		_check(demo.fluid.active_solver.active_count == initial_count,
			"fluid_pool: a liquid starts with a different particle amount")
	_check(positions_match, "fluid_pool: liquid modes use different Pool seed positions")
	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.POOL)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	demo._cycle_material()
	_check(demo.fluid.mode == FluidSystem.FluidKind.LAVA and
		demo.fluid.scenario == FluidSystem.Scenario.POOL and
		str(demo.material_action.find_child("ActionCaption", true, false).text) == "Viscous\nLava",
		"fluid_pool: the single liquid action failed to cycle in Pool")
	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.BASIN)
	_check(not demo.pool_add_action.visible,
		"fluid_pool: add action is visible outside Pool")
	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.POOL)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	var solver: SphFluidSolver = demo.fluid.active_solver
	var generation_before: int = solver.init_generation
	var count_before: int = solver.active_count
	for i in FluidSystem.POOL_ADD_BATCH_DIVISOR:
		demo.pool_add_action.emit_signal("pressed")
	await _wait_sim(demo, 0.2)
	var ids := await _sample_fluid_id_integrity(solver, capacity)
	_check(solver.active_count == capacity and solver.active_count > count_before,
		"fluid_pool: Add did not append liquid to the running simulation")
	_check(int(ids.get("missing", -1)) == 0 and int(ids.get("duplicates", -1)) == 0,
		"fluid_pool: adding particles overwrote or duplicated live particle ids")
	_check(not demo.fluid.can_add_pool_liquid() and demo.pool_add_action.disabled,
		"fluid_pool: Add did not stop at reserved capacity")
	_check(solver.init_generation == generation_before and solver.initialized and
		demo.fluid.scenario == FluidSystem.Scenario.POOL,
		"fluid_pool: Add restarted the solver or changed scene")
	print("FLUPOOL base=%d initial=%d capacity=%d after_add=%d same_seed=%s ids_missing=%d ids_duplicate=%d init=%d" % [
		base_count, initial_count, capacity, solver.active_count,
		str(positions_match), int(ids.get("missing", -1)),
		int(ids.get("duplicates", -1)), generation_before])
	demo.queue_free()
	await process_frame
	_finish("fluid_pool")


func _run_fluid_materials() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid == null or
			demo.fluid.renderer == null or not demo.fluid.renderer._tex_bound):
		await process_frame
	_check(demo.fluid != null and demo.fluid.renderer != null and
		demo.fluid.renderer._tex_bound, "fluid_materials: demo did not initialize")
	if _failures > 0:
		_finish("fluid_materials")
		return
	demo.menu.visible = false
	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.BASIN)
	await _wait_sim(demo, 0.5)
	demo.apply_look(4)
	# Fast enough to pour the whole particle budget inside the 18 s window.
	demo.set_capture_flow(8.0)
	await _wait_sim(demo, 0.5)
	var pouring := await _sample_fluid_phases(demo.fluid.sph_solver)
	await _wait_sim(demo, 18.0)
	var filled := await _sample_fluid_phases(demo.fluid.sph_solver)
	demo.fluid.sph_solver.emitter_enabled = false
	await _wait_sim(demo, 2.0)
	var final := await _sample_fluid_phases(demo.fluid.sph_solver)
	print("FLUMAT water=%.1f oil=%.1f pouring_oil=%.1f settled_delta=%.3f sim=%.2f" % [
		float(final.get("water_volume", 0.0)), float(final.get("oil_volume", 0.0)),
		float(pouring.get("oil_volume", 0.0)),
		float(final.get("oil_y", 0.0)) - float(final.get("water_y", 0.0)),
		demo.fluid.sph_solver._sim_time])
	_check(float(pouring.get("oil_volume", 0.0)) > 0.0 and
		float(filled.get("oil_volume", 0.0)) > float(pouring.get("oil_volume", 0.0)) + 1000.0,
		"fluid_materials: oil was not poured")
	# Particles carry oil volume fractions that drift between neighbours; each
	# phase's total volume (in particles) must survive the separation.
	_check(float(final.get("water_volume", 0.0)) > 0.0 and
		absf(float(final.get("water_volume", 0.0)) - float(filled.get("water_volume", -1.0))) < 1.0 and
		absf(float(final.get("oil_volume", 0.0)) - float(filled.get("oil_volume", -1.0))) < 1.0,
		"fluid_materials: phase volumes changed after the pour filled the basin")
	_check(float(final.get("oil_y", 0.0)) > float(final.get("water_y", 0.0)) + 0.3,
		"fluid_materials: oil did not settle above water")
	demo.queue_free()
	_finish("fluid_materials")


func _run_fluid_honey_fall() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid == null or
			demo.fluid.renderer == null or not demo.fluid.renderer._tex_bound):
		await process_frame
	var ready: bool = demo.fluid != null and demo.fluid.renderer != null \
		and demo.fluid.renderer._tex_bound
	_check(ready, "fluid_honey_fall: demo did not initialize")
	if not ready:
		demo.queue_free()
		_finish("fluid_honey_fall")
		return
	demo.menu.visible = false
	demo.configure_fluid(FluidSystem.FluidKind.HONEY, FluidSystem.Scenario.BASIN)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	var pour_speed: float = demo.fluid.sph_solver.emitter_velocity.y
	# Honey is extruded as a rope: it leaves at the speed that carries the
	# emitted volume at rest density, whatever the particle tier.
	var pour_solver: SphFluidSolver = demo.fluid.sph_solver
	var extrusion: float = pour_solver.emission_per_second * pour_solver.spacing \
		/ float(pour_solver.emitter_width * pour_solver.emitter_width)
	demo.configure_fluid(FluidSystem.FluidKind.HONEY, FluidSystem.Scenario.POOL)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	var solver: SphFluidSolver = demo.fluid.sph_solver
	solver.emitter_enabled = false
	solver.active_count = 1
	demo.fluid.renderer.set_visible_count(1)
	var seed := PackedFloat32Array([0.0, 10.0, 0.0, 0.0])
	RenderingServer.call_on_render_thread(solver.respawn_range.bind(0, seed))
	await _wait_sim(demo, 0.5)
	var state := await _sample_fluid_particle(solver, 0)
	var y: float = float(state.get("y", 10.0))
	var vy: float = float(state.get("vy", 0.0))
	print("FLUHONEY y=%.3f vy=%.3f pour_vy=%.1f sim=%.2f" % [
		y, vy, pour_speed, solver._sim_time])
	_check(is_equal_approx(pour_speed, -extrusion),
		"fluid_honey_fall: Basin honey rope does not leave at its rest-density extrusion speed")
	_check(y < 9.0 and vy < -4.0,
		"fluid_honey_fall: honey free-fall is damped by its material viscosity")
	demo.configure_fluid(FluidSystem.FluidKind.HONEY, FluidSystem.Scenario.CASCADE)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and (demo.fluid._pending_init or
			not demo.fluid.active_solver.initialized):
		await process_frame
	demo.flow_slider.value = demo.flow_slider.max_value
	await _wait_sim(demo, 8.0)
	var normal_stream := await _sample_honey_stream(solver)
	demo.flow_slider.value = demo.flow_slider.min_value
	await _wait_sim(demo, 2.0)
	demo.flow_slider.value = demo.flow_slider.max_value
	await _wait_sim(demo, 8.0)
	var high_stream := await _sample_honey_stream(solver)
	_check(is_equal_approx(demo.flow_slider.max_value, demo.fluid_config.flow_max)
		and is_equal_approx(demo.fluid.flow_rate, demo.flow_slider.value),
		"fluid_honey_fall: Flow slider and honey emitter disagree")
	print("FLUHONEY stream_normal=%d/%d stream_high=%d/%d" % [
		int(normal_stream.get("escaped", -1)), int(normal_stream.get("airborne", 0)),
		int(high_stream.get("escaped", -1)), int(high_stream.get("airborne", 0))])
	_check(int(normal_stream.get("airborne", 0)) > 100 and
		int(normal_stream.get("escaped", -1)) < int(normal_stream.get("airborne", 0)) * 0.05,
		"fluid_honey_fall: normal-flow honey stream sprays outside the chute")
	_check(int(high_stream.get("airborne", 0)) > 100 and
		int(high_stream.get("escaped", -1)) < int(high_stream.get("airborne", 0)) * 0.05,
		"fluid_honey_fall: high-flow honey stream sprays outside the chute")
	demo.queue_free()
	_finish("fluid_honey_fall")


func _sample_honey_stream(solver: SphFluidSolver) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_honey_stream.bind(solver, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


func _read_honey_stream(solver: SphFluidSolver, result: Dictionary) -> void:
	var positions := solver._rd.buffer_get_data(
		solver.parity_positions_rid(solver.current_parity())).to_float32_array()
	var airborne := 0
	var escaped := 0
	for i in solver.live_count():
		if positions[i * 4 + 1] < 10.5:
			continue
		airborne += 1
		# Outside the top chute's footprint: past its side rails (half-width 1.9 m)
		# or beyond the ramp's ends. Honey pooling on the ramp itself -- it heaps
		# around the impact and creeps uphill against the stop -- is not spray.
		var along := positions[i * 4] - solver.emitter_origin.x
		if absf(positions[i * 4 + 2] - solver.emitter_origin.z) > 1.9 \
				or along < -3.4 or along > 4.2:
			escaped += 1
	result["airborne"] = airborne
	result["escaped"] = escaped
	result["done"] = true


func _sample_fluid_particle(solver: SphFluidSolver, index: int) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_fluid_particle.bind(solver, index, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


func _read_fluid_particle(solver: SphFluidSolver, index: int, result: Dictionary) -> void:
	var parity := solver.current_parity()
	var positions := solver._rd.buffer_get_data(
		solver.parity_positions_rid(parity)).to_float32_array()
	var velocities := solver._rd.buffer_get_data(
		solver.parity_velocities_rid(parity)).to_float32_array()
	result["y"] = positions[index * 4 + 1]
	result["vy"] = velocities[index * 4 + 1]
	result["done"] = true


func _sample_fluid_id_integrity(solver: SphFluidSolver, count: int) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_fluid_id_integrity.bind(solver, count, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


func _read_fluid_id_integrity(solver: SphFluidSolver, count: int,
		result: Dictionary) -> void:
	var parity := solver.current_parity()
	var velocities := solver._rd.buffer_get_data(
		solver.parity_velocities_rid(parity)).to_float32_array()
	var seen := PackedByteArray()
	seen.resize(count)
	var duplicates := 0
	for i in solver.live_count():
		var id := int(round(velocities[i * 4 + 3]))
		if id < 0 or id >= count:
			duplicates += 1
		elif seen[id] != 0:
			duplicates += 1
		else:
			seen[id] = 1
	var missing := 0
	for id in count:
		if seen[id] == 0:
			missing += 1
	result["missing"] = missing
	result["duplicates"] = duplicates
	result["done"] = true


func _sample_fluid_phases(solver: SphFluidSolver) -> Dictionary:
	var result := {}
	RenderingServer.call_on_render_thread(_read_fluid_phases.bind(solver, result))
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


func _read_fluid_phases(solver: SphFluidSolver, result: Dictionary) -> void:
	var key := "positions_a" if solver.current_parity() == 0 else "positions_b"
	var positions := solver._rd.buffer_get_data(solver._buffers[key]).to_float32_array()
	# w is the particle's oil volume fraction: weight each phase by it.
	var sums := Vector2.ZERO
	var volumes := Vector2.ZERO
	for i in solver.live_count():
		var oil := positions[i * 4 + 3]
		sums += Vector2(1.0 - oil, oil) * positions[i * 4 + 1]
		volumes += Vector2(1.0 - oil, oil)
	result["water_volume"] = volumes.x
	result["oil_volume"] = volumes.y
	result["water_y"] = sums.x / maxf(volumes.x, 1e-6)
	result["oil_y"] = sums.y / maxf(volumes.y, 1e-6)
	result["done"] = true


## ── fluid_foam ──────────────────────────────────────────────────────────
## Regression gate for the white-particle (foam) aging rule. SebLague ages
## spray stranded with no fluid neighbours unconditionally; our port gated that
## on planet mode, so tank-mode orphans kept their full 5-15 s lifetime forever,
## filled the pool, and eventually starved spawning.
##
## The gate tests the rule itself, deterministically: spawning is frozen, every
## fluid particle is teleported into an airborne blob, and a synthetic cohort of
## 2000 foam particles (life 1.0 s, zero velocity) is written straight into the
## foam buffers on the dry floor ring, 6+ m from where the blob lands. The
## cohort has zero fluid neighbours. With the fix it ages at 5x and is dead in
## 0.2 s; with the bug nothing ages it and all 2000 stay alive. No reliance on
## splash chaos, quality tier or user settings.
##
## Waits run in SIMULATED seconds polled from the solver's clock (the fixed
## 1/60 SimStepClock makes frame counts unequal to time above 60 fps); frame
## guards only bound the wait if rendering stalls.
## Sentinel: "TEST PASS fluid_foam" (GPU phase of tests/run_tests.sh).

func _run_fluid_foam() -> void:
	await _boot_frames(2)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	demo.menu.visible = false

	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		var fluid: Node = demo.fluid
		if fluid != null and fluid.renderer != null and fluid.renderer._tex_bound:
			break

	demo.fluid.set_foam_enabled(true)
	demo.fluid.set_sph_foam_amount(0.0)
	await _wait_sim(demo, WARM_SIM)

	_teleport_fluid_away(demo)
	await _wait_sim(demo, 0.5)
	_inject_foam_cohort(demo)
	await _wait_sim(demo, INJECT_CHECK_SIM)
	var injected := await _sample_foam(demo)
	print("FLUFOAM injected_alive=%d" % int(injected.get("foam_live", -1)))

	await _wait_sim(demo, RESIDUE_SIM)
	var residue := await _sample_foam(demo)
	print("FLUFOAM residue_alive=%d" % int(residue.get("foam_live", -1)))

	var injected_count := int(injected.get("foam_live", -1))
	var residue_count := int(residue.get("foam_live", -1))
	var fail := ""
	if injected_count < INJECT_MIN_ALIVE:
		fail = "inject_failed alive=%d min=%d" % [injected_count, INJECT_MIN_ALIVE]
	elif residue_count >= PASS_MAX_ALIVE:
		fail = "zero_neighbour_foam_immortal alive=%d max=%d" % [
			residue_count, PASS_MAX_ALIVE]
	if fail != "":
		print("FLUFOAM FAIL %s" % fail)
		print("TEST FAIL fluid_foam")
		quit(1)
		return
	print("FLUFOAM PASS injected=%d residue=%d" % [injected_count, residue_count])
	print("TEST PASS fluid_foam")
	quit(0)


## Lifts every fluid slot into one rest-density lattice cube hovering above the
## tank, so the floor ring where the cohort lands stays fluid-free for seconds.
func _teleport_fluid_away(demo: Node) -> void:
	var solver: RefCounted = demo.fluid.sph_solver
	var count: int = demo.fluid.particle_count
	var spacing: float = solver.spacing
	var side := ceili(pow(float(count), 1.0 / 3.0))
	var blob := PackedFloat32Array()
	blob.resize(count * 4)
	for i in count:
		var x := i % side
		@warning_ignore("integer_division")
		var y := (i / side) % side
		@warning_ignore("integer_division")
		var z := i / (side * side)
		var p := Vector3(-side * spacing * 0.5 + x * spacing,
			6.0 + y * spacing,
			-side * spacing * 0.5 + z * spacing)
		blob[i * 4] = p.x
		blob[i * 4 + 1] = p.y
		blob[i * 4 + 2] = p.z
		blob[i * 4 + 3] = 0.0
	RenderingServer.call_on_render_thread(solver.respawn_range.bind(0, blob))


## Overwrites the foam pool with a known cohort on the dry floor ring: life
## 1.0 s, zero velocity, render scale 1. Slots past the cohort stay beyond
## foam_live() and are never touched by the update pass.
func _inject_foam_cohort(demo: Node) -> void:
	var solver: RefCounted = demo.fluid.sph_solver
	var cohort := PackedFloat32Array()
	cohort.resize(COHORT * 4)
	var vel := PackedFloat32Array()
	vel.resize(COHORT * 4)
	var golden := PI * (3.0 - sqrt(5.0))
	for i in COHORT:
		var ang := golden * float(i)
		var radius := COHORT_RADIUS + float(i % 8) * 0.12
		cohort[i * 4] = cos(ang) * radius
		cohort[i * 4 + 1] = 0.11
		cohort[i * 4 + 2] = sin(ang) * radius
		cohort[i * 4 + 3] = COHORT_LIFE
		vel[i * 4 + 3] = 1.0
	var counters := PackedInt32Array([COHORT, 0, 0, 0, 0, 0])
	RenderingServer.call_on_render_thread(_write_foam_buffers.bind(
		solver, cohort.to_byte_array(), vel.to_byte_array(),
		counters.to_byte_array()))


func _write_foam_buffers(solver: RefCounted, pos_bytes: PackedByteArray,
		vel_bytes: PackedByteArray, count_bytes: PackedByteArray) -> void:
	solver._rd.buffer_update(solver._buffers["foam_pos"], 0, pos_bytes.size(), pos_bytes)
	solver._rd.buffer_update(solver._buffers["foam_vel"], 0, vel_bytes.size(), vel_bytes)
	solver._rd.buffer_update(solver._buffers["foam_count"], 0, count_bytes.size(), count_bytes)


func _wait_sim(demo: Node, seconds: float) -> void:
	var solver: RefCounted = demo.fluid.sph_solver
	var target: float = float(solver._sim_time) + seconds
	var guard := int(seconds * GUARD_FRAMES_PER_SECOND)
	while float(solver._sim_time) < target and guard > 0:
		await process_frame
		guard -= 1


func _sample_foam(demo: Node) -> Dictionary:
	var result := {}
	demo.fluid.request_validation_stats(result)
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return result


## ── fluid_resize ────────────────────────────────────────────────────────
## F-FLU-3 probe: does the screen-space fluid composite follow window resizes?
## Boots the real fluid demo, captures at 1280x720, resizes the window to a
## different aspect (900x720), captures again. With the resize unhandled the
## prepass viewports keep their boot-time size and proj_scale, so the fluid
## surface no longer lines up with the scene behind it.
##
## Output PNGs in res://tmp/flu3/, log lines start with "FLU3 ".

func _run_fluid_resize() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var demo: Node = load("res://scenes/fluid_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	root.size = Vector2i(1280, 720)
	demo.menu.visible = false

	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		var renderer: Node = demo.fluid.renderer
		if renderer != null and renderer._tex_bound:
			break
	for i in FLU3_SETTLE_FRAMES:
		await process_frame

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(FLU3_OUT_DIR))
	await _grab_flu3("before_resize_1280x720.png")

	root.size = Vector2i(900, 720)
	for i in 20:
		await process_frame
	await _grab_flu3("after_resize_900x720.png")

	var cam: Camera3D = demo.fluid.camera
	print("FLU3 PROBE DONE window=%dx%d main_viewport=%s depth_vp=%s" % [
		root.size.x, root.size.y,
		str(cam.get_viewport().get_visible_rect().size),
		str(demo.fluid.renderer.depth_vp.size),
	])
	quit(0)


func _grab_flu3(shot_name: String) -> void:
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	img.save_png(ProjectSettings.globalize_path("%s/%s" % [FLU3_OUT_DIR, shot_name]))
	print("FLU3 SHOT " + shot_name)


## ── fluid_tier ──────────────────────────────────────────────────────────
## Regression gate for the quality-tier switch lifecycle. Every queued re-init
## validates FluidConfig first, so a tier push that leaves the config pair
## inconsistent strands the solver uninitialized and the fluid vanishes (the
## 2026-09-23 Ultra->Medium bug). This walks the REAL menu path — the same
## set_tier the Quality profile option emits — through every downshift and
## upshift, scene changes and a restart, and asserts the solver comes back
## initialized each time. Boots at Medium first, since a fresh boot never went
## through the buggy path.
## Sentinel: "TEST PASS fluid_tier" (GPU phase of tests/run_tests.sh).

func _run_fluid_tier() -> void:
	await _boot_frames(2)
	var manager: Node = root.get_node("GameManager")
	manager.set_setting("fluid_quality_profile", 1) # MEDIUM
	manager.current_demo = "fluid_demo"

	var demo: Node = load(TIER_DEMO).instantiate()
	root.add_child(demo)
	await process_frame
	demo.menu.visible = false

	if not await _soak(demo):
		_fail_tier(demo, "boot at Medium")
		return
	print("FLUTIER boot_medium initialized=%s" % demo.fluid.active_solver.initialized)

	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.CASCADE)
	if not await _soak(demo) or demo.fluid.scenario != FluidSystem.Scenario.CASCADE:
		_fail_tier(demo, "switch to Cascade")
		return
	print("FLUTIER cascade_scene initialized=%s" % demo.fluid.active_solver.initialized)
	demo.configure_fluid(FluidSystem.FluidKind.WATER, FluidSystem.Scenario.POOL)
	if not await _soak(demo):
		_fail_tier(demo, "return to Pool")
		return

	# Every downshift from Ultra used to strand the solver, plus the upshifts
	# around them; end back on Medium.
	for tier in [3, 0, 2, 1]:
		demo.quality.set_tier(tier)
		if not await _soak(demo):
			_fail_tier(demo, "tier %d" % tier)
			return
		print("FLUTIER tier_%d initialized=%s count=%d tex=%d" % [tier,
			demo.fluid.active_solver.initialized, demo.fluid.particle_count,
			demo.fluid.config.texture_width])

	demo.quality.set_tier(SimQualityProfile.Tier.ULTRA)
	demo.menu._do_reset()
	if not await _soak(demo) \
			or demo.quality.requested != FluidQualityProfile.default_tier() \
			or demo.quality._option.selected != FluidQualityProfile.default_tier() \
			or demo.fluid.particle_count != FluidQualityProfile.PARTICLE_COUNT[
				FluidQualityProfile.default_tier()] \
			or int(manager.get_setting("fluid_quality_profile", -1)) \
				!= FluidQualityProfile.default_tier():
		_fail_tier(demo, "factory tier reset")
		return
	print("FLUTIER factory_reset requested=%d stored=%d" % [demo.quality.requested,
		manager.get_setting("fluid_quality_profile", -1)])

	# The Reset action: free + re-init against the current config.
	demo.fluid.restart()
	if not await _soak(demo):
		_fail_tier(demo, "restart")
		return

	manager.set_setting("fluid_quality_profile", 3) # restore the user's tier
	print("TEST PASS fluid_tier")
	quit(0)


## Waits for the queued free+init to land and the sim to run for a second: a
## stranded solver reports initialized=false, a config error surfaces as a
## timeout here because init_render returns before allocating.
func _soak(demo: Node) -> bool:
	var deadline := Time.get_ticks_msec() + TIER_INIT_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		await process_frame
		var fluid: Node = demo.fluid
		if fluid != null and fluid.active_solver != null \
				and fluid.active_solver.initialized and fluid.renderer != null \
				and fluid.renderer._tex_bound:
			break
	if not demo.fluid.active_solver.initialized:
		return false
	var solver: SphFluidSolver = demo.fluid.active_solver
	var target: float = float(solver._sim_time) + TIER_SOAK_SIM
	var guard := int(TIER_SOAK_SIM * GUARD_FRAMES_PER_SECOND)
	while float(solver._sim_time) < target and guard > 0:
		await process_frame
		guard -= 1
	return demo.fluid.active_solver.initialized


func _fail_tier(demo: Node, stage: String) -> void:
	print("FLUTIER FAIL %s initialized=%s count=%d tex=%d" % [stage,
		demo.fluid.active_solver.initialized, demo.fluid.particle_count,
		demo.fluid.config.texture_width])
	print("TEST FAIL fluid_tier")
	quit(1)


## ── fractal_policy ──────────────────────────────────────────────────────
## Display-policy probe: what the screen shows DURING zoom gestures.
##
## Boots the real fractal_demo scene with no harness and drives realistic
## wheel input (notched zoom with pauses) plus a continuous deep dive. The
## policy under test:
##   1. the preview pass always runs at the FULL iteration count the view
##      needs — a capped preview paints deep zooms black (blob) or false
##      structure; resolution, not iterations, is the cost knob;
##   2. the renderer stays live while moving (it renders every frame and
##      never sits idle on an older image);
##   3. after stillness the accumulation completes and the renderer idles;
##   4. the autopilot (perpetual motion) keeps the same guarantees, and each
##      2 s hold refreshes every pixel at full resolution at least once.
## Frame times are logged during gestures as a jank metric. PNGs land in
## res://tmp/policy/ for visual inspection.

func _run_fractal_policy() -> void:
	await _boot_frames(3)
	root.size = Vector2i(POLICY_W, POLICY_H)
	var demo: Node = load("res://scenes/fractal_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	root.size = Vector2i(POLICY_W, POLICY_H)

	var cam: FractalCamera = demo._camera
	var view: FractalView = demo._view
	view.resize(root.size)
	demo._autopilot.enabled = false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(POLICY_OUT_DIR))

	# ── Phase A: boot settles to the refined image ────────────────────────
	if not await _wait_settled(view, 10000):
		_fail("boot never settled (state=%d)" % view.state)
		quit(1)
		return
	_shot_policy("a_settled")

	# ── Phase B: realistic wheel scroll — notches with pauses ─────────────
	cam.fractal_type = 0
	cam.center_x = -0.743643887037151
	cam.center_y = 0.131825904205330
	cam.log_zoom = 3.0 * POLICY_LN10
	cam.target_log_zoom = 3.0 * POLICY_LN10
	view.invalidate_orbit()
	if not await _wait_settled(view, 10000):
		_fail("overview never settled before the gesture")
		quit(1)
		return
	var pre_luma := _shot_policy("b_pre_zoom")

	var samples := 0
	var live := 0
	var capped := 0
	var max_delta := 0.0
	for notch in POLICY_NOTCHES:
		cam.zoom_at(FractalCamera.ZOOM_STEP, Vector2(POLICY_W * 0.5, POLICY_H * 0.5), true)
		for f in POLICY_NOTCH_FRAMES:
			var before := Time.get_ticks_usec()
			await process_frame
			max_delta = maxf(max_delta, float(Time.get_ticks_usec() - before) / 1.0e6)
			if f % 4 == 0:
				samples += 1
				var moving := view.state == FractalView.State.MOVING
				var need := cam.iterations_full()
				var iters := _preview_iters(view)
				if iters < need:
					capped += 1
				if moving:
					live += 1
				if notch >= POLICY_NOTCHES - 3 and view.state == FractalView.State.IDLE:
					_fail("wheel scroll end holds a stale image (state=%d, need=%d)" % [
						view.state, need])
				if iters != 0 and iters < need:
					_fail("preview runs capped: %d of %d iterations" % [iters, need])
	print("POLICY scroll live=%d/%d capped=%d/%d max_frame=%.3fs" % [
		live, samples, capped, samples, max_delta])
	if max_delta > 0.25:
		print("POLICY WARN: gesture frame spike %.3fs" % max_delta)
	_shot_policy("b_scroll_late")

	# ── Phase C: continuous deep dive stays live and correct ──────────────
	if not await _wait_settled(view, 20000):
		_fail("post-scroll view never settled (state=%d)" % view.state)
	cam.target_log_zoom = 11.0 * POLICY_LN10
	var became_live := false
	for f in 15:
		await process_frame
		if view.state == FractalView.State.MOVING:
			became_live = true
		if _preview_iters(view) < cam.iterations_full():
			_fail("dive preview capped at %d of %d iterations" % [
				_preview_iters(view), cam.iterations_full()])
	if not became_live:
		_fail("deep dive never switched to the live preview (state=%d)" % view.state)
	print("POLICY dive live=%s state=%d" % [became_live, view.state])
	var mid_luma := _shot_policy("c_dive_mid")
	if mid_luma < 0.25 * pre_luma:
		_fail("dive frame went dark (luma %.4f vs %.4f before)" % [mid_luma, pre_luma])

	# ── Phase D: stillness lands the refine ───────────────────────────────
	if not await _wait_settled(view, 20000):
		_fail("deep view never settled after the dive (state=%d)" % view.state)
	_shot_policy("d_refined_deep")

	# ── Phase E: autopilot = perpetual motion ─────────────────────────────
	demo._autopilot.enabled = true
	demo._autopilot.restart()
	var saw_refined := false
	var auto_capped := false
	for f in 900:
		await process_frame
		if f % 90 == 0:
			print("POLICY auto f%03d state=%d stride=%d zoom=%.1f" % [
				f, view.state, view.sample_stride(), cam.log_zoom / POLICY_LN10])
		if f == 150:
			_shot_policy("e_auto_moving")
		if view.state == FractalView.State.IDLE or (view.state == FractalView.State.REFINING
				and view.refine_progress() * view.aa_samples >= 1.0):
			if not saw_refined:
				_shot_policy("e_auto_hold")
			saw_refined = true
		if _preview_iters(view) != 0 and _preview_iters(view) < cam.iterations_full():
			auto_capped = true
	demo._autopilot.enabled = false
	if auto_capped:
		_fail("autopilot previews ran below the needed iteration count")
	if not saw_refined:
		_fail("autopilot never fully refreshed the image during its holds")
	else:
		print("POLICY autopilot fully refreshed the image during holds")

	if _fails == 0:
		print("POLICY PROBE PASS")
	else:
		print("POLICY PROBE FAIL (%d)" % _fails)
	quit(1 if _fails > 0 else 0)


func _fail(msg: String) -> void:
	_fails += 1
	print("POLICY FAIL: %s" % msg)


func _shot_policy(name: String) -> float:
	var img := root.get_texture().get_image()
	img.save_png(ProjectSettings.globalize_path("%s/%s.png" % [POLICY_OUT_DIR, name]))
	var sum := 0.0
	var n := 0
	for py in range(0, POLICY_H, 16):
		for px in range(0, POLICY_W, 16):
			sum += img.get_pixel(px, py).get_luminance()
			n += 1
	var luma := sum / maxf(float(n), 1.0)
	print("POLICY SHOT %s luma=%.4f" % [name, luma])
	return luma


func _preview_iters(view: FractalView) -> int:
	return int(view._sample_material.get_shader_parameter("max_iterations"))


func _wait_settled(view: FractalView, ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if view.state == FractalView.State.IDLE:
			return true
	return false


## ── fractal_zoom ────────────────────────────────────────────────────────
## F-FR2-1 probe: Julia perturbation vs Mandelbrot rebasing at deep zoom.
##
## Boots the real fractal_demo scene, drives the real FractalCamera to fixed
## deep-zoom targets, saves the displayed frame, then reads back the accumulated
## iteration data and compares it against a float64 CPU reference
## evaluated at the same pixel centers. Deviations beyond float32 boundary
## fuzz mean the perturbation path misrenders (glitch blobs).
##
## Output lines start with "FR2 " and PNGs land in res://tmp/fr2/.

func _run_fractal_zoom() -> void:
	await _boot_frames(2)

	var c := Vector2(JULIA_RE, JULIA_IM)
	# Repelling fixed point of z^2 + c: always on the Julia set boundary.
	var fp := (Vector2.ONE + _complex_sqrt(1.0 - 4.0 * c.x, -4.0 * c.y)) * 0.5
	# Preimage of the critical point: the orbit passes through ~0.
	var pc := _complex_sqrt(-c.x, -c.y)
	# Depth-3 preimage of the fixed point, principal branch each time.
	var p3 := fp
	for i in 3:
		var d := p3 - c
		p3 = _complex_sqrt(d.x, d.y)

	var ln10 := 2.302585092994046
	_targets = [
		["mandel_1e6", 0, -0.743643887037151, 0.131825904205330, 6.0 * ln10],
		["mandel_1e9", 0, -0.743643887037151, 0.131825904205330, 9.0 * ln10],
		["julia_fp_1e6", 1, fp.x, fp.y, 6.0 * ln10],
		["julia_fp_1e9", 1, fp.x, fp.y, 9.0 * ln10],
		["julia_fp_1e10", 1, fp.x, fp.y, 10.0 * ln10],
		["julia_pc_1e6", 1, pc.x, pc.y, 6.0 * ln10],
		["julia_pc_1e9", 1, pc.x, pc.y, 9.0 * ln10],
		["julia_pc_1e10", 1, pc.x, pc.y, 10.0 * ln10],
		["julia_p3fp_1e9", 1, p3.x, p3.y, 9.0 * ln10],
	]

	root.size = Vector2i(VIEW_W, VIEW_H)
	var demo: Node = load("res://scenes/fractal_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	root.size = Vector2i(VIEW_W, VIEW_H)

	var cam: FractalCamera = demo._camera
	var view: FractalView = demo._view
	view.resize(root.size)
	demo._autopilot.enabled = false
	view.aa_samples = 1

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tmp/fr2"))

	for target in _targets:
		await _run_fractal_target(cam, view, target)

	print("FR2 PROBE DONE")
	quit(0)


static func _f32(v: float) -> float:
	var p := PackedFloat32Array([v])
	return p[0]


static func _complex_sqrt(x: float, y: float) -> Vector2:
	var r := sqrt(x * x + y * y)
	return Vector2(
		sqrt(maxf((r + x) * 0.5, 0.0)),
		signf(y) * sqrt(maxf((r - x) * 0.5, 0.0))
	)


func _run_fractal_target(cam: FractalCamera, view: FractalView, target: Array) -> void:
	var tname: String = target[0]
	cam.fractal_type = target[1]
	cam.center_x = target[2]
	cam.center_y = target[3]
	cam.log_zoom = target[4]
	cam.target_log_zoom = target[4]
	cam.update_motion(1.0)
	view.invalidate_orbit()

	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if view.state == FractalView.State.IDLE:
			break
	if view.state != FractalView.State.IDLE:
		print("FR2 %s TIMEOUT state=%d" % [tname, view.state])

	var shot := root.get_texture().get_image()
	shot.save_png(ProjectSettings.globalize_path("res://tmp/fr2/%s.png" % tname))
	var data: Image = view._accum[view._current].get_texture().get_image()

	var iters: int = cam.iterations_full()
	var half := VIEW_BASE / cam.zoom()
	var metric := _compare_fractal(
		data, _f32(cam.center_x), _f32(cam.center_y), target[1], iters,
		VIEW_BASE * 2.0 * half * (float(VIEW_W) / float(VIEW_H)), 2.0 * half, tname
	)
	print("FR2 %s type=%d iters=%d total=%d cls_mismatch=%d big_mu=%d avg_dmu=%.4f" % [
		tname, target[1], iters, metric.total, metric.mismatch, metric.big_mu, metric.avg_dmu,
	])


func _compare_fractal(img: Image, seed_x: float, seed_y: float, ftype: int, iters: int,
		wsx: float, wsy: float, tname: String) -> Dictionary:
	var gx := 0
	var gy := 0
	for px in range(0, VIEW_W, SAMPLE_STEP):
		gx += 1
	for py in range(0, VIEW_H, SAMPLE_STEP):
		gy += 1
	var gpu_img := Image.create(gx, gy, false, Image.FORMAT_RGB8)
	var cpu_img := Image.create(gx, gy, false, Image.FORMAT_RGB8)
	var mask_img := Image.create(gx, gy, false, Image.FORMAT_RGB8)
	var dmu_img := Image.create(gx, gy, false, Image.FORMAT_RGB8)
	var total := 0
	var mismatch := 0
	var gpu_only := 0
	var cpu_only := 0
	var big_mu := 0
	var dmu_sum := 0.0
	var dmu_signed := 0.0
	var dmu_n := 0
	var iy := 0
	for py in range(0, VIEW_H, SAMPLE_STEP):
		var off_y := ((float(py) + 0.5) / float(VIEW_H) - 0.5) * wsy
		var ix := 0
		for px in range(0, VIEW_W, SAMPLE_STEP):
			var off_x := ((float(px) + 0.5) / float(VIEW_W) - 0.5) * wsx
			var ref := _fractal_reference(ftype, seed_x + off_x, seed_y + off_y, iters)
			var g := img.get_pixel(px, py)
			var gpu_escaped := g.a > 0.5
			total += 1
			var gpu_mu := (g.r * FractalView.MU_SPLIT + g.g) / maxf(g.a, 1e-4)
			gpu_img.set_pixel(ix, iy, _dbg_color(gpu_escaped, gpu_mu, iters))
			cpu_img.set_pixel(ix, iy, _dbg_color(ref.escaped, ref.mu, iters))
			var bad: bool = gpu_escaped != ref.escaped
			if bad:
				mismatch += 1
				if gpu_escaped:
					gpu_only += 1
				else:
					cpu_only += 1
				mask_img.set_pixel(ix, iy, Color(1.0, 0.0, 0.0))
			else:
				mask_img.set_pixel(ix, iy, Color(0.0, 1.0, 0.0))
				if ref.escaped:
					var d := absf(gpu_mu - ref.mu)
					var signed: float = gpu_mu - ref.mu
					dmu_sum += d
					dmu_signed += signed
					dmu_n += 1
					var t := clampf(absf(signed) / 200.0, 0.0, 1.0)
					dmu_img.set_pixel(ix, iy,
						Color(1.0 - t if signed < 0.0 else 0.0, 1.0 - t if signed > 0.0 else 0.0, 0.0))
					if d > 1.0:
						big_mu += 1
				else:
					dmu_img.set_pixel(ix, iy, Color(0.0, 0.0, 0.0))
			ix += 1
		iy += 1
	var base := ProjectSettings.globalize_path("res://tmp/fr2/%s" % tname)
	gpu_img.save_png(base + "_gpu.png")
	cpu_img.save_png(base + "_cpu.png")
	mask_img.save_png(base + "_mask.png")
	dmu_img.save_png(base + "_dmu.png")
	print("FR2 %s gpu_only=%d cpu_only=%d signed_dmu=%.3f" % [tname, gpu_only, cpu_only,
		dmu_signed / maxf(float(dmu_n), 1.0)])
	return {
		"total": total,
		"mismatch": mismatch,
		"big_mu": big_mu,
		"avg_dmu": dmu_sum / maxf(float(dmu_n), 1.0),
	}


func _dbg_color(escaped: bool, mu: float, iters: int) -> Color:
	if not escaped:
		return Color(0.0, 0.0, 0.0)
	var t := clampf(mu / float(iters), 0.0, 1.0)
	return Color(t, t, t)


func _fractal_reference(ftype: int, x0: float, y0: float, iters: int) -> Dictionary:
	var zx := 0.0
	var zy := 0.0
	var cx := x0
	var cy := y0
	if ftype == 1:
		zx = x0
		zy = y0
		cx = JULIA_RE
		cy = JULIA_IM
	var n := 0.0
	var escaped := false
	for i in iters:
		var t := zx * zx - zy * zy + cx
		zy = 2.0 * zx * zy + cy
		zx = t
		n += 1.0
		if zx * zx + zy * zy > BAILOUT2:
			escaped = true
			break
	var mu := float(iters)
	if escaped:
		var log_zn := log(zx * zx + zy * zy) * 0.5
		var nu := log(log_zn / 5.545177444479562) / 0.6931471805599453
		mu = n + 1.0 - nu
	return {"escaped": escaped, "mu": mu}


## ── grass ───────────────────────────────────────────────────────────────
## F-GRA-3 probe: does the grass blade fill (GrassRenderer.generate) run more
## than once at launch? Each generate() rebuilds all five LOD MultiMeshes, so
## sampling the identity of the first seeded LOD mesh every frame counts fills without
## touching the runtime path.
##
## seed=0  fresh settings (no persisted Density slider value)
## seed=1  persisted Density that differs from the tier density (0.7)
## seed=2  persisted Density equal to the tier density
##
## Log lines start with "GRA3 ".

func _run_grass() -> void:
	await _boot_frames(2)
	var seed_mode := 0
	var tier := GrassQualityProfile.Tier.MEDIUM
	var palette_seed := 0
	for arg in _extra:
		if arg.begins_with("seed="):
			seed_mode = int(arg.get_slice("=", 1))
		elif arg.begins_with("tier="):
			tier = clampi(int(arg.get_slice("=", 1)), 0, 3)
		elif arg.begins_with("palette="):
			palette_seed = clampi(int(arg.get_slice("=", 1)), 0, 3)
	var settings: Node = root.get_node("/root/UserSettings")
	settings.clear_sim("grass_demo")
	# SimMenu derives its persistence section from GameManager.current_demo;
	# without the real launch flow it stays empty and restore is disabled.
	root.get_node("/root/GameManager").current_demo = "grass_demo"
	root.get_node("/root/GameManager").set_setting("grass_quality_profile", tier)
	var expected_sun_elevation := 24.0
	var expected_sun_azimuth := 187.0
	settings.set_sim_value("grass_demo", "☀️ Sunlight/Sun elevation", expected_sun_elevation)
	settings.set_sim_value("grass_demo", "☀️ Sunlight/Sun azimuth", expected_sun_azimuth)
	if seed_mode == 1:
		settings.set_sim_value("grass_demo", DENSITY_KEY, 0.5)
	elif seed_mode == 2:
		settings.set_sim_value("grass_demo", DENSITY_KEY, TIER_DENSITY)
	if palette_seed == 3:
		settings.set_sim_value("grass_demo", "🎨 Grass Palette/Palette", 3)
		settings.set_sim_value("grass_demo", "🎨 Grass Palette/Base Color", Color(0.22, 0.1, 0.29))
		settings.set_sim_value("grass_demo", "🎨 Grass Palette/Color Gradient", 0.4)

	var demo: Node = load("res://scenes/grass_demo.tscn").instantiate()

	var last_lod_id := 0
	var generates := 0
	var frames: Array = []
	var densities: Array = []

	# The first fill runs inside _ready during add_child, before the first
	# awaitable frame, so sample synchronously here and then every frame.
	root.add_child(demo)
	var boot_sun_color: Color = demo.sun.light_color
	var boot_horizon: Color = demo.sky_material.get_shader_parameter("horizon_color")
	var ground_material: ShaderMaterial = demo.ground_mesh.material_override
	var profile: Dictionary = GrassQualityProfile.values(tier)
	_check(demo.grass.material.get_shader_parameter("cloud_shadow_texture") \
			== demo.cloudscape._shadow_viewport.get_texture() \
			and ground_material.get_shader_parameter("cloud_shadow_texture") \
			== demo.cloudscape._shadow_viewport.get_texture() \
			and (float(demo.cloudscape._shadow_material.get_shader_parameter("cloud_shadow_strength")) > 0.0) \
				== bool(profile.shadows) \
			and is_equal_approx(float(demo.cloudscape._shadow_material.get_shader_parameter("coverage")),
				demo.cloudscape._coverage),
		"GRA3: cloud shadows did not reach grass and ground at player boot")
	_check((demo.main_camera.cull_mask & OceanCloudscape.CLOUD_LAYER) == 0 \
			and demo.cloudscape._cloud_camera.cull_mask == OceanCloudscape.CLOUD_LAYER,
		"GRA3: cloud raymarch escaped into the player camera")
	demo._set_shadows(false)
	_check(is_zero_approx(float(demo.cloudscape._shadow_material.get_shader_parameter("cloud_shadow_strength"))),
		"GRA3: disabling shadows left cloud shadows active")
	demo._set_shadows(true)
	demo.cloudscape.set_enabled(false)
	_check(is_zero_approx(float(demo.cloudscape._shadow_material.get_shader_parameter("cloud_shadow_strength"))),
		"GRA3: disabling clouds left cloud shadows active")
	demo.cloudscape.set_enabled(true)
	demo._set_shadows(profile.shadows)
	var sun_direction: Vector3 = demo.sun.global_basis.z.normalized()
	var sky_direction: Vector3 = demo.sky_material.get_shader_parameter("sun_direction")
	var cloud_direction: Vector3 = demo.cloudscape._data_material.get_shader_parameter("sun_direction")
	_check(is_equal_approx(demo.sun_elevation, expected_sun_elevation) \
			and is_equal_approx(demo.sun_azimuth, expected_sun_azimuth) \
			and demo.sun.rotation_degrees.is_equal_approx(
				Vector3(-expected_sun_elevation, expected_sun_azimuth, 0.0)) \
			and (sun_direction - sky_direction).length() < 0.0001 \
			and (sun_direction - cloud_direction).length() < 0.0001,
		"GRA3: persisted sun position did not reach the light, sky and clouds")
	var sun_elevation_slider: HSlider = demo.menu._entries["☀️ Sunlight/Sun elevation"].node
	var sun_azimuth_slider: HSlider = demo.menu._entries["☀️ Sunlight/Sun azimuth"].node
	sun_elevation_slider.value = 42.0
	sun_azimuth_slider.value = 260.0
	_check(demo.sun.light_color != boot_sun_color \
			and demo.sky_material.get_shader_parameter("horizon_color") != boot_horizon,
		"GRA3: changing sun elevation did not update the daylight palette")
	sun_direction = demo.sun.global_basis.z.normalized()
	sky_direction = demo.sky_material.get_shader_parameter("sun_direction")
	cloud_direction = demo.cloudscape._data_material.get_shader_parameter("sun_direction")
	_check(is_equal_approx(demo.sun_elevation, 42.0) \
			and is_equal_approx(demo.sun_azimuth, 260.0) \
			and is_equal_approx(float(settings.get_sim_value(
				"grass_demo", "☀️ Sunlight/Sun elevation", -1.0)), 42.0) \
			and is_equal_approx(float(settings.get_sim_value(
				"grass_demo", "☀️ Sunlight/Sun azimuth", -1.0)), 260.0) \
			and (sun_direction - sky_direction).length() < 0.0001 \
			and (sun_direction - cloud_direction).length() < 0.0001,
		"GRA3: sun sliders did not update and persist the position across renderers")
	_check(demo.grass.near_detail == profile.near_detail \
			and demo.grass.shadows_enabled == profile.shadows \
			and demo.sun.shadow_enabled == profile.shadows \
			and (seed_mode != 0 or is_equal_approx(demo.grass.density, profile.density)),
		"GRA3: quality tier %d did not reach the player boot path" % tier)
	var expected_palette: int = 3 if palette_seed == 3 else demo.DEFAULT_PALETTE
	var expected_base: Color = Color(0.22, 0.1, 0.29) if palette_seed == 3 \
		else demo.COLOR_PALETTES[demo.DEFAULT_PALETTE].base
	var expected_gradient := 0.4 if palette_seed == 3 else 0.0
	_check(demo.grass.demo_stage == 3 \
			and demo._palette_index == expected_palette \
			and demo._palette_option.selected == expected_palette \
			and demo.grass.material.get_shader_parameter("base_color") == expected_base \
			and is_equal_approx(demo.grass.material.get_shader_parameter("chromatic_strength"), expected_gradient) \
			and demo.ground_mesh.material_override.get_shader_parameter("clump_noise") != null,
		"GRA3: grass palette or ground variation missing at player boot")
	demo.apply_look(0)
	demo._palette_action.pressed.emit()
	var palette_caption := demo._palette_action.find_child("ActionCaption", true, false) as Label
	_check(demo._palette_index == 1 and palette_caption.text == "Meadow" \
			and settings.get_sim_value("grass_demo", "🎨 Grass Palette/Palette", -1) == 1 \
			and demo.grass.material.get_shader_parameter("base_color") == demo.COLOR_PALETTES[1].base \
			and demo.grass.material.get_shader_parameter("plume_color") == demo.COLOR_PALETTES[1].plume \
			and demo.ground_mesh.material_override.get_shader_parameter("moss_color") == demo.COLOR_PALETTES[1].moss,
		"GRA3: palette action did not recolor the whole field")
	var custom_ground := Color(0.2, 0.3, 0.1)
	var ground_picker: ColorPickerButton = demo._palette_pickers["straw"]
	ground_picker.color = custom_ground
	ground_picker.color_changed.emit(custom_ground)
	demo._chromatic_slider.value = 0.35
	_check(demo.ground_mesh.material_override.get_shader_parameter("straw_color") == custom_ground \
			and settings.get_sim_value("grass_demo", "🎨 Grass Palette/Ground Light", null) == custom_ground \
			and is_equal_approx(demo.grass.material.get_shader_parameter("chromatic_strength"), 0.35),
		"GRA3: custom palette controls did not update and persist")
	demo.apply_look(3)
	_check(is_equal_approx(demo.grass.material.get_shader_parameter("chromatic_strength"), 0.7) \
			and is_equal_approx(demo.ground_mesh.material_override.get_shader_parameter("chromatic_strength"), 0.7),
		"GRA3: Prism shader colors did not reach grass and ground")
	demo._palette_action.pressed.emit()
	demo._palette_action.pressed.emit()
	_check(demo._palette_index == 0 and palette_caption.text == "Pampas" \
			and settings.get_sim_value("grass_demo", "🎨 Grass Palette/Palette", -1) == 0,
		"GRA3: palette action did not wrap to Pampas")
	demo._on_stage_selected(2)
	var wind_slider: HSlider = demo.menu._entries["🌿 Grass Properties/Wind Speed"].node
	wind_slider.value = 2.5
	_check(is_equal_approx(demo.grass.wind_speed, 2.5) \
			and is_equal_approx(demo.grass.material.get_shader_parameter("wind_speed"), 2.5) \
			and demo.grass.material.get_shader_parameter("demo_stage") == 2,
		"GRA3: Wind Speed slider did not reach the shader at the Pampas step")
	wind_slider.value = 1.0
	demo._on_stage_selected(3)
	demo.apply_preset(1)
	demo._wind_preset_action.pressed.emit()
	var wind_caption := demo._wind_preset_action.find_child("ActionCaption", true, false) as Label
	_check(is_equal_approx(demo.grass.wind_speed, 2.5) \
			and is_equal_approx(demo.grass.wind_direction_degrees, 70.0) \
			and is_equal_approx(demo.grass.gustiness, 0.85) \
			and wind_caption.text == "Gusty",
		"GRA3: wind preset action did not advance and update the field")
	demo._wind_preset_action.pressed.emit()
	demo._wind_preset_action.pressed.emit()
	_check(wind_caption.text == "Calm" and is_zero_approx(demo.grass.wind_speed),
		"GRA3: wind preset action did not wrap to Calm")
	demo.apply_preset(1)
	var gust_button: Button
	for button in demo.menu._actions:
		var caption := button.find_child("ActionCaption", true, false) as Label
		if caption != null and caption.text == "Gust":
			gust_button = button
	_check(gust_button != null, "GRA3: Gust action missing")
	if gust_button != null:
		gust_button.pressed.emit()
	_check(is_zero_approx(demo.grass._gust_age) and is_equal_approx(demo.grass._gust_strength, 1.0),
		"GRA3: Gust action did not trigger the runtime")
	_check(is_zero_approx(demo.grass._gust_pulse), "GRA3: gust starts with an instant pulse")
	var gust_origin: Vector2 = demo.grass.material.get_shader_parameter("gust_origin")
	var gust_direction: Vector2 = demo.grass.material.get_shader_parameter("gust_direction")
	var gust_distance := (Vector2(demo.orbit_cam.target.x, demo.orbit_cam.target.z) - gust_origin).dot(gust_direction)
	var arrival: float = gust_distance / demo.grass._gust_speed
	var peak_age: float = (gust_distance + 60.0) / demo.grass._gust_speed
	_check(arrival < 2.25 and peak_age < 3.6, "GRA3: Gust action arrives too late in the visible field")
	print("GRA3 GUST BUTTON arrival=%.3fs peak=%.3fs" % [arrival, peak_age])
	demo.grass.tick(0.03, demo.orbit_cam.target, demo.orbit_cam.get_camera().global_position)
	var early_pulse: float = demo.grass._gust_pulse
	demo.grass.tick(0.12, demo.orbit_cam.target, demo.orbit_cam.get_camera().global_position)
	_check(early_pulse > 0.0 and early_pulse < demo.grass._gust_pulse,
		"GRA3: gust does not build gradually")
	_check_grass_gust_coverage(demo.grass)
	demo.grass.tick(demo.grass._gust_duration, demo.orbit_cam.target,
		demo.orbit_cam.get_camera().global_position)
	_check(is_zero_approx(demo.grass._gust_pulse) and demo.grass._gust_age < 0.0 \
			and float(demo.grass.material.get_shader_parameter("gust_age")) < 0.0 \
			and is_zero_approx(float(demo.grass.material.get_shader_parameter("gust_pulse"))),
		"GRA3: expired gust left active shader state")
	_check_grass_deformation()
	var post_fx_rect: ColorRect = demo._post_fx_rect
	_check(post_fx_rect != null and not post_fx_rect.visible \
			and int(demo._post_fx_material.get_shader_parameter("filter_mode")) == 0,
		"GRA3: post filter is not off at boot")
	demo.set_capture_params({"filter": 1})
	_check(post_fx_rect.visible \
			and int(demo._post_fx_material.get_shader_parameter("filter_mode")) == 1 \
			and int(settings.get_sim_value("grass_demo", "🎞 Filters/Filter", -1)) == 1,
		"GRA3: filter capture param did not enable and persist Obra Dinn")
	demo.set_capture_params({"filter": 0})
	_check(not post_fx_rect.visible \
			and int(settings.get_sim_value("grass_demo", "🎞 Filters/Filter", -1)) == 0,
		"GRA3: filter capture param did not switch back to Off")
	if not demo.grass._lod_variants.is_empty():
		generates += 1
		frames.append(-1)
		densities.append(demo.grass.density)
		last_lod_id = (demo.grass._lod_variants[0][0] as MultiMesh).get_instance_id()
		demo.grass.set_demo_stage(0)
		var stage_kept_layout := (demo.grass._lod_variants[0][0] as MultiMesh).get_instance_id() == last_lod_id
		demo.grass.set_demo_stage(3)
		_check(stage_kept_layout, "GRA3: changing the learning step rebuilt grass instances")

	for frame in GRASS_SAMPLE_FRAMES:
		await process_frame
		var grass: Node = demo.grass
		if grass == null:
			continue
		var variants: Array = grass._lod_variants
		if variants.is_empty():
			continue
		var id: int = (variants[0][0] as MultiMesh).get_instance_id()
		if id != last_lod_id:
			generates += 1
			frames.append(frame)
			densities.append(grass.density)
			last_lod_id = id

	var collision_shape: HeightMapShape3D = demo.get_node("Ground/CollisionShape3D").shape
	var collision_image := GRASS_HEIGHTMAP.noise.get_seamless_image(
		collision_shape.map_width, collision_shape.map_depth)
	collision_image.convert(Image.FORMAT_RF)
	var collision_source := collision_image.get_data().to_float32_array()
	var collision_state: PhysicsDirectSpaceState3D = demo.get_world_3d().direct_space_state
	for sample in [Vector2i(192, 192), Vector2i(256, 256),
			Vector2i(320, 320), Vector2i(192, 320)]:
		var world_x := float(sample.x) - float(collision_shape.map_width - 1) * 0.5
		var world_z := float(sample.y) - float(collision_shape.map_depth - 1) * 0.5
		var query := PhysicsRayQueryParameters3D.create(
			Vector3(world_x, 10.0, world_z), Vector3(world_x, -10.0, world_z))
		var hit: Dictionary = collision_state.intersect_ray(query)
		var source_x: int = posmod(sample.x - (collision_shape.map_width >> 1),
			collision_shape.map_width)
		var source_z: int = posmod(sample.y - (collision_shape.map_depth >> 1),
			collision_shape.map_depth)
		var expected_height: float = (collision_source[
			source_x + source_z * collision_shape.map_width]
			- 0.5) * demo.config.heightmap_scale_m
		var collision_matches := not hit.is_empty() \
				and absf(hit.position.y - expected_height) <= 0.01
		_check(collision_matches,
			"GRA3: collision height is misaligned at map sample %s" % sample)
		if not collision_matches:
			break

	var first_variant: Array = demo.grass._lod_variants[0]
	var lod_ordered := true
	var lod_counts: Array[int] = []
	for lod_index in first_variant.size():
		var lod: MultiMesh = first_variant[lod_index]
		lod_counts.append(lod.instance_count)
		if lod_index > 0 and lod.instance_count > lod_counts[lod_index - 1]:
			lod_ordered = false
	for lod_index in range(1, first_variant.size()):
		var fine_lod: MultiMesh = first_variant[lod_index - 1]
		var coarse_lod: MultiMesh = first_variant[lod_index]
		if coarse_lod.instance_count == 0:
			continue
		for sample_index in [0, coarse_lod.instance_count - 1]:
			if not coarse_lod.get_instance_transform(sample_index).origin \
					.is_equal_approx(fine_lod.get_instance_transform(sample_index).origin):
				lod_ordered = false
	_check(lod_ordered and lod_counts[0] >= lod_counts[1] and lod_counts[1] >= lod_counts[2] \
			and lod_counts[2] >= lod_counts[3] and lod_counts[3] >= lod_counts[4],
		"GRA3: LOD levels are not graded subsets of one layout")
	var first_tile: MultiMeshInstance3D = demo.grass._tiles[0][0]
	_check(first_tile.custom_aabb.position.x <= -9.0 \
			and first_tile.custom_aabb.position.z <= -9.0 \
			and first_tile.custom_aabb.position.y <= -3.5 \
			and first_tile.custom_aabb.size.y >= 9.0,
		"GRA3: grass tile bounds do not cover maximum wind displacement")
	var shadow_source: MultiMesh = demo.grass._lod_variants[
		demo.grass._variant_for_tile(first_tile)][2]
	var expected_shadow: Transform3D = shadow_source.get_instance_transform(0)
	expected_shadow.origin += demo.grass._tiles[0][1]
	var baked_shadow: Transform3D = demo.grass._shadow_instance.multimesh.get_instance_transform(0)
	_check(baked_shadow.origin.is_equal_approx(expected_shadow.origin),
		"GRA3: shadow proxy transforms do not match their tile source")

	for profile_tier in range(4):
		demo.set_quality_profile(profile_tier)
		var tier_values: Dictionary = GrassQualityProfile.values(profile_tier)
		first_tile = demo.grass._tiles[0][0]
		var tier_matches: bool = is_equal_approx(demo.grass.density, tier_values.density) \
				and is_equal_approx(demo.grass.config.map_radius_m, tier_values.map_radius_m) \
				and demo.grass.near_detail == tier_values.near_detail \
				and demo.grass.shadows_enabled == tier_values.shadows \
				and demo.sun.shadow_enabled == tier_values.shadows \
				and (float(demo.cloudscape._shadow_material.get_shader_parameter("cloud_shadow_strength")) > 0.0) \
					== bool(tier_values.shadows) \
				and is_equal_approx(demo.shadow_distance_m,
					tier_values.shadow_distance_m) \
				and is_equal_approx(demo.sun.directional_shadow_max_distance,
					tier_values.shadow_distance_m)
		var expected_casting := GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY \
			if tier_values.shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var shadow_instance: MultiMeshInstance3D = demo.grass._shadow_instance
		tier_matches = tier_matches and shadow_instance.cast_shadow == expected_casting \
			and shadow_instance.multimesh.instance_count < first_tile.multimesh.instance_count \
				* demo.grass._tiles.size()
		for tile_data in demo.grass._tiles:
			if tile_data[0].cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
				tier_matches = false
				break
		_check(tier_matches, "GRA3: live quality switch failed at tier %d" % profile_tier)
		if not tier_matches:
			break
	var shadow_distance_slider: HSlider = demo.menu._entries["⚙️ Rendering/Shadow distance"].node
	shadow_distance_slider.value = 53.0
	_check(is_equal_approx(demo.shadow_distance_m, 53.0) \
			and is_equal_approx(demo.sun.directional_shadow_max_distance, 53.0),
		"GRA3: shadow distance slider did not update the light")

	if _failures > 0:
		printerr("GRA3 PROBE FAIL: %d check(s)" % _failures)
		quit(1)
		return
	print("GRA3 PROBE DONE seed=%d tier=%d generates=%d frames=%s densities=%s final_density=%.3f near_detail=%s" % [
		seed_mode, tier, generates, str(frames), str(densities), demo.grass.density,
		str(demo.grass.near_detail)])
	quit(0)


func _check_grass_gust_coverage(grass: GrassRenderer) -> void:
	var original_direction := grass.wind_direction_degrees
	var checked := 0
	for degrees in [0.0, 35.0, 90.0, 135.0, 180.0, 225.0, 270.0, 315.0]:
		grass.set_wind_direction(degrees)
		grass.add_gust(4.0, Vector3(127.0, 0.0, -63.0))
		var direction: Vector2 = grass.material.get_shader_parameter("gust_direction")
		var origin: Vector2 = grass.material.get_shader_parameter("gust_origin")
		var half := grass.config.tile_size_m * 0.5
		for data in grass._tiles:
			var position: Vector3 = data[0].global_position
			for corner in [Vector2(-half, -half), Vector2(half, -half),
					Vector2(-half, half), Vector2(half, half)]:
				var distance: float = (Vector2(position.x, position.z) + corner - origin).dot(direction)
				var peak_age: float = (distance + 60.0) / grass._gust_speed
				_check(distance >= 8.99 and peak_age >= 0.15 \
						and (distance + 190.0) / grass._gust_speed <= grass._gust_release_start + 0.001 \
						and (distance + 275.0) / grass._gust_speed <= grass._gust_duration + 0.001,
					"GRA3: gust missed a tile corner or expired before its recoil")
				checked += 1
	grass.set_wind_direction(original_direction)
	print("GRA3 GUST coverage_corners=%d directions=8" % checked)


func _check_grass_deformation() -> void:
	var rd := RenderingServer.create_local_rendering_device()
	if rd == null:
		print("GRA3 DEFORMATION SKIP renderer has no GPU device")
		return
	var shader_text := FileAccess.get_file_as_string("res://shaders/grass/grass.gdshader")
	var functions := shader_text.substr(shader_text.find("mat3 rotate_y"))
	functions = functions.substr(0, functions.find("void vertex()"))
	var source := RDShaderSource.new()
	source.source_compute = """#version 450
layout(local_size_x = 64) in;
layout(set = 0, binding = 0, std430) readonly buffer Inputs { vec4 inputs[]; };
layout(set = 0, binding = 1, std430) writeonly buffer Results { vec4 results[]; };
layout(push_constant, std430) uniform Params { uint count; } params;
""" + functions + """
void main() {
	uint id = gl_GlobalInvocationID.x;
	if (id >= params.count) { return; }
	vec4 vertex = inputs[id * 4];
	vec4 root = inputs[id * 4 + 1];
	vec4 curve = inputs[id * 4 + 2];
	vec4 part_bend = inputs[id * 4 + 3];
	float head = float(part_bend.x == 1.0);
	float pampas = float(part_bend.x > 0.0);
	mat3 rest = rotate_y(0.61) * mat3(vec3(0.83,0,0), vec3(0,1.37,0), vec3(0,0,1));
	vec3 position = rest * vertex.xyz;
	if (head > 0.5) {
		vec3 pivot = rest * vec3(0.71 * 0.38, 1.1, 0.71 * 0.38);
		position = pivot + rotate_y(0.3) * (position - pivot) * 1.2;
	}
	mat3 normal_rotation;
	vec3 bent = bend_tuft_vertex(position, root, curve, vertex.w, pampas, head,
		1.0, rest, part_bend.zw, normal_rotation);
	float distance = 9.0 + float(id) * 0.25;
	vec2 peak = gust_envelope(distance, (distance + 60.0) / 200.0, 200.0);
	results[id] = vec4(bent, abs(peak.x - 1.0) + abs(peak.y));
}
"""
	var spirv := rd.shader_compile_spirv_from_source(source)
	_check(spirv.compile_error_compute.is_empty(), "GRA3: deformation shader: " + spirv.compile_error_compute)
	if not spirv.compile_error_compute.is_empty():
		rd.free()
		return
	var cases: Array = []
	var input := PackedFloat32Array()
	var builder := preload("res://scripts/grass/grass_multimesh_builder.gd")
	for detailed in [false, true]:
		var arrays: Array = builder.make_tuft_mesh(detailed).surface_get_arrays(0)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
		var roots: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM0]
		var curves: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM1]
		for bend in [Vector2.ZERO, Vector2(-0.18, 0.04), Vector2(0.5, -0.05), Vector2(0.86, 0.6), Vector2(1.17, 0.77)]:
			cases.append([arrays, input.size() / 16, bend])
			for index in vertices.size():
				var kind := floorf(uv[index].x * 0.5)
				input.append_array(PackedFloat32Array([vertices[index].x, vertices[index].y,
					vertices[index].z, uv[index].y if kind == 0.0 else uv[index].y / 0.75]))
				for metadata in [roots, curves]:
					for channel in 4:
						input.append(metadata[index * 4 + channel])
				input.append_array(PackedFloat32Array([kind, 1.0, bend.x, bend.y]))
	var count := input.size() / 16
	var shader := rd.shader_create_from_spirv(spirv)
	var pipeline := rd.compute_pipeline_create(shader)
	var input_buffer := rd.storage_buffer_create(input.size() * 4, input.to_byte_array())
	var output_buffer := rd.storage_buffer_create(count * 16)
	var uniforms: Array[RDUniform] = []
	for binding in 2:
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		uniform.binding = binding
		uniform.add_id(input_buffer if binding == 0 else output_buffer)
		uniforms.append(uniform)
	var uniform_set := rd.uniform_set_create(uniforms, shader, 0)
	var compute := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute, pipeline)
	rd.compute_list_bind_uniform_set(compute, uniform_set, 0)
	var push_constants := PackedInt32Array([count]).to_byte_array()
	rd.compute_list_set_push_constant(compute, push_constants, push_constants.size())
	rd.compute_list_dispatch(compute, ceili(float(count) / 64.0), 1, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()
	var output := rd.buffer_get_data(output_buffer).to_float32_array()
	var rest := Basis(Vector3.UP, 0.61) * Basis.from_scale(Vector3(0.83, 1.37, 1.0))
	var max_error := 0.0
	var max_joint_gap := 0.0
	var segments := 0
	for sample in cases:
		var arrays: Array = sample[0]
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var positions := PackedVector3Array()
		var rest_positions := PackedVector3Array()
		var stalk_tip := Vector3.ZERO
		for index in vertices.size():
			var offset := (int(sample[1]) + index) * 4
			positions.append(Vector3(output[offset], output[offset + 1], output[offset + 2]))
			_check(absf(output[offset + 3]) < 0.000001, "GRA3: gust envelope regression")
			var position := rest * vertices[index]
			if uv[index].x >= 2.0 and uv[index].x <= 3.0:
				var pivot := rest * Vector3(0.71 * 0.38, 1.1, 0.71 * 0.38)
				position = pivot + Basis(Vector3.UP, 0.3) * (position - pivot) * 1.2
			rest_positions.append(position)
			if sample[2] == Vector2.ZERO:
				_check(position.distance_to(positions[index]) < 0.000002,
					"GRA3: deformation changes the resting tuft")
		for triangle in range(0, indices.size(), 6):
			var a := indices[triangle]
			var b := indices[triangle + 1]
			var c := indices[triangle + 2]
			var d := indices[triangle + 5]
			var rest_length := ((rest_positions[c] + rest_positions[d]) * 0.5).distance_to(
				(rest_positions[a] + rest_positions[b]) * 0.5)
			var bent_length := ((positions[c] + positions[d]) * 0.5).distance_to(
				(positions[a] + positions[b]) * 0.5)
			max_error = maxf(max_error, absf(bent_length / rest_length - 1.0))
			segments += 1
			if uv[c].x >= 4.0 and is_equal_approx(uv[c].y, 0.75):
				stalk_tip = (positions[c] + positions[d]) * 0.5
			if uv[a].x == 2.0 and is_equal_approx(uv[a].y, 0.75):
				max_joint_gap = maxf(max_joint_gap, stalk_tip.distance_to((positions[a] + positions[b]) * 0.5))
	_check(max_error < 0.00001, "GRA3: wind stretches grass segments: %.8f" % max_error)
	_check(max_joint_gap < 0.000002, "GRA3: wind detaches plume from stalk: %.8f" % max_joint_gap)
	print("GRA3 DEFORMATION segments=%d max_relative_length_error=%.8f max_joint_gap=%.8f flutter_residue=0" % [segments, max_error, max_joint_gap])
	for resource in [uniform_set, pipeline, shader, input_buffer, output_buffer]:
		rd.free_rid(resource)
	rd.free()


func _run_planet_shape() -> void:
	await _boot_frames(2)
	var settings := root.get_node("/root/UserSettings")
	var manager := root.get_node("/root/GameManager")
	var section := "sim.planet_demo"
	var saved: Dictionary = {}
	if settings._config.has_section(section):
		for key in settings._config.get_section_keys(section):
			saved[key] = settings._config.get_value(section, key)
	var quality_saved: Variant = manager.get_setting("planet_quality_profile", 0)
	manager.current_demo = "planet_demo"
	manager.set_setting("planet_quality_profile", PlanetQualityProfile.Tier.LOW)
	settings.clear_sim("planet_demo")
	settings.set_sim_value("planet_demo", "Shape/Preset", 4)
	settings.set_sim_value("planet_demo", "Shape/Seed", 0)
	var demo := (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	var config: PlanetConfig = demo.generator.config
	_check(demo.capture_ready() and demo.menu._entries["Shape/Preset"].node.selected == 4
			and demo.generator.generated_error == "",
		"planet_shape: Exposed Core did not boot and generate through the scene path")
	_check(config.reference_radius_m >= 4.0 and config.reference_radius_m <= 120.0
			and config.opening_count >= 1 and config.opening_count <= 8
			and config.opening_style == PlanetConfig.OpeningStyle.SHATTERED_SHELL
			and config.opening_count == 7 and is_equal_approx(config.fragment_separation_ratio, 0.18)
			and demo.generator.generated_terrain_style == PlanetConfig.TerrainStyle.CONTINENTAL
			and demo.generator.generated_opening_style == PlanetConfig.OpeningStyle.SHATTERED_SHELL
			and is_equal_approx(float(demo.view.surface.get_shader_parameter("core_fraction")),
				config.core_fraction)
			and float(demo.view.surface.get_shader_parameter("core_emission")) > 0.0,
		"planet_shape: preset config or core material values were not initialized")
	_check(bool(demo.view.surface.get_shader_parameter("interior_enabled"))
			and bool(demo.view.atmosphere.get_shader_parameter("interior_enabled"))
			and demo.view.environment.glow_enabled,
		"planet_shape: interior and atmosphere effects were not enabled by runtime boot")
	var intact_air: Vector3 = Vector3(
		pow(400.0 / demo._atmosphere.wavelengths_nm.x, 4.0),
		pow(400.0 / demo._atmosphere.wavelengths_nm.y, 4.0),
		pow(400.0 / demo._atmosphere.wavelengths_nm.z, 4.0)
	) * demo._atmosphere.scattering_strength
	var broken_air: Vector3 = demo.view.atmosphere.get_shader_parameter("scattering_coefficients")
	_check(broken_air.length() < intact_air.length() * 0.06
			and is_equal_approx(demo._atmosphere.fragmentation_strength, config.opening_strength),
		"planet_shape: shattered shell boot retained a dense spherical atmosphere")
	var shell_field := await _planet_shape_read(demo.generator)
	var shape_data: PackedFloat32Array = demo.generator._request.shape_data.to_float32_array()
	var sites: Array[Vector3] = []
	for site_index in config.opening_count:
		var offset := (2 + site_index * 2) * 4
		sites.append(Vector3(shape_data[offset], shape_data[offset + 1],
			shape_data[offset + 2]).normalized())
	var shell_radius: float = demo.generator.generated_radius
	_check(_planet_field_at(shell_field, demo.generator, Vector3.ZERO) < 0.0
			and _planet_field_at(shell_field, demo.generator, sites[0] * shell_radius * 0.65) > 0.0,
		"planet_shape: shattered shell did not preserve the core and open its forward cavity")
	var seam_air_count := 0
	for first in sites.size():
		for second in range(first + 1, sites.size()):
			var seam_dir := (sites[first] + sites[second]).normalized()
			if seam_dir.dot(sites[0]) > 0.55:
				continue
			var first_dot := seam_dir.dot(sites[first])
			var second_dot := seam_dir.dot(sites[second])
			var top_dot := -INF
			var next_dot := -INF
			var top_index := -1
			var next_index := -1
			for site_index in sites.size():
				var score := seam_dir.dot(sites[site_index])
				if score > top_dot:
					next_dot = top_dot
					next_index = top_index
					top_dot = score
					top_index = site_index
				elif score > next_dot:
					next_dot = score
					next_index = site_index
			if [top_index, next_index].has(first) and [top_index, next_index].has(second) \
					and is_equal_approx(first_dot, second_dot):
				if _planet_field_at(shell_field, demo.generator, seam_dir * shell_radius * 0.85) > 0.0:
					seam_air_count += 1
					if seam_air_count >= 2:
						break
		if seam_air_count >= 2:
			break
	_check(seam_air_count >= 2,
		"planet_shape: shell regions had no separated side/back seams from their site axes")
	var belt_axis := Vector3(shape_data[113], shape_data[114], shape_data[115]).normalized()
	var belt_tangent := belt_axis.cross(Vector3.FORWARD).normalized()
	var belt_bitangent := belt_axis.cross(belt_tangent).normalized()
	for index in 16:
		var angle := TAU * float(index) / 16.0
		var direction := belt_tangent * cos(angle) + belt_bitangent * sin(angle)
		_check(_planet_field_at(shell_field, demo.generator, direction * shell_radius * 0.85) > 0.0,
			"planet_shape: shattered shell belt did not remain open around the entire planet")
	var sliders: Dictionary = demo._menu_builder._sliders
	var structure: OptionButton = demo._menu_builder._options["opening_style"]
	structure.select(PlanetConfig.OpeningStyle.CAVITIES)
	structure.emit_signal("item_selected", PlanetConfig.OpeningStyle.CAVITIES)
	demo._menu_builder._sliders["opening_count"].value = 3.0
	await _planet_shape_scene_wait(demo, 30000)
	_check(demo.generator.generated_opening_style == PlanetConfig.OpeningStyle.CAVITIES,
		"planet_shape: legacy capsule checks did not switch to CAVITIES mode")
	var cavity_air: Vector3 = demo.view.atmosphere.get_shader_parameter("scattering_coefficients")
	_check(cavity_air.is_equal_approx(intact_air)
			and is_zero_approx(demo._atmosphere.fragmentation_strength),
		"planet_shape: cavity mode did not restore its atmosphere")
	sliders["radius"].value = 23.0
	_check(is_equal_approx(demo.generator.radius, 23.0),
		"planet_shape: radius slider did not reach generator")
	for entry in [["seed", "seed", 24680], ["opening_strength", "opening_strength", 0.9],
			["core_fraction", "core_fraction", 0.3], ["continent_strength", "continent_strength", 0.35],
			["mountain_strength", "mountain_strength", 1.2], ["warp_strength", "warp_strength", 0.4],
			["opening_count", "opening_count", 5]]:
		var slider: HSlider = sliders[entry[0]]
		slider.value = float(entry[2])
		_check(is_equal_approx(float(config.get(entry[1])), slider.value),
			"planet_shape: %s slider did not reach generator config" % entry[0])
	sliders["core_emission"].value = 4.0
	_check(is_equal_approx(float(demo.get("core_emission")), 4.0)
			and is_equal_approx(float(demo.view.surface.get_shader_parameter("core_emission")), 4.0),
		"planet_shape: core emission slider did not reach the surface material")
	sliders["seed"].value = 0.0
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(is_equal_approx(float(demo.view.surface.get_shader_parameter("core_fraction")),
		config.core_fraction), "planet_shape: core fraction slider did not reach surface material")
	for entry in [["seed", 0.0], ["opening_strength", 0.8], ["opening_count", 3.0],
			["continent_strength", 0.3], ["mountain_strength", 1.1], ["warp_strength", 0.25],
			["core_fraction", 0.32]]:
		sliders[entry[0]].value = entry[1]
	demo.queue_regen()
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	var fields: Array[PackedFloat32Array] = []
	var generation_ms: Array[float] = []
	var triangles_64 := 0
	for radius in [4.0, 23.0, 120.0]:
		sliders["radius"].value = radius
		demo.generator.resolution = 64
		demo.queue_regen()
		await _planet_shape_scene_wait(demo, 30000)
		_check(demo.generator.generated_error == "" and demo.generator.generated_radius == radius,
			"planet_shape: generation error or wrong radius at %.1f" % radius)
		generation_ms.append(demo.generator.last_generate_ms)
		fields.append(await _planet_shape_read(demo.generator))
		if radius == 23.0:
			triangles_64 = demo.generator.triangle_count
			var mesh: ArrayMesh = demo.planet_mesh.mesh
			var vertices: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			var normals: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_NORMAL]
			var bounds := AABB()
			for i in vertices.size():
				_check(vertices[i].is_finite() and normals[i].is_finite(),
					"planet_shape: non-finite mesh vertex or normal")
				if i == 0:
					bounds = AABB(vertices[i], Vector3.ZERO)
				else:
					bounds = bounds.expand(vertices[i])
			_check(vertices.size() > 0 and bounds.position.x >= -demo.generator.generated_world_size * 0.5
					and bounds.position.y >= -demo.generator.generated_world_size * 0.5
					and bounds.position.z >= -demo.generator.generated_world_size * 0.5
					and bounds.end.x <= demo.generator.generated_world_size * 0.5
					and bounds.end.y <= demo.generator.generated_world_size * 0.5
					and bounds.end.z <= demo.generator.generated_world_size * 0.5,
				"planet_shape: mesh bounds exceeded generated world size")
	var max_scale_error := 0.0
	for i in fields[0].size():
		var base := fields[0][i] / 4.0
		max_scale_error = maxf(max_scale_error, absf(base - fields[1][i] / 23.0))
		max_scale_error = maxf(max_scale_error, absf(base - fields[2][i] / 120.0))
	_check(max_scale_error <= 0.0001,
		"planet_shape: normalized density changed with radius (max error %.7f)" % max_scale_error)
	var same_seed := await _planet_shape_read_after_regen(demo, 23.0, 64, 0, 0.8)
	var repeat_delta := 0.0
	for i in fields[1].size():
		repeat_delta = maxf(repeat_delta, absf(fields[1][i] - same_seed[i]))
	_check(repeat_delta == 0.0, "planet_shape: same seed changed the density field")
	var different_seed := await _planet_shape_read_after_regen(demo, 23.0, 64, 1, 0.8)
	var seed_delta := 0.0
	for i in fields[1].size():
		seed_delta = maxf(seed_delta, absf(fields[1][i] - different_seed[i]))
	_check(seed_delta > 0.0001, "planet_shape: changing seed did not change the density field")
	var closed := await _planet_shape_read_after_regen(demo, 23.0, 64, 0, 0.0)
	var center := int(64 / 2) * 64 * 64 + int(64 / 2) * 64 + int(64 / 2)
	var opening_pos := Vector3(0.18, 0.34, 0.93).normalized() * 0.65 * 23.0
	var box: float = demo.generator.generated_world_size
	var coord := Vector3i(roundi((opening_pos.x / box + 0.5) * 63.0),
		roundi((opening_pos.y / box + 0.5) * 63.0),
		roundi((opening_pos.z / box + 0.5) * 63.0))
	var opening_index := coord.z * 64 * 64 + coord.y * 64 + coord.x
	_check(closed[center] < 0.0 and closed[opening_index] < 0.0,
		"planet_shape: protected core or closed opening was not solid")
	var opened := await _planet_shape_read_after_regen(demo, 23.0, 64, 0, 0.8)
	_check(opened[center] < 0.0 and opened[opening_index] > 0.0,
		"planet_shape: opening did not expose air through the shell while preserving the core")
	demo.generator.resolution = 96
	var triangles_96 := 0
	var ms96 := 0.0
	await _planet_shape_read_after_regen(demo, 23.0, 96, 0, 0.8)
	triangles_96 = demo.generator.triangle_count
	ms96 = demo.generator.last_generate_ms
	_check(demo.generator.generated_resolution == 96 and demo.generator.last_generate_ms > 0.0,
		"planet_shape: 96³ generation did not complete")
	config.triangle_budget_per_cell = 0.1
	demo.generator.resolution = 64
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	_check(not demo.generator.generated_error.is_empty() and demo.generator.triangle_count == 0
			and demo.planet_mesh.mesh == null,
		"planet_shape: triangle overflow returned a clipped or stale surface")
	config.triangle_budget_per_cell = 20.0
	demo.generator.resolution = 64
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	_check(demo.generator.generated_error.is_empty() and demo.generator.triangle_count > 0
			and demo.planet_mesh.mesh != null,
		"planet_shape: valid generation did not recover after overflow")
	settings.set_sim_value("planet_demo", "Shape/Seed", 123)
	settings.set_sim_value("planet_demo", "Interior/Structure", PlanetConfig.OpeningStyle.SHATTERED_SHELL)
	settings.set_sim_value("planet_demo", "Terrain detail/Terrain", PlanetConfig.TerrainStyle.CONTINENTAL)
	sliders["seed"].value = 123.0
	await _boot_frames(2)
	demo.queue_free()
	await _boot_frames(3)
	demo = (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready() and demo.menu._entries["Shape/Preset"].node.selected == 4
			and demo.generator.config.seed == 123
			and demo.generator.config.opening_style == PlanetConfig.OpeningStyle.SHATTERED_SHELL
			and demo.generator.generated_opening_style == PlanetConfig.OpeningStyle.SHATTERED_SHELL,
		"planet_shape: Exposed Core seed/preset did not persist through runtime boot")
	demo.queue_free()
	await _boot_frames(3)
	settings.clear_sim("planet_demo")
	for key in saved:
		settings.set_sim_value("planet_demo", key, saved[key])
	settings._flush()
	manager.set_setting("planet_quality_profile", quality_saved)
	print("PLANET SHAPE scaled=4,23,120 resolution=64,96 max_error=%.8f ms64=%d,%d,%d ms96=%.0f triangles64=%d triangles96=%d" % [
		max_scale_error, generation_ms[0], generation_ms[1], generation_ms[2], ms96,
		triangles_64, triangles_96])
	_finish("planet_shape")


func _planet_shape_scene_wait(demo: Node, timeout_ms: int) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready(), "planet_shape: generation timed out")


func _planet_shape_read(generator: PlanetGenerator) -> PackedFloat32Array:
	var result := {}
	RenderingServer.call_on_render_thread(func():
		result["field"] = generator._rd.buffer_get_data(generator._density_buf).to_float32_array()
		result["done"] = true
	)
	var deadline := Time.get_ticks_msec() + 10000
	while not result.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(result.get("done", false), "planet_shape: density readback timed out")
	return result.get("field", PackedFloat32Array())


func _planet_shape_read_after_regen(demo: Node, radius: float, resolution: int,
		seed: int, opening_strength: float) -> PackedFloat32Array:
	var sliders: Dictionary = demo._menu_builder._sliders
	sliders["radius"].value = radius
	sliders["seed"].value = seed
	sliders["opening_strength"].value = opening_strength
	demo.generator.resolution = resolution
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	_check(demo.generator.generated_error == "",
		"planet_shape: generated_error=%s" % demo.generator.generated_error)
	return await _planet_shape_read(demo.generator)


func _run_planet_controls() -> void:
	await _boot_frames(2)
	var invalid_preset := PlanetPreset.new()
	for entry in [["moon_count", 4], ["ring_outer_ratio", 2.0], ["volcano_size_ratio", 0.0],
			["warp_strength", 2.0], ["lava_glow", 9.0], ["radius_m", 121.0],
			["layer_count", 9], ["noise_strength", -1.0], ["scattering_strength", -1.0]]:
		var original: Variant = invalid_preset.get(entry[0])
		invalid_preset.set(entry[0], entry[1])
		_check(not invalid_preset.validate().is_empty(),
			"planet_controls: preset accepted invalid %s before generation" % entry[0])
		invalid_preset.set(entry[0], original)
	_check(invalid_preset.validate().is_empty(), "planet_controls: default preset failed validation")
	var settings := root.get_node("/root/UserSettings")
	var manager := root.get_node("/root/GameManager")
	var section := "sim.planet_demo"
	var saved: Dictionary = {}
	if settings._config.has_section(section):
		for key in settings._config.get_section_keys(section):
			saved[key] = settings._config.get_value(section, key)
	manager.current_demo = "planet_demo"
	settings.clear_sim("planet_demo")
	var presets: Array[PlanetPreset] = [
		load("res://resources/planet/presets/terra.tres"),
		load("res://resources/planet/presets/verdant.tres"),
		load("res://resources/planet/presets/glacier.tres"),
		load("res://resources/planet/presets/asteroid.tres"),
		load("res://resources/planet/presets/exposed_core.tres"),
		load("res://resources/planet/presets/ringed_world.tres"),
		load("res://resources/planet/presets/volcanic_world.tres"),
	]
	var demo := (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	_check(demo._planet_ready and not demo._fluid.enabled and demo._fluid._system == null,
		"planet_controls: boot did not leave fluid disabled and unallocated")
	var preset_option: OptionButton = demo.menu._entries["Shape/Preset"].node
	_check(preset_option.item_count == presets.size() and preset_option.selected == 0,
		"planet_controls: preset selector did not boot at Terra")
	var layers: HSlider = demo._menu_builder._sliders["layer_count"]
	var detail: HSlider = demo.menu._entries["Performance/Surface detail"].node
	_check(is_equal_approx(layers.step, 1.0) and is_equal_approx(detail.step, 1.0),
		"planet_controls: Layers or Surface detail lost unit steps")
	var sun_button: Button = demo._menu_builder._sun_action
	_check(not sun_button.button_pressed and demo.sun_auto_rotate == false,
		"planet_controls: Sun did not start off")
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready(), "planet_controls: initial planet generation did not settle")
	var radius_slider: HSlider = demo._menu_builder._sliders["radius"]
	var layers_slider: HSlider = demo._menu_builder._sliders["layer_count"]
	var lacunarity_slider: HSlider = demo._menu_builder._sliders["lacunarity"]
	radius_slider.value = 25.0
	layers_slider.value = 6.0
	lacunarity_slider.value = 2.5
	for entry in [["persistence", "persistence", 0.57], ["noise_scale", "noise_scale", 3.25],
			["noise_strength", "noise_strength", 2.2], ["noise_offset", "noise_offset", -0.45]]:
		var slider: HSlider = demo._menu_builder._sliders[entry[0]]
		slider.value = entry[2]
		_check(is_equal_approx(float(demo.generator.get(entry[1])), float(slider.value)) and
			slider.get_parent().get_child(2).text == "%.2f" % float(slider.value),
			"planet_controls: %s did not reach generation or label" % entry[0])
	_check(is_equal_approx(demo.generator.radius, 25.0)
			and demo.generator.num_layers == 6
			and is_equal_approx(demo.generator.lacunarity, 2.5)
			and radius_slider.get_parent().get_child(2).text == "25.00"
			and layers_slider.get_parent().get_child(2).text == "6"
			and lacunarity_slider.get_parent().get_child(2).text == "2.50",
		"planet_controls: Shape sliders did not update generator values and labels")
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready(), "planet_controls: batched Shape changes did not settle")
	preset_option.emit_signal("item_selected", 0)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	var steepness: HSlider = demo.menu._entries["Surface/Steepness"].node
	var intensity: HSlider = demo.menu._entries["Atmosphere/Intensity"].node
	var fluid_gravity: HSlider = demo.menu._entries["Fluid/Gravity"].node
	var render_scale: HSlider = demo.menu._entries["Performance/Render scale"].node
	var detail_slider: HSlider = demo.menu._entries["Performance/Surface detail"].node
	steepness.value = 0.61
	intensity.value = 1.1
	fluid_gravity.value = 3.5
	render_scale.value = 0.90
	detail_slider.value = 5.0
	for entry in [["Steep blend", "flat_blend", 0.0], ["Shade power", "shade_pow", 1.65]]:
		var slider: HSlider = demo.menu._entries["Surface/" + entry[0]].node
		slider.value = entry[2]
		_check(is_equal_approx(float(demo.view.surface.get_shader_parameter(entry[1])), slider.value),
			"planet_controls: %s did not reach surface shader" % entry[0])
	demo._menu_builder._sliders["height_bands"].value = 7.4
	_check(is_equal_approx(float(demo.view.surface.get_shader_parameter("height_bands")), 7.4),
		"planet_controls: Height bands did not reach surface shader")
	for param in demo._menu_builder._pickers:
		var picker: ColorPickerButton = demo._menu_builder._pickers[param]
		picker.color = Color(0.2, 0.4, 0.7)
		picker.color_changed.emit(picker.color)
		_check(demo.view.surface.get_shader_parameter(param).is_equal_approx(picker.color),
			"planet_controls: %s did not reach palette shader" % param)
	for entry in [["Falloff", "density_falloff", 4.7], ["Thickness", "shell_fraction", 0.42]]:
		var slider: HSlider = demo.menu._entries["Atmosphere/" + entry[0]].node
		slider.value = entry[2]
		_check(is_equal_approx(float(demo._atmosphere.get(entry[1])), slider.value),
			"planet_controls: %s did not reach atmosphere" % entry[0])
	demo._menu_builder._sliders["scattering"].value = 29.5
	demo._menu_builder._sliders["red_nm"].value = 680
	demo._menu_builder._sliders["green_nm"].value = 555
	demo._menu_builder._sliders["blue_nm"].value = 490
	_check(is_equal_approx(demo._atmosphere.scattering_strength, 29.5) and
		demo._atmosphere.wavelengths_nm.is_equal_approx(Vector3(680, 555, 490)),
		"planet_controls: scattering/wavelength sliders did not reach atmosphere")
	for entry in [["Pour amount", "pour_fraction", 0.24], ["Viscosity", "viscosity", 0.32],
			["Slip", "slip", 0.997]]:
		var slider: HSlider = demo.menu._entries["Fluid/" + entry[0]].node
		slider.value = entry[2]
		_check(is_equal_approx(float(demo._fluid.get(entry[1])), slider.value),
			"planet_controls: %s was lost while water disabled" % entry[0])
	_check(demo.menu._entries["Fluid/Slip"].node.get_parent().get_child(2).text == "0.997",
		"planet_controls: Slip label rounded away its precision")
	_check(is_equal_approx(float(demo.view.surface.get_shader_parameter("flat_threshold")), 0.61)
			and steepness.get_parent().get_child(2).text == "0.61"
			and is_equal_approx(demo._atmosphere.intensity, 1.1)
			and is_equal_approx(float(demo.view.atmosphere.get_shader_parameter("intensity")), 1.1)
			and intensity.get_parent().get_child(2).text == "1.10"
			and is_equal_approx(demo._fluid.gravity, 3.5)
			and fluid_gravity.get_parent().get_child(2).text == "3.50"
			and is_equal_approx(demo.render_scale, 0.90)
			and render_scale.get_parent().get_child(2).text == "0.90"
			and is_equal_approx(float(demo.view.surface.get_shader_parameter("detail_octaves")), 5.0)
			and detail_slider.get_parent().get_child(2).text == "5",
		"planet_controls: Surface, Atmosphere, Fluid, or Performance sliders did not update values/labels")

	var sun_rect := sun_button.get_global_rect()
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = sun_rect.position + sun_rect.size * 0.5
	click.global_position = click.position
	click.pressed = true
	Input.parse_input_event(click)
	await _boot_frames(1)
	click = InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = sun_rect.position + sun_rect.size * 0.5
	click.global_position = click.position
	Input.parse_input_event(click)
	await _boot_frames(2)
	_check(sun_button.button_pressed and demo.sun_auto_rotate,
		"planet_controls: mouse click did not enable Sun rotation")
	var yaw_before: float = demo.sun_yaw
	var sun_dir_before: Vector3 = demo._atmosphere.sun_direction
	await _boot_frames(8)
	_check(demo.sun_yaw > yaw_before and is_equal_approx(
		demo.sun_light.rotation_degrees.y, demo.sun_yaw)
			and not demo._atmosphere.sun_direction.is_equal_approx(sun_dir_before)
			and demo.view.surface.get_shader_parameter("sun_direction").is_equal_approx(
				demo._atmosphere.sun_direction),
		"planet_controls: Sun rotation did not reach the light and surface material")

	var visible_action_index := 0
	for action in demo.menu._actions:
		if action == sun_button:
			break
		if action.visible:
			visible_action_index += 1
	var shortcut_key := KEY_1 + visible_action_index
	var shortcut := InputEventKey.new()
	shortcut.keycode = shortcut_key
	shortcut.physical_keycode = shortcut_key
	shortcut.pressed = true
	Input.parse_input_event(shortcut)
	await _boot_frames(2)
	shortcut.pressed = false
	Input.parse_input_event(shortcut)
	await _boot_frames(1)
	_check(not sun_button.button_pressed and not demo.sun_auto_rotate,
		"planet_controls: numeric shortcut did not stop Sun rotation")
	yaw_before = demo.sun_yaw
	await _boot_frames(6)
	_check(is_equal_approx(demo.sun_yaw, yaw_before),
		"planet_controls: Sun kept rotating after the shortcut disabled it")

	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.position = sun_rect.position + sun_rect.size * 0.5
	touch.pressed = true
	Input.parse_input_event(touch)
	await _boot_frames(2)
	touch.pressed = false
	Input.parse_input_event(touch)
	await _boot_frames(2)
	_check(sun_button.button_pressed and demo.sun_auto_rotate,
		"planet_controls: touch input did not enable Sun rotation")
	var yaw_slider: HSlider = demo._menu_builder._sliders["sun_yaw"]
	yaw_slider.value = fmod(demo.sun_yaw + 35.0, 360.0)
	await _boot_frames(2)
	_check(not sun_button.button_pressed and not demo.sun_auto_rotate
			and is_equal_approx(demo.sun_light.rotation_degrees.y, demo.sun_yaw),
		"planet_controls: manual Yaw did not stop auto-rotation and update the light")

	for index in presets.size():
		preset_option.select(index)
		preset_option.emit_signal("item_selected", index)
		var ready_deadline := Time.get_ticks_msec() + 25000
		while Time.get_ticks_msec() < ready_deadline and not demo.capture_ready():
			await process_frame
		var preset: PlanetPreset = presets[index]
		_check(preset_option.selected == index
				and is_equal_approx(demo.generator.num_layers, preset.layer_count)
				and is_equal_approx(layers.value, preset.layer_count)
				and is_equal_approx(float(demo._menu_builder._sliders["scattering"].value),
					preset.scattering_strength)
				and demo._atmosphere.wavelengths_nm.is_equal_approx(preset.wavelengths_nm)
				and is_equal_approx(float(demo._menu_builder._sliders["red_nm"].value),
					preset.wavelengths_nm.x)
				and is_equal_approx(float(demo._menu_builder._sliders["green_nm"].value),
					preset.wavelengths_nm.y)
				and is_equal_approx(float(demo._menu_builder._sliders["blue_nm"].value),
					preset.wavelengths_nm.z),
			"planet_controls: preset %d did not sync shape, scattering, and wavelength controls" % index)
		if index == 5:
			_check(demo.config.ring_enabled and demo.config.moon_count == 3
					and demo._menu_builder._toggles["ring_enabled"].button_pressed
					and int(demo._menu_builder._sliders["moon_count"].value) == 3,
				"planet_controls: Ringed World did not sync rings and moons")
		if index == 6:
			_check(demo.config.volcano_count == 4
					and int(demo._menu_builder._sliders["volcano_count"].value) == 4
					and is_equal_approx(demo._menu_builder._sliders["lava_glow"].value, preset.lava_glow),
				"planet_controls: Volcanic World did not sync volcanoes and lava")
		_check(demo.capture_ready(), "planet_controls: preset %d generation did not settle" % index)
		if index == 3:
			_check(demo.generator.generated_terrain_style == PlanetConfig.TerrainStyle.ASTEROID,
				"planet_controls: Asteroid preset did not publish its terrain style")
		if index == 4:
			_check(demo.generator.generated_opening_style == PlanetConfig.OpeningStyle.SHATTERED_SHELL,
				"planet_controls: Exposed Core preset did not publish its opening style")

	preset_option.select(2)
	preset_option.emit_signal("item_selected", 2)
	demo.queue_free()
	await _boot_frames(2)
	demo = (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready() and demo.menu._entries["Shape/Preset"].node.selected == 2
			and is_equal_approx(demo.generator.num_layers, presets[2].layer_count),
		"planet_controls: Glacier selection did not persist through the real boot path")
	demo.queue_free()
	await _boot_frames(2)
	settings.clear_sim("planet_demo")
	for key in saved:
		settings.set_sim_value("planet_demo", key, saved[key])
	settings._flush()
	print("PLANET CONTROLS presets=%d input=mouse,key,touch" % presets.size())
	_finish("planet_controls")


func _run_planet_orbits() -> void:
	await _boot_frames(2)
	var settings := root.get_node("/root/UserSettings")
	var manager := root.get_node("/root/GameManager")
	var section := "sim.planet_demo"
	var saved: Dictionary = {}
	if settings._config.has_section(section):
		for key in settings._config.get_section_keys(section):
			saved[key] = settings._config.get_value(section, key)
	var quality_saved: Variant = manager.get_setting("planet_quality_profile", 0)
	manager.current_demo = "planet_demo"
	manager.set_setting("planet_quality_profile", PlanetQualityProfile.Tier.LOW)
	settings.clear_sim("planet_demo")
	settings.set_sim_value("planet_demo", "Shape/Preset", 5)
	var demo := (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	var config: PlanetConfig = demo.generator.config
	_check(demo.capture_ready() and demo.menu._entries["Shape/Preset"].node.selected == 5
			and config.ring_enabled and config.moon_count == 3
			and demo.orbits.ring_root != null and demo.orbits.moon_nodes.size() == 3,
		"planet_orbits: Ringed World did not boot from stored settings into runtime orbit objects")
	var sliders: Dictionary = demo._menu_builder._sliders
	var toggles: Dictionary = demo._menu_builder._toggles
	for key in ["ring_inner_ratio", "ring_outer_ratio", "ring_tilt_deg", "ring_density",
			"ring_rocks", "moon_count", "moon_distance_ratio", "moon_size_ratio",
			"moon_eccentricity", "orbit_speed"]:
		_check(sliders.has(key), "planet_orbits: missing orbit slider %s" % key)
	_check(toggles.has("ring_enabled") and toggles["ring_enabled"].button_pressed,
		"planet_orbits: ring toggle did not reflect boot config")
	var generated_mesh_id: int = demo.planet_mesh.mesh.get_instance_id()
	var triangle_count: int = demo.generator.triangle_count
	for entry in [["ring_inner_ratio", 2.0], ["ring_outer_ratio", 3.4],
			["ring_tilt_deg", 42.0], ["moon_size_ratio", 0.2], ["moon_eccentricity", 0.16]]:
		sliders[entry[0]].value = entry[1]
		_check(is_equal_approx(float(config.get(entry[0])), float(entry[1])),
			"planet_orbits: %s slider did not reach the orbit config" % entry[0])
	sliders["moon_count"].value = 1.0
	_check(demo.orbits.moon_nodes.size() == 1, "planet_orbits: moon count did not remove satellites")
	sliders["moon_count"].value = 3.0
	sliders["ring_density"].value = 0.81
	sliders["moon_distance_ratio"].value = 4.8
	_check(is_equal_approx(config.ring_density, 0.81)
			and is_equal_approx(config.moon_distance_ratio, 4.8)
			and demo.generator.triangle_count == triangle_count
			and demo.planet_mesh.mesh.get_instance_id() == generated_mesh_id,
		"planet_orbits: ring/moon visual controls regenerated the main planet mesh")
	_check(demo.camera.far >= demo.orbit_cam.max_distance + demo.orbits.extent_radius() - 0.01,
		"planet_orbits: camera far plane clips the configured orbit extent")
	var dust_material: ShaderMaterial = demo.orbits.ring_root.get_node("DustBands").material_override
	_check(dust_material.render_priority == 2 and demo.view.atmosphere.render_priority == 0,
		"planet_orbits: ring material does not draw above the atmosphere")
	_check(demo.orbits.ring_rock_count >= 100
			and demo.orbits._rock_instance.multimesh.visible_instance_count == demo.orbits.ring_rock_count,
		"planet_orbits: ring rock count fell below the low-detail budget")

	var first_moon: MeshInstance3D = demo.orbits.moon_nodes[0]
	var moon_mesh: ArrayMesh = first_moon.mesh
	var moon_arrays: Array = moon_mesh.surface_get_arrays(0)
	var moon_vertices: PackedVector3Array = moon_arrays[Mesh.ARRAY_VERTEX]
	var moon_normals: PackedVector3Array = moon_arrays[Mesh.ARRAY_NORMAL]
	var outward_normals := 0
	for index in moon_vertices.size():
		var vertex: Vector3 = moon_vertices[index]
		var normal: Vector3 = moon_normals[index]
		_check(vertex.is_finite() and normal.is_finite(),
			"planet_orbits: moon mesh contains non-finite vertex or normal")
		if vertex.length_squared() > 0.000001 and normal.length_squared() > 0.000001:
			if vertex.normalized().dot(normal.normalized()) > 0.0:
				outward_normals += 1
	_check(moon_vertices.size() > 0 and moon_normals.size() == moon_vertices.size()
			and outward_normals > moon_vertices.size() * 0.95,
		"planet_orbits: moon mesh normals do not face outward")
	var dust_mesh: ArrayMesh = demo.orbits.ring_root.get_node("DustBands").mesh
	var dust_vertices: PackedVector3Array = dust_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var inner_ratio: float = config.ring_inner_ratio
	var outer_ratio: float = config.ring_outer_ratio
	var dust_min_radius := INF
	var dust_max_radius := 0.0
	var ring_inner_m: float = maxf(demo.generator.generated_radius * inner_ratio,
		demo.generator.generated_surface_radius * 1.05)
	var ring_outer_m: float = maxf(demo.generator.generated_radius * outer_ratio,
		ring_inner_m + demo.generator.generated_radius * 0.2)
	for vertex in dust_vertices:
		_check(vertex.is_finite(), "planet_orbits: ring dust mesh contains a non-finite vertex")
		dust_min_radius = minf(dust_min_radius, Vector2(vertex.x, vertex.z).length())
		dust_max_radius = maxf(dust_max_radius, Vector2(vertex.x, vertex.z).length())
	_check(not dust_vertices.is_empty()
			and is_equal_approx(dust_min_radius, ring_inner_m)
			and is_equal_approx(dust_max_radius, ring_outer_m),
		"planet_orbits: ring mesh bounds do not match configured radii")
	var rocks: MultiMesh = demo.orbits._rock_instance.multimesh
	var rock_outermost := 0.0
	for index in rocks.instance_count:
		var transform: Transform3D = rocks.get_instance_transform(index)
		_check(transform.origin.is_finite() and transform.basis.is_finite(),
			"planet_orbits: ring rock has a non-finite transform")
		rock_outermost = maxf(rock_outermost, Vector2(transform.origin.x, transform.origin.z).length())
	_check(rock_outermost > ring_inner_m
			and rock_outermost < ring_outer_m * 1.05,
		"planet_orbits: ring rocks are not distributed through the configured annulus")
	var full_rock_count := PlanetOrbitSystem.LOW_ROCK_COUNT
	sliders["ring_rocks"].value = 1.0
	_check(rocks.instance_count == full_rock_count
			and demo.orbits.ring_rock_count == full_rock_count
			and rocks.visible_instance_count == full_rock_count,
		"planet_orbits: increasing rock density exposed uninitialized instances")
	for index in rocks.instance_count:
		var transform: Transform3D = rocks.get_instance_transform(index)
		var radius := Vector2(transform.origin.x, transform.origin.z).length()
		_check(transform.origin.is_finite() and transform.basis.is_finite()
				and radius > ring_inner_m * 0.9
				and radius < ring_outer_m * 1.05,
			"planet_orbits: expanded rock budget revealed an invalid transform")

	var ring_normal: Vector3 = demo.orbits.ring_root.global_transform.basis.y.normalized()
	for index in demo.orbits.moon_nodes.size():
		var position: Vector3 = demo.orbits.moon_position(index, 2.4)
		_check(position.is_finite() and absf(position.dot(ring_normal)) < 0.001,
			"planet_orbits: moon orbit does not share the ring plane")
	var moon_axis: float = demo.orbits.moon_orbit_radius(0)
	var eccentricity: float = config.moon_eccentricity
	var angular_rate := 0.55 * pow(demo.generator.generated_radius / moon_axis, 1.5)
	var period := TAU / angular_rate
	_check(demo.orbits.moon_position(0, 3.1).is_equal_approx(
		demo.orbits.moon_position(0, 3.1 + period)),
		"planet_orbits: analytic moon position did not repeat after one period")
	var periapsis := INF
	var apoapsis := 0.0
	for sample in 360:
		var distance: float = demo.orbits.moon_position(0, period * float(sample) / 360.0).length()
		periapsis = minf(periapsis, distance)
		apoapsis = maxf(apoapsis, distance)
	_check(absf(periapsis - moon_axis * (1.0 - eccentricity)) < moon_axis * 0.002
			and absf(apoapsis - moon_axis * (1.0 + eccentricity)) < moon_axis * 0.002,
		"planet_orbits: analytic orbit periapsis/apoapsis bounds are wrong")
	_check(periapsis > ring_outer_m,
		"planet_orbits: first moon intersects the ring bounds")
	var previous_axis := 0.0
	for index in demo.orbits.moon_nodes.size():
		var axis: float = demo.orbits.moon_orbit_radius(index)
		var peri: float = axis * (1.0 - eccentricity)
		var moon_radius: float = config.moon_size_ratio * demo.generator.generated_radius
		_check(peri - moon_radius > ring_outer_m and axis > previous_axis,
			"planet_orbits: moon intersects the ring or shares another moon's orbit")
		previous_axis = axis
	var fast_axis: float = demo.orbits.moon_orbit_radius(1)
	_check(fast_axis > moon_axis
			and pow(demo.generator.generated_radius / moon_axis, 1.5)
				> pow(demo.generator.generated_radius / fast_axis, 1.5),
		"planet_orbits: inner moon does not have the faster period")
	var paused_elapsed: float = demo.orbits.elapsed
	var paused_position: Vector3 = demo.orbits.moon_nodes[0].position
	sliders["orbit_speed"].value = 0.0
	_check(is_equal_approx(demo.orbits.elapsed, paused_elapsed)
			and demo.orbits.moon_nodes[0].position.is_equal_approx(paused_position),
		"planet_orbits: changing orbit speed caused a phase jump")
	demo.orbits.advance(1.0)
	_check(is_equal_approx(demo.orbits.elapsed, paused_elapsed)
			and demo.orbits.moon_nodes[0].position.is_equal_approx(paused_position),
		"planet_orbits: speed zero did not pause orbital motion")
	sliders["orbit_speed"].value = 2.0
	var accelerated_elapsed: float = demo.orbits.elapsed
	demo.orbits.advance(0.5)
	_check(is_equal_approx(demo.orbits.elapsed, accelerated_elapsed + 1.0),
		"planet_orbits: orbit speed did not scale elapsed orbital time")
	sliders["orbit_speed"].value = 1.0

	var duplicate := PlanetOrbitSystem.new()
	root.add_child(duplicate)
	duplicate.configure(config, demo.generator.generated_radius,
		demo.generator.generated_surface_radius, 0)
	var duplicate_vertices: PackedVector3Array = duplicate.moon_nodes[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	_check(duplicate_vertices == moon_vertices,
		"planet_orbits: moon mesh changed for the same seed")
	var duplicate_rocks: MultiMesh = duplicate._rock_instance.multimesh
	_check(duplicate_rocks.instance_count == rocks.instance_count,
		"planet_orbits: seeded ring rock budget changed")
	for index in rocks.instance_count:
		_check(rocks.get_instance_transform(index).is_equal_approx(
			duplicate_rocks.get_instance_transform(index)),
			"planet_orbits: ring rock transforms changed for the same seed")
	var changed_seed: PlanetConfig = config.duplicate()
	changed_seed.seed = 17
	duplicate.configure(changed_seed, demo.generator.generated_radius,
		demo.generator.generated_surface_radius, 0)
	_check(duplicate.moon_nodes[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] != moon_vertices
			and not duplicate._rock_instance.multimesh.get_instance_transform(0).is_equal_approx(
				rocks.get_instance_transform(0)),
		"planet_orbits: changing the seed did not change moon or ring geometry")
	duplicate.stop()
	duplicate.stop()
	duplicate.queue_free()

	var normalized_axis: float = moon_axis / demo.generator.generated_radius
	var normalized_position: Vector3 = demo.orbits.moon_position(0, 2.4) / demo.generator.generated_radius
	var normalized_ring_outer: float = dust_max_radius / demo.generator.generated_radius
	var scale_errors := 0.0
	for radius in [4.0, 23.0, 120.0]:
		sliders["radius"].value = radius
		deadline = Time.get_ticks_msec() + 30000
		while Time.get_ticks_msec() < deadline and not demo.capture_ready():
			await process_frame
		_check(demo.capture_ready() and demo.generator.generated_error == ""
				and is_equal_approx(demo.generator.generated_radius, radius),
			"planet_orbits: radius %.1f did not generate" % radius)
		var scaled_axis: float = demo.orbits.moon_orbit_radius(0) / demo.generator.generated_radius
		var scaled_position: Vector3 = demo.orbits.moon_position(0, 2.4) / demo.generator.generated_radius
		var scaled_ring_inner: float = maxf(demo.generator.generated_radius * config.ring_inner_ratio,
			demo.generator.generated_surface_radius * 1.05)
		var scaled_ring_outer: float = maxf(demo.generator.generated_radius * config.ring_outer_ratio,
			scaled_ring_inner + demo.generator.generated_radius * 0.2) / demo.generator.generated_radius
		scale_errors = maxf(scale_errors, absf(scaled_axis - normalized_axis))
		scale_errors = maxf(scale_errors, scaled_position.distance_to(normalized_position))
		scale_errors = maxf(scale_errors, absf(scaled_ring_outer - normalized_ring_outer))
		var scale_periapsis: float = scaled_axis * (1.0 - eccentricity) * demo.generator.generated_radius
		_check(scale_periapsis > scaled_ring_outer * demo.generator.generated_radius
				and scale_periapsis < demo.generator.generated_surface_radius * 14.0,
			"planet_orbits: ring/moon bounds intersect or escape the orbit view at radius %.1f" % radius)
		_check(demo.camera.far >= demo.orbit_cam.max_distance + demo.orbits.extent_radius() - 0.01,
			"planet_orbits: camera far plane clips scaled orbit bounds")
	_check(scale_errors < 0.002,
		"planet_orbits: normalized orbit/ring bounds changed with scale (%.6f)" % scale_errors)
	var low_detail_vertices: int = demo.orbits.moon_nodes[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].size()
	demo.quality.set_tier(PlanetQualityProfile.Tier.MEDIUM)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	_check(demo.capture_ready()
			and demo.generator.generated_resolution == PlanetQualityProfile.RESOLUTION[PlanetQualityProfile.Tier.MEDIUM]
			and demo.orbits.ring_rock_count == 420
			and demo.orbits.moon_nodes[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].size()
			> low_detail_vertices,
		"planet_orbits: medium quality did not update orbit geometry budgets")

	toggles["ring_enabled"].button_pressed = false
	_check(demo.orbits.ring_root == null and demo.orbits.ring_rock_count == 0,
		"planet_orbits: disabling rings did not clean up ring objects")
	toggles["ring_enabled"].button_pressed = true
	_check(demo.orbits.ring_root != null and demo.orbits.ring_rock_count > 0,
		"planet_orbits: enabling rings did not restore ring objects")
	var preset_option: OptionButton = demo.menu._entries["Shape/Preset"].node
	preset_option.select(4)
	preset_option.emit_signal("item_selected", 4)
	deadline = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline and not demo.capture_ready():
		await process_frame
	toggles["ring_enabled"].button_pressed = true
	sliders["moon_count"].value = 3.0
	var exposed_ring_outer: float = maxf(demo.generator.generated_radius * config.ring_outer_ratio,
		maxf(demo.generator.generated_radius * config.ring_inner_ratio,
			demo.generator.generated_surface_radius * 1.05) + demo.generator.generated_radius * 0.2)
	var exposed_moon_periapsis: float = demo.orbits.moon_orbit_radius(0) * (1.0 - config.moon_eccentricity)
	_check(demo.capture_ready() and demo.orbits.ring_root != null
			and demo.orbits.moon_nodes.size() == 3
			and exposed_ring_outer > demo.generator.generated_surface_radius
			and exposed_moon_periapsis > exposed_ring_outer
				+ config.moon_size_ratio * demo.generator.generated_radius
			and demo.camera.far >= demo.orbit_cam.max_distance + demo.orbits.extent_radius() - 0.01,
		"planet_orbits: manually ringed Exposed Core has intersecting or clipped orbit bounds")
	demo.orbits.stop()
	demo.orbits.stop()
	_check(demo.orbits.ring_root == null and demo.orbits.moon_nodes.is_empty()
			and demo.orbits.ring_rock_count == 0 and demo.orbits.get_child_count() == 0,
		"planet_orbits: stop was not idempotent or left orbit objects behind")
	demo.queue_free()
	await _boot_frames(3)
	settings.clear_sim("planet_demo")
	for key in saved:
		settings.set_sim_value("planet_demo", key, saved[key])
	settings._flush()
	manager.set_setting("planet_quality_profile", quality_saved)
	print("PLANET ORBITS rocks=%d moon_vertices=%d scale_error=%.6f period=%.3f" % [
		full_rock_count, moon_vertices.size(), scale_errors, period])
	_finish("planet_orbits")


func _run_planet_volcanoes() -> void:
	await _boot_frames(2)
	var settings := root.get_node("/root/UserSettings")
	var manager := root.get_node("/root/GameManager")
	var section := "sim.planet_demo"
	var saved: Dictionary = {}
	if settings._config.has_section(section):
		for key in settings._config.get_section_keys(section):
			saved[key] = settings._config.get_value(section, key)
	var quality_saved: Variant = manager.get_setting("planet_quality_profile", 0)
	manager.current_demo = "planet_demo"
	manager.set_setting("planet_quality_profile", PlanetQualityProfile.Tier.LOW)
	settings.clear_sim("planet_demo")
	settings.set_sim_value("planet_demo", "Shape/Preset", 6)
	var demo := (load("res://scenes/planet_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	await _planet_shape_scene_wait(demo, 30000)
	var config: PlanetConfig = demo.generator.config
	var generator: PlanetGenerator = demo.generator
	var original_volcano_count: int = config.volcano_count
	_check(demo.menu._entries["Shape/Preset"].node.selected == 6
			and config.volcano_count == 4 and generator.generated_volcanoes.size() == 4
			and demo.eruptions != null and demo.eruptions.active_count >= 0,
		"planet_volcanoes: stored Volcanic World did not boot geometry and eruption runtime")
	_check(demo.view.environment.glow_enabled
			and is_equal_approx(float(demo.view.surface.get_shader_parameter("lava_glow")), config.lava_glow)
			and int(demo.view.surface.get_shader_parameter("volcano_count")) == 4,
		"planet_volcanoes: boot glow or surface volcano uniforms were not initialized")
	var sliders: Dictionary = demo._menu_builder._sliders
	for key in ["volcano_count", "volcano_size_ratio", "volcano_height_ratio",
			"volcano_activity", "lava_glow", "eruption_rate_hz"]:
		_check(sliders.has(key), "planet_volcanoes: missing slider %s" % key)
	for volcano in generator.generated_volcanoes:
		var axis := Vector3(volcano.x, volcano.y, volcano.z)
		_check(axis.is_finite() and absf(axis.length() - 1.0) < 0.002
				and is_finite(volcano.w) and volcano.w > 0.0 and volcano.w < 1.5,
			"planet_volcanoes: descriptor axis or measured base radius is invalid")
	var original_mesh_id: int = demo.planet_mesh.mesh.get_instance_id()
	var original_triangles: int = generator.triangle_count
	sliders["volcano_activity"].value = 0.0
	sliders["lava_glow"].value = 2.0
	sliders["eruption_rate_hz"].value = 0.0
	_check(generator.triangle_count == original_triangles
			and demo.planet_mesh.mesh.get_instance_id() == original_mesh_id
			and is_equal_approx(config.volcano_activity, 0.0)
			and is_equal_approx(config.lava_glow, 2.0)
			and is_equal_approx(config.eruption_rate_hz, 0.0)
			and is_equal_approx(float(demo.view.surface.get_shader_parameter("lava_glow")), 2.0),
		"planet_volcanoes: live eruption controls regenerated terrain or missed material/config")
	var residue_deadline := Time.get_ticks_msec() + 3000
	while demo.eruptions.active_count > 0 and Time.get_ticks_msec() < residue_deadline:
		await process_frame
	_check(demo.eruptions.active_count == 0,
		"planet_volcanoes: inactive eruption fragments did not expire within three seconds")
	var inactive_emitted: int = demo.eruptions.emitted_count
	await _boot_frames(30)
	_check(demo.eruptions.emitted_count == inactive_emitted,
		"planet_volcanoes: activity zero continued to emit particles")
	sliders["volcano_activity"].value = 1.0
	sliders["eruption_rate_hz"].value = 6.0
	var emission_deadline := Time.get_ticks_msec() + 2000
	while demo.eruptions.active_count == 0 and Time.get_ticks_msec() < emission_deadline:
		await process_frame
	_check(demo.eruptions.active_count > 0 or demo.eruptions.emitted_count > 0,
		"planet_volcanoes: positive activity and rate did not restart eruptions")
	sliders["eruption_rate_hz"].value = 0.0
	var emitted_at_zero_rate: int = demo.eruptions.emitted_count
	_check(demo.eruptions.active_count > 0,
		"planet_volcanoes: zero rate removed already emitted fragments")
	await _boot_frames(30)
	_check(demo.eruptions.emitted_count == emitted_at_zero_rate,
		"planet_volcanoes: zero rate still emitted new particles")
	sliders["eruption_rate_hz"].value = 6.0
	var shape_mesh_id: int = demo.planet_mesh.mesh.get_instance_id()
	sliders["volcano_size_ratio"].value = 0.31
	sliders["volcano_height_ratio"].value = 0.20
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	_check(is_equal_approx(generator.generated_volcano_size_ratio, 0.31)
			and is_equal_approx(generator.generated_volcano_height_ratio, 0.20)
			and demo.planet_mesh.mesh.get_instance_id() != shape_mesh_id,
		"planet_volcanoes: shape sliders did not regenerate and publish their settings")
	var field := await _planet_shape_read(generator)
	var volcano := generator.generated_volcanoes[0]
	var volcano_shape_data: PackedFloat32Array = generator._request.shape_data.to_float32_array()
	_check(is_equal_approx(volcano_shape_data[75], PlanetConfig.VOLCANO_FLOOR_FRACTION)
			and is_equal_approx(volcano_shape_data[111], PlanetConfig.VOLCANO_CRATER_BOTTOM_RATIO)
			and is_equal_approx(volcano_shape_data[112], PlanetConfig.VOLCANO_CRATER_TOP_RATIO),
		"planet_volcanoes: density shape data lost crater floor or width constants")
	var axis := Vector3(volcano.x, volcano.y, volcano.z)
	var radius: float = generator.generated_radius
	var floor_ratio: float = volcano.w + generator.generated_volcano_height_ratio * PlanetConfig.VOLCANO_FLOOR_FRACTION
	var floor_air := _planet_field_at(field, generator, axis * radius * (floor_ratio + 0.045))
	var floor_below := _planet_field_at(field, generator, axis * radius * (floor_ratio - 0.035))
	var rim_solid := _planet_field_at(field, generator,
		axis.rotated(Vector3.UP.cross(axis).normalized(), generator.generated_volcano_size_ratio * 0.45)
			* radius * (volcano.w + generator.generated_volcano_height_ratio * 0.25))
	_check(floor_air > 0.0 and floor_below < 0.0 and rim_solid < 0.0,
		"planet_volcanoes: density readback did not contain an open crater floor and solid rim")
	var mesh: ArrayMesh = demo.planet_mesh.mesh
	var vertices: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_NORMAL]
	var mesh_bounds := AABB()
	for index in vertices.size():
		_check(vertices[index].is_finite() and normals[index].is_finite(),
			"planet_volcanoes: generated mesh contains non-finite vertex or normal")
		mesh_bounds = AABB(vertices[index], Vector3.ZERO) if index == 0 else mesh_bounds.expand(vertices[index])
	var half_world := generator.generated_world_size * 0.5
	_check(not vertices.is_empty() and mesh_bounds.position.x >= -half_world
			and mesh_bounds.position.y >= -half_world and mesh_bounds.position.z >= -half_world
			and mesh_bounds.end.x <= half_world and mesh_bounds.end.y <= half_world
			and mesh_bounds.end.z <= half_world,
		"planet_volcanoes: generated mesh exceeded its allocated volume")
	var baseline := field
	var flank_rays: Array[Vector3] = []
	var flank_surfaces: Array[float] = []
	var flank_tangent := axis.cross(Vector3.UP).normalized()
	var flank_bitangent := axis.cross(flank_tangent).normalized()
	for azimuth in 16:
		var angle := TAU * float(azimuth) / 16.0
		var around := flank_tangent * cos(angle) + flank_bitangent * sin(angle)
		var ray := (axis * cos(0.45 * 0.31) + around * sin(0.45 * 0.31)).normalized()
		var top := volcano.w
		for radial_step in 100:
			var radial := volcano.w - 0.1 + float(radial_step) * 0.004
			if _planet_field_at(baseline, generator, ray * radius * radial) < 0.0:
				top = radial
		flank_rays.append(ray)
		flank_surfaces.append(top)
	var no_volcanoes: PackedFloat32Array
	sliders.volcano_count.value = 0
	await _planet_shape_scene_wait(demo, 30000)
	no_volcanoes = await _planet_shape_read(generator)
	var field_delta := 0.0
	for index in baseline.size():
		field_delta = maxf(field_delta, absf(baseline[index] - no_volcanoes[index]))
	_check(field_delta > 0.001 and generator.generated_volcanoes.is_empty(),
		"planet_volcanoes: count zero did not remove volcanoes from the live density field")
	var flank_min := INF
	var flank_max := -INF
	for azimuth in flank_rays.size():
		var top := volcano.w
		for radial_step in 100:
			var radial := volcano.w - 0.1 + float(radial_step) * 0.004
			if _planet_field_at(no_volcanoes, generator, flank_rays[azimuth] * radius * radial) < 0.0:
				top = radial
		var elevation := flank_surfaces[azimuth] - top
		flank_min = minf(flank_min, elevation)
		flank_max = maxf(flank_max, elevation)
	_check(flank_max > 0.025 and flank_max - flank_min > 0.008,
		"planet_volcanoes: generated flanks retained a uniform cone (height=%.4f range=%.4f)" % [flank_max, flank_max - flank_min])
	sliders.volcano_count.value = original_volcano_count
	await _planet_shape_scene_wait(demo, 30000)
	var same_seed: PackedVector4Array = generator.generated_volcanoes.duplicate()
	config.seed += 1
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	var changed_seed := generator.generated_volcanoes
	_check(same_seed.size() > 0 and same_seed.size() == changed_seed.size()
			and Vector3(same_seed[0].x, same_seed[0].y, same_seed[0].z).distance_to(
				Vector3(changed_seed[0].x, changed_seed[0].y, changed_seed[0].z)) > 0.01,
		"planet_volcanoes: changed seed did not change generated volcano descriptors")
	config.seed -= 1
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	var scaled_reference := generator.generated_volcanoes.duplicate()
	var scale_error := 0.0
	for scaled_radius in [4.0, 120.0]:
		sliders.radius.value = scaled_radius
		demo.queue_regen()
		await _planet_shape_scene_wait(demo, 30000)
		_check(generator.generated_volcanoes.size() == scaled_reference.size(),
			"planet_volcanoes: scaling changed descriptor count")
		for index in scaled_reference.size():
			var first := scaled_reference[index]
			var current := generator.generated_volcanoes[index]
			scale_error = maxf(scale_error, Vector3(first.x, first.y, first.z).distance_to(
				Vector3(current.x, current.y, current.z)))
			scale_error = maxf(scale_error, absf(first.w - current.w))
	_check(scale_error < 0.001,
		"planet_volcanoes: normalized descriptors changed with radius (%.6f)" % scale_error)
	demo.quality.set_tier(PlanetQualityProfile.Tier.MEDIUM)
	await _planet_shape_scene_wait(demo, 30000)
	_check(generator.generated_resolution == PlanetQualityProfile.RESOLUTION[PlanetQualityProfile.Tier.MEDIUM]
			and demo.eruptions.capacity == 192,
		"planet_volcanoes: medium quality did not update terrain and eruption budgets")
	var standalone := PlanetEruptionSystem.new()
	root.add_child(standalone)
	standalone.set_process(false)
	var test_config: PlanetConfig = config.duplicate()
	test_config.seed = 127
	standalone.start(test_config, generator.generated_volcanoes, 23.0, 0.32, 0.22,
		PlanetQualityProfile.Tier.LOW)
	for step in 30:
		standalone.advance(1.0 / 30.0)
	var positions := standalone.projectile_positions()
	_check(standalone.active_count <= standalone.capacity and standalone.active_count > 0,
		"planet_volcanoes: isolated eruption simulation missed its budget or emission")
	for position in positions:
		_check(position.is_finite(), "planet_volcanoes: projectile position is non-finite")
	var standalone_repeat := PlanetEruptionSystem.new()
	root.add_child(standalone_repeat)
	standalone_repeat.set_process(false)
	standalone_repeat.start(test_config, generator.generated_volcanoes, 23.0, 0.32, 0.22,
		PlanetQualityProfile.Tier.LOW)
	for step in 30:
		standalone_repeat.advance(1.0 / 30.0)
	_check(standalone_repeat.projectile_positions() == positions,
		"planet_volcanoes: fixed seed and step changed projectile positions")
	standalone_repeat.stop()
	standalone_repeat.queue_free()
	var normalized_positions := PackedVector3Array()
	for position in positions:
		normalized_positions.append(position / 23.0)
	var particle_scale_error := 0.0
	for scaled_radius in [4.0, 120.0]:
		var scaled_system := PlanetEruptionSystem.new()
		root.add_child(scaled_system)
		scaled_system.set_process(false)
		scaled_system.start(test_config, generator.generated_volcanoes, scaled_radius, 0.32, 0.22,
			PlanetQualityProfile.Tier.LOW)
		for step in 30:
			scaled_system.advance(1.0 / 30.0)
		var scaled_positions := scaled_system.projectile_positions()
		_check(scaled_positions.size() == normalized_positions.size(),
			"planet_volcanoes: particle count changed with radius")
		for index in mini(scaled_positions.size(), normalized_positions.size()):
			particle_scale_error = maxf(particle_scale_error,
				(scaled_positions[index] / scaled_radius).distance_to(normalized_positions[index]))
		scaled_system.stop()
		scaled_system.queue_free()
	_check(particle_scale_error < 0.0001,
		"planet_volcanoes: normalized eruption positions changed with radius (%.6f)" % particle_scale_error)
	standalone.stop()
	standalone.stop()
	_check(standalone.active_count == 0,
		"planet_volcanoes: stop did not clear active projectiles idempotently")
	standalone.queue_free()
	demo.generator.iso_level = generator.generated_radius * 5.0
	demo.queue_regen()
	await _planet_shape_scene_wait(demo, 30000)
	_check(demo.planet_mesh.mesh == null and generator.generated_volcanoes.is_empty()
			and demo.eruptions.active_count == 0 and demo.eruptions.capacity == 0
			and int(demo.view.surface.get_shader_parameter("volcano_count")) == 0
			and not demo.view.environment.glow_enabled,
		"planet_volcanoes: empty terrain retained volcano geometry or eruption runtime")
	demo.queue_free()
	await _boot_frames(3)
	settings.clear_sim("planet_demo")
	for key in saved:
		settings.set_sim_value("planet_demo", key, saved[key])
	settings._flush()
	manager.set_setting("planet_quality_profile", quality_saved)
	print("PLANET VOLCANOES count=%d field_delta=%.4f scale_error=%.6f particles=%d flank_range=%.4f" % [
		 same_seed.size(), field_delta, maxf(scale_error, particle_scale_error), positions.size(), flank_max - flank_min])
	_finish("planet_volcanoes")


func _planet_field_at(field: PackedFloat32Array, generator: PlanetGenerator, position: Vector3) -> float:
	var resolution: int = generator.generated_resolution
	var half: float = generator.generated_world_size * 0.5
	var grid := (position / (2.0 * half) + Vector3.ONE * 0.5) * float(resolution - 1)
	var base := Vector3i(floori(grid.x), floori(grid.y), floori(grid.z))
	var fraction := grid - Vector3(base)
	base.x = clampi(base.x, 0, resolution - 2)
	base.y = clampi(base.y, 0, resolution - 2)
	base.z = clampi(base.z, 0, resolution - 2)
	var value := 0.0
	for dz in 2:
		for dy in 2:
			for dx in 2:
				var weight := (fraction.x if dx == 1 else 1.0 - fraction.x)
				weight *= fraction.y if dy == 1 else 1.0 - fraction.y
				weight *= fraction.z if dz == 1 else 1.0 - fraction.z
				value += field[(base.z + dz) * resolution * resolution
					+ (base.y + dy) * resolution + base.x + dx] * weight
	return value


## ── mixopt ──────────────────────────────────────────────────────────────
## Boot-path probe for the Mixwell demo options and snapshot-cache churn: it
## instantiates res://scenes/mixwell_demo.tscn exactly like a player launch
## (GameManager.current_demo set, no harness) and drives the public option API.
##
## Checks:
## - every quality tier lands the tier-table spp in config AND in the dropdown
##   (the tier push passes the raw spp, the menu passes an index — both paths);
## - picking an official example re-syncs the Source dropdown;
## - the comparison overlay re-syncs the Display widget and drops diagnostics;
## - idle accumulation does not rebuild the render snapshot every frame.
##
## Log lines start with "MIXOPT ".

func _run_mixopt() -> void:
	await _boot_frames(2)
	var failures := 0
	var settings: Node = root.get_node("/root/UserSettings")
	settings.clear_sim("mixwell_demo")
	var manager: Node = root.get_node("/root/GameManager")
	manager.current_demo = "mixwell_demo"
	manager.set_setting("mixwell_quality_profile", 1)

	var demo: Node = load("res://scenes/mixwell_demo.tscn").instantiate()
	root.add_child(demo)
	for i in 10:
		await process_frame
	if not demo.solver.is_initialized():
		print("MIXOPT FAIL solver not initialized (GPU compute unavailable?)")
		quit(1)
		return
	print("MIXOPT boot ok quality=%s" % demo.quality.label())

	# Quality tiers: the raw spp must reach config and the dropdown item.
	var tier := (int(demo.quality.requested) + 1) % 4
	for step in 4:
		while demo._render_transition or not demo.solver.is_initialized():
			await process_frame
		demo.quality.set_tier(tier)
		for i in 4:
			await process_frame
		var expected: int = MixwellQualityProfile.values(tier).target_spp
		var actual: int = demo.config.target_spp
		if actual != expected:
			failures += 1
			print("MIXOPT FAIL tier %d config.target_spp=%d expected %d" % [tier, actual, expected])
		var node: OptionButton = demo.quality._controls["target_spp"].node
		var shown := MixwellConfig.SPP_TARGETS.find(expected)
		if node.selected != shown:
			failures += 1
			print("MIXOPT FAIL tier %d spp dropdown item=%d expected %d" % [tier, node.selected, shown])
		tier = (tier + 1) % 4
	if failures == 0:
		print("MIXOPT PASS quality tiers drive spp + dropdown")

	# Official examples must re-sync the Source dropdown (Fig. 15 grid -> source 0).
	while demo._render_transition or not demo.solver.is_initialized():
		await process_frame
	demo._select_official_example(4)
	await process_frame
	if demo.source_option.selected != demo.source_mode:
		failures += 1
		print("MIXOPT FAIL source dropdown %d != source_mode %d" % [
			demo.source_option.selected, demo.source_mode])
	elif demo.config.source_mode != 0 or demo.solver.get_boundary_mode() \
			!= demo.config.boundary_mode:
		failures += 1
		print("MIXOPT FAIL example source not applied to config/solver")
	else:
		print("MIXOPT PASS official example re-syncs Source dropdown")

	# The comparison overlay forces Result view: Display widget + diagnostics follow.
	while demo._render_transition or not demo.solver.is_initialized():
		await process_frame
	demo._select_display(4)
	if not demo.solver.diagnostics_enabled():
		failures += 1
		print("MIXOPT FAIL display 'Area error' did not enable diagnostics")
	demo._select_comparison(1)
	if demo.display_mode != 0 or demo.display_option.selected != 0:
		failures += 1
		print("MIXOPT FAIL comparison left display_mode=%d widget=%d" % [
			demo.display_mode, demo.display_option.selected])
	elif demo.solver.diagnostics_enabled():
		failures += 1
		print("MIXOPT FAIL diagnostics still enabled under comparison overlay")
	else:
		print("MIXOPT PASS comparison overlay re-syncs Display + diagnostics")
	demo._select_comparison(0)
	await process_frame

	# Idle accumulation: the snapshot cache must hold (no per-frame rebuilds).
	while demo._render_transition or not demo.solver.is_initialized():
		await process_frame
	var builds_before: int = demo.solver.snapshot_build_count
	for i in CHURN_FRAMES:
		await process_frame
	var built: int = demo.solver.snapshot_build_count - builds_before
	if built > MAX_IDLE_BUILDS:
		failures += 1
		print("MIXOPT FAIL snapshot rebuilt %dx in %d idle frames" % [built, CHURN_FRAMES])
	else:
		print("MIXOPT PASS snapshot cache held (%d builds / %d frames)" % [built, CHURN_FRAMES])
	if demo.status_label.text.is_empty():
		failures += 1
		print("MIXOPT FAIL status label empty")
	else:
		print("MIXOPT PASS status label populated")

	if failures == 0:
		print("MIXOPT PROBE DONE ok")
		quit(0)
	else:
		print("MIXOPT PROBE DONE failures=%d" % failures)
		quit(1)


## ── mixdraw ─────────────────────────────────────────────────────────────
## Freehand drawing benchmark for the Mixwell demo, booted like a player launch.
## Drives real mouse events (press, one motion per frame, release) along loops
## and reports, per stroke: mean/max frame time while drawing, retained vs drawn
## length, render size during the drag, and the time to reach target spp after
## release. Log lines start with "MIXDRAW ".

const MIXDRAW_STROKES := 8
const MIXDRAW_POINTS := 160
const MIXDRAW_STEP_PX := 14.0

func _mixdraw_mouse(position: Vector2, pressed: int) -> void:
	var event: InputEvent
	if pressed < 0:
		var motion := InputEventMouseMotion.new()
		motion.position = position
		motion.global_position = position
		motion.button_mask = MOUSE_BUTTON_MASK_LEFT
		event = motion
	else:
		var button := InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTON_LEFT
		button.pressed = pressed == 1
		button.position = position
		button.global_position = position
		event = button
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func _run_mixdraw() -> void:
	await _boot_frames(2)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	root.size = Vector2i(1280, 720)
	if _extra.size() > 1:
		var parts: PackedStringArray = _extra[1].split("x")
		root.size = Vector2i(int(parts[0]), int(parts[1]))
	var settings: Node = root.get_node("/root/UserSettings")
	settings.clear_sim("mixwell_demo")
	var manager: Node = root.get_node("/root/GameManager")
	manager.current_demo = "mixwell_demo"
	if not _extra.is_empty():
		manager.set_setting("mixwell_quality_profile", int(_extra[0]))
	var demo: Node = load("res://scenes/mixwell_demo.tscn").instantiate()
	root.add_child(demo)
	for i in 30:
		await process_frame
	if not demo.solver.is_initialized():
		print("MIXDRAW FAIL solver not initialized")
		quit(1)
		return
	print("MIXDRAW boot quality=%s spp=%d final_scale=%.2f render=%s" % [
		demo.quality.label(), demo.config.target_spp, demo.config.final_scale,
		demo.solver.get_render_size()])
	var canvas: Vector2 = demo.size
	var total_drawn := 0.0
	for stroke in MIXDRAW_STROKES:
		var centre := canvas * Vector2(0.3 + 0.08 * stroke, 0.45 + 0.03 * (stroke % 3))
		var radius := 90.0 + 15.0 * stroke
		var points: Array[Vector2] = []
		var angle := 0.0
		for i in MIXDRAW_POINTS:
			points.append(centre + Vector2(cos(angle), sin(angle)) * radius
					* (0.6 + 0.4 * float(i) / MIXDRAW_POINTS))
			angle += MIXDRAW_STEP_PX / radius
		_mixdraw_mouse(points[0], 1)
		await process_frame
		var drag_render: Vector2i = demo.solver.get_render_size()
		var frame_ms: Array[float] = []
		var drag_gpu := 0.0
		var last := Time.get_ticks_usec()
		for i in range(1, points.size()):
			_mixdraw_mouse(points[i], -1)
			total_drawn += points[i].distance_to(points[i - 1])
			await process_frame
			var now := Time.get_ticks_usec()
			frame_ms.append(float(now - last) / 1000.0)
			last = now
			drag_gpu = maxf(drag_gpu, float(demo.solver.get_timings().get("total", 0.0)))
		_mixdraw_mouse(points.back(), 0)
		for i in 600:
			await process_frame
			if not demo._render_transition and not demo._preview_active \
					and demo.sample_index >= demo.config.target_spp:
				break
		var mean := 0.0
		var worst := 0.0
		for value in frame_ms:
			mean += value
			worst = maxf(worst, value)
		mean /= maxf(frame_ms.size(), 1.0)
		var retained := 0.0
		for kept in demo.strokes:
			for i in range(1, kept.points_px.size()):
				retained += kept.points_px[i].distance_to(kept.points_px[i - 1])
		for i in 10:
			await process_frame
		print("MIXDRAW stroke %d drag_ms mean=%.1f max=%.1f segments=%d drag_render=%s drag_sample_gpu_max=%.2f final_render=%s final_sample_gpu=%.2f retained_px=%.0f/%.0f" % [
			stroke, mean, worst, demo.solver.get_segment_count(), drag_render, drag_gpu,
			demo.solver.get_render_size(), float(demo.solver.get_timings().get("total", 0.0)),
			retained, total_drawn])
	# Undo down to the first stroke: the baked prefix shrinks, so the map is
	# rebuilt from scratch at least once.
	while demo.strokes.size() > 1:
		var generation: int = demo.solver.create_render_snapshot().bake_generation
		var start := Time.get_ticks_usec()
		demo._undo()
		await process_frame
		await process_frame
		var rebuilt: bool = demo.solver.create_render_snapshot().bake_generation != generation
		print("MIXDRAW undo strokes=%d rebuilt=%s frames_ms=%.1f sample_gpu=%.2f baked=%d" % [
			demo.strokes.size(), rebuilt, float(Time.get_ticks_usec() - start) / 1000.0,
			float(demo.solver.get_timings().get("total", 0.0)), demo.solver.get_baked_segment_count()])
	print("MIXDRAW PROBE DONE")
	quit(0)


## ── mixshot ─────────────────────────────────────────────────────────────
## Screenshots for eyeballing the Mixwell demo at 1280x720: curve presets,
## then a freehand loop mid-drag (1 spp) and after convergence. Writes PNGs to
## the directory given as first argument. Log lines start with "MIXSHOT ".

func _mixshot_save(path: String) -> void:
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(path)
	print("MIXSHOT %s" % path)


func _run_mixshot() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var out_dir: String = _extra[0] if not _extra.is_empty() else "res://tmp"
	var manager: Node = root.get_node("/root/GameManager")
	manager.current_demo = "mixwell_demo"
	var demo: Node = load("res://scenes/mixwell_demo.tscn").instantiate()
	root.add_child(demo)
	for i in 20:
		await process_frame
	demo.experience.visible = false
	for preset in [6, 7, 15, 17]:
		demo._select_motion(preset)
		for i in 40:
			await process_frame
		await _mixshot_save("%s/preset_%02d.png" % [out_dir, preset])
	demo._select_official_example(0)
	demo.experience.visible = false
	for i in 20:
		await process_frame
	var centre: Vector2 = demo.size * 0.5
	_mixdraw_mouse(centre + Vector2(220.0, 0.0), 1)
	await process_frame
	for i in 1 + 140:
		var angle := float(i) * 0.06
		_mixdraw_mouse(centre + Vector2(cos(angle), sin(angle)) * (220.0 - float(i) * 0.9), -1)
		await process_frame
	await _mixshot_save("%s/drag.png" % out_dir)
	_mixdraw_mouse(centre, 0)
	for i in 60:
		await process_frame
	await _mixshot_save("%s/released.png" % out_dir)
	print("MIXSHOT DONE")
	quit(0)


## ── mixbake ─────────────────────────────────────────────────────────────
## Baked-map fidelity: two strokes replayed live are compared with the same
## strokes where the first one is baked into the map. The displacement fields
## must agree to a fraction of a pixel almost everywhere.
## Sentinel: "TEST PASS mixbake".

var _mixbake_readback: Array = []

func _mixbake_displacement(solver: MixwellSolver, strokes: Array, label: String,
		reset := true) -> PackedFloat32Array:
	if reset:
		solver.set_strokes([], 2)
	solver.set_strokes(strokes, 2)
	var snapshot = solver.create_render_snapshot()
	_mixbake_readback.clear()
	RenderingServer.call_on_render_thread(func() -> void:
		solver.reset_accumulation()
		solver.render_sample(0, snapshot)
		_mixbake_readback.append(solver.readback_displacement())
		solver.render_samples(1, 15, snapshot)
		var size := solver.get_render_size()
		var bytes := solver._rd.texture_get_data(solver.get_display_texture(), 0)
		var image := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBAH, bytes)
		image.convert(Image.FORMAT_RGB8)
		_mixbake_readback.append(image)
		if not _extra.is_empty():
			image.save_png("%s/mixbake_%s.png" % [_extra[0], label]))
	for i in 3:
		await process_frame
	return _mixbake_readback[0] if not _mixbake_readback.is_empty() else PackedFloat32Array()


func _mixbake_stroke(points: PackedVector2Array) -> MixwellStroke:
	var stroke := MixwellStroke.new()
	stroke.radius_px = 18.0
	stroke.points_px = points
	return stroke


## Live reference (window large enough for both strokes) against the same
## strokes with the first one baked; returns the error distribution in pixels.
func _mixbake_case(solver: MixwellSolver, name: String, strokes: Array,
		strict := true) -> Dictionary:
	solver.live_segment_limit = 256
	var live := await _mixbake_displacement(solver, strokes, name + "_live")
	var live_image: Image = _mixbake_readback[1] if _mixbake_readback.size() > 1 else null
	var live_baked := solver.get_baked_segment_count()
	solver.live_segment_limit = strokes[1].segment_count() + 2
	var baked := await _mixbake_displacement(solver, strokes, name + "_baked")
	var baked_image: Image = _mixbake_readback[1] if _mixbake_readback.size() > 1 else null
	var baked_count := solver.get_baked_segment_count()
	var speckles := 0
	if live_image != null and baked_image != null:
		for y in live_image.get_height():
			for x in live_image.get_width():
				var a := live_image.get_pixel(x, y)
				var b := baked_image.get_pixel(x, y)
				if maxf(maxf(absf(a.r - b.r), absf(a.g - b.g)), absf(a.b - b.b)) > 0.15:
					speckles += 1
	print("MIXBAKE %s colour_diff_px=%d" % [name, speckles])
	_check(live_baked == 0 and baked_count == strokes[0].segment_count(),
		"mixbake %s: expected 0/%d baked segments, got %d/%d" % [name,
		strokes[0].segment_count(), live_baked, baked_count])
	var pixel_count := live.size() / 2
	_check(pixel_count > 0 and baked.size() == live.size(), "mixbake %s: readback missing" % name)
	var pixel := 2.0 / float(solver.get_render_size().y)
	var errors := PackedFloat32Array()
	var moved := 0
	var total := 0.0
	for index in range(0, mini(live.size(), baked.size()), 2):
		var error := Vector2(live[index] - baked[index], live[index + 1] - baked[index + 1]).length() / pixel
		errors.append(error)
		total += error
		if Vector2(live[index], live[index + 1]).length() > pixel:
			moved += 1
	errors.sort()
	var result := {
		"moved": moved,
		"mean": total / float(maxi(pixel_count, 1)),
		"p99": errors[int(errors.size() * 0.99)] if not errors.is_empty() else INF,
		"p999": errors[int(errors.size() * 0.999)] if not errors.is_empty() else INF,
		"worst": errors[errors.size() - 1] if not errors.is_empty() else INF,
	}
	print("MIXBAKE %s moved_px=%d mean=%.5f p99=%.4f p999=%.4f worst=%.3f" % [name,
		result.moved, result.mean, result.p99, result.p999, result.worst])
	_check(moved > 1000, "mixbake %s: strokes barely moved the field" % name)
	result["colour_diff"] = speckles
	if strict:
		_check(result.mean < 0.02, "mixbake %s: mean deviation %.4f px" % [name, result.mean])
		_check(result.p99 < 0.05, "mixbake %s: p99 deviation %.4f px" % [name, result.p99])
		_check(speckles <= 4, "mixbake %s: %d pixels differ in colour" % [name, speckles])
	return result


func _run_mixbake() -> void:
	await _boot_frames(2)
	var size := Vector2i(640, 360)
	var solver := MixwellSolver.new()
	solver.initialize(size, MixwellConfig.new(), size)
	solver.set_preset(2)
	# The baked map now serves the drawing preview only (converging samples
	# evaluate strokes exactly); this measures that preview's fidelity.
	solver.set_exact_strokes(false)
	RenderingServer.call_on_render_thread(solver.init_render.bind(solver.create_render_snapshot()))
	for i in 3:
		await process_frame
	_check(solver.is_initialized(), "mixbake: GPU solver did not initialize")
	var path := PackedVector2Array()
	for index in 21:
		var angle := float(index) * 0.22
		path.append(Vector2(320.0, 180.0) + Vector2(cos(angle), sin(angle)) * (60.0 + 3.0 * index))
	var head := _mixbake_stroke(path.slice(0, 13))
	var crossing := PackedVector2Array()
	for index in 11:
		crossing.append(Vector2(170.0, 60.0).lerp(Vector2(470.0, 300.0), float(index) / 10.0))
	# A stroke resumed at the previous tine end drags material from the map's
	# crease; one crossing it from elsewhere is the common case and stays tight.
	await _mixbake_case(solver, "continue", [head, _mixbake_stroke(path.slice(12))])
	var cross := await _mixbake_case(solver, "cross", [head, _mixbake_stroke(crossing)])
	_check(cross.p999 < 1.0, "mixbake cross: p99.9 deviation %.3f px" % cross.p999)
	# A head longer than the replay budget: the crossing reads the bare map.
	var long_path := PackedVector2Array()
	for index in 141:
		var angle := float(index) * 0.05
		long_path.append(Vector2(320.0, 180.0) + Vector2(cos(angle), sin(angle))
				* (40.0 + 0.9 * float(index)))
	var long_head := _mixbake_stroke(long_path)
	long_head.points_px = PackedVector2Array()
	for point in long_path:
		long_head.append_drag_point(point, 4.0)
	var old := await _mixbake_case(solver, "old", [long_head, _mixbake_stroke(crossing)], false)
	var render := solver.get_render_size()
	_check(old.colour_diff * 200 < render.x * render.y,
		"mixbake old: %d pixels differ in colour" % old.colour_diff)
	# Undo of a partially baked stroke restores a keyframe copy: it must
	# match a map rebuilt from scratch with the same baked strokes.
	solver.live_segment_limit = 13
	var growing := _mixbake_stroke(crossing.slice(0, 3))
	await _mixbake_displacement(solver, [head, growing], "grow_a")
	growing.points_px = crossing
	for index in 20:
		growing.points_px.append(Vector2(470.0, 300.0) - Vector2(float(index + 1) * 12.0, 0.0))
	await _mixbake_displacement(solver, [head, growing], "grow_b", false)
	var grown_generation: int = solver.create_render_snapshot().bake_generation
	var rewound := await _mixbake_displacement(solver, [head], "rewound", false)
	_check(solver.create_render_snapshot().bake_generation == grown_generation
			and solver.get_baked_segment_count() == 12,
		"mixbake: undo did not rewind to a keyframe")
	solver.live_segment_limit = 1
	var rebuilt := await _mixbake_displacement(solver, [head, MixwellStroke.new()], "rebuilt")
	var rewind_error := 0.0
	for index in mini(rewound.size(), rebuilt.size()):
		rewind_error = maxf(rewind_error, absf(rewound[index] - rebuilt[index]))
	print("MIXBAKE rewind max_error=%.9f" % rewind_error)
	_check(rewound.size() > 0 and rewound.size() == rebuilt.size() and rewind_error < 1.0e-6,
		"mixbake: rewound map differs from a rebuild by %.9f" % rewind_error)
	RenderingServer.call_on_render_thread(solver.free_render)
	await process_frame
	_finish("mixbake")


## ── tornado_boot_look ───────────────────────────────────────────────────
## Boot-parity probe: instantiates the tornado demo the way a player run does
## (no capture harness, no apply_look call) and asserts the look state
## _apply_storm_type(0) must apply at boot. The funnel/particles historically
## kept their brown shader-default dust when the boot call was missing, which
## capture-only validation masked because the harness always calls apply_look.
## Sentinel: "TEST PASS tornado_boot_look" (GPU phase of tests/run_tests.sh).

func _check_boot_look() -> void:
	_check(_demo.get("storm_type") == 0,
		"boot did not leave storm_type at the Normal default")
	var funnel_mat: ShaderMaterial = _demo.get_node("Tornado/FunnelVolume").material_override
	var cloud_mat: ShaderMaterial = _demo.get_node("Tornado/CloudDeck").material_override
	var dust_mat: ShaderMaterial = _demo.get_node("Tornado/DustParticles").process_material
	var skirt_mat: ShaderMaterial = _demo.get_node("Tornado/SkirtParticles").process_material
	var ground_mesh: MeshInstance3D = _demo.get_node("Ground/MeshInstance3D")
	var ground_mat: Material = ground_mesh.material_override \
		if ground_mesh.material_override != null \
		else ground_mesh.get_surface_override_material(0)
	_check(ground_mat is ShaderMaterial
		and (ground_mat as ShaderMaterial).shader != null
		and (ground_mat as ShaderMaterial).shader.resource_path == GROUND_SHADER_PATH,
		"ground does not use %s at boot" % GROUND_SHADER_PATH)
	_check(_param(funnel_mat, "storm_type") == 0
		and _param(cloud_mat, "storm_type") == 0
		and _param(ground_mat as ShaderMaterial, "storm_type") == 0,
		"boot did not push storm_type into the funnel/cloud/ground materials")
	var storm_color: Color = _demo.get("storm_color")
	_check(_param_color(funnel_mat, "funnel_color", storm_color),
		"boot funnel_color %s does not match the storm color %s" % [
			_param(funnel_mat, "funnel_color"), storm_color])
	var deck_tone: Color = storm_color.lerp(Color(0.5, 0.52, 0.57), 0.22)
	_check(_param_color(funnel_mat, "deck_color", deck_tone),
		"boot deck_color %s does not match the derived deck tone %s" % [
			_param(funnel_mat, "deck_color"), deck_tone])
	_check(_param_color(cloud_mat, "cloud_color", deck_tone),
		"boot cloud_color %s does not match the derived deck tone %s" % [
			_param(cloud_mat, "cloud_color"), deck_tone])
	var dust_color := Color(0.46, 0.46, 0.48)
	_check(_param_color(funnel_mat, "dust_color", dust_color)
		and _param_color(cloud_mat, "dust_color", dust_color),
		"boot kept the shader-default dust color on the funnel/cloud")
	_check(_param_color(dust_mat, "particle_color", dust_color)
		and _param_color(skirt_mat, "particle_color", dust_color),
		"boot kept the shader-default particle color on the dust/skirt particles")
	_check(_param_color(ground_mat as ShaderMaterial, "ground_a", Color(0.33, 0.31, 0.17))
		and _param_color(ground_mat as ShaderMaterial, "ground_b", Color(0.15, 0.2, 0.1))
		and _param_color(ground_mat as ShaderMaterial, "ground_accent", Color(0.17, 0.14, 0.11))
		and _paramf(ground_mat as ShaderMaterial, "ground_glow", 0.0),
		"boot did not apply the Normal ground palette")
	var env: Environment = _demo.get_node("WorldEnvironment").environment
	_check(env.background_mode == Environment.BG_SKY
		and _color_near(env.fog_light_color, Color(0.3, 0.32, 0.37))
		and _color_near(env.ambient_light_color, Color(0.5, 0.52, 0.57)),
		"boot did not apply the Normal environment palette")


func _param(material: Material, parameter: StringName) -> Variant:
	return (material as ShaderMaterial).get_shader_parameter(parameter)


func _param_color(material: ShaderMaterial, parameter: StringName,
		expected: Color) -> bool:
	var value: Variant = material.get_shader_parameter(parameter)
	return value is Color and _color_near(value, expected)


func _paramf(material: ShaderMaterial, parameter: StringName, expected: float) -> bool:
	var value: Variant = material.get_shader_parameter(parameter)
	return value is float and absf(value - expected) < 1.0e-4


func _color_near(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) < 1.0e-4 and absf(a.g - b.g) < 1.0e-4 \
		and absf(a.b - b.b) < 1.0e-4 and absf(a.a - b.a) < 1.0e-4


## ── fps ─────────────────────────────────────────────────────────────────
## Quality-tier fps probe: loads a demo, applies a tier through its
## SimQualityState, and reports the average fps over a wall-clock window with
## vsync off. Read-only with respect to persistence — GameManager.set_setting
## only touches the in-memory dictionary, and the process quits without saving.
##
##   tests/probe.sh fps nbody_demo medium
##   godot -s res://tests/probe.gd -- fps target=ocean_demo tier=3 seconds=6

func _fps_parse_args() -> bool:
	for arg in _extra:
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() == 1:
			_fps_set_target(arg)
			continue
		var value: String = split[1]
		match String(split[0]):
			"target": _fps_set_target(value)
			"tier":
				var lowered := value.to_lower()
				_tier = TIER_NAMES.find(lowered)
				if _tier < 0:
					_tier = clampi(int(value), 0, TIER_NAMES.size() - 1)
			"seconds": _seconds = clampf(float(value), 1.0, 60.0)
			"warmup": _warmup = maxi(0, int(value))
			"settle": _fps_settle_seconds = clampf(float(value), 0.0, 60.0)
			"size":
				var dims := value.split("x")
				if dims.size() == 2:
					_size = Vector2i(maxi(16, int(dims[0])), maxi(16, int(dims[1])))
			"bodies": _fps_bodies = clampi(int(value), 1, 40)
			"medium": _fps_medium = clampi(int(value), 0, 4)
			"param":
				var assignment := value.split(":", true, 1)
				if assignment.size() == 2:
					_fps_params[String(assignment[0])] = float(assignment[1])
			"profile": _fps_profile = value == "1" or value.to_lower() == "true"
	if _scene_path == "" or _tier < 0:
		push_error("FPS PROBE FAIL: need a demo target and tier=" + str(TIER_NAMES))
		quit(1)
		return false
	return true


func _fps_set_target(value: String) -> void:
	if "://" in value:
		_scene_path = value
		return
	for entry in GameManager.DEMOS:
		if entry.key == value:
			_scene_path = entry.scene
			root.get_node("GameManager").set("current_demo", entry.key)
			return
	push_error("FPS PROBE FAIL: unknown demo key %s" % value)
	quit(1)


func _run_fps() -> void:
	await process_frame
	if not await _fps_wait_ready():
		return
	if _demo.has_method("set_quality_profile"):
		_demo.set_quality_profile(_tier)
	elif "quality" in _demo and _demo.quality is SimQualityState:
		_demo.quality.set_tier(_tier)
	else:
		push_error("FPS PROBE FAIL: %s has no quality state" % _scene_path)
		quit(1)
		return
	if not await _fps_wait_ready():
		return
	if not _fps_params.is_empty():
		if not _demo.has_method("set_capture_params"):
			push_error("FPS PROBE FAIL: target does not support parameter overrides")
			quit(1)
			return
		await _demo.set_capture_params(_fps_params)
		if not await _fps_wait_ready():
			return
	if _fps_medium >= 0:
		if not _demo.has_method("set_capture_medium"):
			push_error("FPS PROBE FAIL: target does not support medium selection")
			quit(1)
			return
		_demo.set_capture_medium(_fps_medium)
	if _fps_bodies > 0:
		if not _demo.has_method("_throw_object"):
			push_error("FPS PROBE FAIL: target does not support body population")
			quit(1)
			return
		_demo.set("max_objects", _fps_bodies)
		_demo.set("_object_index", 3)
		_demo.set("_object_density_kg_m3", 650.0)
		_demo.set("_throw_speed_m_s", 1.0)
		var bodies: Array = _demo.get("bodies")
		while bodies.size() < _fps_bodies:
			_demo.call("_throw_object")
			bodies = _demo.get("bodies")
	# UserSettings restores the persisted window size once the autoloads are in;
	# force the requested size back so the measurement is deterministic.
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	var settle_deadline := Time.get_ticks_usec() + int(_fps_settle_seconds * 1_000_000.0)
	while Time.get_ticks_usec() < settle_deadline:
		await process_frame
	for frame in _warmup:
		await process_frame
	if _fps_profile and _demo.has_method("set_capture_profiling"):
		_demo.set_capture_profiling(true)
	var frames := 0
	var t0 := Time.get_ticks_usec()
	var deadline := t0 + int(_seconds * 1_000_000.0)
	while Time.get_ticks_usec() < deadline:
		await process_frame
		frames += 1
	var elapsed := float(Time.get_ticks_usec() - t0) / 1_000_000.0
	var population := ""
	if _demo.has_method("_throw_object"):
		var live_bodies: Array = _demo.get("bodies")
		population = " bodies=%d" % live_bodies.size()
	print("FPS PROBE target=%s tier=%s fps=%.1f frames=%d seconds=%.2f settle=%.1f size=%dx%d%s" % [
		_scene_path.get_file().get_basename(), TIER_NAMES[_tier],
		float(frames) / elapsed, frames, elapsed, _fps_settle_seconds,
		_size.x, _size.y, population])
	if _fps_profile and _demo.has_method("capture_metadata"):
		print(_demo.capture_metadata("fps"))
	quit(0)


## Same readiness contract as capture_demo: demos expose capture_ready() when
## their GPU resources are up, and a tier switch can rebuild them.
func _fps_wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 20000
	while _demo.has_method("capture_ready") and not _demo.capture_ready() \
			and Time.get_ticks_msec() < deadline:
		await process_frame
	if _demo.has_method("capture_ready") and not _demo.capture_ready():
		push_error("FPS PROBE FAIL: target did not become ready")
		quit(1)
		return false
	return true


## ── foam_convergence / foam_histogram (shared readback helpers) ─────────

func _half(bits: int) -> float:
	var exponent := (bits >> 10) & 0x1f
	if exponent == 31:
		return NAN
	var sign := -1.0 if bits & 0x8000 else 1.0
	var mantissa := bits & 0x3ff
	if exponent == 0:
		return sign * mantissa * pow(2.0, -24.0)
	return sign * (1.0 + mantissa / 1024.0) * pow(2.0, exponent - 15)


func _read_texture(rid: RID, layer: int, expected_bytes: int = 0) -> PackedByteArray:
	var data: PackedByteArray = await TextureReadback.new().read_layer(rid, layer,
		expected_bytes)
	if data.is_empty():
		push_error("PROBE FAIL: texture readback failed (timeout or size mismatch)")
	return data


func _foam_base(data: PackedByteArray, size: int) -> PackedByteArray:
	var base_bytes := size * size * 8
	var expected := 0
	var mip_size := size
	while mip_size > 0:
		expected += mip_size * mip_size * 8
		mip_size /= 2
	if data.size() != expected:
		return PackedByteArray()
	return data.slice(0, base_bytes)


## ── foam_convergence ────────────────────────────────────────────────────
## Reads back normal/foam textures at frames 60/180/600/1800/3600, prints
## "FOAM CONVERGENCE" stats, fails on non-finite/unbounded fields.

func _foam_source_stats(data: PackedByteArray, size: int) -> Dictionary:
	var finite := 0
	var active := 0
	var sum := 0.0
	for i in size * size:
		var value := _half(data.decode_u16(i * 8 + 6))
		if is_nan(value) or is_inf(value):
			continue
		finite += 1
		sum += value
		if value > 0.035:
			active += 1
	return {
		"mean": sum / maxf(float(finite), 1.0),
		"coverage": float(active) / maxf(float(finite), 1.0),
		"finite": finite,
		"expected": size * size,
	}


func _foam_stats(data: PackedByteArray, size: int) -> Dictionary:
	var finite := 0
	var persistent_sum := 0.0
	var fresh_sum := 0.0
	var maximum := 0.0
	var minimum := 0.0
	for i in size * size:
		var persistent := data.decode_float(i * 8)
		var fresh := data.decode_float(i * 8 + 4)
		if is_nan(persistent) or is_inf(persistent) \
				or is_nan(fresh) or is_inf(fresh):
			continue
		finite += 1
		persistent_sum += persistent
		fresh_sum += fresh
		maximum = maxf(maximum, maxf(persistent, fresh))
		minimum = minf(minimum, minf(persistent, fresh))
	var divisor := maxf(float(finite), 1.0)
	return {
		"persistent": persistent_sum / divisor,
		"fresh": fresh_sum / divisor,
		"max": maximum,
		"min": minimum,
		"finite": finite,
		"expected": size * size,
	}


func _run_foam_convergence() -> void:
	var demo = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline \
			and not (demo.solver.initialized and demo.texture_bound):
		await process_frame
	if not demo.solver.initialized or not demo.texture_bound:
		push_error("FOAM PROBE FAIL: ocean did not initialize before deadline")
		demo.queue_free()
		quit(1)
		return
	demo.set_quality_profile(OceanQualityProfile.Tier.MEDIUM)
	deadline = Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline and not (demo.solver.initialized and demo.texture_bound):
		await process_frame
	if not demo.solver.initialized or not demo.texture_bound:
		push_error("FOAM PROBE FAIL: quality did not initialize")
		quit(1)
		return
	demo.apply_preset(3)
	demo.set_capture_time(20.0)
	demo.set_capture_fixed_delta(FIXED_DT)
	demo.set_capture_ui(false)
	demo.set_capture_interaction(false)
	demo.set_frozen(false)
	var elapsed := 0
	var map_size: int = demo.solver.map_size
	var near_size: int = demo.solver.foam_near_size
	print("FOAM PROBE preset=Storm quality=High seed=1000,31337 domains=%s map_size=%d near_size=%d" % [
		demo.solver.foam_field_domains(), map_size, near_size])
	for target in CONV_SAMPLE_FRAMES:
		while elapsed < target:
			demo.move_capture_camera(Vector3(0.5, 0.0, 0.0))
			await process_frame
			elapsed += 1
		demo.set_frozen(true)
		var lines: Array[String] = []
		for layer in 3:
			var normal := await _read_texture(demo.solver.get_normal_tex_rid(), layer,
				map_size * map_size * 8)
			var foam := _foam_base(await _read_texture(
				demo.solver.get_foam_near_read_tex_rid(), layer), near_size)
			if normal.is_empty() or foam.is_empty():
				push_error("FOAM PROBE FAIL: empty layer %d at frame %d" % [layer, target])
				demo.queue_free()
				quit(1)
				return
			var source := _foam_source_stats(normal, map_size)
			var field := _foam_stats(foam, near_size)
			if source.finite != source.expected or field.finite != field.expected or field.max > 1.0 or field.min < 0.0:
				push_error("FOAM PROBE FAIL: non-finite or unbounded field")
				quit(1)
				return
			lines.append("layer=%d cascade_source_mean=%.6f cascade_source_cov=%.6f persistent_mean=%.6f fresh_mean=%.6f max=%.6f source_finite=%d/%d foam_finite=%d/%d" % [
				layer, source.mean, source.coverage, field.persistent, field.fresh,
				field.max, source.finite, source.expected, field.finite, field.expected])
		print("FOAM CONVERGENCE frame=%d seconds=%.1f state=%s %s" % [
			target, float(target) * FIXED_DT, JSON.stringify(demo.solver.foam_state()), " | ".join(lines)])
		demo.set_frozen(false)
	demo.queue_free()
	await process_frame
	print("FOAM CONVERGENCE DONE")
	quit(0)


## ── foam_histogram ──────────────────────────────────────────────────────
## Runs 600 frames, reads back foam layers, prints "HISTO" stats +
## source-alpha histograms.

func _field_stats(source: PackedByteArray, source_size: int,
		foam: PackedByteArray, foam_size: int) -> Dictionary:
	var source_texels := source_size * source_size
	var foam_texels := foam_size * foam_size
	var source_sum := 0.0
	var persistent_sum := 0.0
	var fresh_sum := 0.0
	var maximum := 0.0
	var source_finite := 0
	var foam_finite := 0
	var source_active := 0
	for i in source_texels:
		var source_value := _half(source.decode_u16(i * 8 + 6))
		if is_nan(source_value) or is_inf(source_value):
			continue
		source_finite += 1
		source_sum += source_value
		if source_value > 0.035:
			source_active += 1
	for i in foam_texels:
		var persistent := foam.decode_float(i * 8)
		var fresh := foam.decode_float(i * 8 + 4)
		if is_nan(persistent) or is_inf(persistent) \
				or is_nan(fresh) or is_inf(fresh):
			continue
		foam_finite += 1
		persistent_sum += persistent
		fresh_sum += fresh
		maximum = maxf(maximum, maxf(persistent, fresh))
	var source_divisor := maxf(float(source_finite), 1.0)
	var foam_divisor := maxf(float(foam_finite), 1.0)
	return {
		"source_mean": source_sum / source_divisor,
		"source_coverage": float(source_active) / source_divisor,
		"persistent_mean": persistent_sum / foam_divisor,
		"fresh_mean": fresh_sum / foam_divisor,
		"max": maximum,
		"finite": foam_finite,
		"expected": foam_texels,
		"source_finite": source_finite,
		"source_expected": source_texels,
	}


func _histogram(data: PackedByteArray, size: int, offset: int, stride: int) -> String:
	var bins := PackedInt32Array()
	bins.resize(21)
	var count := 0
	for i in range(0, size * size, stride):
		var value := _half(data.decode_u16(i * 8 + offset))
		if is_nan(value) or is_inf(value):
			continue
		bins[mini(int(clampf(value, 0.0, 1.0) * 20.0), 20)] += 1
		count += 1
	var line := ""
	for bin in 21:
		line += " %.0f" % (float(bins[bin]) * 100.0 / maxf(float(count), 1.0))
	return line


func _run_foam_histogram() -> void:
	var demo = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	await process_frame
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline \
			and not (demo.solver.initialized and demo.texture_bound):
		await process_frame
	if not demo.solver.initialized or not demo.texture_bound:
		push_error("HISTO FAIL: ocean did not initialize before deadline")
		demo.queue_free()
		quit(1)
		return
	demo.apply_preset(3)
	demo.set_capture_time(20.0)
	demo.set_capture_fixed_delta(1.0 / 30.0)
	demo.set_frozen(false)
	for frame in 600:
		await process_frame
	demo.set_frozen(true)
	await process_frame
	var size: int = demo.solver.foam_near_size
	var map_size: int = demo.solver.map_size
	var normal_layers: Array[PackedByteArray] = []
	var foam_layers: Array[PackedByteArray] = []
	for layer in 3:
		normal_layers.append(await _read_texture(demo.solver.get_normal_tex_rid(), layer,
			map_size * map_size * 8))
		foam_layers.append(_foam_base(await _read_texture(
			demo.solver.get_foam_near_read_tex_rid(), layer), size))
		if normal_layers[layer].is_empty() or foam_layers[layer].is_empty():
			push_error("HISTO FAIL: empty layer %d readback" % layer)
			demo.queue_free()
			quit(1)
			return
		var stats := _field_stats(normal_layers[layer], map_size, foam_layers[layer], size)
		if stats.finite != stats.expected or stats.source_finite != stats.source_expected:
			push_error("HISTO FAIL: non-finite field")
			quit(1)
			return
		print("HISTO layer=%d cascade_source_mean=%.6f cascade_source_cov=%.6f persistent_mean=%.6f fresh_mean=%.6f max=%.6f finite=%d/%d source_finite=%d/%d" % [
			layer, stats.source_mean, stats.source_coverage, stats.persistent_mean,
			stats.fresh_mean, stats.max, stats.finite, stats.expected,
			stats.source_finite, stats.source_expected])
		print("HISTO layer=%d source_alpha:%s" % [layer,
			_histogram(normal_layers[layer], map_size, 6, 4)])
	demo.queue_free()
	await process_frame
	print("HISTO DONE")
	quit(0)


func _run_river_slope() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var speed := 0.85
	var cell := 0.125
	var output_dir := ProjectSettings.globalize_path("res://tmp/river-slope-probe")
	var grades: Array[float] = [0.05, 0.15, 0.30]
	var headings: Array[Vector2] = [Vector2(0.0, -1.0), Vector2(1.0, 0.0), Vector2(1.0, -1.0)]
	var window := Vector2(16.0, 24.0)
	var seconds := 10.0
	var shift := Vector2.ZERO
	var guidance := Vector2(1.0, 5.0)
	for arg in _extra:
		var pair := arg.split("=", true, 1)
		if pair[0] == "speed":
			speed = float(pair[1])
		elif pair[0] == "grades":
			grades.assign(Array(pair[1].split(",")).map(func(value: String) -> float: return float(value)))
		elif pair[0] == "headings":
			var names := {"z": Vector2(0.0, -1.0), "x": Vector2(1.0, 0.0), "diagonal": Vector2(1.0, -1.0)}
			headings.assign(Array(pair[1].split(",")).map(func(value: String) -> Vector2: return names[value]))
		elif pair[0] == "current_hz":
			guidance.x = float(pair[1])
		elif pair[0] == "level_hz":
			guidance.y = float(pair[1])
		elif pair[0] == "shift":
			shift = Vector2(float(pair[1].get_slice(",", 0)), float(pair[1].get_slice(",", 1)))
		elif pair[0] == "seconds":
			seconds = float(pair[1])
		elif pair[0] == "window":
			window = Vector2.ZERO if pair[1] == "0" else Vector2(16.0, 24.0)
		elif pair[0] == "cell":
			cell = float(pair[1])
		elif pair[0] == "out":
			output_dir = pair[1] if pair[1].begins_with("/") else ProjectSettings.globalize_path("res://" + pair[1])
	DirAccess.make_dir_recursive_absolute(output_dir)
	var scene := _river_probe_stage()
	var camera := scene.get_node("Camera") as Camera3D
	var all_pass := true
	for grade in grades:
		for heading in headings:
			all_pass = await _river_slope_case(scene, camera, grade, heading, speed, guidance, cell, window, seconds, shift, output_dir) and all_pass
	_check(all_pass, "river_slope: every channel must keep its water, depth, banks and foam within the criteria")
	scene.queue_free()
	_finish("river_slope")


func _river_slope_case(scene: Node3D, camera: Camera3D, grade: float, heading: Vector2,
		speed: float, guidance: Vector2, cell: float, window: Vector2, seconds: float, shift: Vector2, output_dir: String) -> bool:
	var field := SlopeLandscape.new(grade, heading, Vector2(40.0, 40.0))
	var config := RiverConfig.new()
	config.water_level_m = 0.0
	config.speed_m_s = speed
	config.current_guidance_hz = guidance.x
	config.level_guidance_hz = guidance.y
	var river := _river_probe_system(field, config, camera)
	river.swe_window_m = window
	river.swe_cell_m = cell
	river.fixed_delta_s = 1.0 / 60.0
	camera.global_transform = Transform3D(Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0)), Vector3(shift.x, 30.0, shift.y))
	var ground := MeshInstance3D.new()
	ground.mesh = _river_slope_ground(field)
	scene.add_child(ground)
	scene.add_child(river)
	river.start()
	var deadline := Time.get_ticks_msec() + 30000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	var name := "grade%02d_%s" % [roundi(grade * 100.0), "z" if heading.x == 0.0 else ("x" if heading.y == 0.0 else "diagonal")]
	if not river.swe.initialized:
		print("RIVER SLOPE %s FAIL: solver did not initialize" % name)
		river.queue_free()
		ground.queue_free()
		return false
	river.swe.profiling = true
	var gpu_ms := 0.0
	var frames := roundi(seconds * 60.0)
	for frame in frames:
		await process_frame
		if frame >= frames / 2:
			gpu_ms += river.swe.gpu_ms() / float(frames - frames / 2)
	river.frozen = true
	await _boot_frames(3)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("%s/%s.png" % [output_dir, name])
	var snapshot: Dictionary = river.swe.solver.snapshot()
	var grid: Vector2i = river.swe.solver.grid
	var size := grid.x * grid.y * 16
	var surface := (await TextureReadback.new().read_layer(snapshot.surface, 0, size)).to_float32_array()
	var terrain := (await TextureReadback.new().read_layer(snapshot.terrain, 0, size)).to_float32_array()
	var foam := (await TextureReadback.new().read_layer(snapshot.foam, 0, size)).to_float32_array()
	var region: Rect2 = river.swe.region_m
	var wet := 0
	var kept := 0
	var core := 0
	var off_depth := 0
	var overtopped := 0
	var overtop_max := 0.0
	var foamy := 0
	var ratios := PackedFloat32Array()
	var depth_map := Image.create(grid.x, grid.y, false, Image.FORMAT_RGB8)
	for y in grid.y:
		for x in grid.x:
			var point := region.position + (Vector2(x, y) + Vector2.ONE * 0.5) * river.swe.cell_m
			var i := (y * grid.x + x) * 4
			var reference := maxf(terrain[i + 1] - terrain[i], 0.0)
			var depth := surface[i + 3]
			depth_map.set_pixel(x, y, Color(clampf(depth - reference, 0.0, 0.5) * 2.0, clampf(reference, 0.0, 0.3) / 0.3, clampf(reference - depth, 0.0, 0.3) / 0.3))
			if minf(minf(point.x - region.position.x, region.end.x - point.x),
					minf(point.y - region.position.y, region.end.y - point.y)) < 2.5:
				continue
			if reference <= 0.015:
				if depth > 0.05:
					overtopped += 1
				overtop_max = maxf(overtop_max, depth)
				continue
			wet += 1
			kept += int(depth > 0.015)
			foamy += int(foam[i] > 0.5)
			if reference >= 0.2:
				core += 1
				var ratio := depth / reference
				ratios.append(ratio)
				off_depth += int(ratio < 0.8 or ratio > 1.2)
	ratios.sort()
	depth_map.save_png("%s/%s_depth.png" % [output_dir, name])
	var kept_pct := 100.0 * kept / maxf(wet, 1.0)
	var off_pct := 100.0 * off_depth / maxf(core, 1.0)
	var foam_pct := 100.0 * foamy / maxf(wet, 1.0)
	var passed := wet > 0 and kept_pct >= 99.0 and off_pct <= 1.0 and overtopped == 0 and foam_pct <= 0.5
	print("RIVER SLOPE %s speed=%.2f guidance_hz=%.2f/%.2f cell=%.3f wet_cells=%d kept=%.2f%% depth_p01=%.3f depth_p50=%.3f depth_p99=%.3f outside_80_120=%.2f%% overtop_cells=%d overtop_max_m=%.3f foam=%.2f%% gpu_ms=%.3f %s" % [
		name, speed, guidance.x, guidance.y, river.swe.cell_m, wet, kept_pct,
		ratios[int(ratios.size() * 0.01)] if not ratios.is_empty() else 0.0,
		ratios[int(ratios.size() * 0.5)] if not ratios.is_empty() else 0.0,
		ratios[mini(int(ratios.size() * 0.99), ratios.size() - 1)] if not ratios.is_empty() else 0.0,
		off_pct, overtopped, overtop_max, foam_pct, gpu_ms, "PASS" if passed else "FAIL"])
	river.queue_free()
	ground.queue_free()
	await _boot_frames(2)
	return passed


func _run_river_spill() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var seconds := 20.0
	var spills := true
	var domain_m := 24.0
	for arg in _extra:
		var pair := arg.split("=", true, 1)
		if pair[0] == "seconds":
			seconds = float(pair[1])
		elif pair[0] == "spill":
			spills = pair[1] != "0"
		elif pair[0] == "domain":
			domain_m = float(pair[1])
	var scene := _river_probe_stage()
	var camera := scene.get_node("Camera") as Camera3D
	camera.global_transform = Transform3D(Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0)), Vector3(0.0, 30.0, 0.0))
	var lips := _spill_probe_lips()
	var field := _spill_probe_field(lips, domain_m)
	field.spills = spills
	var config := RiverConfig.new()
	config.water_level_m = 0.0
	config.speed_m_s = 0.5
	var river := _river_probe_system(field, config, camera)
	river.fixed_delta_s = 1.0 / 60.0
	scene.add_child(river)
	river.start()
	var deadline := Time.get_ticks_msec() + 30000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(river.swe.initialized, "river_spill: solver must initialize")
	river.swe.profiling = true
	var gpu_ms := 0.0
	var frames := roundi(seconds * 60.0)
	for frame in frames:
		await process_frame
		if frame >= frames / 2:
			gpu_ms += river.swe.gpu_ms() / float(frames - frames / 2)
	river.frozen = true
	await _boot_frames(3)
	var snapshot: Dictionary = river.swe.solver.snapshot()
	_check(snapshot.has("spill_state"), "river_spill: a spilling field must run the spill particles")
	if not snapshot.has("spill_state"):
		print("RIVER SPILL FAIL no spill buffers (spill=%s)" % spills)
		scene.queue_free()
		_finish("river_spill")
		return
	var books: Dictionary = await _spill_books(snapshot)
	var particles: PackedFloat32Array = books.particles
	var sides := {}
	var stray := 0
	for i in range(0, particles.size(), 12):
		if particles[i + 3] <= 0.0:
			continue
		var side := _spill_probe_side(lips, _spill_origin(river.swe, particles[i + 8]))
		if side.is_empty():
			stray += 1
		else:
			sides[side] = int(sides.get(side, 0)) + 1
	print("RIVER SPILL %s lip_sides=%d/%d stray=%d gpu_ms=%.2f cells=%d" % [books.summary, sides.size(), lips.size() * 4, stray, gpu_ms,
		river.swe.solver.grid.x * river.swe.solver.grid.y])
	for lip in lips.size():
		print("RIVER SPILL lip=%d height=%.1f sides=%s" % [lip, lips[lip][2], ["n", "e", "s", "w"].map(func(name: String) -> int: return int(sides.get("%d%s" % [lip, name], 0)))])
	_check(books.emitted > 0, "river_spill: steep lips must spill")
	_check(books.balanced, "river_spill: spilled water must be accounted for within 1%: emitted = landed + in flight, landed = taken by the grid, none lost")
	_check(sides.size() == lips.size() * 4, "river_spill: every side of every lip must spill, whatever its orientation and height")
	_check(stray == 0, "river_spill: gentle slopes and flat water must not spill")
	_check(gpu_ms <= 3.0, "river_spill: solver with spill must stay within 3 ms of GPU")
	scene.queue_free()
	_finish("river_spill")


func _run_river_cascade() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var seconds := 20.0
	for arg in _extra:
		var pair := arg.split("=", true, 1)
		if pair[0] == "seconds":
			seconds = float(pair[1])
	var scene := _river_probe_stage()
	var camera := scene.get_node("Camera") as Camera3D
	camera.global_transform = Transform3D(Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0)), Vector3(0.0, 40.0, 0.0))
	var started := Time.get_ticks_usec()
	var field = CascadeField.new()
	print("RIVER CASCADE build_ms=%.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	var river: RiverSystem = null
	var all_pass := true
	for preset: String in ["calm", "natural_flow", "rapids", "high_water"]:
		var config := (load("res://resources/river/presets/%s.tres" % preset) as RiverConfig).duplicate() as RiverConfig
		if river == null:
			river = _river_probe_system(field, config, camera)
			river.fixed_delta_s = 1.0 / 60.0
			scene.add_child(river)
			river.start()
			var deadline := Time.get_ticks_msec() + 30000
			while not river.swe.initialized and Time.get_ticks_msec() < deadline:
				await process_frame
			_check(river.swe.initialized, "river_cascade: solver must initialize")
		else:
			river.apply_config(config)
			river.reset()
		river.frozen = false
		river.swe.profiling = true
		var gpu_ms := 0.0
		# High Water fills the pool hardest and takes a minute to settle: once settled, its pool must stay put.
		var settles := preset == "high_water"
		var frames := roundi((seconds + (60.0 if settles else 0.0)) * 60.0)
		var pool_before := 0.0
		for frame in frames:
			await process_frame
			if frame >= frames / 2:
				gpu_ms += river.swe.gpu_ms() / float(frames - frames / 2)
			if frame == frames - 600:
				pool_before = await _cascade_pool_level(river)
		# Falls land as steadily as they leave: water landing on the boil of earlier landings came down in pulses.
		var landed := PackedFloat64Array()
		var at_frame := PackedInt64Array()
		for sample in 31:
			landed.append(await _spill_landed_units(river.swe.solver.snapshot()))
			at_frame.append(Engine.get_process_frames())
			for i in 3:
				await process_frame
		var rates := PackedFloat64Array()
		for i in landed.size() - 1:
			rates.append((landed[i + 1] - landed[i]) / maxf(at_frame[i + 1] - at_frame[i], 1.0))
		var sorted_rates := rates.duplicate()
		sorted_rates.sort()
		var landing_pulse := sorted_rates[sorted_rates.size() - 1] / maxf(sorted_rates[sorted_rates.size() / 2], 1.0)
		river.frozen = true
		await _boot_frames(3)
		var pool_end := await _cascade_pool_level(river)
		var pool_held := pool_end < config.water_level_m + 0.5 and (not settles or pool_end - pool_before < 0.03)
		var snapshot: Dictionary = river.swe.solver.snapshot()
		var books: Dictionary = await _spill_books(snapshot)
		var particles: PackedFloat32Array = books.particles
		var curtains := {}
		var stray := 0
		var stray_spots := {}
		# Rocks splitting a lip stand clear of the flood: water running over one spills off all its sides.
		var rock_spills := 0
		for i in range(0, particles.size(), 12):
			if particles[i + 3] <= 0.0:
				continue
			var origin := _spill_origin(river.swe, particles[i + 8])
			for river_line in field.rivers:
				var at: Vector4 = river_line.locate(origin)
				rock_spills += int(river_line.rock(at.x, at.y) >= field.sample_bed(origin) - 0.05 and river_line.edge_m(at.x, at.y) < 0.0)
			var curtain := _cascade_curtain(field, origin)
			if curtain.is_empty():
				stray += 1
				var spot := Vector2i(origin.round())
				stray_spots[spot] = int(stray_spots.get(spot, 0)) + 1
			else:
				curtains[curtain] = int(curtains.get(curtain, 0)) + 1
		var lips := 0
		var spilling := {}
		for r in field.rivers.size():
			for k in field.rivers[r].lips_m.size():
				lips += 1
				for curtain: String in curtains:
					if curtain.begins_with("%d.%d." % [r, k]):
						spilling["%d.%d" % [r, k]] = true
		var grid: Vector2i = river.swe.solver.grid
		var surface: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.surface, 0, grid.x * grid.y * 16)).to_float32_array()
		var finite := true
		var fastest := 0.0
		for i in range(0, surface.size(), 4):
			finite = finite and is_finite(surface[i]) and is_finite(surface[i + 1]) and is_finite(surface[i + 3])
			if surface[i + 3] > 0.02:
				fastest = maxf(fastest, Vector2(surface[i], surface[i + 1]).length())
		# A spilling field runs free, so each reach settles at the head its lip passes: it must hold water, within its banks.
		var levels_held := true
		var levels := ""
		for river_line in field.rivers:
			for reach in river_line.levels_m.size() - 1:
				var start: float = river_line.lips_m[reach - 1] if reach > 0 else maxf(river_line.lips_m[0] - 6.0, 0.0)
				var point: Vector2 = river_line.line_point((start + river_line.lips_m[reach]) * 0.5, 0.0)
				var cell := Vector2i(((point - river.swe.region_m.position) / river.swe.cell_m).floor())
				var index := (cell.y * grid.x + cell.x) * 4
				var error: float = surface[index + 2] - river_line.levels_m[reach] - config.water_level_m
				levels_held = levels_held and surface[index + 3] > 0.05 \
					and surface[index + 2] < river_line.levels_m[reach] + CascadeField.BANK_HEIGHT_M - 0.1
				levels += " %+.3f" % error
		# A sheet leaves over its whole face, from the bed up to the surface: every spilling cell has water in the air,
		# and its highest live emission reaches near its surface, so no wall shows between the pool and the sheet.
		var bed: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.terrain, 0, grid.x * grid.y * 16)).to_float32_array()
		var faces: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.spill, 0, grid.x * grid.y * 16)).to_float32_array()
		var highest := {}
		for i in range(0, particles.size(), 12):
			if particles[i + 3] > 0.0:
				var emitted_from := int(particles[i + 8])
				highest[emitted_from] = maxf(float(highest.get(emitted_from, -INF)), particles[i + 11])
		var lip_cells := 0
		var aired := 0
		var reaching := 0
		for cell in grid.x * grid.y:
			if (int(faces[cell * 4] + 0.5) & 15) == 0 or surface[cell * 4 + 3] < 0.05:
				continue
			lip_cells += 1
			if highest.has(cell):
				aired += 1
				reaching += int(highest[cell] - bed[cell * 4] >= 0.8 * (faces[cell * 4 + 2] - bed[cell * 4]))
		var aired_share := aired / maxf(lip_cells, 1.0)
		var reaching_share := reaching / maxf(aired, 1.0)
		# Every spilling face of a wet cell gets a sheet: the list holds exactly those faces.
		var listing: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.spill_lips, 0, SweSolver.SPILL_LIP_CAPACITY * 16)).to_float32_array()
		var listed := 0
		for i in range(1, listing.size(), 4):
			listed += int(listing[i] > 0.5)
		var spilling_faces := 0
		for cell in grid.x * grid.y:
			if surface[cell * 4 + 3] > SweSolver.WET_DEPTH_M:
				var bits := int(faces[cell * 4] + 0.5) & 15
				spilling_faces += (bits & 1) + ((bits >> 1) & 1) + ((bits >> 2) & 1) + ((bits >> 3) & 1)
		# A cell that a wet neighbour spills onto and that falls on down is part of the wall: water held there is a
		# terrace drawn halfway down the fall. A ledge with the water below just under it is drowned, not a fall.
		var step_m: float = SweSolver.SPILL_SLOPE * river.swe.cell_m
		var walls := 0
		var wet_walls := 0
		for y in range(1, grid.y - 1):
			for x in range(1, grid.x - 1):
				var cell := y * grid.x + x
				var fed := false
				var falls := false
				for offset: int in [1, -1, grid.x, -grid.x]:
					var other := cell + offset
					fed = fed or (bed[other * 4] - bed[cell * 4] > step_m and surface[other * 4 + 3] > SweSolver.WET_DEPTH_M
						and bed[other * 4] > bed[cell * 4] + surface[cell * 4 + 3])
					falls = falls or (bed[cell * 4] - bed[other * 4] > step_m
						and bed[cell * 4] > bed[other * 4] + surface[other * 4 + 3] + 0.05)
				if fed and falls:
					walls += 1
					wet_walls += int(surface[cell * 4 + 3] > 0.02)
		# The drawn surface splits at every spill face: the upper cell's edge stays above the cell below, which ends
		# lower or draws nothing, so no wall of water hangs over the fall. Cells of one surface share their corners.
		var corners: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.corners, 0, grid.x * grid.y * 16)).to_float32_array()
		# Per face (east, west, north, south): this cell's two corners on it, then the neighbour's two at the same points.
		var face_corners := [[1, 3, 0, 2], [0, 2, 1, 3], [2, 3, 0, 1], [0, 1, 2, 3]]
		var face_offsets := [1, -1, grid.x, -grid.x]
		var split_faces := 0
		var bridged_faces := 0
		var ramp_faces := 0
		var unsplit := []
		var bridges := []
		var joined_edges := 0
		var sealed_edges := 0
		for y in range(1, grid.y - 1):
			for x in range(1, grid.x - 1):
				var cell := y * grid.x + x
				if surface[cell * 4 + 3] <= SweSolver.WET_DEPTH_M:
					continue
				var bits := int(faces[cell * 4] + 0.5)
				for i in 4:
					var other: int = cell + face_offsets[i]
					var own_pair := Vector2(corners[cell * 4 + face_corners[i][0]], corners[cell * 4 + face_corners[i][1]])
					var other_pair := Vector2(corners[other * 4 + face_corners[i][2]], corners[other * 4 + face_corners[i][3]])
					if bits & (1 << i):
						# One shared end is the water running round the end of a lip; both shared would hang a wall, unless
						# the step is no taller than a slope the solver runs as flow (a lip the pool below nearly drowns):
						# what stands of it above the water below, as spills() measures drowning, not the drop in level.
						var shared := (own_pair - other_pair).abs()
						var stitched: bool = shared.x < 1.0e-4 and shared.y < 1.0e-4
						var standing: float = bed[cell * 4] - bed[other * 4] - surface[other * 4 + 3]
						bridged_faces += int(stitched and standing > step_m)
						ramp_faces += int(stitched and standing <= step_m)
						if stitched and standing > step_m and bridges.size() < 8:
							bridges.append("(%.2f,%.2f f%d standing=%.3f pair=%.3f,%.3f beds=%.3f/%.3f depths=%.3f/%.3f)" % [
								river.swe.region_m.position.x + (x + 0.5) * river.swe.cell_m, river.swe.region_m.position.y + (y + 0.5) * river.swe.cell_m,
								i, standing, own_pair.x, own_pair.y, bed[cell * 4], bed[other * 4], surface[cell * 4 + 3], surface[other * 4 + 3]])
						var split := is_inf(other_pair.x) or minf(own_pair.x, own_pair.y) > maxf(other_pair.x, other_pair.y) + 0.01
						split_faces += int(split)
						if not split and unsplit.size() < 8:
							unsplit.append("(%.2f,%.2f f%d own=%.3f,%.3f below=%.3f,%.3f levels=%.3f/%.3f)" % [
								river.swe.region_m.position.x + (x + 0.5) * river.swe.cell_m, river.swe.region_m.position.y + (y + 0.5) * river.swe.cell_m,
								i, own_pair.x, own_pair.y, other_pair.x, other_pair.y, bed[cell * 4] + surface[cell * 4 + 3],
								bed[other * 4] + surface[other * 4 + 3] if surface[other * 4 + 3] > SweSolver.WET_DEPTH_M else -INF])
					elif i % 2 == 0 and surface[other * 4 + 3] > SweSolver.WET_DEPTH_M and not (bits & (16 << i)) \
							and absf(bed[cell * 4] + surface[cell * 4 + 3] - bed[other * 4] - surface[other * 4 + 3]) < 0.5 * step_m:
						joined_edges += 1
						sealed_edges += int((own_pair - other_pair).abs().length() < 1.0e-4)
		# Every fall leaves from one brink level, within its cell's water; the surface bending down to it stays smooth:
		# at most one cell in twenty of a bend zone draws an edge along the flow steeper than BRINK_FOLD_SLOPE (a hydrostatic
		# drawdown folds at about 2; the steepest left are the solver's own torrents past rocks).
		var zone: PackedFloat32Array = (await TextureReadback.new().read_layer(snapshot.brink_zone, 0, grid.x * grid.y * 16)).to_float32_array()
		var brink_errors := 0
		var fold := 0.0
		var fold_at := Vector2.ZERO
		var fold_cell := 0
		var folds := PackedFloat32Array()
		var tent_max := 0.0
		var tent_at := Vector2.ZERO
		var tents := 0
		for cell in grid.x * grid.y:
			var depth: float = surface[cell * 4 + 3]
			if depth <= SweSolver.WET_DEPTH_M:
				continue
			var brink: float = faces[cell * 4 + 2]
			if int(faces[cell * 4] + 0.5) & 15 and not (brink >= bed[cell * 4] - 1.0e-4 and brink <= bed[cell * 4] + depth + 1.0e-4):
				brink_errors += 1
			# How far a corner of a cell beside a lip, not spilling itself, stands above its own water: a lip's end tenting up.
			if (int(faces[cell * 4] + 0.5) & 15) == 0 and cell % grid.x > 0 and cell % grid.x < grid.x - 1 and cell / grid.x > 0 \
					and cell / grid.x < grid.y - 1:
				var beside := false
				for offset: int in [1, -1, grid.x, -grid.x, grid.x + 1, grid.x - 1, -grid.x + 1, -grid.x - 1]:
					beside = beside or (int(faces[(cell + offset) * 4] + 0.5) & 15) != 0
				if beside:
					var top_corner := maxf(maxf(corners[cell * 4], corners[cell * 4 + 1]), maxf(corners[cell * 4 + 2], corners[cell * 4 + 3]))
					var tent := top_corner - bed[cell * 4] - depth
					tents += int(tent > 0.1)
					if tent > tent_max:
						tent_max = tent
						tent_at = river.swe.region_m.position + (Vector2(cell % grid.x, cell / grid.x) + Vector2.ONE * 0.5) * river.swe.cell_m
			if zone[cell * 4 + 1] < 0.0 or zone[cell * 4 + 1] > 0.85 * zone[cell * 4 + 2]:
				continue
			var c := Vector4(corners[cell * 4], corners[cell * 4 + 1], corners[cell * 4 + 2], corners[cell * 4 + 3])
			var along_x := absf(surface[cell * 4]) >= absf(surface[cell * 4 + 1])
			var rise := maxf(absf(c.y - c.x), absf(c.w - c.z)) if along_x else maxf(absf(c.z - c.x), absf(c.w - c.y))
			folds.append(rise / river.swe.cell_m)
			if rise / river.swe.cell_m > fold:
				fold = rise / river.swe.cell_m
				fold_cell = cell
				fold_at = river.swe.region_m.position + (Vector2(cell % grid.x, cell / grid.x) + Vector2.ONE * 0.5) * river.swe.cell_m
		folds.sort()
		var folded := folds.size() - folds.bsearch(BRINK_FOLD_SLOPE, false)
		var fold_p95: float = folds[int(folds.size() * 0.95)] if not folds.is_empty() else 0.0
		print("RIVER CASCADE preset=%s brink_errors=%d fold=%.2f at=(%.2f,%.2f) zone_cells=%d folded=%d p95=%.2f" % [preset, brink_errors,
			fold, fold_at.x, fold_at.y, folds.size(), folded, fold_p95])
		print("RIVER CASCADE TENT preset=%s max=%.3f at=(%.2f,%.2f) over_0.1=%d" % [preset, tent_max, tent_at.x, tent_at.y, tents])
		if fold_p95 > BRINK_FOLD_SLOPE:
			var around: Array[String] = []
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var n := fold_cell + dy * grid.x + dx
					around.append("(%d,%d level=%.3f zone_brink=%.3f d=%.2f L=%.2f arriving=%.3f faces=%d brink=%.3f v=%.2f,%.2f)" % [dx, dy,
						bed[n * 4] + surface[n * 4 + 3], zone[n * 4], zone[n * 4 + 1], zone[n * 4 + 2], zone[n * 4 + 3],
						int(faces[n * 4] + 0.5) & 15, faces[n * 4 + 2], surface[n * 4], surface[n * 4 + 1]])
			print("RIVER CASCADE fold_corners=%.3f,%.3f,%.3f,%.3f around=%s" % [corners[fold_cell * 4], corners[fold_cell * 4 + 1],
				corners[fold_cell * 4 + 2], corners[fold_cell * 4 + 3], " ".join(around)])
		var keys := curtains.keys()
		keys.sort()
		print("RIVER CASCADE preset=%s %s lips=%d/%d curtains=%s stray=%d max_speed=%.2f level_errors=[%s] gpu_ms=%.2f cells=%d lip_cells=%d aired=%.3f reaching=%.3f sheets=%d/%d wet_walls=%d/%d pool=%.3f->%.3f rock_spills=%d split=%d/%d bridged=%d ramps=%d sealed=%d/%d landing_pulse=%.2f" % [
			preset, books.summary, spilling.size(), lips, keys.map(func(key: String) -> String: return "%s:%d" % [key, curtains[key]]),
			stray, fastest, levels.strip_edges(), gpu_ms, grid.x * grid.y, lip_cells, aired_share, reaching_share, listed, spilling_faces,
			wet_walls, walls, pool_before, pool_end, rock_spills, split_faces, spilling_faces, bridged_faces, ramp_faces, sealed_edges, joined_edges, landing_pulse])
		if not unsplit.is_empty():
			print("RIVER CASCADE unsplit=%s" % " ".join(unsplit))
		if not bridges.is_empty():
			print("RIVER CASCADE bridges=%s" % " ".join(bridges))
		if stray > 0:
			var spots := stray_spots.keys()
			spots.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return stray_spots[a] > stray_spots[b])
			print("RIVER CASCADE stray_spots=%s" % [spots.slice(0, 12).map(func(spot: Vector2i) -> String: return "%s:%d" % [spot, stray_spots[spot]])])
		var passed: bool = books.balanced and books.finite and finite and spilling.size() == lips and stray == 0 \
			and fastest <= 8.0 and levels_held and gpu_ms <= 3.3 and reaching_share >= 0.85 \
			and listed == spilling_faces and spilling_faces <= SweSolver.SPILL_LIP_CAPACITY and wet_walls == 0 and pool_held \
			and rock_spills == 0 and bridged_faces == 0 and sealed_edges == joined_edges and landing_pulse <= 1.2 \
			and brink_errors == 0 and fold_p95 <= BRINK_FOLD_SLOPE
		all_pass = all_pass and passed
	_check(all_pass, "river_cascade: every lip must spill and only lips, never off a rock, from its surface with a sheet on every face, the drawn surface splitting there and sealed elsewhere, no water held on a wall, volume must balance, reaches must hold water within their banks, the pool must hold its level, speed and solver time must stay bounded")
	scene.queue_free()
	_finish("river_cascade")


# Ground the scenery draws dry under water the mesh draws over it: rock and ground testing another level than the water
# mesh (brown lines down a thin film). Each view renders three times from a frozen solver: with the water surface,
# without it, and with the ground and rock coloured by their own under-water test (tests/river_wet_ground.gdshader).
func _run_river_wet_ground() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var manager := root.get_node("GameManager")
	var saved_tier: int = manager.get_setting("river_quality_profile")
	manager.set_setting("river_quality_profile", 1)
	var demo := (load("res://scenes/river_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var classify := load(WET_GROUND_SHADER) as Shader
	var scenery_shaders := ["res://addons/river_swe/shaders/river_ground.gdshader", "res://addons/river_swe/shaders/river_rock.gdshader"]
	var hidden := ["WaterfallSheets", "WaterfallFoam", "RiverSkirt", "WaterfallSpray*", "MistVolume", "RockSplashes"]
	var all_pass := true
	# Scene, waterfall angle, preset, views: the 50 degree ramp in Calm and Natural, the Cascades in Natural and High Water.
	# A view is a capture view or an orbit (target, distance, pitch, yaw). Seen from low, a ray can pass through the open
	# side of the water at a lip and reach ground beyond it, so the ramp is seen from above.
	var ramp_top := [Vector3(0.0, 3.0, 1.5), 9.0, -80.0, 180.0]
	for setup: Array in [[1, 50.0, 0, [ramp_top]], [1, 50.0, 1, [ramp_top]],
			[2, 0.0, 1, ["lips_main", "pool"]], [2, 0.0, 3, ["lips_main", "pool"]]]:
		demo.set_capture_scene(setup[0])
		if setup[0] == 1:
			demo.set_capture_params({"angle": setup[1]})
		var deadline := Time.get_ticks_msec() + 60000
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		demo.apply_preset(setup[2])
		while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(demo.capture_ready(), "river_wet_ground: the scene must boot")
		demo.set_capture_ui(false)
		demo.set_capture_fixed_delta(1.0 / 60.0)
		demo.set_capture_params({"grass": 0.0})
		await _boot_frames(1200)
		var river: RiverSystem = demo.river
		river.frozen = true
		var shown: Array[Node3D] = []
		for pattern: String in hidden:
			for node in demo.find_children(pattern, "", true, false):
				if node is Node3D and node.visible:
					node.visible = false
					shown.append(node)
		var surface := demo.find_child("RiverSurface", true, false) as Node3D
		for view: Variant in setup[3]:
			if view is String:
				demo.set_capture_view(view)
			else:
				demo.orbit.target = view[0]
				demo.orbit.distance = view[1]
				demo.orbit.pitch = view[2]
				demo.orbit.yaw = view[3]
				demo.orbit._update_transform()
			var label := str(view) if view is String else "orbit%.0f" % view[2]
			var with_water := await _wet_ground_frame()
			surface.visible = false
			var without_water := await _wet_ground_frame()
			var swapped := {}
			for material: ShaderMaterial in river.scenery_materials:
				if material.shader.resource_path in scenery_shaders:
					swapped[material] = material.shader
					material.shader = classify
			var classes := await _wet_ground_frame()
			for material: ShaderMaterial in swapped:
				material.shader = swapped[material]
			surface.visible = true
			var counts := _wet_ground_counts(with_water, without_water, classes)
			var share := counts.x / maxf(counts.y, 1.0)
			var passed := counts.y > 1000 and share <= WET_GROUND_MISMATCH
			if not passed:
				classes.save_png("res://tmp/river-wet-ground-%d-%d-%s.png" % [setup[0], setup[2], label])
				with_water.save_png("res://tmp/river-wet-ground-%d-%d-%s-water.png" % [setup[0], setup[2], label])
				without_water.save_png("res://tmp/river-wet-ground-%d-%d-%s-dry.png" % [setup[0], setup[2], label])
			print("RIVER WET GROUND scene=%d preset=%d view=%s under_water=%d drawn_dry=%d share=%.4f%s" % [setup[0], setup[2],
				label, counts.y, counts.x, share, "" if passed else " FAIL"])
			all_pass = all_pass and passed
		for node: Node3D in shown:
			node.visible = true
		river.frozen = false
	_check(all_pass, "river_wet_ground: ground and rock under visible water must be drawn under it")
	manager.set_setting("river_quality_profile", saved_tier)
	demo.queue_free()
	_finish("river_wet_ground")


func _wet_ground_frame() -> Image:
	await _boot_frames(4)
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


# x: pixels of scenery the water visibly covers but its own test draws above the water; y: all scenery the water covers.
func _wet_ground_counts(with_water: Image, without_water: Image, classes: Image) -> Vector2i:
	var counts := Vector2i.ZERO
	for y in range(0, classes.get_height(), 2):
		for x in range(0, classes.get_width(), 2):
			var c := classes.get_pixel(x, y)
			var above := c.g > c.r + 0.3 and c.b > c.r + 0.3
			if not above and not (c.r > c.g + 0.3 and c.b > c.g + 0.3):
				continue
			var a := with_water.get_pixel(x, y)
			var b := without_water.get_pixel(x, y)
			if absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b) < 0.1:
				continue
			counts.y += 1
			if above:
				counts.x += 1
	return counts


# "<river>.<lip>.<curtain>" of the nearest cascade lip within 2 m of an emission point (water landing on a spur flank spills again). "" when on none.
# Centre of the cell a spill particle was emitted from (its emission cell index).
func _spill_origin(swe: Node3D, cell_index: float) -> Vector2:
	var columns: int = swe.solver.grid.x
	var cell := Vector2(int(cell_index) % columns, int(cell_index) / columns)
	return swe.region_m.position + (cell + Vector2.ONE * 0.5) * swe.cell_m


func _cascade_pool_level(river: RiverSystem) -> float:
	var grid: Vector2i = river.swe.solver.grid
	var surface: PackedFloat32Array = (await TextureReadback.new().read_layer(river.swe.solver.snapshot().surface, 0, grid.x * grid.y * 16)).to_float32_array()
	var cell := Vector2i(((CascadeField.POOL_CENTER_M - river.swe.region_m.position) / river.swe.cell_m).floor())
	return surface[(cell.y * grid.x + cell.x) * 4 + 2]


func _cascade_curtain(field, origin: Vector2) -> String:
	var best := ""
	var nearest := 2.0
	for r in field.rivers.size():
		var river_line = field.rivers[r]
		var at: Vector4 = river_line.locate(origin)
		if absf(at.y) > river_line.half_width_m + 2.0:
			continue
		for k in river_line.lips_m.size():
			var distance := absf(at.x - river_line.lip_m(k, at.y))
			if distance < nearest:
				var curtain := 0
				for spur: float in river_line.spurs_m[k]:
					curtain += int(spur < at.y)
				nearest = distance
				best = "%d.%d.%d" % [r, k, curtain]
	return best


# Six rectangular plateaus on a ring, each turned to its own heading, from 0.5 to 6 m above the pool floor.
func _spill_probe_lips() -> Array:
	var lips := []
	var turns: Array[float] = [17.0, 63.0, 128.0, 205.0, 251.0, 322.0]
	var heights: Array[float] = [0.5, 1.0, 2.0, 3.0, 4.5, 6.0]
	for i in 6:
		lips.append([Vector2.from_angle(TAU * i / 6.0) * 7.0, deg_to_rad(turns[i]), heights[i]])
	return lips


func _spill_probe_field(lips: Array, domain_m: float) -> RiverField:
	var field := RiverField.new()
	field.domain_m = Vector2(domain_m, domain_m)
	var size := Vector2i(field.domain_m / 0.125)
	var values := PackedFloat32Array()
	for y in size.y:
		for x in size.x:
			var point := field.domain_rect().position + (Vector2(x, y) + Vector2.ONE * 0.5) * 0.125
			# Pool floor with a slow current, and a wet 45 degree pyramid that must never spill.
			var bed := clampf(1.5 - maxf(maxf(absf(point.x), absf(point.y)) - 1.0, 0.0), 0.0, 1.5)
			var level := 0.3 if bed <= 0.0 else bed + 0.1
			var flow := Vector2(0.3, 0.0) if bed <= 0.0 else Vector2.ZERO
			for lip: Array in lips:
				var local: Vector2 = (point - lip[0]).rotated(-lip[1])
				if absf(local.x) <= 1.0 and absf(local.y) <= 0.75:
					bed = lip[2]
					level = bed + 0.12
					flow = Vector2.ZERO
			values.append_array([bed, level, flow.x, flow.y])
	field.solver_terrain_image = Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBAF, values.to_byte_array())
	return field


# "<lip><side>" for an emission point just outside one side of a plateau, "" when it is near none.
func _spill_probe_side(lips: Array, origin: Vector2) -> String:
	for i in lips.size():
		var local: Vector2 = (origin - lips[i][0]).rotated(-lips[i][1])
		if absf(local.x) > 1.4 or absf(local.y) > 1.15:
			continue
		var reach := Vector2(absf(local.x) - 1.0, absf(local.y) - 0.75)
		if reach.x >= reach.y:
			return "%d%s" % [i, "e" if local.x > 0.0 else "w"]
		return "%d%s" % [i, "n" if local.y > 0.0 else "s"]
	return ""


func _river_probe_stage() -> Node3D:
	var scene := Node3D.new()
	root.add_child(scene)
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.45, 0.55, 0.65)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.5, 0.55, 0.6)
	var world_environment := WorldEnvironment.new()
	world_environment.environment = environment
	scene.add_child(world_environment)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55.0, 30.0, 0.0)
	scene.add_child(sun)
	var camera := Camera3D.new()
	camera.name = "Camera"
	scene.add_child(camera)
	camera.current = true
	return scene


func _river_probe_system(field: RiverField, config: RiverConfig, camera: Camera3D) -> RiverSystem:
	var river := RiverSystem.new()
	river.config = config
	river.field = field
	river.camera = camera
	river.scene_world = camera.get_world_3d()
	river.compute_available = RenderingServer.get_rendering_device() != null
	river.micro_normal = load("res://resources/ocean/micro_normal.png")
	river.foam_filaments = load("res://resources/ocean/foam_variant_03_flowing_filaments.png")
	river.foam_bubbles = load("res://resources/ocean/foam_variant_01_microbubbles.png")
	river.reflection_scale = 0.0
	return river


func _river_slope_ground(field: RiverField) -> ArrayMesh:
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	var steps := Vector2i(field.domain_m / 0.5)
	var origin := field.domain_rect().position
	for y in steps.y:
		for x in steps.x:
			var corners: Array[Vector2] = [origin + Vector2(x, y) * 0.5, origin + Vector2(x + 1, y) * 0.5,
				origin + Vector2(x, y + 1) * 0.5, origin + Vector2(x + 1, y + 1) * 0.5]
			for index in [0, 1, 2, 1, 3, 2]:
				var point: Vector2 = corners[index]
				surface.add_vertex(Vector3(point.x, field.sample_bed(point), point.y))
	surface.generate_normals()
	var mesh := surface.commit()
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.42, 0.36, 0.28)
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, material)
	return mesh


func _run_river_domain() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var scene := _river_probe_stage()
	var camera := scene.get_node("Camera") as Camera3D
	var field := SlopeLandscape.new(0.05, Vector2(0.0, -1.0), Vector2(40.0, 40.0))
	_river_prepare_images(field, Vector2.ZERO)
	var config := RiverConfig.new()
	config.water_level_m = 0.0
	config.current_guidance_hz = 1.0
	config.level_guidance_hz = 5.0
	var river := _river_probe_system(field, config, camera)
	river.swe_window_m = Vector2(16.0, 24.0)
	river.swe_range_m = 10.0
	river.swe_cell_m = 0.25
	river.fixed_delta_s = 1.0 / 60.0
	_river_look(camera, Vector2(0.0, 0.0))
	scene.add_child(river)
	var started := Time.get_ticks_usec()
	river.loading_stage = func(label: String) -> void:
		if not label.is_empty():
			print("RIVER DOMAIN stage %.2f ms %s" % [(Time.get_ticks_usec() - started) / 1000.0, label])
	river.start()
	var start_ms := (Time.get_ticks_usec() - started) / 1000.0
	var start_frame_ms := await _river_slowest_frame_ms(3)
	var deadline := Time.get_ticks_msec() + 30000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(river.swe.initialized and river.swe.region_m.size == Vector2(16.0, 24.0),
		"river_domain: the windowed solver must start on a 16 x 24 m window")
	await _boot_frames(120)
	river.frozen = true
	await _boot_frames(2)
	var before: Dictionary = await _river_window_state(river)
	_river_look(camera, Vector2(0.0, -8.0))
	await _boot_frames(3)
	var after: Dictionary = await _river_window_state(river)
	var moved: bool = after.region != before.region
	var shared := 0
	var identical := 0
	for key: Vector2i in before.depth:
		if after.depth.has(key):
			shared += 1
			identical += int(is_equal_approx(before.depth[key], after.depth[key]))
	print("RIVER DOMAIN window_follow moved=%s region=%s -> %s shared_cells=%d identical=%d" % [moved, before.region, after.region, shared, identical])
	_check(moved and shared > 0 and identical == shared,
		"river_domain: a window snap must carry the overlapping state over unchanged")
	river.frozen = false
	var steady_frame_ms := await _river_slowest_frame_ms(30)
	_river_prepare_images(field, Vector2(0.0, -24.0))
	started = Time.get_ticks_usec()
	river.move_domain(Vector2(0.0, -24.0))
	var move_ms := (Time.get_ticks_usec() - started) / 1000.0
	var move_frame_ms := await _river_slowest_frame_ms(3)
	_river_look(camera, Vector2(0.0, -24.0))
	await _boot_frames(180)
	var metrics := await _river_window_metrics(river, field)
	print("RIVER DOMAIN move_domain steady_frame_max_ms=%.2f start_ms=%.2f start_frame_ms=%.2f move_ms=%.2f move_frame_ms=%.2f region=%s kept=%.2f%% depth_p50=%.3f bed_error_m=%.4f" % [
		steady_frame_ms, start_ms, start_frame_ms, move_ms, move_frame_ms, river.swe.region_m, metrics.kept, metrics.depth_p50, metrics.bed_error_m])
	_check(river.field.domain_rect().has_point(Vector2(0.0, -24.0)) and river.swe.region_m.get_center().distance_to(Vector2(0.0, -24.0)) < 4.0
		and metrics.kept >= 99.0 and absf(metrics.depth_p50 - 1.0) < 0.05 and metrics.bed_error_m < 0.02,
		"river_domain: move_domain must keep simulating the moved river without a restart")
	_river_look(camera, Vector2(15.0, -24.0))
	var faded := await _river_wait(func() -> bool: return river.swe.blend == 0.0 and not river.swe.live, 3.0)
	_river_look(camera, Vector2(0.0, -24.0))
	await _boot_frames(2)
	var warming := river.swe.live and river.swe.blend == 0.0
	var returned := await _river_wait(func() -> bool: return river.swe.blend == 1.0, 3.0)
	print("RIVER DOMAIN lod faded=%s warming=%s returned=%s" % [faded, warming, returned])
	_check(faded and warming and returned,
		"river_domain: far from water the solver must fade out and stop, then warm up and fade back in")
	_river_prepare_images(field, Vector2(200.0, -24.0))
	river.move_domain(Vector2(200.0, -24.0))
	await _boot_frames(3)
	var idle := not river.field.has_water and not river._surface.visible
	_river_prepare_images(field, Vector2(0.0, -24.0))
	river.move_domain(Vector2(0.0, -24.0))
	await _boot_frames(3)
	var woken := river.field.has_water and river._surface.visible
	print("RIVER DOMAIN idle dry=%s woken=%s" % [idle, woken])
	_check(idle and woken, "river_domain: a dry domain must idle and wake again with water")
	river.stop()
	await _boot_frames(2)
	started = Time.get_ticks_usec()
	started = Time.get_ticks_usec()
	river.start()
	var restart_ms := (Time.get_ticks_usec() - started) / 1000.0
	var restart_frame_ms := await _river_slowest_frame_ms(3)
	print("RIVER DOMAIN restart start_ms=%.2f first_frame_ms=%.2f" % [restart_ms, restart_frame_ms])
	river.queue_free()
	scene.queue_free()
	await _boot_frames(2)
	_finish("river_domain")


func _river_prepare_images(field: RiverField, origin: Vector2) -> void:
	field.origin_m = origin
	field.flow_image = null
	field.bed_image = null
	var cells := Vector2i(160, 160)
	var flow := field.bake(0.0, cells)
	field.flow_image = flow.get_image()
	field.bed_image = field.bed_texture.get_image()
	var values := PackedFloat32Array()
	values.resize(cells.x * cells.y * 4)
	var corner := field.domain_rect().position
	for y in cells.y:
		for x in cells.x:
			var point := corner + (Vector2(x, y) + Vector2.ONE * 0.5) * field.domain_m / Vector2(cells)
			var drive := field.sample_solver(point, 0.0)
			var i := (y * cells.x + x) * 4
			values[i] = field.sample_bed(point)
			values[i + 1] = field.sample_height(point, 0.0)
			values[i + 2] = drive.r
			values[i + 3] = drive.g
	field.solver_terrain_image = Image.create_from_data(cells.x, cells.y, false, Image.FORMAT_RGBAF, values.to_byte_array())


func _river_look(camera: Camera3D, point: Vector2) -> void:
	camera.global_transform = Transform3D(Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0)), Vector3(point.x, 6.0, point.y))


func _river_wait(condition: Callable, seconds: float) -> bool:
	var deadline := Time.get_ticks_msec() + roundi(seconds * 1000.0)
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	return condition.call()


func _river_slowest_frame_ms(count: int) -> float:
	var slowest := 0.0
	for frame in count:
		var started := Time.get_ticks_usec()
		await process_frame
		slowest = maxf(slowest, (Time.get_ticks_usec() - started) / 1000.0)
	return slowest


func _river_window_state(river: RiverSystem) -> Dictionary:
	var grid: Vector2i = river.swe.solver.grid
	var snapshot: Dictionary = river.swe.solver.snapshot()
	var surface := (await TextureReadback.new().read_layer(snapshot.surface, 0, grid.x * grid.y * 16)).to_float32_array()
	var region: Rect2 = river.swe.region_m
	var depth := {}
	for y in grid.y:
		for x in grid.x:
			var world := Vector2i(((region.position + (Vector2(x, y) + Vector2.ONE * 0.5) * river.swe.cell_m) / river.swe.cell_m).floor())
			depth[world] = surface[(y * grid.x + x) * 4 + 3]
	return {"region": region, "depth": depth}


func _river_window_metrics(river: RiverSystem, field: RiverField) -> Dictionary:
	var grid: Vector2i = river.swe.solver.grid
	var snapshot: Dictionary = river.swe.solver.snapshot()
	var size := grid.x * grid.y * 16
	var surface := (await TextureReadback.new().read_layer(snapshot.surface, 0, size)).to_float32_array()
	var terrain := (await TextureReadback.new().read_layer(snapshot.terrain, 0, size)).to_float32_array()
	var region: Rect2 = river.swe.region_m
	var wet := 0
	var kept := 0
	var bed_error := 0.0
	var ratios := PackedFloat32Array()
	for y in grid.y:
		for x in grid.x:
			var point := region.position + (Vector2(x, y) + Vector2.ONE * 0.5) * river.swe.cell_m
			if minf(minf(point.x - region.position.x, region.end.x - point.x),
					minf(point.y - region.position.y, region.end.y - point.y)) < 2.5:
				continue
			var i := (y * grid.x + x) * 4
			var reference := maxf(terrain[i + 1] - terrain[i], 0.0)
			if reference <= 0.015:
				continue
			wet += 1
			kept += int(surface[i + 3] > 0.015)
			if reference >= 0.2:
				ratios.append(surface[i + 3] / reference)
				bed_error = maxf(bed_error, absf(terrain[i] - field.sample_bed(point)))
	ratios.sort()
	return {"kept": 100.0 * kept / maxf(wet, 1.0), "depth_p50": ratios[ratios.size() / 2] if not ratios.is_empty() else 0.0,
		"bed_error_m": bed_error}


const FIXTURE_WALK_M_S := 1.5
const FIXTURE_WALK_FRAMES := 600
const FIXTURE_EYE_M := 2.5


func _run_river_fixtures() -> void:
	await _boot_frames(2)
	root.size = Vector2i(1280, 720)
	var source_dir := ProjectSettings.globalize_path("res://tmp/simple_forest_fixtures")
	var output_dir := ProjectSettings.globalize_path("res://tmp/river-fixtures-probe")
	var only := PackedStringArray()
	var continuous_dry := false
	var current_cap := 0.0
	var guided := false
	var record := false
	for arg in _extra:
		var pair := arg.split("=", true, 1)
		if pair[0] == "dir":
			source_dir = pair[1] if pair[1].begins_with("/") else ProjectSettings.globalize_path("res://" + pair[1])
		elif pair[0] == "out":
			output_dir = pair[1] if pair[1].begins_with("/") else ProjectSettings.globalize_path("res://" + pair[1])
		elif pair[0] == "only":
			only = pair[1].split(",")
		elif pair[0] == "dry_surface":
			continuous_dry = pair[1] == "continuous"
		elif pair[0] == "current_cap":
			current_cap = float(pair[1])
		elif pair[0] == "guided":
			guided = pair[1] == "1"
		elif pair[0] == "record":
			record = pair[1] == "1"
	DirAccess.make_dir_recursive_absolute(output_dir)
	var names := PackedStringArray()
	for file in DirAccess.get_files_at(source_dir):
		if file.ends_with(".json") and (only.is_empty() or only.has(file.get_basename())):
			names.append(file.get_basename())
	names.sort()
	var scene := _river_probe_stage()
	var camera := scene.get_node("Camera") as Camera3D
	var passed := 0
	for name in names:
		passed += int(await _river_fixture_case(scene, camera, source_dir, name, output_dir, continuous_dry,
			current_cap, guided, record))
	scene.queue_free()
	await _boot_frames(2)
	print("RIVER FIXTURES DONE passed=%d/%d" % [passed, names.size()])
	quit(0)


func _river_fixture_case(scene: Node3D, camera: Camera3D, source_dir: String, name: String, output_dir: String, continuous_dry: bool,
		current_cap: float, guided: bool, record: bool) -> bool:
	var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("%s/%s.json" % [source_dir, name]))
	var field := RiverField.new()
	field.solver_terrain_image = Image.load_from_file("%s/%s_solver_terrain.exr" % [source_dir, name])
	field.flow_image = Image.load_from_file("%s/%s_flow.exr" % [source_dir, name])
	field.bed_image = Image.load_from_file("%s/%s_bed.exr" % [source_dir, name])
	field.origin_m = Vector2(meta.origin_m[0], meta.origin_m[1])
	field.domain_m = Vector2(meta.domain_m[0], meta.domain_m[1])
	field.height_range_m = Vector2(meta.height_range_m[0], meta.height_range_m[1])
	if continuous_dry:
		print("RIVER FIXTURE %s dry_surface=continuous rewritten_texels=%d/%d" % [name,
			_river_fixture_continuous_dry(field.solver_terrain_image), _river_fixture_continuous_dry(field.bed_image)])
	if current_cap > 0.0:
		print("RIVER FIXTURE %s current_cap=%.2f capped_texels=%d" % [name, current_cap,
			_river_fixture_cap_current(field.solver_terrain_image, 2, false, current_cap)
			+ _river_fixture_cap_current(field.flow_image, 0, true, current_cap)])
	var terrain_image := field.solver_terrain_image
	var image_wet := 0
	var low_banks := 0
	for y in terrain_image.get_height():
		for x in terrain_image.get_width():
			image_wet += int(_river_fixture_wet(terrain_image, Vector2i(x, y)))
			low_banks += int(_river_fixture_low_bank(terrain_image, Vector2i(x, y)))
	print("RIVER FIXTURE %s loaded formats=%d/%d/%d wet_texels=%d expected=%d low_bank_texels=%d" % [name,
		terrain_image.get_format(), field.flow_image.get_format(), field.bed_image.get_format(),
		image_wet, int(meta.wet_texels), low_banks])
	var config := RiverConfig.new()
	config.water_level_m = 0.0
	config.speed_m_s = 1.0
	config.current_guidance_hz = 1.0
	config.level_guidance_hz = 5.0
	var river := _river_probe_system(field, config, camera)
	river.swe_window_m = Vector2(16.0, 24.0)
	river.swe_cell_m = 0.25
	river.swe_range_m = 20.0
	river.fixed_delta_s = 1.0 / 60.0
	var ground := MeshInstance3D.new()
	ground.mesh = _river_fixture_ground(field)
	scene.add_child(ground)
	var point := _river_fixture_start(field)
	var heading := _river_fixture_heading(field, point, Vector2.RIGHT)
	for step in roundi(FIXTURE_WALK_M_S * FIXTURE_WALK_FRAMES / 60.0 * 0.5 / 0.25):
		heading = _river_fixture_heading(field, point, heading)
		point -= heading * 0.25
	heading = _river_fixture_heading(field, point, heading)
	var walk_start := point
	_river_fixture_pose(camera, field, point, heading)
	scene.add_child(river)
	river.start()
	river.water_material.set_shader_parameter("guided_coverage", true)
	var deadline := Time.get_ticks_msec() + 30000
	while not river.swe.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	if not river.swe.initialized:
		print("RIVER FIXTURE %s FAIL: solver did not initialize" % name)
		river.queue_free()
		ground.queue_free()
		await _boot_frames(2)
		return false
	await _boot_frames(120)
	var start_pair: Array[Image] = []
	if guided:
		river.swe.set_enabled(false)
	else:
		start_pair = await _river_fixture_pair(river, output_dir, name, "start")
	river.frozen = false
	river.swe.profiling = true
	var gpu_ms := 0.0
	var clip_dir := "%s/%s_%s" % [output_dir, name, "guided" if guided else ("swe_cap" + str(current_cap) if current_cap > 0.0 else "swe")]
	if record:
		DirAccess.make_dir_recursive_absolute(clip_dir)
	for frame in FIXTURE_WALK_FRAMES:
		heading = heading.lerp(_river_fixture_heading(field, point, heading), 0.05).normalized()
		point += heading * FIXTURE_WALK_M_S / 60.0
		_river_fixture_pose(camera, field, point, heading)
		await process_frame
		if record and frame % 2 == 0:
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png("%s/%04d.png" % [clip_dir, frame / 2])
		if frame >= FIXTURE_WALK_FRAMES / 2:
			gpu_ms += river.swe.gpu_ms() / float(FIXTURE_WALK_FRAMES - FIXTURE_WALK_FRAMES / 2)
	if guided:
		print("RIVER FIXTURE %s guided walk done frames=%s" % [name, clip_dir if record else "none"])
		river.queue_free()
		ground.queue_free()
		await _boot_frames(2)
		return false
	river.frozen = true
	await _boot_frames(3)
	var snapshot: Dictionary = river.swe.solver.snapshot()
	var grid: Vector2i = river.swe.solver.grid
	var size := grid.x * grid.y * 16
	var surface := (await TextureReadback.new().read_layer(snapshot.surface, 0, size)).to_float32_array()
	var terrain := (await TextureReadback.new().read_layer(snapshot.terrain, 0, size)).to_float32_array()
	var foam := (await TextureReadback.new().read_layer(snapshot.foam, 0, size)).to_float32_array()
	var region: Rect2 = river.swe.region_m
	var wet := 0
	var kept := 0
	var overflow := 0
	var overflow_max := 0.0
	var foamy := 0
	var ratios := PackedFloat32Array()
	var faults := {"lost": [0, 0, 0], "overflow": [0, 0, 0], "depth": [0, 0, 0], "foam": [0, 0, 0]}
	var examples := PackedStringArray()
	var depth_map := Image.create(grid.x, grid.y, false, Image.FORMAT_RGB8)
	for y in grid.y:
		for x in grid.x:
			var cell_point := region.position + (Vector2(x, y) + Vector2.ONE * 0.5) * river.swe.cell_m
			var i := (y * grid.x + x) * 4
			var reference := maxf(terrain[i + 1] - terrain[i], 0.0)
			var depth := surface[i + 3]
			depth_map.set_pixel(x, y, Color(clampf(depth - reference, 0.0, 0.5) * 2.0, clampf(reference, 0.0, 0.3) / 0.3, clampf(reference - depth, 0.0, 0.3) / 0.3))
			if minf(minf(cell_point.x - region.position.x, region.end.x - cell_point.x),
					minf(cell_point.y - region.position.y, region.end.y - cell_point.y)) < 2.5:
				continue
			var kinds: Array[String] = []
			if reference <= 0.015:
				if depth > 0.05:
					overflow += 1
					kinds.append("overflow")
				overflow_max = maxf(overflow_max, depth)
			else:
				wet += 1
				kept += int(depth > 0.015)
				if depth <= 0.015:
					kinds.append("lost")
				if foam[i] > 0.5:
					foamy += 1
					kinds.append("foam")
				if reference >= 0.2:
					var ratio := depth / reference
					ratios.append(ratio)
					if ratio < 0.8 or ratio > 1.2:
						kinds.append("depth")
			if kinds.is_empty():
				continue
			var texel := Vector2i(((cell_point - field.domain_rect().position) / field.domain_m * Vector2(terrain_image.get_size())).floor())
			var cause := _river_fixture_cause(terrain_image, field, cell_point)
			for kind in kinds:
				faults[kind][cause] += 1
			if examples.size() < 12:
				var source := terrain_image.get_pixelv(texel)
				examples.append("%s@texel%s(%.2f,%.2f):solver_ref=%.3f,texel_depth=%.3f,depth=%.3f,%s" % ["+".join(kinds), texel,
					cell_point.x, cell_point.y, reference, source.g - source.r, depth, ["sentinel", "low_bank", "solver"][cause]])
	ratios.sort()
	depth_map.save_png("%s/%s_depth.png" % [output_dir, name])
	var end_pair := await _river_fixture_pair(river, output_dir, name, "end")
	var sheet := Image.create(1280, 720, false, Image.FORMAT_RGBA8)
	for index in 4:
		var tile: Image = (start_pair + end_pair)[index]
		tile.convert(Image.FORMAT_RGBA8)
		tile.resize(640, 360)
		sheet.blit_rect(tile, Rect2i(0, 0, 640, 360), Vector2i(index % 2 * 640, index / 2 * 360))
	sheet.save_png("%s/%s_sheet.png" % [output_dir, name])
	var kept_pct := 100.0 * kept / maxf(wet, 1.0)
	var p01 := ratios[int(ratios.size() * 0.01)] if not ratios.is_empty() else 0.0
	var p99 := ratios[mini(int(ratios.size() * 0.99), ratios.size() - 1)] if not ratios.is_empty() else 0.0
	var passed := wet > 0 and not ratios.is_empty() and kept_pct >= 99.0 and p01 >= 0.8 and p99 <= 1.2 and overflow == 0 and foamy == 0
	print("RIVER FIXTURE %s speed_p50=%.2f grade_p50=%.3f walk=%s->%s region=%s wet_cells=%d kept=%.2f%% depth_p01=%.3f depth_p50=%.3f depth_p99=%.3f overflow=%d overflow_max_m=%.3f foam_cells=%d gpu_ms=%.3f diff_start=%.4f diff_end=%.4f %s" % [
		name, float(meta.current_m_s.p50), float(meta.surface_grade.p50), walk_start.snapped(Vector2.ONE * 0.1), point.snapped(Vector2.ONE * 0.1),
		region, wet, kept_pct, p01, ratios[ratios.size() / 2] if not ratios.is_empty() else 0.0, p99, overflow, overflow_max, foamy, gpu_ms,
		_river_fixture_difference(start_pair[0], start_pair[1]), _river_fixture_difference(end_pair[0], end_pair[1]), "PASS" if passed else "FAIL"])
	print("RIVER FIXTURE %s faults sentinel/low_bank/solver lost=%s overflow=%s depth=%s foam=%s" % [
		name, faults.lost, faults.overflow, faults.depth, faults.foam])
	for example in examples:
		print("RIVER FIXTURE %s fault %s" % [name, example])
	river.queue_free()
	ground.queue_free()
	await _boot_frames(2)
	return passed


func _river_fixture_wet(terrain: Image, texel: Vector2i) -> bool:
	var data := terrain.get_pixelv(texel.clamp(Vector2i.ZERO, terrain.get_size() - Vector2i.ONE))
	return data.g - data.r > 0.015


func _river_fixture_continuous_dry(image: Image) -> int:
	var source := image.duplicate() as Image
	var bounds := Rect2i(Vector2i.ZERO, source.get_size())
	var rewritten := 0
	for y in bounds.size.y:
		for x in bounds.size.x:
			var texel := source.get_pixel(x, y)
			if _river_fixture_wet(source, Vector2i(x, y)):
				continue
			var level := -INF
			for neighbour_y in range(y - 1, y + 2):
				for neighbour_x in range(x - 1, x + 2):
					var neighbour := Vector2i(neighbour_x, neighbour_y)
					if bounds.has_point(neighbour) and _river_fixture_wet(source, neighbour):
						level = maxf(level, source.get_pixelv(neighbour).g)
			if level == -INF:
				continue
			texel.g = minf(texel.r - 0.05, level)
			image.set_pixel(x, y, texel)
			rewritten += 1
	return rewritten


func _river_fixture_cap_current(image: Image, channel: int, scaled_by_wet: bool, cap_m_s: float) -> int:
	var capped := 0
	for y in image.get_height():
		for x in image.get_width():
			var texel := image.get_pixel(x, y)
			var wet := texel.a if scaled_by_wet else 1.0
			if wet <= 0.0:
				continue
			var current := Vector2(texel[channel], texel[channel + 1]) / wet
			if current.length() <= cap_m_s:
				continue
			current = current.limit_length(cap_m_s) * wet
			texel[channel] = current.x
			texel[channel + 1] = current.y
			image.set_pixel(x, y, texel)
			capped += 1
	return capped


func _river_fixture_low_bank(terrain: Image, texel: Vector2i) -> bool:
	if _river_fixture_wet(terrain, texel):
		return false
	var bed := terrain.get_pixelv(texel).r
	for offset: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
		var neighbour := texel + offset
		if Rect2i(Vector2i.ZERO, terrain.get_size()).has_point(neighbour) and _river_fixture_wet(terrain, neighbour) \
				and terrain.get_pixelv(neighbour).g > bed + 0.05:
			return true
	return false


func _river_fixture_cause(terrain: Image, field: RiverField, point: Vector2) -> int:
	var cell := (point - field.domain_rect().position) / field.domain_m * Vector2(terrain.get_size()) - Vector2.ONE * 0.5
	var texel := Vector2i(cell.round())
	if _river_fixture_wet(terrain, texel):
		var low := Vector2i(cell.floor())
		for offset: Vector2i in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			if not _river_fixture_wet(terrain, low + offset):
				return 0
		return 2
	return 1 if _river_fixture_low_bank(terrain, texel) else 2


func _river_fixture_ground(field: RiverField) -> ArrayMesh:
	var image := field.solver_terrain_image
	var size := image.get_size()
	var cell := field.domain_m / Vector2(size)
	var corner := field.domain_rect().position + cell * 0.5
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	for y in size.y:
		for x in size.x:
			var slope := Vector2(image.get_pixel(mini(x + 1, size.x - 1), y).r - image.get_pixel(maxi(x - 1, 0), y).r,
				image.get_pixel(x, mini(y + 1, size.y - 1)).r - image.get_pixel(x, maxi(y - 1, 0)).r) / (cell * 2.0)
			var point := corner + Vector2(x, y) * cell
			vertices.append(Vector3(point.x, image.get_pixel(x, y).r, point.y))
			normals.append(Vector3(-slope.x, 1.0, -slope.y).normalized())
			if x + 1 < size.x and y + 1 < size.y:
				var a := y * size.x + x
				indices.append_array([a, a + 1, a + size.x, a + 1, a + size.x + 1, a + size.x])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.42, 0.36, 0.28)
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, material)
	return mesh


func _river_fixture_start(field: RiverField) -> Vector2:
	var image := field.solver_terrain_image
	var size := image.get_size()
	var cell := field.domain_m / Vector2(size)
	var corner := field.domain_rect().position
	var deepest := Vector2.INF
	var deepest_m := 0.0
	var nearest := Vector2.INF
	for y in size.y:
		for x in size.x:
			var texel := image.get_pixel(x, y)
			var depth := texel.g - texel.r
			if depth <= 0.015:
				continue
			var point := corner + (Vector2(x, y) + Vector2.ONE * 0.5) * cell
			if point.distance_to(field.origin_m) <= 3.0 and depth > deepest_m:
				deepest = point
				deepest_m = depth
			if nearest == Vector2.INF or point.distance_to(field.origin_m) < nearest.distance_to(field.origin_m):
				nearest = point
	return deepest if deepest_m > 0.0 else nearest


func _river_fixture_heading(field: RiverField, point: Vector2, previous: Vector2) -> Vector2:
	var drive := field.sample_solver(point, 0.0)
	var current := Vector2(drive.r, drive.g)
	return current.normalized() if current.length() >= 0.05 else previous


func _river_fixture_pose(camera: Camera3D, field: RiverField, point: Vector2, heading: Vector2) -> void:
	var eye := Vector3(point.x, maxf(field.sample_height(point, 0.0), field.sample_bed(point)) + FIXTURE_EYE_M, point.y)
	var forward := Vector3(heading.x * cos(PI / 6.0), -sin(PI / 6.0), heading.y * cos(PI / 6.0))
	camera.look_at_from_position(eye, eye + forward, Vector3.UP)


func _river_fixture_pair(river: RiverSystem, output_dir: String, name: String, label: String) -> Array[Image]:
	river.frozen = true
	await _boot_frames(3)
	await RenderingServer.frame_post_draw
	var simulated := root.get_texture().get_image()
	river.swe.set_enabled(false)
	await _boot_frames(3)
	await RenderingServer.frame_post_draw
	var guided := root.get_texture().get_image()
	river.swe.set_enabled(true)
	simulated.save_png("%s/%s_%s_swe.png" % [output_dir, name, label])
	guided.save_png("%s/%s_%s_guided.png" % [output_dir, name, label])
	return [simulated, guided]


func _river_fixture_difference(a: Image, b: Image) -> float:
	var small_a := a.duplicate() as Image
	var small_b := b.duplicate() as Image
	small_a.resize(320, 180)
	small_b.resize(320, 180)
	var total := 0.0
	for y in 180:
		for x in 320:
			total += absf(small_a.get_pixel(x, y).get_luminance() - small_b.get_pixel(x, y).get_luminance())
	return total / (320.0 * 180.0)


const PARITY_FRAMES := 150
const PARITY_FIELDS := {"u": 4, "v": 4, "w": 4, "scal": 16, "scal2": 16}
const PARITY_OUT_DIR := "res://tmp/fire_parity"
const PARITY_FUEL_POS := Vector3(0.0, 0.3, 0.0)
const PARITY_FUEL_RADIUS_M := 0.8
const PARITY_FUEL_RATE_PER_S := 0.2


func _fire_parity_fail(reason: String) -> void:
	print("FIRE_PARITY FAIL %s" % reason)
	quit(1)


func _fire_parity_wait(out: Dictionary, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not out.get("done", false) and Time.get_ticks_msec() < deadline:
		await process_frame
	return out.get("done", false)


func _run_fire_parity() -> void:
	var label := _extra[0] if not _extra.is_empty() else "run"
	await _boot_frames(2)
	var solver := FireGpuSolver.new()
	solver.set_simulation_hz(30)
	if label.begins_with("rest"):
		solver.rest_enabled = true
		solver.blast_rest_period_s = 0.3
	RenderingServer.call_on_render_thread(solver.init_render)
	var init_deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < init_deadline:
		await process_frame
	if not solver.initialized:
		_fire_parity_fail("solver not initialized (no RenderingDevice or init error)")
		return
	var fuel_per_step := PARITY_FUEL_RATE_PER_S * solver.timestep
	for frame in PARITY_FRAMES:
		solver.push_event(FireGpuSolver.EVENT_FUEL, PARITY_FUEL_POS, PARITY_FUEL_RADIUS_M, fuel_per_step)
		if frame == 0:
			solver.push_event(FireGpuSolver.EVENT_IGNITE, Vector3(0.0, 0.5, 0.0), 1.0, 0.4)
		RenderingServer.call_on_render_thread(solver.step_render.bind(1))
		await process_frame
	var out := {}
	RenderingServer.call_on_render_thread(_fire_parity_read.bind(solver, out))
	if not await _fire_parity_wait(out, 60000):
		_fire_parity_fail("readback timed out")
		return
	if out.has("error"):
		_fire_parity_fail(out["error"])
		return
	var lines: PackedStringArray = out["lines"]
	var head := "FIRE_PARITY %s tiles=%d frames=%d" % [out["hash"], out["tiles"], PARITY_FRAMES]
	lines.insert(0, head)
	var dir := ProjectSettings.globalize_path(PARITY_OUT_DIR)
	DirAccess.make_dir_recursive_absolute(dir)
	var file := FileAccess.open("%s/%s.txt" % [dir, label], FileAccess.WRITE)
	if file == null:
		_fire_parity_fail("cannot write %s" % dir)
		return
	file.store_string("\n".join(lines) + "\n")
	file.close()
	for line in lines:
		print(line)
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	quit(0)


func _fire_parity_hash(chunks: Array) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	for chunk in chunks:
		ctx.update(chunk)
	return ctx.finish().hex_encode()


func _fire_parity_read(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var vtis := PackedInt32Array()
	for i in indir.size():
		if indir[i] >= 0:
			vtis.append(i)
	if vtis.is_empty():
		out["error"] = "no resident tiles"
		out["done"] = true
		return
	var cells := pool.atlas_cells()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var field_hashes := PackedStringArray()
	var lines := PackedStringArray()
	var tile := FireTilePool.TILE
	for field in PARITY_FIELDS:
		var bpp: int = PARITY_FIELDS[field]
		var data: PackedByteArray = rd.texture_get_data(solver._tex[field + suffix], 0)
		var chunks: Array = []
		for vti in vtis:
			chunks.append(PackedInt32Array([vti]).to_byte_array())
			var origin := pool.atlas_origin(indir[vti])
			for lz in tile:
				for ly in tile:
					var off := (((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x) * bpp
					chunks.append(data.slice(off, off + tile * bpp))
		var h := _fire_parity_hash(chunks)
		field_hashes.append(h)
		lines.append("field_%s %s" % [field, h])
	var tile_hash := _fire_parity_hash([vtis.to_byte_array()])
	lines.append("tile_set %s" % tile_hash)
	var stats := rd.buffer_get_data(solver._stats_buf, 0, FireGpuSolver.STATS_WORDS * 4)
	var stats_hash := _fire_parity_hash([stats])
	lines.append("stats %s" % stats_hash)
	lines.append("max_temperature_k=%d reaction_sum=%d fuel_sum=%d parity=%d" % [
		stats.decode_u32(FireGpuSolver.STAT_MAX_T * 4),
		stats.decode_u32(FireGpuSolver.STAT_REACTION_SUM * 4),
		stats.decode_u32(FireGpuSolver.STAT_FUEL_SUM * 4), solver._parity])
	out["hash"] = _fire_parity_hash(["".join(field_hashes).to_utf8_buffer(),
		tile_hash.to_utf8_buffer(), stats_hash.to_utf8_buffer()])
	out["tiles"] = vtis.size()
	out["lines"] = lines
	out["done"] = true


const BLAST_FRAMES := 60
const BLAST_PULSE_S := 0.15
const BLAST_CENTRE := Vector3(0.0, 1.5, 0.0)
const BLAST_RADIUS_M := 1.5
const BLAST_RATE := Vector4(30.0, 2200.0, 0.3, 0.2)
const BLAST_SHELL_M := Vector2(2.4, 2.6)
const BLAST_RESIDUAL_LIMIT := 0.10


func _blast_fail(reason: String) -> void:
	print("TEST FAIL fire_blast %s" % reason)
	quit(1)


func _run_fire_blast() -> void:
	await _boot_frames(2)
	var solver := FireGpuSolver.new()
	solver.blast_enabled = true
	solver.set_simulation_hz(30)
	RenderingServer.call_on_render_thread(solver.init_render)
	var init_deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < init_deadline:
		await process_frame
	if not solver.initialized:
		_blast_fail("solver not initialized (no RenderingDevice or init error)")
		return
	var pulse_frames := ceili(BLAST_PULSE_S / solver.timestep)
	var rows: Array[Dictionary] = []
	for frame in BLAST_FRAMES:
		var rate := BLAST_RATE
		if frame >= pulse_frames:
			rate.x = 0.0
		solver.set_blasts(PackedVector4Array([Vector4(BLAST_CENTRE.x, BLAST_CENTRE.y,
			BLAST_CENTRE.z, BLAST_RADIUS_M)]), PackedVector4Array([rate]))
		if frame == 0:
			solver.push_event(FireGpuSolver.EVENT_BLAST, BLAST_CENTRE, BLAST_RADIUS_M, 0.0)
		var out := {"rate": rate.x}
		RenderingServer.call_on_render_thread(_fire_blast_frame.bind(solver, out))
		if not await _fire_parity_wait(out, 60000):
			_blast_fail("frame %d readback timed out" % frame)
			return
		out["frame"] = frame
		rows.append(out)
		await process_frame
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)

	var failures := PackedStringArray()
	print("FIRE_BLAST frame rate  resid/s  S_max/s  ratio  max_face_mps  shell_vr_mps  max_T_K  tiles")
	for row in rows:
		print("FIRE_BLAST %3d %5.1f %8.3f %8.3f %6.3f %10.2f %12.3f %8.0f %5d" % [row["frame"],
			row["rate"], row["residual"], row["s_max"], row["ratio"], row["max_face"],
			row["shell_vr"], row["max_t"], row["tiles"]])
		if row["bad"] > 0:
			failures.append("non-finite values at frame %d" % row["frame"])
		if row["frame"] < pulse_frames:
			if row["ratio"] >= BLAST_RESIDUAL_LIMIT:
				failures.append("residual/S_max %.3f at frame %d" % [row["ratio"], row["frame"]])
			if row["shell_vr"] <= 0.0:
				failures.append("shell radial velocity %.3f not outward at frame %d" % [
					row["shell_vr"], row["frame"]])
	if rows[0]["max_t"] <= 1500.0:
		failures.append("max temperature after injection %.0f K" % rows[0]["max_t"])
	var tail := 0.0
	for row in rows.slice(BLAST_FRAMES - 10):
		tail += row["residual"] / 10.0
	var tail_limit: float = BLAST_RESIDUAL_LIMIT * BLAST_RATE.x
	print("FIRE_BLAST tail_residual_mean=%.3f limit=%.3f" % [tail, tail_limit])
	if tail >= tail_limit:
		failures.append("residual %.3f 1/s after the pulse" % tail)
	if failures.is_empty():
		print("TEST PASS fire_blast")
		quit(0)
	else:
		_blast_fail("; ".join(failures))


func _fire_blast_frame(solver: FireGpuSolver, out: Dictionary) -> void:
	solver.step_render(1)
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var stats := rd.buffer_get_data(solver._stats_buf, 0, FireGpuSolver.STATS_WORDS * 4)
	out["residual"] = float(stats.decode_u32(FireGpuSolver.STAT_MAX_DIVERGENCE * 4)) / FireGpuSolver.STAT_SCALE
	out["max_t"] = float(stats.decode_u32(FireGpuSolver.STAT_MAX_T * 4))
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var fields := {}
	for field in ["u", "v", "w", "scal", "scal2"]:
		fields[field] = rd.texture_get_data(solver._tex[field + suffix], 0).to_float32_array()
	var cells := pool.atlas_cells()
	var dims := solver.sim_dims()
	var h := solver.cell_size
	var half := Vector3(dims.x, 0.0, dims.z) * h * 0.5
	var tile := FireTilePool.TILE
	var tiles := 0
	var bad := 0
	var s_max := 0.0
	var max_face := 0.0
	var shell_sum := 0.0
	var shell_n := 0
	var face_shift := [Vector3(0.5, 0.0, 0.0), Vector3(0.0, 0.5, 0.0), Vector3(0.0, 0.0, 0.5)]
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		tiles += 1
		var vt := FireTilePool.vt_of(vti)
		var origin := pool.atlas_origin(indir[vti])
		for lz in tile:
			for ly in tile:
				for lx in tile:
					var idx := ((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx
					var centre := (Vector3(vt * tile + Vector3i(lx, ly, lz)) + Vector3.ONE * 0.5) * h - half
					var d := centre.distance_to(BLAST_CENTRE)
					s_max = maxf(s_max, out["rate"] * (1.0 - smoothstep(0.0, BLAST_RADIUS_M, d)))
					for k in 4:
						if not is_finite(fields["scal"][idx * 4 + k]) or not is_finite(fields["scal2"][idx * 4 + k]):
							bad += 1
					for axis in 3:
						var value: float = fields["uvw"[axis]][idx]
						if not is_finite(value):
							bad += 1
							continue
						max_face = maxf(max_face, absf(value))
						var shift: Vector3 = face_shift[axis]
						var r: Vector3 = centre - shift * h - BLAST_CENTRE
						var rl: float = r.length()
						if rl >= BLAST_SHELL_M.x and rl <= BLAST_SHELL_M.y:
							shell_sum += value * r[axis] / rl
							shell_n += 1
	out["tiles"] = tiles
	out["bad"] = bad
	out["s_max"] = s_max
	out["ratio"] = out["residual"] / s_max if s_max > 0.0 else 0.0
	out["max_face"] = max_face
	out["shell_vr"] = 3.0 * shell_sum / maxf(float(shell_n), 1.0)
	out["done"] = true


const TERRACE_CUBE := 48
const TERRACE_FRAMES := [12, 24, 36]
const TERRACE_LAST_FRAME := 36
const TERRACE_MIN_AMP_K := 100.0
const TERRACE_FRONT_GRAD_K := 100.0
const TERRACE_RANGE := "res://resources/explosion/presets/fireball_range.tres"
const TERRACE_CHARGE := "res://resources/explosion/presets/fireball_charge.tres"
const TERRACE_POINT := Vector3(0.0, 1.4, 0.0)


func _run_blast_terrace() -> void:
	var variant := _extra[0] if not _extra.is_empty() else "base"
	if not ["base", "sl", "rad0", "vort0", "press4"].has(variant):
		print("TEST FAIL blast_terrace unknown variant %s" % variant)
		quit(1)
		return
	await _boot_frames(2)
	var system := ExplosionSystem.new()
	system.config = load(TERRACE_RANGE)
	system.start()
	var solver := system.solver
	if solver == null:
		print("TEST FAIL blast_terrace solver not created")
		quit(1)
		return
	match variant:
		"sl": solver.advection_mode = FireGpuSolver.ADVECTION_SEMI_LAGRANGIAN
		"rad0": solver.radiation_coefficient = 0.0
		"vort0": solver.vorticity_mode = FireGpuSolver.VORTICITY_OFF
		"press4": solver.pressure_iterations *= 4
	var init_deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < init_deadline:
		await process_frame
	if not solver.initialized:
		print("TEST FAIL blast_terrace solver not initialized (no RenderingDevice or init error)")
		quit(1)
		return
	var charge: ExplosionCharge = load(TERRACE_CHARGE)
	print("BLAST_TERRACE %s charge continuous=%s pulse_s=%.3f radius_m=%.2f cell_m=%.3f hz=%d" % [
		variant, charge.continuous, charge.pulse_duration_s, charge.radius_m,
		system.config.cell_size_m, system.config.simulation_hz])
	system.detonate(TERRACE_POINT, charge)
	var failed := false
	for frame in range(1, TERRACE_LAST_FRAME + 1):
		system.advance(solver.timestep)
		RenderingServer.call_on_render_thread(ExplosionSystem._step_render.bind(solver, 1))
		if TERRACE_FRAMES.has(frame):
			var raw := {}
			RenderingServer.call_on_render_thread(_terrace_read.bind(solver, raw))
			if not await _fire_parity_wait(raw, 60000) or raw.has("error"):
				failed = true
				print("BLAST_TERRACE %s %d readback failed %s" % [variant, frame, raw.get("error", "timeout")])
				break
			if frame == TERRACE_FRAMES[0]:
				print("BLAST_TERRACE FORMAT scal=%s display=%s" % [raw["scal_format"], raw["display_format"]])
			_terrace_report(variant, frame, solver, raw)
		await process_frame
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	if failed:
		print("TEST FAIL blast_terrace")
		quit(1)
		return
	system.free()
	print("BLAST_TERRACE DONE %s" % variant)
	quit(0)


const BLAST_PARITY_STEPS := 90


func _run_blast_parity() -> void:
	await _boot_frames(2)
	var system := ExplosionSystem.new()
	system.config = load(TERRACE_RANGE)
	system.start()
	var solver := system.solver
	if solver == null:
		print("BLAST_PARITY FAIL solver not created")
		quit(1)
		return
	var init_deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < init_deadline:
		await process_frame
	if not solver.initialized:
		print("BLAST_PARITY FAIL solver not initialized (no RenderingDevice or init error)")
		quit(1)
		return
	system.detonate(TERRACE_POINT, load(TERRACE_CHARGE))
	var peak := 0
	for step in BLAST_PARITY_STEPS:
		system.advance(solver.timestep)
		RenderingServer.call_on_render_thread(ExplosionSystem._step_render.bind(solver, 1))
		await process_frame
		peak = maxi(peak, int(solver.get_debug_pool_stats().get("resident", 0)))
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(solver, pool_out))
	if not await _fire_parity_wait(pool_out, 60000) or _blast_pool_report(pool_out, "blast_parity", peak):
		quit(1)
		return
	var out := {}
	RenderingServer.call_on_render_thread(_fire_parity_read.bind(solver, out))
	if not await _fire_parity_wait(out, 60000) or out.has("error"):
		print("BLAST_PARITY FAIL readback %s" % out.get("error", "timeout"))
		quit(1)
		return
	var lines: PackedStringArray = out["lines"]
	lines.insert(0, "BLAST_PARITY %s tiles=%d steps=%d strength=%.3f" % [
		out["hash"], out["tiles"], BLAST_PARITY_STEPS, solver.blast_turbulence_strength])
	var dir := ProjectSettings.globalize_path(PARITY_OUT_DIR)
	DirAccess.make_dir_recursive_absolute(dir)
	var file := FileAccess.open("%s/p2_blast.txt" % dir, FileAccess.WRITE)
	if file == null:
		print("BLAST_PARITY FAIL cannot write %s" % dir)
		quit(1)
		return
	file.store_string("\n".join(lines) + "\n")
	file.close()
	for line in lines:
		print(line)
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	system.free()
	quit(0)


const TURB_STEPS: Array[int] = [60, 90, 120]
const TURB_RATIO_LO := 0.7
const TURB_RATIO_HI := 1.4


# blast_turbulence: the velocity the curl noise adds to the fireball plume, as the difference against the same
# run with strength 0, over the cells the reference run holds above the band's low edge.
func _run_blast_turbulence() -> void:
	var preset := "fireball_range"
	var strength := -1.0
	for arg in _extra:
		if arg.begins_with("preset="):
			preset = arg.trim_prefix("preset=")
		elif arg.begins_with("strength="):
			strength = arg.trim_prefix("strength=").to_float()
	await _boot_frames(2)
	var config: ExplosionConfig = load("res://resources/explosion/presets/%s.tres" % preset)
	if strength < 0.0:
		strength = config.turbulence_strength
	var base := await _turbulence_run(config, 0.0)
	var forced := await _turbulence_run(config, strength)
	if base.size() != TURB_STEPS.size() or forced.size() != TURB_STEPS.size():
		print("TEST FAIL blast_turbulence readback")
		quit(1)
		return
	var total := Vector3.ZERO
	var total_n := 0
	for i in TURB_STEPS.size():
		var sum := Vector3.ZERO
		var n := 0
		var rise := 0.0
		var cells: Vector3i = base[i]["cells"]
		var indir_a: PackedInt32Array = base[i]["indir"]
		var indir_b: PackedInt32Array = forced[i]["indir"]
		for vti in indir_a.size():
			if indir_a[vti] < 0 or indir_b[vti] < 0:
				continue
			var a := _terrace_slot_origin(indir_a[vti], cells / FireTilePool.TILE)
			var b := _terrace_slot_origin(indir_b[vti], cells / FireTilePool.TILE)
			for lz in FireTilePool.TILE:
				for ly in FireTilePool.TILE:
					for lx in FireTilePool.TILE:
						var ia := ((a.z + lz) * cells.y + a.y + ly) * cells.x + a.x + lx
						if base[i]["scal"][ia * 4] <= config.turbulence_band_lo_k:
							continue
						var ib := ((b.z + lz) * cells.y + b.y + ly) * cells.x + b.x + lx
						var d := Vector3(forced[i]["u"][ib] - base[i]["u"][ia], forced[i]["v"][ib] - base[i]["v"][ia],
							forced[i]["w"][ib] - base[i]["w"][ia])
						sum += d * d
						rise += base[i]["v"][ia]
						n += 1
		total += sum
		total_n += n
		var rms := (sum / maxf(float(n), 1.0))
		var horizontal := sqrt(0.5 * (rms.x + rms.z))
		print("BLAST_TURBULENCE t=%.2f cells=%d mean_v_mps=%.2f rms_h_mps=%.4f rms_v_mps=%.4f ratio=%.3f" % [
			TURB_STEPS[i] / float(config.simulation_hz), n, rise / maxf(float(n), 1.0), horizontal,
			sqrt(rms.y), horizontal / maxf(sqrt(rms.y), 1e-9)])
	var pooled := total / maxf(float(total_n), 1.0)
	var h := sqrt(0.5 * (pooled.x + pooled.z))
	var ratio := h / maxf(sqrt(pooled.y), 1e-9)
	print("BLAST_TURBULENCE preset=%s strength=%.3f rms_h_mps=%.4f rms_v_mps=%.4f ratio=%.3f" % [
		preset, strength, h, sqrt(pooled.y), ratio])
	_check(total_n > 0 and ratio >= TURB_RATIO_LO and ratio <= TURB_RATIO_HI,
		"blast_turbulence: horizontal to vertical disturbance RMS in [%.1f, %.1f] (%.3f)" % [TURB_RATIO_LO, TURB_RATIO_HI, ratio])
	_finish("blast_turbulence")


func _turbulence_run(config: ExplosionConfig, strength: float) -> Array:
	var system := ExplosionSystem.new()
	system.config = config
	system.start()
	var solver := system.solver
	var rows: Array = []
	if solver == null:
		return rows
	system.turbulence_strength = strength
	var init_deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < init_deadline:
		await process_frame
	if not solver.initialized:
		return rows
	system.detonate(TERRACE_POINT, load(TERRACE_CHARGE))
	for step in range(1, TURB_STEPS[-1] + 1):
		system.advance(solver.timestep)
		RenderingServer.call_on_render_thread(ExplosionSystem._step_render.bind(solver, 1))
		await process_frame
		if not TURB_STEPS.has(step):
			continue
		var out := {}
		RenderingServer.call_on_render_thread(_turbulence_read.bind(solver, out))
		if not await _fire_parity_wait(out, 60000):
			break
		rows.append(out)
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	system.free()
	return rows


func _turbulence_read(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var suffix := "_a" if solver._parity == 0 else "_b"
	out["indir"] = rd.texture_get_data(solver._pool._tex["indir"], 0).to_int32_array()
	for field in ["u", "v", "w", "scal"]:
		out[field] = rd.texture_get_data(solver._tex[field + suffix], 0).to_float32_array()
	out["cells"] = solver._pool.atlas_cells()
	out["done"] = true


func _blast_pool_read(solver: FireGpuSolver, out: Dictionary) -> void:
	out["stats"] = solver.read_pool_stats()
	out["done"] = true


## Prints the POOL line; true when tiles were dropped or the readback failed.
func _blast_pool_report(out: Dictionary, probe: String, peak: int) -> bool:
	if not out.get("done", false) or out["stats"].is_empty():
		print("TEST FAIL %s pool readback" % probe)
		return true
	var stats: Dictionary = out["stats"]
	print("POOL peak=%d slots=%d exhausted=%d" % [peak, stats["budget"], stats["exhausted"]])
	if int(stats["exhausted"]) > 0:
		print("TEST FAIL %s pool exhausted" % probe)
		return true
	return false


func _terrace_format_name(format: int) -> String:
	match format:
		RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT: return "rgba32f"
		RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT: return "rgba16f"
		RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM: return "rgba8"
	return "format_%d" % format


func _terrace_read(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var suffix := "_a" if solver._parity == 0 else "_b"
	out["indir"] = rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	out["scal"] = rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	out["scal_format"] = _terrace_format_name(rd.texture_get_format(solver._tex["scal" + suffix]).format)
	out["display_format"] = _terrace_format_name(solver._display_format)
	out["cells"] = pool.atlas_cells()
	out["done"] = true


func _terrace_slot_origin(slot: int, tiles: Vector3i) -> Vector3i:
	return Vector3i(slot % tiles.x, (slot / tiles.x) % tiles.y, slot / (tiles.x * tiles.y)) * FireTilePool.TILE


func _terrace_report(variant: String, frame: int, solver: FireGpuSolver, raw: Dictionary) -> void:
	var indir: PackedInt32Array = raw["indir"]
	var scal: PackedFloat32Array = raw["scal"]
	var cells: Vector3i = raw["cells"]
	var atlas_tiles := cells / FireTilePool.TILE
	var ambient := solver.ambient_temperature
	var resident := {}
	for i in indir.size():
		if indir[i] >= 0 and indir[i] < 0xFFFFFFF0:
			resident[i] = indir[i]
	var best_t := -1.0
	var hot := Vector3i.ZERO
	var tile := FireTilePool.TILE
	for vti: int in resident:
		var vt := Vector3i(vti % FireTilePool.VTILES.x, (vti / FireTilePool.VTILES.x) % FireTilePool.VTILES.y,
			vti / (FireTilePool.VTILES.x * FireTilePool.VTILES.y))
		var origin := _terrace_slot_origin(resident[vti], atlas_tiles)
		for lz in tile:
			for ly in tile:
				for lx in tile:
					var t := scal[(((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx) * 4]
					if t > best_t:
						best_t = t
						hot = vt * tile + Vector3i(lx, ly, lz)
	var half := TERRACE_CUBE / 2
	var lo := hot - Vector3i(half, half, half)
	var cube := PackedFloat32Array()
	cube.resize(TERRACE_CUBE * TERRACE_CUBE * TERRACE_CUBE)
	var hot_cells := 0
	var centroid := Vector3.ZERO
	var dims := solver.sim_dims()
	var cell_m := solver.cell_size
	for z in TERRACE_CUBE:
		for y in TERRACE_CUBE:
			for x in TERRACE_CUBE:
				var c := lo + Vector3i(x, y, z)
				var t := ambient
				if c.x >= 0 and c.y >= 0 and c.z >= 0:
					var vt := c / tile
					if vt.x < FireTilePool.VTILES.x and vt.y < FireTilePool.VTILES.y and vt.z < FireTilePool.VTILES.z:
						var slot: int = resident.get(FireTilePool.vti_of(vt), -1)
						if slot >= 0:
							var o := _terrace_slot_origin(slot, atlas_tiles) + Vector3i(c.x & 7, c.y & 7, c.z & 7)
							t = scal[((o.z * cells.y + o.y) * cells.x + o.x) * 4]
				cube[x + TERRACE_CUBE * (y + TERRACE_CUBE * z)] = t
				if t >= 1000.0:
					hot_cells += 1
					centroid += Vector3((c.x + 0.5) * cell_m - dims.x * cell_m * 0.5, (c.y + 0.5) * cell_m,
						(c.z + 0.5) * cell_m - dims.z * cell_m * 0.5)
	var front_cells := 0
	var n := TERRACE_CUBE
	for z in range(1, n - 1):
		for y in range(1, n - 1):
			for x in range(1, n - 1):
				var i := x + n * (y + n * z)
				var g := 0.5 * Vector3(cube[i + 1] - cube[i - 1], cube[i + n] - cube[i - n],
					cube[i + n * n] - cube[i - n * n])
				if g.length() >= TERRACE_FRONT_GRAD_K:
					front_cells += 1
	print("BLAST_TERRACE %s %d info hot_cell=%s max_t=%.0f display_t=%.0f t_clamp=%.0f cells_ge_1000K=%d r_eq_1000K_cells=%.2f front_cells_in_cube=%d tiles=%d centroid_m=%s r_eq_1000K_m=%.2f" % [
		variant, frame, hot, best_t, solver.display_temperature, solver.temperature_clamp, hot_cells,
		pow(3.0 * hot_cells / (4.0 * PI), 1.0 / 3.0), front_cells, resident.size(),
		centroid / maxf(hot_cells, 1), pow(3.0 * hot_cells / (4.0 * PI), 1.0 / 3.0) * cell_m])

	_terrace_interior(variant, frame, cube, best_t, hot_cells, lo, solver)
	var widths := PackedFloat32Array()
	var inflections := PackedInt32Array()
	var plateau_pairs := 0
	var plateau_equal := 0
	var line := PackedFloat32Array()
	line.resize(n)
	for axis in 3:
		for a in n:
			for b in n:
				for k in n:
					match axis:
						0: line[k] = cube[k + n * (a + n * b)]
						1: line[k] = cube[a + n * (k + n * b)]
						2: line[k] = cube[a + n * (b + n * k)]
				var stat := _terrace_line(line, solver.temperature_clamp)
				for crossing: Dictionary in stat:
					widths.append(crossing["width"])
					inflections.append(crossing["inflections"])
					plateau_pairs += crossing["pairs"]
					plateau_equal += crossing["equal"]
	if widths.is_empty():
		print("BLAST_TERRACE %s %d crossings=0" % [variant, frame])
		return
	var sorted_w := widths.duplicate()
	sorted_w.sort()
	var infl_hist := PackedInt32Array([0, 0, 0, 0, 0])
	for count in inflections:
		infl_hist[mini(count, 4)] += 1
	var width_edges := [1.0, 1.5, 2.0, 3.0, 4.0, 6.0]
	var width_hist := PackedInt32Array()
	width_hist.resize(width_edges.size() + 1)
	for w in widths:
		var bin := 0
		while bin < width_edges.size() and w >= width_edges[bin]:
			bin += 1
		width_hist[bin] += 1
	print("BLAST_TERRACE %s %d crossings=%d width_med=%.2f width_p90=%.2f infl_hist(0,1,2,3,4+)=%s infl_ge3=%.3f plateau_frac=%.4f plateau_pairs=%d" % [
		variant, frame, widths.size(), sorted_w[sorted_w.size() / 2], sorted_w[int(sorted_w.size() * 0.9)],
		Array(infl_hist), float(infl_hist[3] + infl_hist[4]) / widths.size(),
		float(plateau_equal) / maxf(plateau_pairs, 1), plateau_pairs])
	print("BLAST_TERRACE %s %d width_hist(<1,1-1.5,1.5-2,2-3,3-4,4-6,>=6)=%s" % [variant, frame, Array(width_hist)])


# One crossing per side of the line's peak: front rising from <= 10 % to >= 90 % of the line's range.
func _terrace_line(line: PackedFloat32Array, t_clamp: float) -> Array:
	var found := []
	var n := line.size()
	var lo := line[0]
	var pk := line[0]
	var peak := 0
	for i in n:
		lo = minf(lo, line[i])
		if line[i] > pk:
			pk = line[i]
			peak = i
	var amp := pk - lo
	if amp < TERRACE_MIN_AMP_K:
		return found
	var t10 := lo + 0.1 * amp
	var t90 := lo + 0.9 * amp
	for dir: int in [-1, 1]:
		var r := peak
		while r + dir >= 0 and r + dir < n and line[r + dir] >= t90:
			r += dir
		var k := r + dir
		if k < 0 or k >= n:
			continue
		while k >= 0 and k < n and line[k] > t10:
			k += dir
		if k < 0 or k >= n:
			continue
		var seg := PackedFloat32Array()
		var i := k
		while true:
			seg.append(line[i])
			if i == r:
				break
			i -= dir
		var m := seg.size()
		var x10 := (t10 - seg[0]) / (seg[1] - seg[0])
		var x90 := float(m - 2) + (t90 - seg[m - 2]) / (seg[m - 1] - seg[m - 2])
		var thr := 0.02 * (seg[m - 1] - seg[0])
		var ext := PackedFloat32Array()
		var e_lo := maxi(mini(k, r) - 1, 0)
		var e_hi := mini(maxi(k, r) + 1, n - 1)
		for j in range(e_lo, e_hi + 1):
			ext.append(line[j])
		var flips := 0
		var last_sign := 0
		for j in range(1, ext.size() - 1):
			var d2 := ext[j - 1] - 2.0 * ext[j] + ext[j + 1]
			if absf(d2) <= thr:
				continue
			var sgn := 1 if d2 > 0.0 else -1
			if last_sign != 0 and sgn != last_sign:
				flips += 1
			last_sign = sgn
		var pairs := 0
		var equal := 0
		for j in range(m - 1):
			var p := seg[j]
			var q := seg[j + 1]
			if absf(p - t_clamp) <= 1e-4 * t_clamp or absf(q - t_clamp) <= 1e-4 * t_clamp:
				continue
			pairs += 1
			if absf(p - q) <= 1e-4 * maxf(absf(p), absf(q)):
				equal += 1
		found.append({"width": x90 - x10, "inflections": flips, "pairs": pairs, "equal": equal})
	return found


# Core metrics over samples with T >= 0.5 max_T: Nyquist energy fraction, alternating-d2 fraction, radial profile.
func _terrace_interior(variant: String, frame: int, cube: PackedFloat32Array, max_t: float, _hot_cells: int,
		_lo: Vector3i, solver: FireGpuSolver) -> void:
	var n := TERRACE_CUBE
	var thr := 0.5 * max_t
	var ambient := solver.ambient_temperature
	var num := [0.0, 0.0, 0.0]
	var den := [0.0, 0.0, 0.0]
	var alt := [0, 0, 0]
	var tot := [0, 0, 0]
	var line := PackedFloat32Array()
	line.resize(n)
	for axis in 3:
		for a in n:
			for b in n:
				for k in n:
					match axis:
						0: line[k] = cube[k + n * (a + n * b)]
						1: line[k] = cube[a + n * (k + n * b)]
						2: line[k] = cube[a + n * (b + n * k)]
				for i in range(2, n - 2):
					if line[i - 2] < thr or line[i - 1] < thr or line[i] < thr or line[i + 1] < thr or line[i + 2] < thr:
						continue
					var d2 := line[i - 1] - 2.0 * line[i] + line[i + 1]
					var dm := line[i - 2] - 2.0 * line[i - 1] + line[i]
					var dp := line[i] - 2.0 * line[i + 1] + line[i + 2]
					var g := (line[i + 1] - line[i - 1]) * 0.5
					num[axis] += d2 * d2
					den[axis] += g * g
					tot[axis] += 1
					if absf(d2) > 0.1 and absf(dm) > 0.1 and absf(dp) > 0.1 and d2 * dm < 0.0 and d2 * dp < 0.0:
						alt[axis] += 1
	var names := ["x", "y", "z"]
	for axis in 3:
		print("BLAST_TERRACE %s %d core axis=%s samples=%d nyquist_frac=%.4f alternating_frac=%.4f" % [
			variant, frame, names[axis], tot[axis], num[axis] / maxf(num[axis] + den[axis], 1e-9),
			float(alt[axis]) / maxf(tot[axis], 1)])
	var xy_n: float = num[0] + num[1]
	var xy_d: float = den[0] + den[1]
	print("BLAST_TERRACE %s %d core xy nyquist_frac=%.4f alternating_frac=%.4f | z nyquist_frac=%.4f alternating_frac=%.4f | all nyquist_frac=%.4f" % [
		variant, frame, xy_n / maxf(xy_n + xy_d, 1e-9), float(alt[0] + alt[1]) / maxf(tot[0] + tot[1], 1),
		num[2] / maxf(num[2] + den[2], 1e-9), float(alt[2]) / maxf(tot[2], 1),
		(xy_n + num[2]) / maxf(xy_n + num[2] + xy_d + den[2], 1e-9)])
	var cc := Vector3.ZERO
	var cn := 0
	for z in n:
		for y in n:
			for x in n:
				if cube[x + n * (y + n * z)] >= 1000.0:
					cc += Vector3(x, y, z)
					cn += 1
	cc /= maxf(cn, 1)
	var bins := 26
	var sum := PackedFloat64Array()
	var cnt := PackedInt32Array()
	sum.resize(bins)
	cnt.resize(bins)
	for z in n:
		for y in n:
			for x in n:
				var bin := int(Vector3(x, y, z).distance_to(cc) / 0.5)
				if bin < bins:
					sum[bin] += cube[x + n * (y + n * z)]
					cnt[bin] += 1
	var core_min := INF
	var core_max := -INF
	var core_sum := 0.0
	var core_sq := 0.0
	var core_n := 0
	for z in n:
		for y in n:
			for x in n:
				if Vector3(x, y, z).distance_to(cc) < 4.0:
					var t := cube[x + n * (y + n * z)]
					core_min = minf(core_min, t)
					core_max = maxf(core_max, t)
					core_sum += t
					core_sq += t * t
					core_n += 1
	var core_mean := core_sum / maxf(core_n, 1)
	print("BLAST_TERRACE %s %d core_r<4cells n=%d min=%.4f max=%.4f mean=%.3f std=%.4f" % [
		variant, frame, core_n, core_min, core_max, core_mean, sqrt(maxf(core_sq / maxf(core_n, 1) - core_mean * core_mean, 0.0))])
	_terrace_hp(variant, frame, cube, max_t, ambient)
	_terrace_rim(variant, frame, cube, cell_m_for_rim(solver), ambient, solver)
	var profile := PackedStringArray()
	for bin in bins:
		profile.append("%.1f:%.0f" % [bin * 0.5, sum[bin] / maxf(cnt[bin], 1) if cnt[bin] > 0 else ambient])
	print("BLAST_TERRACE %s %d radial(cells:meanK)=%s" % [variant, frame, " ".join(profile)])


func cell_m_for_rim(solver: FireGpuSolver) -> float:
	return solver.cell_size


# Tangential variation per 0.25-cell radial bin (3.5..7 cells) about the (T - ambient)-weighted centroid,
# next to the same statistics on the analytic logistic shell + rim bump sampled at the same cells.
func _terrace_rim(variant: String, frame: int, cube: PackedFloat32Array, cell_m: float, ambient: float,
		_solver: FireGpuSolver) -> void:
	var n := TERRACE_CUBE
	var cc := Vector3.ZERO
	var wsum := 0.0
	for z in n:
		for y in n:
			for x in n:
				var w := cube[x + n * (y + n * z)] - ambient
				cc += w * Vector3(x, y, z)
				wsum += w
	cc /= maxf(wsum, 1e-6)
	var peak_k := 0.5 * (cube[n / 2 + n * (n / 2 + n * (n / 2))] + ambient)
	var fields := {"field": cube}
	for sigma in [0.6, 1.2]:
		var ana := PackedFloat32Array()
		ana.resize(cube.size())
		for z in n:
			for y in n:
				for x in n:
					var r := Vector3(x, y, z).distance_to(cc)
					var bump := 100.0 * exp(-0.5 * pow((r - 5.25) / sigma, 2.0))
					ana[x + n * (y + n * z)] = ambient + (1506.0 - ambient) / (1.0 + exp((r - 6.75) * 4.394 / 2.5)) + bump
		fields["ana_s%.1f" % sigma] = ana
	for key: String in fields:
		var f: PackedFloat32Array = fields[key]
		var sum := PackedFloat64Array()
		var sq := PackedFloat64Array()
		var cnt := PackedInt32Array()
		for arr in [sum, sq, cnt]:
			arr.resize(14)
		for z in n:
			for y in n:
				for x in n:
					var r := Vector3(x, y, z).distance_to(cc)
					if r < 3.5 or r >= 7.0:
						continue
					var bin := int((r - 3.5) / 0.25)
					var t := f[x + n * (y + n * z)]
					sum[bin] += t
					sq[bin] += t * t
					cnt[bin] += 1
		var parts := PackedStringArray()
		for bin in 14:
			var mean := sum[bin] / maxf(cnt[bin], 1)
			var sd := sqrt(maxf(sq[bin] / maxf(cnt[bin], 1) - mean * mean, 0.0))
			parts.append("%.2f:%.0f/%.1f/%.4f" % [3.5 + bin * 0.25, mean, sd, sd / maxf(mean, 1.0)])
		print("BLAST_TERRACE %s %d rim[%s] r:mean/std/cv=%s" % [variant, frame, key, " ".join(parts)])


func _terrace_box3(f: PackedFloat32Array, i: int, n: int) -> float:
	var sum := 0.0
	for dz in range(-1, 2):
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				sum += f[i + dx + n * (dy + n * dz)]
	return sum / 27.0


# Rim cells 0.3 < (T-Tamb)/(Tmax-Tamb) < 0.95: RMS of T - box3(T) for the field and for its own radial-mean reference.
func _terrace_hp(variant: String, frame: int, cube: PackedFloat32Array, max_t: float, ambient: float) -> void:
	var n := TERRACE_CUBE
	var cc := Vector3.ZERO
	var wsum := 0.0
	for z in n:
		for y in n:
			for x in n:
				var w := cube[x + n * (y + n * z)] - ambient
				cc += w * Vector3(x, y, z)
				wsum += w
	cc /= maxf(wsum, 1e-6)
	var nb := 180
	var sum := PackedFloat64Array()
	var cnt := PackedInt32Array()
	sum.resize(nb + 1)
	cnt.resize(nb + 1)
	for z in n:
		for y in n:
			for x in n:
				var bin := mini(int(Vector3(x, y, z).distance_to(cc) / 0.25), nb)
				sum[bin] += cube[x + n * (y + n * z)]
				cnt[bin] += 1
	var prof := PackedFloat32Array()
	prof.resize(nb + 1)
	for b in nb + 1:
		prof[b] = sum[b] / maxf(cnt[b], 1) if cnt[b] > 0 else ambient
	var ref := PackedFloat32Array()
	ref.resize(cube.size())
	for z in n:
		for y in n:
			for x in n:
				var q := Vector3(x, y, z).distance_to(cc) / 0.25 - 0.5
				var b0 := clampi(int(floor(q)), 0, nb - 1)
				ref[x + n * (y + n * z)] = lerpf(prof[b0], prof[b0 + 1], clampf(q - b0, 0.0, 1.0))
	var hp_f := 0.0
	var hp_r := 0.0
	var d2 := [0.0, 0.0, 0.0]
	var count := 0
	for z in range(1, n - 1):
		for y in range(1, n - 1):
			for x in range(1, n - 1):
				var i := x + n * (y + n * z)
				var frac := (cube[i] - ambient) / maxf(max_t - ambient, 1.0)
				if frac <= 0.3 or frac >= 0.95:
					continue
				var h := cube[i] - _terrace_box3(cube, i, n)
				var hr := ref[i] - _terrace_box3(ref, i, n)
				hp_f += h * h
				hp_r += hr * hr
				d2[0] += pow(cube[i - 1] - 2.0 * cube[i] + cube[i + 1], 2.0)
				d2[1] += pow(cube[i - n] - 2.0 * cube[i] + cube[i + n], 2.0)
				d2[2] += pow(cube[i - n * n] - 2.0 * cube[i] + cube[i + n * n], 2.0)
				count += 1
	var c := maxf(count, 1)
	var rms_f := sqrt(hp_f / c)
	var rms_r := sqrt(hp_r / c)
	print("BLAST_TERRACE %s %d hp rim_cells=%d rms_field=%.3f rms_ref=%.3f R_hp=%.2f d2_rms x=%.2f y=%.2f z=%.2f" % [
		variant, frame, count, rms_f, rms_r, rms_f / maxf(rms_r, 1e-6), sqrt(d2[0] / c), sqrt(d2[1] / c), sqrt(d2[2] / c)])


# Scene probe: runs the explosion demo scene [scene, frame] like the capture harness and reports the hottest fireball.
func _run_blast_scene() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 1
	var frames := int(_extra[1]) if _extra.size() > 1 else 60
	root.size = Vector2i(1280, 720)
	var demo: Node = (load("res://scenes/explosion_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 60000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	demo.set_capture_scene(scene_index)
	demo.set_capture_fixed_delta(0.0166667)
	demo.set_frozen(true)
	for i in 3:
		await process_frame
	await demo.set_capture_params({"camera_scale": 0.5, "charge_scale": float(_extra[2]) if _extra.size() > 2 else 1.0})
	for i in 90:
		await process_frame
	demo.set_frozen(false)
	for i in frames:
		await process_frame
	var solver: FireGpuSolver = demo.explosion.solver
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(solver, pool_out))
	if not await _fire_parity_wait(pool_out, 60000) or _blast_pool_report(pool_out, "blast_scene", demo._peak_tiles):
		quit(1)
		return
	var raw := {}
	RenderingServer.call_on_render_thread(_terrace_read.bind(solver, raw))
	if not await _fire_parity_wait(raw, 60000):
		print("TEST FAIL blast_scene readback")
		quit(1)
		return
	var indir: PackedInt32Array = raw["indir"]
	var scal: PackedFloat32Array = raw["scal"]
	var cells: Vector3i = raw["cells"]
	var atlas_tiles := cells / FireTilePool.TILE
	var tile := FireTilePool.TILE
	var ambient := solver.ambient_temperature
	var resident := {}
	for i in indir.size():
		if indir[i] >= 0 and indir[i] < 0xFFFFFFF0:
			resident[i] = indir[i]
	var best_t := -1.0
	var hot := Vector3i.ZERO
	for vti: int in resident:
		var vt := Vector3i(vti % FireTilePool.VTILES.x, (vti / FireTilePool.VTILES.x) % FireTilePool.VTILES.y,
			vti / (FireTilePool.VTILES.x * FireTilePool.VTILES.y))
		var origin := _terrace_slot_origin(resident[vti], atlas_tiles)
		for lz in tile:
			for ly in tile:
				for lx in tile:
					var t := scal[(((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx) * 4]
					if t > best_t:
						best_t = t
						hot = vt * tile + Vector3i(lx, ly, lz)
	var n := TERRACE_CUBE
	var lo := hot - Vector3i(n / 2, n / 2, n / 2)
	var cube := PackedFloat32Array()
	cube.resize(n * n * n)
	for z in n:
		for y in n:
			for x in n:
				var c := lo + Vector3i(x, y, z)
				var t := ambient
				if c.x >= 0 and c.y >= 0 and c.z >= 0:
					var vt := c / tile
					if vt.x < FireTilePool.VTILES.x and vt.y < FireTilePool.VTILES.y and vt.z < FireTilePool.VTILES.z:
						var slot: int = resident.get(FireTilePool.vti_of(vt), -1)
						if slot >= 0:
							var o := _terrace_slot_origin(slot, atlas_tiles) + Vector3i(c.x & 7, c.y & 7, c.z & 7)
							t = scal[((o.z * cells.y + o.y) * cells.x + o.x) * 4]
				cube[x + n * (y + n * z)] = t
	var cc := Vector3.ZERO
	var wsum := 0.0
	var hot_cells := 0
	for z in n:
		for y in n:
			for x in n:
				var w := cube[x + n * (y + n * z)] - ambient
				if cube[x + n * (y + n * z)] >= 1000.0:
					hot_cells += 1
				cc += w * Vector3(x, y, z)
				wsum += w
	cc /= maxf(wsum, 1e-6)
	var core_sum := 0.0
	var core_n := 0
	for z in n:
		for y in n:
			for x in n:
				if Vector3(x, y, z).distance_to(cc) < 2.0:
					core_sum += cube[x + n * (y + n * z)]
					core_n += 1
	var cell_m := solver.cell_size
	var dims := solver.sim_dims()
	var centre_cell := Vector3(lo) + cc
	var centre_m := Vector3((centre_cell.x + 0.5) * cell_m - dims.x * cell_m * 0.5, (centre_cell.y + 0.5) * cell_m,
		(centre_cell.z + 0.5) * cell_m - dims.z * cell_m * 0.5)
	var r_eq_cells := pow(3.0 * hot_cells / (4.0 * PI), 1.0 / 3.0)
	var screen: Vector2 = demo.camera.unproject_position(centre_m)
	print("BLAST_TERRACE scene=%d step=%d hot_cell=%s max_t=%.0f centroid_m=%s r_eq_1000K_cells=%.2f r_eq_1000K_m=%.3f core_t=%.0f cells_ge_1000K=%d screen_px=%s fireballs_tiles=%d" % [
		scene_index, frames, hot, best_t, centre_m, r_eq_cells, r_eq_cells * cell_m, core_sum / maxf(core_n, 1),
		hot_cells, screen, resident.size()])
	var rs := PackedFloat64Array()
	var rc := PackedInt32Array()
	rs.resize(26)
	rc.resize(26)
	var cube_max_r := PackedFloat32Array()
	cube_max_r.resize(26)
	for z in n:
		for y in n:
			for x in n:
				var b := int(Vector3(x, y, z).distance_to(cc) / 0.5)
				if b < 26:
					rs[b] += cube[x + n * (y + n * z)]
					rc[b] += 1
					cube_max_r[b] = maxf(cube_max_r[b], cube[x + n * (y + n * z)])
	var prof := PackedStringArray()
	for b in 26:
		prof.append("%.1f:%.0f/%.0f" % [b * 0.5, rs[b] / maxf(rc[b], 1), cube_max_r[b]])
	print("BLAST_TERRACE scene radial(cells:mean/max K)=%s" % " ".join(prof))
	print("BLAST_TERRACE DONE scene")
	quit(0)


const CAMP_TIP_K := 900.0
const CAMP_OUT_DIR := "res://tmp/fire_realism/campfire"


func _camp_tip(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var suffix := "_a" if solver._parity == 0 else "_b"
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var scal := rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	var cells := pool.atlas_cells()
	var atlas_tiles := cells / FireTilePool.TILE
	var tile := FireTilePool.TILE
	var top := -1
	var tiles := 0
	for vti in indir.size():
		var slot := indir[vti]
		if slot < 0 or slot >= 0xFFFFFFF0:
			continue
		tiles += 1
		var vy := (vti / FireTilePool.VTILES.x) % FireTilePool.VTILES.y
		if (vy + 1) * tile <= top:
			continue
		var origin := _terrace_slot_origin(slot, atlas_tiles)
		for ly in range(tile - 1, -1, -1):
			var cy := vy * tile + ly
			if cy <= top:
				break
			var hit := false
			for lz in tile:
				var row := ((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x
				for lx in tile:
					if scal[(row + lx) * 4] >= CAMP_TIP_K:
						hit = true
						break
				if hit:
					break
			if hit:
				top = cy
				break
	out["top_cell"] = top
	out["tiles"] = tiles
	out["done"] = true


func _camp_spectrum(series: PackedFloat64Array, rate_hz: float) -> Array:
	var n := series.size()
	var mean := 0.0
	for v in series:
		mean += v
	mean /= float(n)
	var x := PackedFloat64Array()
	x.resize(n)
	for i in n:
		x[i] = (series[i] - mean) * (0.5 - 0.5 * cos(TAU * float(i) / float(n - 1)))
	var out: Array = []
	var f := 0.1
	while f <= 6.0:
		var re := 0.0
		var im := 0.0
		for i in n:
			var a := TAU * f * float(i) / rate_hz
			re += x[i] * cos(a)
			im -= x[i] * sin(a)
		out.append(Vector2(f, sqrt(re * re + im * im)))
		f += 0.02
	return out


func _run_fire_camp() -> void:
	var fuel_mode := _extra[0] if _extra.size() > 0 else "wood"
	var preset := int(_extra[1]) if _extra.size() > 1 else 2
	var warm_s := float(_extra[2]) if _extra.size() > 2 else 15.0
	var measure_s := float(_extra[3]) if _extra.size() > 3 else 12.0
	var label := _extra[4] if _extra.size() > 4 else fuel_mode
	root.size = Vector2i(1280, 720)
	var demo: Node = (load("res://scenes/fire_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 90000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	demo.set_quality_profile(preset)
	for i in 3:
		await process_frame
	if fuel_mode == "gas":
		demo.set_capture_fuel(true)
	if _extra.size() > 5:
		demo.wood_pile.set_flame_boost(float(_extra[5]))
	var solver: FireGpuSolver = demo.solver
	solver.diagnostic_counters = true
	demo.set_capture_fixed_delta(solver.timestep)
	for i in 3:
		await process_frame
	var cell_m := solver.cell_size
	var emitter_text := ""
	if fuel_mode == "wood":
		var emitters = demo.wood_pile.emitters()
		emitter_text = "emitters=%s" % str(emitters)
	print("FIRE_CAMP start mode=%s preset=%d cell=%.3f hz=%d dt=%.5f substeps_per_frame_target=1 fuel=%d %s" % [
		fuel_mode, preset, cell_m, solver.simulation_hz, solver.timestep, solver.fuel_index, emitter_text.left(400)])
	var warm_frames := ceili(warm_s / solver.timestep)
	var total_frames := warm_frames + ceili(measure_s / solver.timestep)
	var heights := PackedFloat64Array()
	var q_kw := PackedFloat64Array()
	var burn_kg_s := PackedFloat64Array()
	var csv := PackedStringArray(["frame,sim_step,top_m,q_kw,tiles,max_t"])
	var last_step := solver._simulation_step
	for frame in total_frames:
		await process_frame
		var out := {}
		RenderingServer.call_on_render_thread(_camp_tip.bind(solver, out))
		if not await _fire_parity_wait(out, 60000):
			print("FIRE_CAMP FAIL readback timeout")
			quit(1)
			return
		var stats := solver.get_stats()
		var steps := solver._simulation_step - last_step
		last_step = solver._simulation_step
		var top_m := (float(out["top_cell"]) + 1.0) * cell_m
		var q := float(stats["diag_chemical_heat_j"]) / solver.timestep / 1000.0
		csv.append("%d,%d,%.3f,%.2f,%d,%.0f" % [frame, solver._simulation_step, top_m, q, out["tiles"], stats["max_temperature"]])
		if frame >= warm_frames and steps == 1:
			heights.append(top_m)
			q_kw.append(q)
			burn_kg_s.append(float(stats["diag_fuel_burned_kg"]) / solver.timestep)
		if frame % 90 == 0:
			print("FIRE_CAMP t=%.1fs top=%.2fm Q=%.1fkW maxT=%.0f tiles=%d" % [float(frame) * solver.timestep, top_m, q, stats["max_temperature"], out["tiles"]])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CAMP_OUT_DIR))
	var file := FileAccess.open("%s/probe_%s.csv" % [CAMP_OUT_DIR, label], FileAccess.WRITE)
	if file != null:
		file.store_string("\n".join(csv) + "\n")
		file.close()
	var n := heights.size()
	var sorted := heights.duplicate()
	sorted.sort()
	var l50 := sorted[n / 2]
	var l90 := sorted[int(float(n) * 0.9)]
	var l10 := sorted[int(float(n) * 0.1)]
	var mean_q := 0.0
	var mean_burn := 0.0
	for v in q_kw:
		mean_q += v
	for v in burn_kg_s:
		mean_burn += v
	mean_q /= float(n)
	mean_burn /= float(n)
	var spectrum := _camp_spectrum(heights, 1.0 / solver.timestep)
	var best := Vector2.ZERO
	for p: Vector2 in spectrum:
		if p.y > best.y:
			best = p
	var ranked: Array = spectrum.duplicate()
	ranked.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.y > b.y)
	print("FIRE_CAMP RESULT mode=%s samples=%d Q_mean_kW=%.1f fuel_burn_g_s=%.2f L50_above_ground_m=%.2f L10=%.2f L90=%.2f L50_above_emitter_m=%.2f puff_peak_hz=%.2f amp=%.1f" % [
		fuel_mode, n, mean_q, mean_burn * 1000.0, l50, l10, l90, l50 - demo.emitter_position.y, best.x, best.y])
	print("FIRE_CAMP spectrum_top=%s" % str(ranked.slice(0, 6)))
	print("FIRE_CAMP DONE")
	quit(0)


const ACTIONS_SCENE := "res://scenes/explosion_demo.tscn"


func _actions_wait(_demo: Node, seconds: float) -> void:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		await process_frame


func _actions_mouse(button: int, pressed: bool, at: Vector2) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.pressed = pressed
	event.position = at
	event.global_position = at
	Input.parse_input_event(event)
	await process_frame


func _actions_click(at: Vector2) -> void:
	await _actions_mouse(MOUSE_BUTTON_LEFT, true, at)
	await _actions_mouse(MOUSE_BUTTON_LEFT, false, at)


func _actions_watch(demo: Node, events: Array) -> void:
	events.clear()
	demo.explosion.detonated.connect(func(origin: Vector3, charge: ExplosionCharge, _carry: Vector3) -> void:
		events.append({origin = origin, flash = charge.flash_energy, radius = charge.radius_m}))


func _actions_caption(button: Button) -> String:
	return (button.find_child("ActionCaption", true, false) as Label).text


func _actions_balls(demo: Node) -> int:
	var count := 0
	for child in demo.projectile_root.get_children():
		if child is RigidBody3D and not child.is_queued_for_deletion():
			count += 1
	return count


## Simulation seconds the last _actions_rates window could not run: frames longer than the catch-up cap plus one step of debt.
var _rates_forced_drop_s := 0.0


func _actions_rates(demo: Node) -> Vector2:
	var solver: FireGpuSolver = demo.explosion.solver
	var sim0 := solver.simulation_time
	var wall0 := solver.wall_time
	var real0 := Time.get_ticks_msec()
	var last_us := Time.get_ticks_usec()
	_rates_forced_drop_s = 0.0
	while Time.get_ticks_msec() < real0 + 2000:
		await process_frame
		var now_us := Time.get_ticks_usec()
		var frame_s := float(now_us - last_us) / 1e6 * Engine.time_scale
		last_us = now_us
		_rates_forced_drop_s += maxf(frame_s - float(solver.max_catchup_steps + 1) * solver.timestep, 0.0)
	var real_s := float(Time.get_ticks_msec() - real0) / 1000.0
	return Vector2((solver.simulation_time - sim0) / solver.timestep / real_s, (solver.wall_time - wall0) / real_s)


func _actions_fuse_s(demo: Node) -> float:
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	await _actions_wait(demo, 0.3)
	var barrel: ExplosiveBarrel = demo._scenery._barrels[0]
	barrel.apply_blast(barrel.global_position + Vector3(1.0, 0.0, 0.0), 6.0, 20.0)
	var start := Time.get_ticks_msec()
	while is_instance_valid(barrel) and not barrel.detonated and Time.get_ticks_msec() - start < 20000:
		await process_frame
	return float(Time.get_ticks_msec() - start) / 1000.0


func _actions_flash_s(demo: Node) -> float:
	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	demo.detonate_scene()
	var flash: OmniLight3D = null
	var start := Time.get_ticks_msec()
	while flash == null and Time.get_ticks_msec() - start < 2000:
		await process_frame
		for child in demo.projectile_root.get_children():
			if child is OmniLight3D:
				flash = child
	var born := Time.get_ticks_msec()
	while flash != null and is_instance_valid(flash) and Time.get_ticks_msec() - born < 15000:
		await process_frame
	return float(Time.get_ticks_msec() - born) / 1000.0


func _actions_cam(demo: Node) -> Array:
	return [demo.orbit_cam.target, demo.orbit_cam.distance, demo.orbit_cam.yaw, demo.orbit_cam.pitch]


func _actions_intact(demo: Node) -> int:
	var count := 0
	for barrel in demo._scenery._barrels:
		count += 1 if is_instance_valid(barrel) and not barrel.detonated else 0
	return count


func _actions_scene_reset_camera(demo: Node, events: Array) -> void:
	var menu: ExplosionMenu = demo._menu_builder
	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	var cam := _actions_cam(demo)
	demo.throw_ball()
	await _actions_wait(demo, 0.5)
	demo.detonate_scene()
	await _actions_wait(demo, 1.0)
	demo.clear_smoke()
	await _actions_wait(demo, 0.5)
	demo.reset_simulation()
	await _actions_wait(demo, 0.5)
	print("EXPLOSION ACTIONS camera_range before=%s after=%s" % [str(cam), str(_actions_cam(demo))])
	_check(_actions_cam(demo) == cam, "explosion_actions: throw, detonate, clear and reset leave the range camera alone")

	var visited := []
	for step in 3:
		menu.scene_action.pressed.emit()
		await _actions_wait(demo, 0.6)
		var framing: Dictionary = ExplosionScenery.FRAMING[demo.scene_index]
		visited.append(demo.scene_index)
		print("EXPLOSION ACTIONS scene_action scene=%d option=%d label=%s target=%s distance=%.0f throw_disabled=%s" % [
			demo.scene_index, menu.scene_option.selected, _actions_caption(menu.scene_action), str(demo.orbit_cam.target),
			demo.orbit_cam.distance, str(menu.throw_action.disabled)])
		_check(menu.scene_option.selected == demo.scene_index and _actions_caption(menu.scene_action) == "Scene"
			and demo.orbit_cam.target == framing.target and demo.orbit_cam.distance == framing.distance,
			"explosion_actions: scene action %d syncs option, label and framing" % step)
	_check(visited == [1, 2, 0], "explosion_actions: the scene action cycles 0 to 1 to 2 to 0")

	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	await _actions_wait(demo, 1.0)
	cam = _actions_cam(demo)
	_check(_actions_intact(demo) == ExplosionBarrelYard.default_barrel_count(), "explosion_actions: barrels start with the default yard intact")
	demo.detonate_scene()
	await _actions_wait(demo, 5.0)
	var intact_after_chain := _actions_intact(demo)
	demo.reset_simulation()
	await _actions_wait(demo, 0.5)
	print("EXPLOSION ACTIONS barrels_reset intact_after_chain=%d intact_after_reset=%d count=%d camera_same=%s" % [
		intact_after_chain, _actions_intact(demo), demo._scenery._barrels.size(), str(_actions_cam(demo) == cam)])
	_check(intact_after_chain < ExplosionBarrelYard.default_barrel_count() and _actions_intact(demo) == ExplosionBarrelYard.default_barrel_count()
		and demo._scenery._barrels.size() == ExplosionBarrelYard.default_barrel_count(),
		"explosion_actions: reset respawns the default yard after a chain")
	_check(_actions_cam(demo) == cam, "explosion_actions: the barrels chain and reset leave the camera alone")

	demo.set_scene(ExplosionMenu.SCENE_MUSHROOM)
	await _actions_wait(demo, 1.0)
	cam = _actions_cam(demo)
	_actions_watch(demo, events)
	var balls_before := _actions_balls(demo)
	await _actions_click(Vector2(root.size) * 0.5)
	demo.throw_ball()
	await _actions_wait(demo, 0.5)
	print("EXPLOSION ACTIONS mushroom throw_disabled=%s detonations_after_click_and_throw=%d balls=%d" % [
		str(menu.throw_action.disabled), events.size(), _actions_balls(demo) - balls_before])
	_check(menu.throw_action.disabled and menu.throw_action.visible and events.is_empty() and _actions_balls(demo) == balls_before,
		"explosion_actions: mushroom disables Throw, a click and a throw do nothing")
	demo.detonate_scene()
	await _actions_wait(demo, 3.0)
	var fired := events.size()
	demo.clear_smoke()
	demo.reset_simulation()
	await _actions_wait(demo, 0.5)
	print("EXPLOSION ACTIONS mushroom detonations=%d camera_same=%s cam=%s" % [fired, str(_actions_cam(demo) == cam), str(_actions_cam(demo))])
	_check(fired == 1 and _actions_cam(demo) == cam, "explosion_actions: mushroom Detonate fires once and no action moves the camera")
	demo.set_scene(0)
	_check(not menu.throw_action.disabled, "explosion_actions: Throw is enabled again outside the mushroom")
	await _actions_wait(demo, 1.0)


func _actions_bar(demo: Node) -> void:
	var menu: SimMenu = demo.menu
	var expected := ["Scene", "Reset", "Throw", "Detonate", "Barrels +", "Clear smoke", "Pause"]
	var seen := []
	for scene in 3:
		demo.set_scene(scene)
		await _actions_wait(demo, 0.4)
		var labels := []
		var visible := []
		var disabled := []
		for button in menu._actions:
			labels.append(_actions_caption(button))
			visible.append(button.visible)
			disabled.append(button.disabled)
		seen.append({labels = labels, visible = visible, disabled = disabled})
		print("EXPLOSION ACTIONS bar scene=%d labels=%s disabled=%s" % [scene, str(labels), str(disabled)])
		var slow_ok: bool = str(labels[7]).begins_with("Slow") and labels.slice(0, 7) == expected and labels.size() == 8
		_check(slow_ok, "explosion_actions: bar order and constant labels in scene %d" % scene)
		_check(not visible.has(false), "explosion_actions: no action hidden in scene %d" % scene)
		var want_disabled := [false, false, scene == ExplosionMenu.SCENE_MUSHROOM, false, scene != ExplosionMenu.SCENE_BARRELS, false, false, false]
		_check(disabled == want_disabled, "explosion_actions: disabled states in scene %d are Throw off in the mushroom, Barrels + only in barrels" % scene)
	_check(seen[0].labels == seen[1].labels and seen[1].labels == seen[2].labels and seen[0].visible == seen[2].visible,
		"explosion_actions: label list and visibility identical in scenes 0, 1 and 2")
	demo.set_scene(0)
	await _actions_wait(demo, 0.5)


func _actions_throws(demo: Node, events: Array) -> void:
	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	var cam := _actions_cam(demo)
	var size := Vector2(root.size)
	var screen := size * Vector2(0.5, 0.6)
	var aim := ExplosionActions.aim_point(demo.camera, screen, 1000.0)
	var r: float = demo.launcher._preset.radius_m
	_actions_watch(demo, events)
	demo.reset_simulation()
	await _actions_wait(demo, 0.3)
	demo._throw_at(screen)
	var ball: RigidBody3D
	for child in demo.projectile_root.get_children():
		ball = child as RigidBody3D if ball == null else ball
	var from := ball.global_position
	var line := Vector3(aim.x, r, aim.z) - from
	var worst := 0.0
	var last := from
	while is_instance_valid(ball) and not ball.is_queued_for_deletion():
		last = ball.global_position
		var along := clampf((last - from).dot(line) / line.length_squared(), 0.0, 1.0)
		worst = maxf(worst, (last - (from + line * along)).length())
		await process_frame
	await _actions_wait(demo, 0.5)
	var hit: Vector3 = events[0].origin if not events.is_empty() else Vector3(999, 0, 999)
	var miss := Vector2(hit.x - aim.x, hit.z - aim.z).length()
	print("EXPLOSION ACTIONS straight from=%s aim=%s last=%s worst_line_dev_m=%.3f hit_miss_m=%.3f detonations=%d" % [
		str(from), str(aim), str(last), worst, miss, events.size()])
	_check(worst < 0.2 and last.y < from.y - 0.5, "explosion_actions: the ball flies a straight line down to the aim, no arc (deviation %.3f m)" % worst)
	_check(miss < 0.3, "explosion_actions: the ball lands within 0.3 m of the aim point (%.3f m)" % miss)
	_check(events.size() == 1, "explosion_actions: one detonation per exploding ball")
	_check(demo.launcher.flying_count() == 0, "explosion_actions: no ball counted in flight after the impact")

	demo.reset_simulation()
	await _actions_wait(demo, 0.3)
	var sky := Vector2(size.x * 0.5, 2.0)
	for i in 3:
		demo._throw_at(sky)
	_check(_actions_balls(demo) == 1, "explosion_actions: three throws in one frame launch one ball (cooldown)")
	await _actions_wait(demo, ExplosionActions.THROW_COOLDOWN_S + 0.1)
	demo._throw_at(sky)
	var flying: int = demo.launcher.flying_count()
	print("EXPLOSION ACTIONS cap balls=%d flying=%d cap=%d cooldown_s=%.2f" % [_actions_balls(demo), flying,
		ExplosionActions.MAX_BALLS_IN_FLIGHT, ExplosionActions.THROW_COOLDOWN_S])
	_check(_actions_balls(demo) == 2 and flying == 2,
		"explosion_actions: a throw after the cooldown is accepted well below the in-flight cap")
	var gravity_ok := true
	for child in demo.projectile_root.get_children():
		gravity_ok = gravity_ok and (not child is RigidBody3D or (child as RigidBody3D).gravity_scale == 0.0)
	_check(gravity_ok, "explosion_actions: a ball in flight has no gravity")
	_check(_actions_cam(demo) == cam, "explosion_actions: throws leave the orbit fields alone")
	demo.reset_simulation()
	await _actions_wait(demo, 0.3)
	_check(demo.launcher.flying_count() == 0 and _actions_balls(demo) == 0, "explosion_actions: reset clears the balls in flight")


func _actions_shake_run(demo: Node, scene: int) -> Dictionary:
	demo.set_scene(scene)
	await _actions_wait(demo, 1.0)
	var state := {t = 0.0, born = -1.0}
	var on_blast := func(_origin: Vector3, _charge: ExplosionCharge, _carry: Vector3) -> void: state.born = state.t
	demo.explosion.detonated.connect(on_blast)
	var cam := _actions_cam(demo)
	var shake_cam: Camera3D = demo.camera
	var first := -1.0
	var last_nonzero := -1.0
	var peak := Vector3.ZERO
	var cam_same := true
	var baseline := shake_cam.rotation
	demo.detonate_scene()
	var end := Time.get_ticks_msec() + 9000
	while Time.get_ticks_msec() < end:
		await process_frame
		state.t += demo.get_process_delta_time()
		var rot := shake_cam.rotation - baseline
		if rot != Vector3.ZERO:
			first = state.t if first < 0.0 else first
			last_nonzero = state.t
			peak = Vector3(maxf(peak.x, absf(rot.x)), maxf(peak.y, absf(rot.y)), maxf(peak.z, absf(rot.z)))
		cam_same = cam_same and _actions_cam(demo) == cam
		if first >= 0.0 and state.t - last_nonzero > 0.5:
			break
	demo.explosion.detonated.disconnect(on_blast)
	return {born = state.born, first = first, last = last_nonzero, peak = peak, cam_same = cam_same, final = shake_cam.rotation, baseline = baseline,
		active = demo._actions.shake.active(), frame_s = 1.0 / 60.0 * ExplosionActions.BASE_PACE}


func _actions_shake(demo: Node) -> void:
	var near := await _actions_shake_run(demo, 0)
	var max_rad := deg_to_rad(ExplosionCameraShake.MAX_ANGLE_DEG) + 1e-6
	var decay_s: float = near.last - near.first
	print("EXPLOSION ACTIONS shake_near born=%.3f first=%.3f last=%.3f peak_deg=%s final=%s cam_same=%s" % [
		near.born, near.first, near.last, str(near.peak * 180.0 / PI), str(near.final), str(near.cam_same)])
	_check(near.first > 0.0 and near.peak.length() > 0.0, "explosion_actions: the camera rotates locally during the shake")
	_check(near.peak.x <= max_rad and near.peak.y <= max_rad and near.peak.z <= max_rad, "explosion_actions: shake stays within 1 degree")
	_check(decay_s < 1.0 and near.final == near.baseline and not near.active, "explosion_actions: the shake decays to exactly the baseline in under 1 s (%.2f s)" % decay_s)
	_check(near.cam_same, "explosion_actions: orbit fields unchanged through a shake")
	var far := await _actions_shake_run(demo, ExplosionMenu.SCENE_MUSHROOM)
	var far_distance: float = demo.camera.global_position.distance_to(demo._ground_zero())
	var delay: float = far.first - far.born
	var expected := ExplosionCameraShake.onset_s(far_distance)
	print("EXPLOSION ACTIONS shake_far born=%.3f first=%.3f delay_s=%.3f expected_s=%.3f distance_m=%.0f peak_deg=%s final=%s" % [
		far.born, far.first, delay, expected, far_distance, str(far.peak * 180.0 / PI), str(far.final)])
	_check(far.born >= 0.0 and absf(delay - expected) <= far.frame_s * 2.0, "explosion_actions: the shock reaches the camera after distance / 343 m/s (%.3f vs %.3f s)" % [delay, expected])
	var unit := ExplosionCameraShake.new()
	unit.camera = demo.camera
	unit.on_detonated(Vector3(0.0, 0.0, 0.0), demo._charge(), Vector3.ZERO)
	var queued_s: float = unit._pending[0].x - unit._time_s
	var exact_s := ExplosionCameraShake.onset_s(demo.camera.global_position.length())
	_check(absf(queued_s - exact_s) < 1e-6 and absf(exact_s - demo.camera.global_position.length() / 343.0) < 1e-9,
		"explosion_actions: the queued onset is exactly distance / 343 m/s")
	unit.stop()
	var tilted := Camera3D.new()
	tilted.rotation = Vector3(0.2, -0.3, 0.1)
	demo.add_child(tilted)
	var offset := ExplosionCameraShake.new()
	offset.camera = tilted
	offset.on_detonated(Vector3(0.0, 0.0, 1.0), demo._charge(), Vector3.ZERO)
	for i in 120:
		offset.update(1.0 / 60.0)
	var shaken := tilted.rotation != Vector3(0.2, -0.3, 0.1) or not offset.active()
	offset.stop()
	_check(shaken and tilted.rotation == Vector3(0.2, -0.3, 0.1), "explosion_actions: a tilted camera returns to its own rotation")
	tilted.free()
	var gone := ExplosionCameraShake.new()
	gone.camera = Camera3D.new()
	gone.camera.free()
	gone.stop()
	_check(far.cam_same and far.final == far.baseline, "explosion_actions: mushroom shake leaves the orbit alone and ends at the baseline")
	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	var reset_baseline: Vector3 = demo.camera.rotation
	demo.detonate_scene()
	while demo.camera.rotation == reset_baseline:
		await process_frame
	demo.reset_simulation()
	_check(demo.camera.rotation == reset_baseline and not demo._actions.shake.active(), "explosion_actions: reset stops a running shake at once")


func _run_explosion_actions() -> void:
	root.size = Vector2i(1280, 720)
	var demo: Node = (load(ACTIONS_SCENE) as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 60000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready(), "explosion_actions: demo did not initialise")
	if not demo.capture_ready():
		_finish("explosion_actions")
		return
	var events := []
	var camera: Camera3D = demo.camera
	var size := Vector2(root.size)

	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	_check(_actions_caption(demo._menu_builder.detonate_action) == "Detonate", "barrels label")
	await _actions_wait(demo, 1.0)
	_actions_watch(demo, events)
	demo.orbit_cam.min_distance = 4.0
	demo.orbit_cam.distance = 6.0
	demo.orbit_cam.target = Vector3(0.0, 1.0, 0.0)
	await _actions_wait(demo, 0.3)
	var target: ExplosiveBarrel = demo._scenery._barrels[5]
	var aimed := Vector3(target.position.x, 0.0, target.position.z)
	var screen := camera.unproject_position(target.global_position)
	var yaw := float(demo.orbit_cam.yaw)
	await _actions_mouse(MOUSE_BUTTON_LEFT, true, size * 0.5)
	for i in 3:
		var motion := InputEventMouseMotion.new()
		motion.relative = Vector2(20.0, 0.0)
		motion.position = size * 0.5 + Vector2(20.0 * (i + 1), 0.0)
		Input.parse_input_event(motion)
		await process_frame
	await _actions_mouse(MOUSE_BUTTON_LEFT, false, size * 0.5 + Vector2(60.0, 0.0))
	_check(_actions_balls(demo) == 0 and not is_equal_approx(float(demo.orbit_cam.yaw), yaw),
		"explosion_actions: a left drag orbits and throws nothing")
	demo.orbit_cam.yaw = yaw
	await _actions_wait(demo, 0.3)
	screen = camera.unproject_position(target.global_position)
	var impacts := []
	demo.launcher.impact.connect(func(at: Vector3, _r: float, _i: float) -> void: impacts.append(at))
	await _actions_click(screen)
	_check(_actions_balls(demo) == 1, "explosion_actions: a left click throws one ball")
	await _actions_wait(demo, 3.0)
	var fireballs := 0
	for entry in events:
		fireballs += 1 if entry.flash == 0.0 else 0
	var first_hit := Vector3(events[0].origin.x, 0.0, events[0].origin.z) if not events.is_empty() else Vector3(99, 0, 99)
	var target_gone := not is_instance_valid(target) or target.detonated
	print("EXPLOSION ACTIONS impacts=%s aimed=%s screen=%s" % [str(impacts), str(aimed), str(screen)])
	print("EXPLOSION ACTIONS barrel_hit detonations=%d fireball_charges=%d first_hit_dist_m=%.2f target_gone=%s" % [
		events.size(), fireballs, first_hit.distance_to(aimed), str(target_gone)])
	_check(target_gone and fireballs == 0 and first_hit.distance_to(aimed) < 1.0,
		"explosion_actions: the ball must detonate the barrel it hit, not spawn a fireball")

	demo.reset_simulation()
	await _actions_wait(demo, 1.0)
	_actions_watch(demo, events)
	screen = camera.unproject_position(Vector3(10.0, 0.0, 5.0))
	await _actions_click(screen)
	await _actions_wait(demo, 3.0)
	var any_barrel := false
	for barrel in demo._scenery._barrels:
		any_barrel = any_barrel or not is_instance_valid(barrel) or barrel.detonated
	print("EXPLOSION ACTIONS ground_hit detonations=%d barrel_detonated=%s" % [events.size(), str(any_barrel)])
	_check(events.is_empty() and not any_barrel, "explosion_actions: a ball on the ground makes no explosion in barrels")
	await _actions_click(screen)
	var late_ball: RigidBody3D = null
	for child in demo.projectile_root.get_children():
		late_ball = child as RigidBody3D if late_ball == null else late_ball
	var late_found := late_ball != null
	for i in 240:
		if late_ball == null or not is_instance_valid(late_ball) or late_ball.get_colliding_bodies().size() > 0:
			break
		await process_frame
	var late_target: ExplosiveBarrel = demo._scenery._barrels[0]
	if late_ball != null and is_instance_valid(late_ball):
		late_ball.linear_velocity = Vector3.ZERO
		late_ball.global_position = late_target.global_position + Vector3(ExplosiveBarrel.RADIUS_M + 0.1, 0.0, 0.0)
	await _actions_wait(demo, 1.0)
	print("EXPLOSION ACTIONS late_hit ball_found=%s barrel_detonated=%s" % [str(late_found),
		str(not is_instance_valid(late_target) or late_target.detonated)])
	_check(late_found and (not is_instance_valid(late_target) or late_target.detonated),
		"explosion_actions: a ball that touched the ground first still detonates a barrel it reaches later")

	var expected := ["Detonate", "Detonate", "Detonate"]
	for index in 3:
		demo.set_scene(index)
		await _actions_wait(demo, 1.0)
		_actions_watch(demo, events)
		var light_before: int = demo.projectile_root.get_child_count()
		demo.detonate_scene()
		await _actions_wait(demo, 0.3 / ExplosionActions.BASE_PACE)
		var lights := 0
		for child in demo.projectile_root.get_children():
			lights += 1 if child is OmniLight3D else 0
		print("EXPLOSION ACTIONS detonate scene=%d label=%s detonations=%d flash_lights=%d origin=%s" % [
			index, _actions_caption(demo._menu_builder.detonate_action), events.size(), lights,
			str(events[0].origin) if not events.is_empty() else "none"])
		_check(_actions_caption(demo._menu_builder.detonate_action) == expected[index], "explosion_actions: label scene %d" % index)
		_check(events.size() == 1, "explosion_actions: Detonate in scene %d must fire exactly one detonation" % index)
		if index == 0:
			_check(lights == 1 and light_before == 0 and events.size() == 1 and absf(events[0].origin.y - events[0].radius) < 1e-3,
				"explosion_actions: range Detonate must flash and sit on the ground")

	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	var solver: FireGpuSolver = demo.explosion.solver
	var explosion_before: ExplosionSystem = demo.explosion
	var root_before: Node = demo._scenery._root
	var baseline := int(solver.get_debug_pool_stats().get("resident", 0))
	demo.detonate_scene()
	await _actions_wait(demo, 2.0)
	var busy := int(solver.get_debug_pool_stats().get("resident", 0))
	demo.clear_smoke()
	var after := busy
	var frames := 0
	while frames < 90 and after > baseline + 2:
		await process_frame
		frames += 1
		after = int(solver.get_debug_pool_stats().get("resident", 0))
	print("EXPLOSION ACTIONS clear baseline=%d busy=%d after=%d frames=%d same_system=%s same_scenery=%s" % [
		baseline, busy, after, frames, str(demo.explosion == explosion_before), str(demo._scenery._root == root_before)])
	_check(busy > baseline + 2 and after <= baseline + 2, "explosion_actions: clear smoke must return resident tiles to the baseline")
	_check(demo.explosion == explosion_before and demo._scenery._root == root_before, "explosion_actions: clear smoke must not rebuild")
	var queued := ExplosionScenery.base_charge(0)
	for i in 4:
		demo.explosion.detonate(Vector3(float(i), 1.0, 0.0), queued)
	demo.detonate_scene()
	var pending_before: int = demo.explosion.pending_count()
	demo.clear_smoke()
	var rings_left: int = demo._scenery._dust._rings.size()
	var fx_left: int = demo._fx.get_child_count()
	print("EXPLOSION ACTIONS clear_all pending=%d->%d dust_rings=%d fx_nodes_queued_for_free=%d" % [
		pending_before, demo.explosion.pending_count(), rings_left, fx_left])
	_check(demo.explosion.pending_count() == pending_before and pending_before >= 4 and rings_left == 0,
		"explosion_actions: clear smoke keeps queued detonations and stops the dust rings")
	await _actions_scene_reset_camera(demo, events)
	await _actions_bar(demo)
	await _actions_throws(demo, events)
	await _actions_shake(demo)

	await _actions_wait(demo, 0.5)
	var hz: int = demo.explosion.config.simulation_hz
	var base_ticks := int(ExplosionActions.default_tick_rate())
	var ticks_full := Engine.physics_ticks_per_second
	var dropped_before: float = demo.explosion.solver.dropped_time
	var rate_full := await _actions_rates(demo)
	var dropped_full: float = demo.explosion.solver.dropped_time - dropped_before
	var forced_drop_s := _rates_forced_drop_s
	var flash_full := await _actions_flash_s(demo)
	demo.cycle_slow()
	await _actions_wait(demo, 0.5)
	var ticks_half := Engine.physics_ticks_per_second
	var rate_half := await _actions_rates(demo)
	var fuse_half := await _actions_fuse_s(demo)
	var flash_half := await _actions_flash_s(demo)
	demo.cycle_slow()
	demo.cycle_slow()
	var fuse_full := await _actions_fuse_s(demo)
	demo.cycle_slow()
	demo.set_scene(0)
	await _actions_wait(demo, 1.0)
	solver = demo.explosion.solver
	print("EXPLOSION ACTIONS slow time_scale=%.2f hz=%d steps_per_s=%.1f->%.1f solver_clock=%.2f->%.2f fuse_s=%.2f->%.2f fuse_ratio=%.2f flash_s=%.2f->%.2f ticks=%d->%d dropped_base=%.3f" % [
		Engine.time_scale, hz, rate_full.x, rate_half.x, rate_full.y, rate_half.y, fuse_full, fuse_half,
		fuse_half / fuse_full, flash_full, flash_half, ticks_full, ticks_half, dropped_full])
	var pace := ExplosionActions.BASE_PACE
	_check(is_equal_approx(Engine.time_scale, pace * 0.5), "explosion_actions: slow 0.5x sets the engine clock to 0.7, 0.7 times the original pace")
	_check(absf(rate_half.y - pace * 0.5) < 0.1 and absf(rate_full.y - pace) < 0.2, "explosion_actions: solver clock runs 1.4x at base pace and 0.7x at slow 0.5x")
	_check(absf(rate_half.x - pace * 0.5 * float(hz)) < 0.1 * float(hz) and absf(rate_full.x - pace * float(hz)) < 0.2 * float(hz),
		"explosion_actions: solver substeps per second are %.0f at slow 0.5x and %.0f at base pace" % [pace * 0.5 * hz, pace * hz])
	_check(fuse_half / fuse_full > 1.7 and fuse_half / fuse_full < 2.4, "explosion_actions: fuse real time halves at base pace")
	_check(flash_half / flash_full > 1.7 and flash_half / flash_full < 2.4, "explosion_actions: flash tween real time halves at base pace")
	_check(ticks_full == int(roundf(pace * base_ticks)) and ticks_half == base_ticks, "explosion_actions: physics tick rate follows the clock")
	_check(dropped_full <= forced_drop_s + solver.timestep, "explosion_actions: no simulation time dropped at base pace beyond what slow frames force (%.3f dropped, %.3f forced)" % [dropped_full, forced_drop_s])

	demo.set_paused(true)
	await _actions_wait(demo, 0.3)
	var paused_sim := solver.simulation_time
	var paused_wall := solver.wall_time
	demo.detonate_scene()
	await _actions_wait(demo, 0.3)
	var flash: OmniLight3D
	for child in demo.projectile_root.get_children():
		if child is OmniLight3D:
			flash = child
	var flash_before := flash.light_energy if flash != null else -1.0
	await _actions_wait(demo, 1.5)
	var flash_after := flash.light_energy if flash != null else -2.0
	print("EXPLOSION ACTIONS pause time_scale=%.2f sim_delta=%.4f wall_delta=%.4f flash=%.3f->%.3f" % [
		Engine.time_scale, solver.simulation_time - paused_sim, solver.wall_time - paused_wall, flash_before, flash_after])
	_check(Engine.time_scale == 0.0 and solver.wall_time == paused_wall, "explosion_actions: pause stops the solver clock")
	_check(flash != null and is_equal_approx(flash_before, flash_after), "explosion_actions: pause freezes the flash tween")
	demo.set_paused(false)
	var resume_sim := solver.simulation_time
	var resume_real := Time.get_ticks_msec()
	var worst_frame_steps := 0
	while Time.get_ticks_msec() - resume_real < 1000:
		await process_frame
		worst_frame_steps = maxi(worst_frame_steps, solver.last_substeps)
	var resume_s := float(Time.get_ticks_msec() - resume_real) / 1000.0
	var resume_sim_s := solver.simulation_time - resume_sim
	print("EXPLOSION ACTIONS resume sim_s=%.3f real_s=%.3f worst_frame_substeps=%d cap=%d" % [
		resume_sim_s, resume_s, worst_frame_steps, solver.max_catchup_steps])
	_check(resume_sim_s <= resume_s * 1.0 + 0.05, "explosion_actions: no catch-up burst after resume (slow 0.5x)")
	demo.queue_free()
	await _boot_frames(2)
	_check(Engine.time_scale == 1.0 and Engine.physics_ticks_per_second == int(ExplosionActions.default_tick_rate()),
		"explosion_actions: leaving the demo restores the engine clock and tick rate")
	_finish("explosion_actions")


func _settings_boot() -> Node:
	root.size = Vector2i(1280, 720)
	var demo: Node = (load(ACTIONS_SCENE) as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 60000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	return demo


func _settings_vec(value: Variant) -> String:
	var v: Vector3 = value
	return "(%.3f,%.3f,%.3f)" % [v.x, v.y, v.z]


# Frame-averaged GPU ms of the main viewport and of the half-resolution volume viewport after the chain starts.
func _settings_gpu_ms(demo: Node, frames: int) -> Vector2:
	var main_rid := root.get_viewport_rid()
	var volume_rid: RID = demo.presentation.volume_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(main_rid, true)
	RenderingServer.viewport_set_measure_render_time(volume_rid, true)
	var main_sum := 0.0
	var volume_sum := 0.0
	for i in 20:
		await process_frame
	for i in frames:
		await process_frame
		main_sum += RenderingServer.viewport_get_measured_render_time_gpu(main_rid)
		volume_sum += RenderingServer.viewport_get_measured_render_time_gpu(volume_rid)
	RenderingServer.viewport_set_measure_render_time(main_rid, false)
	RenderingServer.viewport_set_measure_render_time(volume_rid, false)
	return Vector2(main_sum, volume_sum) / float(frames)


func _run_explosion_settings() -> void:
	var demo := await _settings_boot()
	_check(demo.capture_ready(), "explosion_settings: demo did not initialise")
	if not demo.capture_ready():
		_finish("explosion_settings")
		return
	var menu: ExplosionMenu = demo._menu_builder
	var settings: ExplosionSettings = menu.settings
	var material: ShaderMaterial = demo.presentation.volume_material

	for scene in 3:
		demo.set_scene(scene)
		await _actions_wait(demo, 0.3)
		var shown: float = menu.darkness_slider.value
		var used: Vector3 = demo.presentation.volume_material.get_shader_parameter("smoke_albedo")
		var ambient: Vector3 = demo.presentation.volume_material.get_shader_parameter("smoke_ambient_rgb")
		print("EXPLOSION SETTINGS default_darkness scene=%d slider=%.2f albedo=%s ambient=%s" % [
			scene, shown, _settings_vec(used), _settings_vec(ambient)])
		_check(used.is_equal_approx(ExplosionSettings.albedo_for(shown)), "explosion_settings: scene %d slider shows the albedo in use" % scene)
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	await _actions_wait(demo, 0.5)
	var speeds := []
	demo.explosion.blast.connect(func(_o: Vector3, _r: float, speed: float) -> void: speeds.append(speed))
	var base_speed := ExplosionScenery.base_charge(ExplosionMenu.SCENE_BARRELS).blast_speed_mps
	menu.blast_slider.value = 1.5
	demo.detonate_scene()
	await _actions_wait(demo, 0.5)
	var blast_speed: float = speeds[0] if not speeds.is_empty() else -1.0
	print("EXPLOSION SETTINGS blast_force slider=%.2f system=%.2f emitted_speed=%.2f base=%.2f row_visible=%s" % [
		menu.blast_slider.value, demo.explosion.blast_force_scale, blast_speed, base_speed, menu.blast_slider.get_parent().visible])
	_check(is_equal_approx(blast_speed, base_speed * 1.5), "explosion_settings: blast force scales the emitted shock speed")
	_check(menu.blast_slider.min_value >= ExplosionSettings.BLAST_FORCE_MIN, "explosion_settings: blast force minimum")

	menu.darkness_slider.value = 0.0
	var light_albedo: Vector3 = material.get_shader_parameter("smoke_albedo")
	menu.darkness_slider.value = 1.0
	var black_albedo: Vector3 = material.get_shader_parameter("smoke_albedo")
	demo.reset_simulation()
	var after_reset: Vector3 = material.get_shader_parameter("smoke_albedo")
	demo.set_scene(ExplosionMenu.SCENE_MUSHROOM)
	var after_scene: Vector3 = demo.presentation.volume_material.get_shader_parameter("smoke_albedo")
	material = demo.presentation.volume_material
	print("EXPLOSION SETTINGS darkness 0=%s 1=%s after_reset=%s after_scene_change=%s soot_fraction_untouched=%s" % [
		_settings_vec(light_albedo), _settings_vec(black_albedo), _settings_vec(after_reset), _settings_vec(after_scene),
		str(demo._capture.soot_fraction < 0.0)])
	_check(light_albedo.is_equal_approx(ExplosionSettings.ALBEDO_LIGHT) and black_albedo.is_equal_approx(ExplosionSettings.ALBEDO_BLACK),
		"explosion_settings: darkness drives smoke_albedo from light grey to black")
	_check(after_reset.is_equal_approx(black_albedo) and after_scene.is_equal_approx(black_albedo),
		"explosion_settings: the chosen darkness survives reset and scene change")

	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	menu.wind_slider.value = 2.5
	menu.wind_dir_slider.value = 90.0
	var wind: Vector3 = demo.explosion.solver.wind
	demo.set_scene(ExplosionMenu.SCENE_MUSHROOM)
	menu.wind_slider.value = 99.0
	var capped: Vector3 = demo.explosion.solver.wind
	print("EXPLOSION SETTINGS wind barrels(2.5 m/s, 90deg)=%s mushroom_request_99=%s cap=%.1f" % [
		_settings_vec(wind), _settings_vec(capped), ExplosionSettings.wind_max(ExplosionMenu.SCENE_MUSHROOM)])
	_check(wind.is_equal_approx(Vector3(0.0, 0.0, 2.5)), "explosion_settings: wind speed and direction reach the solver")
	_check(is_equal_approx(capped.length(), ExplosionSettings.wind_max(ExplosionMenu.SCENE_MUSHROOM)),
		"explosion_settings: the mushroom wind is capped")

	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	material = demo.presentation.volume_material
	var base_step := 0.0
	var base_budget := 0
	for level in 3:
		menu.quality_option.select(level)
		menu.quality_option.item_selected.emit(level)
		var step: float = material.get_shader_parameter("march_step")
		var budget: int = material.get_shader_parameter("march_budget")
		if level == ExplosionSettings.QUALITY_MEDIUM:
			base_step = step
			base_budget = budget
		print("EXPLOSION SETTINGS quality=%s march_step=%.3f march_budget=%d half_res=%s render_scale=%.2f" % [
			ExplosionSettings.QUALITY_NAMES[level], step, budget, str(demo.presentation._volume_half_res),
			root.scaling_3d_scale])
		_check(is_equal_approx(root.scaling_3d_scale, ExplosionSettings.QUALITY_LEVELS[level].render_scale),
			"explosion_settings: quality %d render scale" % level)
	menu.quality_option.item_selected.emit(0)
	_check(float(material.get_shader_parameter("march_step")) > base_step and int(material.get_shader_parameter("march_budget")) < base_budget,
		"explosion_settings: Low marches coarser and shorter than Medium")

	menu.detail_slider.value = 0.0
	var mode_off: int = material.get_shader_parameter("billow_mode")
	menu.detail_slider.value = 0.5
	var mode_on: int = material.get_shader_parameter("billow_mode")
	var strength: float = material.get_shader_parameter("billow_strength")
	print("EXPLOSION SETTINGS detail 0 -> billow_mode=%d, 0.5 -> billow_mode=%d billow_strength=%.2f preset_strength=%.2f" % [
		mode_off, mode_on, strength, demo.explosion.config.billow.strength])
	_check(mode_off == 0 and mode_on > 0 and is_equal_approx(strength, 0.5), "explosion_settings: surface detail drives the billow strength")
	_check(is_equal_approx(demo.explosion.config.billow.strength, 1.0), "explosion_settings: the preset billow is never mutated")

	demo.set_scene(0)
	_check(not menu.blast_slider.get_parent().visible, "explosion_settings: blast force is hidden where no body feels it")
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	_check(menu.blast_slider.get_parent().visible, "explosion_settings: blast force is shown with barrels")

	menu.detail_slider.value = 1.0
	for level in 3:
		menu.quality_option.select(level)
		menu.quality_option.item_selected.emit(level)
		demo.set_scene(ExplosionMenu.SCENE_BARRELS)
		await _actions_wait(demo, 1.0)
		demo.detonate_scene()
		var ms := await _settings_gpu_ms(demo, 120)
		print("EXPLOSION SETTINGS gpu quality=%s main_ms=%.2f volume_vp_ms=%.2f" % [
			ExplosionSettings.QUALITY_NAMES[level], ms.x, ms.y])
	menu.quality_option.item_selected.emit(ExplosionSettings.QUALITY_MEDIUM)
	demo.queue_free()
	await _boot_frames(2)
	_check(is_equal_approx(root.scaling_3d_scale, 1.0), "explosion_settings: leaving the demo restores the render scale")
	_finish("explosion_settings")


func _run_explosion_chain() -> void:
	var demo := await _settings_boot()
	var menu: ExplosionMenu = demo._menu_builder
	var forces: Array[float] = []
	for value in _extra:
		forces.append(float(value))
	for force in forces:
		var count := [0]
		demo.set_scene(ExplosionMenu.SCENE_BARRELS)
		demo.explosion.detonated.connect(func(_o: Vector3, _c: ExplosionCharge, _v: Vector3) -> void: count[0] += 1)
		menu.blast_slider.min_value = 0.0
		menu.blast_slider.value = force
		await _actions_wait(demo, 0.5)
		demo.detonate_scene()
		var start := Time.get_ticks_msec()
		while count[0] < 8 and Time.get_ticks_msec() - start < 12000:
			await process_frame
		print("EXPLOSION CHAIN force=%.2f detonations=%d/8 after_s=%.1f" % [
			force, count[0], float(Time.get_ticks_msec() - start) / 1000.0])
	demo.queue_free()
	await _boot_frames(2)
	print("EXPLOSION CHAIN DONE")
	quit(0)


# explosion_pace: per scene, the solver and GPU cost per frame at the base pace and at slow 0.5x (the pace before the base was raised).
func _run_explosion_pace() -> void:
	var demo := await _settings_boot()
	var solver_ref: FireGpuSolver
	for scene in 3:
		demo.set_scene(scene)
		await _actions_wait(demo, 1.0)
		solver_ref = demo.explosion.solver
		solver_ref.profiling = true
		demo.detonate_scene()
		await _actions_wait(demo, 1.0)
		for step in 2:
			if step == 1:
				demo.cycle_slow()
			await _actions_wait(demo, 0.5)
			var main_rid := root.get_viewport_rid()
			var volume_rid: RID = demo.presentation.volume_viewport().get_viewport_rid()
			RenderingServer.viewport_set_measure_render_time(main_rid, true)
			RenderingServer.viewport_set_measure_render_time(volume_rid, true)
			var sums := {"total": 0.0, "topology": 0.0, "main": 0.0, "volume": 0.0, "substeps": 0.0, "frames": 0.0}
			var wall0 := solver_ref.wall_time
			var real0 := Time.get_ticks_msec()
			var dropped0 := solver_ref.dropped_time
			for i in 180:
				await process_frame
				var t := solver_ref.get_timings()
				sums["total"] += float(t.get("total", 0.0))
				sums["topology"] += float(t.get("topology", 0.0))
				sums["main"] += RenderingServer.viewport_get_measured_render_time_gpu(main_rid)
				sums["volume"] += RenderingServer.viewport_get_measured_render_time_gpu(volume_rid)
				sums["substeps"] += float(solver_ref.last_substeps)
				sums["frames"] += 1.0
			RenderingServer.viewport_set_measure_render_time(main_rid, false)
			RenderingServer.viewport_set_measure_render_time(volume_rid, false)
			var n: float = sums["frames"]
			print("EXPLOSION PACE scene=%d pace=%s time_scale=%.2f fps=%.1f substeps=%.2f solver_ms=%.2f topology_ms=%.2f main_ms=%.2f volume_ms=%.2f gpu_total_ms=%.2f dropped_s=%.3f sim_ratio=%.2f" % [
				scene, "base" if step == 0 else "slow0.5", Engine.time_scale, n / (float(Time.get_ticks_msec() - real0) / 1000.0),
				sums["substeps"] / n, sums["total"] / n, sums["topology"] / n, sums["main"] / n, sums["volume"] / n,
				(sums["main"] + sums["volume"]) / n,
				solver_ref.dropped_time - dropped0, (solver_ref.wall_time - wall0) / (float(Time.get_ticks_msec() - real0) / 1000.0)])
		demo.cycle_slow()
		demo.cycle_slow()
		solver_ref.profiling = false
	demo.queue_free()
	await _boot_frames(2)
	print("EXPLOSION PACE DONE")
	quit(0)


# explosion_pace_shots <scene> <base|slow> <out_dir>: frames at 0.5/1/2/4 simulated seconds after the detonation, one fixed step of game time per frame.
func _run_explosion_pace_shots() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 0
	var slow := _extra.size() > 1 and str(_extra[1]) == "slow"
	var out_dir := str(_extra[2]) if _extra.size() > 2 else "res://tmp/explosion_pace"
	var demo := await _settings_boot()
	if slow:
		demo.cycle_slow()
	var step_s: float = Engine.time_scale / 60.0
	demo.set_capture_scene(scene_index)
	demo.set_capture_fixed_delta(step_s)
	demo.set_frozen(true)
	for i in 3:
		await process_frame
	await demo.set_capture_params({"camera_scale": 1.5})
	demo.set_capture_ui(false)
	for i in 90:
		await process_frame
	demo.set_frozen(false)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out_dir))
	var frame := 0
	for instant in [0.5, 1.0, 2.0, 4.0]:
		var target := int(roundf(instant / step_s))
		while frame < target:
			await process_frame
			frame += 1
		await RenderingServer.frame_post_draw
		var path := "%s/s%d_%s_%.1fs.png" % [out_dir, scene_index, "slow" if slow else "base", instant]
		root.get_texture().get_image().save_png(ProjectSettings.globalize_path(path))
		print("EXPLOSION PACE SHOT %s frame=%d sim_s=%.2f solver_sim_s=%.2f" % [path, frame, float(frame) * step_s, demo.explosion.solver.simulation_time])
	demo.queue_free()
	await _boot_frames(2)
	print("EXPLOSION PACE SHOTS DONE")
	quit(0)


# explosion_ball_shot <out_prefix>: one throw at 0.35x, shots early, mid, close-up and late on a side view that follows the ball.
func _run_explosion_ball_shot() -> void:
	var prefix := str(_extra[0]) if _extra.size() > 0 else "res://tmp/ball"
	var demo := await _settings_boot()
	demo.set_scene(0)
	demo.cycle_slow()
	demo.cycle_slow()
	for i in 60:
		await process_frame
	demo.set_capture_ui(false)
	demo._throw_at(Vector2(root.size) * Vector2(0.5, 0.62))
	var ball: RigidBody3D
	for child in demo.projectile_root.get_children():
		ball = child as RigidBody3D if ball == null else ball
	demo.orbit_cam.min_distance = 1.0
	var shots := {8: ["early", 6.0], 35: ["mid", 6.0], 55: ["close", 2.5], 72: ["late", 6.0]}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(prefix).get_base_dir())
	for frame in 80:
		if is_instance_valid(ball):
			demo.orbit_cam.target = ball.global_position
		demo.orbit_cam.yaw = 75.0
		demo.orbit_cam.pitch = -8.0
		demo.orbit_cam.distance = shots[frame][1] if shots.has(frame) else (2.5 if frame > 45 and frame < 60 else 6.0)
		await process_frame
		if shots.has(frame):
			await RenderingServer.frame_post_draw
			var path := "%s_%s.png" % [ProjectSettings.globalize_path(prefix), shots[frame][0]]
			print("EXPLOSION BALL SHOT %s ball_alive=%s err=%d" % [path, str(is_instance_valid(ball)), root.get_texture().get_image().save_png(path)])
	demo.queue_free()
	await _boot_frames(2)
	print("EXPLOSION BALL SHOT DONE")
	quit(0)


# explosion_soak <scene> <frames> <charge> <wind_mps> [wind_deg] [repeat_frames]: fixed 60 Hz steps, a new detonation every repeat_frames (0 = only the first), then the pool counters.
func _run_explosion_soak() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 2
	var frames := int(_extra[1]) if _extra.size() > 1 else 3600
	var charge := float(_extra[2]) if _extra.size() > 2 else 1.0
	var wind_mps := float(_extra[3]) if _extra.size() > 3 else 0.0
	var wind_deg := float(_extra[4]) if _extra.size() > 4 else 0.0
	var repeat_frames := int(_extra[5]) if _extra.size() > 5 else 0
	var demo := await _settings_boot()
	demo.set_capture_scene(scene_index)
	demo.set_capture_fixed_delta(0.0166667 * Engine.time_scale)
	demo.set_frozen(true)
	for i in 3:
		await process_frame
	await demo.set_capture_params({"charge_scale": charge})
	demo.set_charge_scale(demo.charge_scale)
	demo._menu_builder.settings.wind_mps = wind_mps
	demo._menu_builder.settings.wind_deg = wind_deg
	demo._menu_builder.settings.apply_wind()
	for i in 60:
		await process_frame
	demo.set_frozen(false)
	for i in frames:
		await process_frame
		if repeat_frames > 0 and i > 0 and i % repeat_frames == 0:
			demo.detonate_scene()
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(demo.explosion.solver, pool_out))
	await _fire_parity_wait(pool_out, 60000)
	var failed := _blast_pool_report(pool_out, "explosion_soak", demo._peak_tiles)
	var stats: Dictionary = demo.explosion.solver.get_stats()
	print("EXPLOSION SOAK scene=%d frames=%d charge=%.2f (applied %.2f) wind=%.1f@%.0f peak_tiles=%d max_temp=%d" % [
		scene_index, frames, charge, demo.charge_scale, wind_mps, wind_deg, demo._peak_tiles, int(stats["max_temperature"])])
	print("EXPLOSION SOAK %s" % ("FAIL" if failed or demo._peak_tiles >= int(pool_out["stats"]["budget"]) else "DONE"))
	quit(1 if failed else 0)


const CARRY_POINT := Vector3(0.0, 1.0, 0.0)
const CARRY_VELOCITY := Vector3(28.0, 0.0, 0.0)
const CARRY_STEPS := 60
const CARRY_MIN_LEAN_M := 1.0


func _carry_read(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var scal := rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	var scal2 := rd.texture_get_data(solver._tex["scal2" + suffix], 0).to_float32_array()
	var cells := pool.atlas_cells()
	var dims := solver.sim_dims()
	var cell_m := solver.cell_size
	var tile := FireTilePool.TILE
	var sums := {"soot": 0.0, "heat": 0.0, "both": 0.0}
	var moments := {"soot": Vector3.ZERO, "heat": Vector3.ZERO, "both": Vector3.ZERO}
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		var vt := FireTilePool.vt_of(vti)
		var origin := pool.atlas_origin(indir[vti])
		for lz in tile:
			for ly in tile:
				for lx in tile:
					var i := ((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx
					var soot := scal2[i * 4 + 1]
					var heat := maxf(scal[i * 4] - solver.ambient_temperature, 0.0)
					var c := vt * tile + Vector3i(lx, ly, lz)
					var p := Vector3((c.x + 0.5) * cell_m - dims.x * cell_m * 0.5, (c.y + 0.5) * cell_m,
						(c.z + 0.5) * cell_m - dims.z * cell_m * 0.5)
					for key in sums:
						var w := soot if key == "soot" else (heat if key == "heat" else soot * heat)
						sums[key] += w
						moments[key] += p * w
	for key in sums:
		out[key] = moments[key] / maxf(sums[key], 1e-12)
	out["done"] = true


func _carry_run(carry: Vector3) -> Dictionary:
	var system := ExplosionSystem.new()
	system.config = load(TERRACE_RANGE)
	system.start()
	var solver := system.solver
	var deadline := Time.get_ticks_msec() + 60000
	while solver != null and not solver.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	if solver == null or not solver.initialized:
		return {}
	system.detonate(CARRY_POINT, load(TERRACE_CHARGE), carry)
	for step in CARRY_STEPS:
		system.advance(solver.timestep)
		RenderingServer.call_on_render_thread(ExplosionSystem._step_render.bind(solver, 1))
		await process_frame
	var out := {}
	RenderingServer.call_on_render_thread(_carry_read.bind(solver, out))
	await _fire_parity_wait(out, 60000)
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	system.free()
	return out


func _run_explosion_carry() -> void:
	await _boot_frames(2)
	var plain := await _carry_run(Vector3.ZERO)
	var carried := await _carry_run(CARRY_VELOCITY)
	if plain.is_empty() or carried.is_empty() or not plain.get("done", false) or not carried.get("done", false):
		_check(false, "explosion_carry: solver did not initialise or readback failed")
		_finish("explosion_carry")
		return
	var direction := CARRY_VELOCITY.normalized()
	var best := 0.0
	for key in ["soot", "heat", "both"]:
		var lean: float = ((carried[key] as Vector3) - (plain[key] as Vector3)).dot(direction)
		print("EXPLOSION CARRY %s plain=%s carried=%s lean_m=%.3f" % [key, _settings_vec(plain[key]), _settings_vec(carried[key]), lean])
		if key == "heat":
			best = lean
	var cross := ((carried["heat"] as Vector3) - (plain["heat"] as Vector3)) - direction * best
	print("EXPLOSION CARRY horizontal lean after %.1f s = %.3f m, sideways %.3f m, vertical %.3f m" % [
		float(CARRY_STEPS) / 60.0, best, Vector2(cross.x, cross.z).length(), cross.y])
	_check(best > CARRY_MIN_LEAN_M, "explosion_carry: the carried fireball leans %.3f m along the throw, at least %.1f m expected" % [best, CARRY_MIN_LEAN_M])
	_check(absf(cross.y) < best, "explosion_carry: the lean is horizontal, not vertical")
	_finish("explosion_carry")


const SMOKE_TIMES_S := [5.0, 15.0, 30.0, 60.0, 90.0, 120.0, 180.0]
## Barrel smoke thins out instead of being cut, and the nuclear cap is kept whole past 60 s: both take longer to go.
const SMOKE_TARGET_S := [20.0, 60.0, 180.0]
const SMOKE_GONE_EPSILON := 5.0


func _smoke_read(solver: FireGpuSolver, floor_soot: float, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var scal2 := rd.texture_get_data(solver._tex["scal2" + suffix], 0).to_float32_array()
	var cells := pool.atlas_cells()
	var tile := FireTilePool.TILE
	var visible := 0.0
	var raw := 0.0
	var peak := 0.0
	var resident := 0
	var live := 0
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		resident += 1
		var origin := pool.atlas_origin(indir[vti])
		var tile_peak := 0.0
		for lz in tile:
			for ly in tile:
				for lx in tile:
					var soot := scal2[(((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx) * 4 + 1]
					raw += soot
					visible += maxf(soot - floor_soot, 0.0)
					tile_peak = maxf(tile_peak, soot)
		peak = maxf(peak, tile_peak)
		if tile_peak > floor_soot:
			live += 1
	out["visible"] = visible
	out["raw"] = raw
	out["peak"] = peak
	out["resident"] = resident
	out["live"] = live
	out["done"] = true


# explosion_smoke <scene> [wind_mps]: demo-driven fixed steps, visible soot (after the floor) summed over the resident field at SMOKE_TIMES_S.
func _run_explosion_smoke() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 0
	var wind_mps := float(_extra[1]) if _extra.size() > 1 else 0.0
	var demo := await _settings_boot()
	demo.set_capture_scene(scene_index)
	var config: ExplosionConfig = ExplosionScenery.config_for(scene_index)
	demo.set_capture_fixed_delta(float(config.max_substeps_per_frame) / float(config.simulation_hz))
	demo.set_frozen(true)
	for i in 3:
		await process_frame
	demo._menu_builder.settings.wind_mps = wind_mps
	demo._menu_builder.settings.apply_wind()
	for i in 60:
		await process_frame
	var solver: FireGpuSolver = demo.explosion.solver
	var floor_soot := solver.soot_floor()
	print("EXPLOSION SMOKE scene=%d half_life_s=%.1f floor=%.4f step_s=%.4f" % [
		scene_index, solver.blast_soot_half_life_s, floor_soot, demo.explosion.fixed_delta_s])
	demo.set_frozen(false)
	var sim_s := 0.0
	var next := 0
	var failed := false
	while next < SMOKE_TIMES_S.size() and SMOKE_TIMES_S[next] <= maxf(SMOKE_TARGET_S[scene_index], 120.0):
		await process_frame
		sim_s += demo.explosion.fixed_delta_s
		if sim_s < SMOKE_TIMES_S[next]:
			continue
		var out := {}
		RenderingServer.call_on_render_thread(_smoke_read.bind(solver, floor_soot, out))
		if not await _fire_parity_wait(out, 60000):
			failed = true
			break
		if SMOKE_TIMES_S[next] >= SMOKE_TARGET_S[scene_index]:
			_check(out["visible"] <= SMOKE_GONE_EPSILON, "explosion_smoke: scene %d smoke must be gone by %.0f s, %.2f visible at %.0f s" % [scene_index, SMOKE_TARGET_S[scene_index], out["visible"], SMOKE_TIMES_S[next]])
		print("EXPLOSION SMOKE t=%.0fs sim=%.1fs visible_soot=%.2f raw_soot=%.2f max_soot=%.4f resident=%d tiles_over_floor=%d" % [
			SMOKE_TIMES_S[next], sim_s, out["visible"], out["raw"], out["peak"], out["resident"], out["live"]])
		next += 1
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(solver, pool_out))
	await _fire_parity_wait(pool_out, 60000)
	failed = _blast_pool_report(pool_out, "explosion_smoke", demo._peak_tiles) or failed
	failed = failed or _failures > 0
	print("EXPLOSION SMOKE %s" % ("FAIL" if failed else "DONE"))
	quit(1 if failed else 0)


func _yard_live(demo: Node) -> int:
	return demo._scenery._yard.live_count()


func _yard_motion(at: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	Input.parse_input_event(motion)
	await process_frame
	await process_frame


func _yard_ring_ok(demo: Node, label: String) -> void:
	var yard: ExplosionBarrelYard = demo._scenery._yard
	await _yard_motion(Vector2(500.0, 400.0))
	var want := ExplosiveBarrel.chain_reach_m(demo._charge().blast_radius_m, demo.explosion.blast_speed_mps(demo._charge()), demo._charge().radius_m)
	var ground := ExplosionActions.aim_point(demo.camera, Vector2(500.0, 400.0), ExplosionBarrelYard.AIM_LIMIT_M)
	var flat := Vector2(yard.ring.global_position.x - ground.x, yard.ring.global_position.z - ground.z).length()
	print("EXPLOSION YARD ring %s radius=%.3f want=%.3f follow_err=%.3f visible=%s" % [label, yard.ring_radius_m, want, flat, str(yard.ring.visible)])
	_check(yard.ring.visible and is_equal_approx(yard.ring_radius_m, want) and want > 0.0, "explosion_yard: ring radius is the chain reach (%s)" % label)
	_check(flat < 0.01, "explosion_yard: the ring follows the cursor (%s)" % label)


func _run_explosion_yard() -> void:
	var demo := await _settings_boot()
	var menu: ExplosionMenu = demo._menu_builder
	_check(demo.capture_ready(), "explosion_yard: demo did not initialise")
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	if not _extra.is_empty():
		await _yard_soak(demo, int(_extra[0]), float(_extra[1]) if _extra.size() > 1 else 1.0)
		return
	await _actions_wait(demo, 1.5)
	var yard: ExplosionBarrelYard = demo._scenery._yard
	var cam := _actions_cam(demo)
	var decor := yard._obstacles.size()
	var props_start: Array[Vector3] = []
	for prop in yard._props:
		props_start.append(prop.global_position)
	var base_count := _yard_live(demo)
	print("EXPLOSION YARD start barrels=%d decor=%d props=%d limit=%d" % [base_count, decor, props_start.size(), ExplosionBarrelYard.BARREL_LIMIT])
	_check(base_count == ExplosionBarrelYard.default_barrel_count() and decor > 8 and not props_start.is_empty(), "explosion_yard: default yard has its default barrels and its decor")
	_check(not menu.barrels_action.disabled, "explosion_yard: Barrels + is enabled below the limit")
	await _yard_ring_ok(demo, "default")

	menu.barrels_action.pressed.emit()
	await _actions_wait(demo, 0.3)
	var after_button := _yard_live(demo)
	print("EXPLOSION YARD button count=%d" % after_button)
	_check(after_button == base_count + 4, "explosion_yard: Barrels + adds a cluster of 4")
	_check(_actions_cam(demo) == cam, "explosion_yard: Barrels + leaves the camera alone")
	demo.reset_simulation()
	await _actions_wait(demo, 1.0)
	yard = demo._scenery._yard
	var balls := _actions_balls(demo)
	await _actions_mouse(MOUSE_BUTTON_RIGHT, true, Vector2(900.0, 500.0))
	await _actions_mouse(MOUSE_BUTTON_RIGHT, false, Vector2(900.0, 500.0))
	await _actions_wait(demo, 0.3)
	var after_right := _yard_live(demo)
	print("EXPLOSION YARD right_click count=%d balls=%d" % [after_right, _actions_balls(demo) - balls])
	_check(after_right == base_count + 4 and _actions_balls(demo) == balls, "explosion_yard: right-click places a cluster and throws nothing")
	await _actions_click(Vector2(640.0, 360.0))
	_check(_actions_balls(demo) == balls + 1 and _yard_live(demo) == after_right, "explosion_yard: left click still throws and places nothing")
	_check(_actions_cam(demo) == cam, "explosion_yard: right and left click leave the camera alone")

	var spots: Array[Vector2] = [Vector2(6.5, 2.0), Vector2(-7.0, 3.0), Vector2(-7.0, -2.8), Vector2(7.0, -3.0), Vector2(0.0, 0.0)]
	for spot in spots:
		yard.add_cluster(spot)
	var full := _yard_live(demo)
	var before_refusal := yard.barrels.size()
	var refused: bool = not yard.add_cluster(Vector2(0.0, 0.0)) and not demo._scenery.add_cluster_at(demo.camera, Vector2(640.0, 360.0))
	await _actions_wait(demo, 0.3)
	print("EXPLOSION YARD limit live=%d refused=%s button_disabled=%s" % [full, str(refused), str(menu.barrels_action.disabled)])
	_check(full == ExplosionBarrelYard.BARREL_LIMIT and refused and yard.barrels.size() == before_refusal, "explosion_yard: placement is refused at the limit")
	_check(menu.barrels_action.disabled, "explosion_yard: Barrels + is disabled at the limit")
	var clear_ok := true
	var live: Array[ExplosiveBarrel] = []
	for barrel in yard.barrels:
		if is_instance_valid(barrel) and not barrel.detonated:
			live.append(barrel)
	for i in live.size():
		var p := Vector2(live[i].global_position.x, live[i].global_position.z)
		for j in range(i + 1, live.size()):
			if p.distance_to(Vector2(live[j].global_position.x, live[j].global_position.z)) < ExplosiveBarrel.RADIUS_M * 1.6:
				clear_ok = false
	_check(clear_ok, "explosion_yard: no two barrels overlap")
	var tight := 0
	for barrel in live:
		var hit: bool = yard._hits_obstacle(Vector2(barrel.global_position.x, barrel.global_position.z), ExplosiveBarrel.RADIUS_M * 0.5)
		tight += 1 if hit else 0
		if hit:
			print("EXPLOSION YARD overlap at %s" % str(barrel.global_position))
	_check(tight == 0, "explosion_yard: no barrel overlaps the decor (%d)" % tight)
	var first := live[0]
	first.detonate()
	await _actions_wait(demo, 3.0)
	print("EXPLOSION YARD drop live=%d disabled=%s" % [_yard_live(demo), str(menu.barrels_action.disabled)])
	_check(not menu.barrels_action.disabled, "explosion_yard: Barrels + is enabled again once the count drops")

	demo.reset_simulation()
	await _actions_wait(demo, 1.0)
	yard = demo._scenery._yard
	var props_after := 0
	for prop in yard._props:
		props_after += 1 if prop.global_position.distance_to(props_start[yard._props.find(prop)]) < 0.05 else 0
	print("EXPLOSION YARD reset live=%d decor=%d props_home=%d/%d disabled=%s" % [_yard_live(demo), yard._obstacles.size(), props_after, props_start.size(), str(menu.barrels_action.disabled)])
	_check(_yard_live(demo) == ExplosionBarrelYard.default_barrel_count() and yard._obstacles.size() == decor and props_after == props_start.size() and not menu.barrels_action.disabled,
		"explosion_yard: Reset restores the default barrels, the decor and the button")
	_check(_actions_cam(demo) == cam, "explosion_yard: Reset leaves the camera alone")
	demo.set_charge_scale(1.3)
	await _yard_ring_ok(demo, "charge 1.3")
	demo.set_charge_scale(1.0)

	var events := []
	_actions_watch(demo, events)
	demo.detonate_scene()
	var start := Time.get_ticks_msec()
	while events.size() < ExplosionBarrelYard.default_barrel_count() and Time.get_ticks_msec() - start < 30000:
		await process_frame
	var chain_s := float(Time.get_ticks_msec() - start) / 1000.0
	await _actions_wait(demo, 2.0)
	var moved := 0
	for i in yard._props.size():
		moved += 1 if is_instance_valid(yard._props[i]) and yard._props[i].global_position.distance_to(props_start[i]) > 0.3 else 0
	print("EXPLOSION YARD chain detonations=%d/%d after_s=%.1f props_moved=%d/%d" % [events.size(), ExplosionBarrelYard.default_barrel_count(), chain_s, moved, props_start.size()])
	_check(events.size() == ExplosionBarrelYard.default_barrel_count() and chain_s < 30.0, "explosion_yard: the default chain detonates every default barrel barrels")
	_check(moved > 0, "explosion_yard: blasts push the crates and pallets")
	_check(_actions_cam(demo) == cam, "explosion_yard: the chain leaves the camera alone")

	demo.reset_simulation()
	await _actions_wait(demo, 1.0)
	yard = demo._scenery._yard
	for spot in spots:
		yard.add_cluster(spot)
	demo._peak_tiles = 0
	var soak_events := []
	_actions_watch(demo, soak_events)
	var soak_live := _yard_live(demo)
	demo.detonate_scene()
	start = Time.get_ticks_msec()
	while soak_events.size() < soak_live and Time.get_ticks_msec() - start < 60000:
		await process_frame
	await _actions_wait(demo, 6.0)
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(demo.explosion.solver, pool_out))
	await _fire_parity_wait(pool_out, 60000)
	var failed := _blast_pool_report(pool_out, "explosion_yard", demo._peak_tiles)
	print("EXPLOSION YARD soak barrels=%d detonations=%d peak_tiles=%d" % [soak_live, soak_events.size(), demo._peak_tiles])
	_check(soak_live == ExplosionBarrelYard.BARREL_LIMIT and soak_events.size() == soak_live, "explosion_yard: the full yard chains completely")
	_check(not failed and demo._peak_tiles < int(pool_out["stats"]["budget"]), "explosion_yard: the full yard never exhausts the tile pool")
	_check(_actions_cam(demo) == cam, "explosion_yard: the full chain leaves the camera alone")
	_finish("explosion_yard")


func _yard_soak(demo: Node, target: int, charge_scale: float) -> void:
	demo.set_charge_scale(charge_scale)
	await _actions_wait(demo, 1.5)
	var yard: ExplosionBarrelYard = demo._scenery._yard
	var spots: Array[Vector2] = [Vector2(6.5, 2.0), Vector2(-7.0, 3.0), Vector2(-7.0, -2.8), Vector2(7.0, -3.0), Vector2(0.0, 0.0)]
	for spot in spots:
		if _yard_live(demo) < target:
			yard.add_cluster(spot)
	var events := []
	_actions_watch(demo, events)
	while target > 0 and target < ExplosionBarrelYard.default_barrel_count() and yard.barrels.size() > target:
		yard.barrels.pop_back().free()
	var live := _yard_live(demo)
	demo._peak_tiles = 0
	demo.detonate_scene()
	var start := Time.get_ticks_msec()
	while events.size() < live and Time.get_ticks_msec() - start < 60000:
		await process_frame
	await _actions_wait(demo, 6.0)
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(demo.explosion.solver, pool_out))
	await _fire_parity_wait(pool_out, 60000)
	var failed := _blast_pool_report(pool_out, "explosion_yard", demo._peak_tiles)
	print("EXPLOSION YARD soak barrels=%d detonations=%d peak_tiles=%d" % [live, events.size(), demo._peak_tiles])
	_check(not failed and events.size() == live, "explosion_yard: soak chain completes without exhausting the pool")
	_finish("explosion_yard")


func _run_explosion_yard_sweep() -> void:
	var cell := float(_extra[0])
	var target := int(_extra[1])
	var at_max := String(_extra[2]) == "max"
	var demo := await _settings_boot()
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	var config := ExplosionScenery.config_for(ExplosionMenu.SCENE_BARRELS).duplicate() as ExplosionConfig
	config.cell_size_m = cell
	var rebuilt: bool = demo._build_simulation(config)
	print("YARD SWEEP rebuilt=%s config_error=%s" % [str(rebuilt), config.validate()])
	var scale := 1.0
	if at_max:
		scale = demo._menu_builder.limit_charge_scale(demo.explosion, ExplosionMenu.SCENE_BARRELS, 99.0)
	demo.set_charge_scale(scale)
	demo.reset_simulation()
	await _actions_wait(demo, 1.5)
	var yard: ExplosionBarrelYard = demo._scenery._yard
	var spots: Array[Vector2] = [Vector2(6.5, 2.0), Vector2(-7.0, 3.0), Vector2(-7.0, -2.8), Vector2(7.0, -3.0), Vector2(0.0, 0.0)]
	for spot in spots:
		if _yard_live(demo) < target:
			yard.add_cluster(spot)
	while target < ExplosionBarrelYard.default_barrel_count() and yard.barrels.size() > target:
		yard.barrels.pop_back().free()
	var events := []
	_actions_watch(demo, events)
	var live := _yard_live(demo)
	demo._peak_tiles = 0
	demo.detonate_scene()
	var start := Time.get_ticks_msec()
	while events.size() < live and Time.get_ticks_msec() - start < 60000:
		await process_frame
	var duration_s := float(Time.get_ticks_msec() - start) / 1000.0
	await _actions_wait(demo, 6.0)
	var pool_out := {}
	RenderingServer.call_on_render_thread(_blast_pool_read.bind(demo.explosion.solver, pool_out))
	await _fire_parity_wait(pool_out, 60000)
	var stats: Dictionary = pool_out.get("stats", {})
	print("YARD SWEEP cell=%.2f n=%d charge=%s(%.2f) peak=%d slots=%s exhausted=%s completed=%d/%d dur_s=%.1f" % [
		cell, live, "max" if at_max else "def", demo.charge_scale, demo._peak_tiles, str(stats.get("budget", "?")),
		str(stats.get("exhausted", "?")), events.size(), live, duration_s])
	var budget := float(stats.get("budget", 0))
	var min_free := budget - float(demo._peak_tiles)
	print("YARD SWEEP relief min_free=%d end_relief_factor=%.2f" % [int(min_free), float(stats.get("relief", 1.0))])
	print("YARD SWEEP DONE")
	quit(0)


func _run_explosion_yard_shots() -> void:
	var cell := float(_extra[0])
	var demo := await _settings_boot()
	demo.set_scene(ExplosionMenu.SCENE_BARRELS)
	var config := ExplosionScenery.config_for(ExplosionMenu.SCENE_BARRELS).duplicate() as ExplosionConfig
	config.cell_size_m = cell
	demo._build_simulation(config)
	demo.reset_simulation()
	demo.set_capture_fixed_delta(0.0166667 * Engine.time_scale)
	for i in 90:
		await process_frame
	demo.detonate_scene()
	var frame := 0
	for second in [1, 2]:
		while frame < second * 60:
			await process_frame
			frame += 1
		await RenderingServer.frame_post_draw
		var path := ProjectSettings.globalize_path("res://tmp/round4/D/cell_%.2f_t%d.png" % [cell, second])
		root.get_texture().get_image().save_png(path)
		print("YARD SWEEP shot %s" % path)
	print("YARD SWEEP DONE")
	quit(0)


# explosion_spark_cost <scene> <sparks 0|1> <frames> [dust 0|1]: mean main-viewport GPU ms after the detonation, fixed 60 Hz steps.
func _run_explosion_spark_cost() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 0
	var sparks_on := int(_extra[1]) != 0 if _extra.size() > 1 else true
	var frames := int(_extra[2]) if _extra.size() > 2 else 24
	var demo := await _settings_boot()
	demo.set_scene(scene_index)
	demo.set_capture_fixed_delta(0.0166667)
	for i in 60:
		await process_frame
	if not sparks_on:
		demo.explosion.detonated.disconnect(demo._fx.on_detonated)
	if _extra.size() > 3 and int(_extra[3]) == 0:
		demo.explosion.detonated.disconnect(demo._scenery._dust._on_detonated)
	var main_rid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(main_rid, true)
	demo.detonate_scene()
	var sums := [0.0, 0.0, 0.0]
	var peak := 0.0
	for i in frames:
		await process_frame
		var ms := RenderingServer.viewport_get_measured_render_time_gpu(main_rid)
		sums[mini(i / 12, 2)] += ms
		peak = maxf(peak, ms)
	print("SPARK COST scene=%d sparks=%s frames=%d mean_ms_f0_11=%.3f f12_23=%.3f f24_plus=%.3f peak_ms=%.3f" % [
		scene_index, str(sparks_on), frames, sums[0] / 12.0, sums[1] / 12.0, sums[2] / maxf(1.0, frames - 24.0), peak])
	demo.queue_free()
	await _boot_frames(2)
	print("SPARK COST DONE")
	quit(0)


# explosion_perf <scene> <sim_s> <default|Low|Medium|High> [cam_mult=1]: game pace (real frame deltas), one line per 5 s of solver time.
func _run_explosion_perf() -> void:
	var scene_index := int(_extra[0]) if _extra.size() > 0 else 2
	var sim_len_s := float(_extra[1]) if _extra.size() > 1 else 30.0
	var quality_arg := str(_extra[2]) if _extra.size() > 2 else "default"
	var cam_mult := float(_extra[3]) if _extra.size() > 3 else 1.0
	var size_arg := str(_extra[4]) if _extra.size() > 4 else ""
	var demo := await _settings_boot()
	if size_arg != "":
		root.size = Vector2i(int(size_arg.get_slice("x", 0)), int(size_arg.get_slice("x", 1)))
		for i in 10:
			await process_frame
	demo.set_scene(scene_index)
	if quality_arg != "default":
		demo._menu_builder.settings.quality = ExplosionSettings.QUALITY_NAMES.find(quality_arg)
		demo._menu_builder.settings.apply_quality()
	if cam_mult != 1.0:
		demo.orbit_cam.max_distance *= cam_mult
		demo.orbit_cam.distance *= cam_mult
	for i in 60:
		await process_frame
	var solver: FireGpuSolver = demo.explosion.solver
	solver.profiling = true
	var main_rid := root.get_viewport_rid()
	var volume_rid: RID = demo.presentation.volume_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(main_rid, true)
	RenderingServer.viewport_set_measure_render_time(volume_rid, true)
	var vol_mat: ShaderMaterial = demo.presentation.volume_material
	print("PERF display root_size=%s vsync=%d window=%s" % [str(root.size), DisplayServer.window_get_vsync_mode(), str(DisplayServer.window_get_size())])
	print("PERF cfg scene=%d quality=%s cam_mult=%.2f dist=%.0f fov=%.1f cell=%.1f time_scale=%.2f hz=%d max_sub=%d march_step=%s march_budget=%s half_res=%s vol_vp=%s main_vp=%s" % [
		scene_index, quality_arg, cam_mult, demo.orbit_cam.distance, demo.camera.fov, solver.cell_size, Engine.time_scale,
		solver.simulation_hz, solver.max_catchup_steps, str(vol_mat.get_shader_parameter("march_step")),
		str(vol_mat.get_shader_parameter("march_budget")), str(demo.presentation.volume_viewport().render_target_update_mode),
		str(demo.presentation.volume_viewport().size), str(root.size)])
	demo.detonate_scene()
	var sim0 := solver.simulation_time
	var window_s := 5.0
	var next_s := window_s
	var keys_printed := false
	var sums := {}
	var main_sum := 0.0
	var vol_sum := 0.0
	var sub_sum := 0
	var wall_sum := 0
	var wall_max := 0
	var frames := 0
	var last_us := Time.get_ticks_usec()
	var wall_start_ms := Time.get_ticks_msec()
	var peak_resident := 0
	while solver.simulation_time - sim0 <= sim_len_s and Time.get_ticks_msec() - wall_start_ms < 700000:
		await process_frame
		var now_us := Time.get_ticks_usec()
		var dt := now_us - last_us
		last_us = now_us
		wall_sum += dt
		wall_max = maxi(wall_max, dt)
		main_sum += RenderingServer.viewport_get_measured_render_time_gpu(main_rid)
		vol_sum += RenderingServer.viewport_get_measured_render_time_gpu(volume_rid)
		sub_sum += solver.last_substeps
		var timings := solver.get_timings()
		for key: String in timings:
			sums[key] = float(sums.get(key, 0.0)) + float(timings[key])
		peak_resident = maxi(peak_resident, int(solver.get_debug_pool_stats().get("resident", 0)))
		frames += 1
		if solver.simulation_time - sim0 >= next_s:
			if not keys_printed:
				print("PERF timing_keys %s" % [str(timings.keys())])
				keys_printed = true
			var pool := solver.get_debug_pool_stats()
			var parts := ""
			var ordered := sums.keys()
			ordered.sort()
			for key: String in ordered:
				parts += " %s=%.2f" % [key, float(sums[key]) / float(frames)]
			print("PERF t=%.0f frames=%d main_gpu_ms=%.2f vol_gpu_ms=%.2f substeps=%.2f resident=%d peak_resident=%d free=%d wall_ms_mean=%.1f wall_ms_max=%.1f dropped_s=%.2f |%s" % [
				solver.simulation_time - sim0, frames, main_sum / frames, vol_sum / frames, float(sub_sum) / frames,
				int(pool.get("resident", -1)), peak_resident, int(pool.get("free", -1)), float(wall_sum) / frames / 1000.0, float(wall_max) / 1000.0,
				solver.dropped_time, parts])
			next_s += window_s
			sums = {}
			main_sum = 0.0
			vol_sum = 0.0
			sub_sum = 0
			wall_sum = 0
			wall_max = 0
			frames = 0
	demo.queue_free()
	await _boot_frames(2)
	print("PERF DONE")
	quit(0)


# explosion_ball_impact <out_prefix>: one throw at 0.35x, side view following the ball, shots 4, 12 and 30 frames after it detonates.
func _run_explosion_ball_impact() -> void:
	var prefix := str(_extra[0]) if _extra.size() > 0 else "res://tmp/ball_impact"
	var demo := await _settings_boot()
	demo.set_scene(0)
	demo.cycle_slow()
	demo.cycle_slow()
	for i in 60:
		await process_frame
	demo.set_capture_ui(false)
	demo._throw_at(Vector2(root.size) * Vector2(0.5, 0.62))
	var ball: RigidBody3D
	for child in demo.projectile_root.get_children():
		ball = child as RigidBody3D if ball == null else ball
	demo.orbit_cam.min_distance = 1.0
	var impact_frame := -1
	var focus := Vector3.ZERO
	var shots := {4: "a", 12: "b", 30: "c"}
	for frame in 400:
		if is_instance_valid(ball):
			focus = ball.global_position
		elif impact_frame < 0:
			impact_frame = frame
		demo.orbit_cam.target = focus
		demo.orbit_cam.yaw = 75.0
		demo.orbit_cam.pitch = -8.0
		demo.orbit_cam.distance = 5.0 if impact_frame >= 0 else 6.0
		await process_frame
		if impact_frame >= 0 and shots.has(frame - impact_frame):
			await RenderingServer.frame_post_draw
			var path := "%s_%s.png" % [ProjectSettings.globalize_path(prefix), shots[frame - impact_frame]]
			print("EXPLOSION BALL IMPACT %s err=%d" % [path, root.get_texture().get_image().save_png(path)])
		if impact_frame >= 0 and frame - impact_frame > 30:
			break
	demo.queue_free()
	await _boot_frames(2)
	print("EXPLOSION BALL IMPACT DONE impact_frame=%d" % impact_frame)
	quit(0)


const X1_READ_UNTIL_S := 2.0
const X1_HOT_K := 800.0
const X1_SHOTS_S := [0.05, 0.1, 0.2, 0.3, 0.5, 0.8, 1.2, 2.0]
const X1_NUKE_SHOTS_S := [3.0, 5.0, 8.0, 12.0]


func _x1_read(solver: FireGpuSolver, out: Dictionary, centre: Vector3, hot_k: float, soot_bar: float, soot_vis: float, kernel_offset := Vector3.ZERO) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var suffix := "_a" if solver._parity == 0 else "_b"
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var scal := rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	var scal2 := rd.texture_get_data(solver._tex["scal2" + suffix], 0).to_float32_array()
	var uvw: Array[PackedFloat32Array] = []
	for axis in 3:
		uvw.append(rd.texture_get_data(solver._tex["uvw"[axis] + suffix], 0).to_float32_array())
	var cells := pool.atlas_cells()
	var tile := FireTilePool.TILE
	var cs := solver.cell_size
	var dims := solver.sim_dims()
	var hot_r2 := 0.0
	var hot_kernel_r2 := 0.0
	var hot_sum := Vector3.ZERO
	var hot_n := 0
	var hot_cheb := 0.0
	var tile_cheb := 0.0
	var support := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
	var bar_r2 := 0.0
	var vis_r2 := 0.0
	var vmax := 0.0
	var tmax := 0.0
	var stats := rd.buffer_get_data(solver._stats_buf, 0, FireGpuSolver.STATS_WORDS * 4)
	out["div"] = float(stats.decode_u32(FireGpuSolver.STAT_MAX_DIVERGENCE * 4)) / FireGpuSolver.STAT_SCALE
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		var vt := FireTilePool.vt_of(vti)
		var origin := pool.atlas_origin(indir[vti])
		var tile_c := Vector3((float(vt.x * tile) + 0.5 * tile - float(dims.x) * 0.5) * cs - centre.x, (float(vt.y * tile) + 0.5 * tile) * cs - centre.y, (float(vt.z * tile) + 0.5 * tile - float(dims.z) * 0.5) * cs - centre.z)
		tile_cheb = maxf(tile_cheb, maxf(absf(tile_c.x), maxf(absf(tile_c.y), absf(tile_c.z))) + 0.5 * tile * cs)
		for lz in tile:
			var pz := (float(vt.z * tile + lz) + 0.5 - float(dims.z) * 0.5) * cs - centre.z
			for ly in tile:
				var py := (float(vt.y * tile + ly) + 0.5) * cs - centre.y
				for lx in tile:
					var px := (float(vt.x * tile + lx) + 0.5 - float(dims.x) * 0.5) * cs - centre.x
					var i := ((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx
					var r2 := px * px + py * py + pz * pz
					var t := scal[i * 4]
					tmax = maxf(tmax, t)
					if t >= hot_k:
						hot_r2 = maxf(hot_r2, r2)
						hot_kernel_r2 = maxf(hot_kernel_r2, (Vector3(px, py, pz) - kernel_offset).length_squared())
						hot_sum += Vector3(px, py, pz)
						hot_n += 1
						var pv := Vector3(px, py, pz)
						support[0] = maxf(support[0], px)
						support[1] = maxf(support[1], py)
						support[2] = maxf(support[2], -py)
						support[3] = maxf(support[3], (px + pz) * 0.70710678)
						support[4] = maxf(support[4], (px + py + pz) * 0.57735027)
						support[5] = maxf(support[5], (px + py) * 0.70710678)
						hot_cheb = maxf(hot_cheb, maxf(absf(px), maxf(absf(py), absf(pz))))
					var soot := scal2[i * 4 + 1]
					if soot >= soot_bar and r2 > bar_r2:
						bar_r2 = r2
					if soot >= soot_vis and r2 > vis_r2:
						vis_r2 = r2
					vmax = maxf(vmax, maxf(absf(uvw[0][i]), maxf(absf(uvw[1][i]), absf(uvw[2][i]))))
	out["hot_r"] = sqrt(hot_r2)
	out["hot_rk"] = sqrt(hot_kernel_r2)
	out["hot_cheb"] = hot_cheb
	out["support"] = support
	out["tile_cheb"] = tile_cheb
	out["hot_c"] = hot_sum / maxf(float(hot_n), 1.0)
	out["bar_r"] = sqrt(bar_r2)
	out["vis_r"] = sqrt(vis_r2)
	out["vmax"] = vmax
	out["tmax"] = tmax
	out["done"] = true


func _x1_ring_radius(demo: Node) -> Vector2:
	var shell := 0.0
	for child in demo._fx.get_children():
		var mesh := child as MeshInstance3D
		if mesh != null and mesh.mesh is SphereMesh:
			shell = maxf(shell, mesh.scale.x)
	var dust := 0.0
	for ring: Dictionary in demo._scenery._dust._rings:
		dust = maxf(dust, (ring.wall as MeshInstance3D).scale.x)
	return Vector2(shell, dust)


func _x1_print_charge(label: String, charge: ExplosionCharge, system: ExplosionSystem) -> void:
	print("X1 CHARGE %s radius_m=%.2f temperature_k=%.0f fuel=%.2f soot=%.2f divergence_per_s=%.2f pulse_duration_s=%.2f blast_radius_m=%.1f blast_speed_mps=%.1f flash_energy=%.1f carry=%.2f continuous=%s sink_m=%.1f onset_s=%.1f peak_source_mps=%.1f" % [
		label, charge.radius_m, charge.temperature_k, charge.fuel_fraction, charge.soot_fraction, charge.divergence_per_s,
		charge.pulse_duration_s, charge.blast_radius_m, charge.blast_speed_mps, charge.flash_energy, charge.carry_fraction,
		str(charge.continuous), charge.sink_m, charge.onset_s, system.peak_source_mps(charge)])
	if charge.companion != null:
		_x1_print_charge(label + ".companion", charge.companion, system)


# explosion_expand <scene 0|1|2|3 (3 = thrown ball, 4 = one barrel charge with the yard cleared)> <out_dir> [read|shots] [comma list of shot times in s] [legacy: the shipped fixed-radius divergence charges, for before/after comparisons]: read = per solver step radii and speed for the first 2 s; shots = close captures with the engine clock re-synced to one solver step per frame (the tween-driven shell ring follows the engine clock).
func _run_explosion_expand() -> void:
	var scene := int(_extra[0])
	var out_dir := ProjectSettings.globalize_path(str(_extra[1]))
	var reading := _extra.size() < 3 or str(_extra[2]) == "read"
	DirAccess.make_dir_recursive_absolute(out_dir)
	if _extra.size() > 4 and str(_extra[4]) == "legacy":
		for legacy: ExplosionCharge in [ExplosionScenery.FIREBALL_CHARGE, ExplosionScenery.BARREL_CHARGE]:
			legacy.growth_ratio = 1.0
			legacy.formation_s = 0.0
			legacy.divergence_per_s = 80.0
			legacy.carry_fraction = 0.5 if legacy == ExplosionScenery.FIREBALL_CHARGE else 0.0
			legacy.pulse_duration_s = 0.4 if legacy == ExplosionScenery.FIREBALL_CHARGE else 0.35
	var demo := await _settings_boot()
	demo.set_scene(0 if scene == 3 else (1 if scene == 4 else scene))
	if scene == 4:
		for barrel in demo._scenery._barrels:
			if is_instance_valid(barrel):
				barrel.queue_free()
	var system: ExplosionSystem = demo.explosion
	var solver: FireGpuSolver = system.solver
	var config: ExplosionConfig = system.config
	if _extra.size() > 5:
		solver.pressure_iterations = int(_extra[5])
		if _extra.size() > 8:
			solver.advection_mode = int(_extra[8])
		if _extra.size() > 9:
			demo.presentation.proxy_margin_m = float(_extra[9])
		solver.pressure_coarse_cycles = int(_extra[6]) if _extra.size() > 6 else solver.pressure_coarse_cycles
	demo.set_capture_ui(false)
	for i in 60:
		await process_frame
	var t0 := Time.get_ticks_usec()
	for i in 30:
		await process_frame
	var frame_s := float(Time.get_ticks_usec() - t0) / 30.0e6
	var pace: float = ExplosionActions.BASE_PACE
	Engine.time_scale = solver.timestep / frame_s
	system.fixed_delta_s = solver.timestep
	print("X1 CONFIG scene=%d cell_size_m=%.3f simulation_hz=%d velocity_clamp_mps=%.1f exposure_temperature_k=%.0f soot_keep_fraction=%.5f tile_keep_scale=%.1f frame_s=%.4f engine_time_scale=%.3f game_pace=%.2f" % [
		scene, config.cell_size_m, config.simulation_hz, config.velocity_clamp_mps, config.exposure_temperature_k,
		config.soot_keep_fraction, config.tile_keep_scale, frame_s, Engine.time_scale, pace])
	var det := {"origin": null, "charge": null, "t": 0.0}
	system.detonated.connect(func(origin: Vector3, charge: ExplosionCharge, _carry: Vector3) -> void:
		if det.origin == null:
			det.origin = origin
			det.charge = charge
			det.t = solver.simulation_time)
	if scene == 3:
		demo._throw_at(Vector2(root.size) * Vector2(0.5, 0.62))
		demo.orbit_cam.min_distance = 1.0
		var ball: RigidBody3D
		for child in demo.projectile_root.get_children():
			ball = child as RigidBody3D if ball == null else ball
		var focus := Vector3.ZERO
		for i in 900:
			if det.origin != null:
				break
			if is_instance_valid(ball):
				focus = ball.global_position
			demo.orbit_cam.target = focus
			demo.orbit_cam.yaw = 75.0
			demo.orbit_cam.pitch = -8.0
			demo.orbit_cam.distance = 9.0
			await process_frame
	elif scene == 1:
		demo._scenery.detonate_first()
	elif scene == 2:
		system.detonate(demo._ground_zero(), demo._charge())
	else:
		system.detonate(demo.CAPTURE_POINT, demo._charge())
	while det.origin == null:
		await process_frame
	var origin: Vector3 = det.origin
	_x1_print_charge("scene%d" % scene, det.charge, system)
	print("X1 ORIGIN scene=%d origin=(%.2f,%.2f,%.2f) charge_scale=%.2f" % [scene, origin.x, origin.y, origin.z, demo.charge_scale])
	if scene != 2:
		demo.orbit_cam.min_distance = 1.0
		demo.orbit_cam.target = origin + Vector3(0.0, 1.0, 0.0)
		demo.orbit_cam.yaw = 75.0 if scene == 3 else 30.0
		demo.orbit_cam.pitch = -8.0
		demo.orbit_cam.distance = 9.0 if scene == 3 else 12.0
	var shots: Array = X1_SHOTS_S.duplicate()
	if _extra.size() > 3:
		shots = []
		for part in str(_extra[3]).split(","):
			shots.append(float(part))
	var images := []
	var last_us := Time.get_ticks_usec()
	if scene == 2 and _extra.size() <= 3:
		shots.append_array(X1_NUKE_SHOTS_S)
	var next_shot := 0
	var hot_k := X1_HOT_K
	var soot_bar := solver.blast_soot_keep
	var rows := []
	var elapsed_s := 0.0
	var end_s: float = shots[shots.size() - 1] if not reading else X1_READ_UNTIL_S
	while elapsed_s <= end_s + solver.timestep:
		await process_frame
		if not reading:
			var now_us := Time.get_ticks_usec()
			Engine.time_scale = clampf(solver.timestep / (float(now_us - last_us) * 1.0e-6), 0.2, 5.0)
			last_us = now_us
		elapsed_s = solver.simulation_time - det.t + solver.timestep
		if reading and elapsed_s <= X1_READ_UNTIL_S + solver.timestep:
			var out := {}
			var kernel_now := Vector4(origin.x, origin.y, origin.z, 0.0)
			if not solver._blast.is_empty():
				kernel_now = solver._blast[0]
			var kernel_offset := Vector3(kernel_now.x, kernel_now.y, kernel_now.z) - origin
			RenderingServer.call_on_render_thread(_x1_read.bind(solver, out, origin, hot_k, soot_bar, 0.05, kernel_offset))
			if not await _fire_parity_wait(out, 60000):
				print("X1 FAIL readback")
				quit(1)
				return
			if _extra.size() > 7 and absf(elapsed_s - float(_extra[7])) < 0.5 * solver.timestep:
				print("X1 SUPPORT t=%.3f +x=%.2f +y=%.2f -y=%.2f xz45=%.2f xyz=%.2f xy45=%.2f kernel_r=%.2f" % [elapsed_s, out["support"][0], out["support"][1], out["support"][2], out["support"][3], out["support"][4], out["support"][5], solver._blast[0].w])
			var ring := _x1_ring_radius(demo)
			rows.append([elapsed_s, out["hot_r"], out["vmax"]])
			print("X1 STEP scene=%d t=%.4f wall=%.4f hot_r=%.2f soot_bar_r=%.2f soot_vis_r=%.2f vmax=%.1f tmax=%.0f shell_r=%.2f dust_r=%.2f kernel_r=%.2f hot_cheb=%.2f tile_cheb=%.2f hot_rk=%.2f kernel_dx=%.2f,%.2f,%.2f hot_c=%.2f,%.2f,%.2f div=%.1f" % [
				scene, elapsed_s, elapsed_s / pace, out["hot_r"], out["bar_r"], out["vis_r"], out["vmax"], out["tmax"], ring.x, ring.y,
				kernel_now.w, out["hot_cheb"], out["tile_cheb"], out["hot_rk"], kernel_offset.x, kernel_offset.y, kernel_offset.z,
				out["hot_c"].x, out["hot_c"].y, out["hot_c"].z, out["div"]])
		if not reading and next_shot < shots.size() and elapsed_s >= float(shots[next_shot]) - 0.5 * solver.timestep:
			await RenderingServer.frame_post_draw
			images.append([float(shots[next_shot]), elapsed_s, root.get_texture().get_image()])
			last_us = Time.get_ticks_usec()
			next_shot += 1
	for entry in images:
		var path := "%s/s%d_%05.2fs.png" % [out_dir, scene, entry[0]]
		print("X1 SHOT %s t=%.4f err=%d" % [path, entry[1], (entry[2] as Image).save_png(path)])
	var hot_max := 0.0
	var v_max := 0.0
	for row in rows:
		hot_max = maxf(hot_max, row[1])
		v_max = maxf(v_max, row[2])
	var line := "X1 SUMMARY scene=%d hot_r_max=%.2f vmax_peak=%.1f" % [scene, hot_max, v_max]
	for fraction in [0.1, 0.5, 0.9]:
		for row in rows:
			if row[1] >= fraction * hot_max:
				line += " t%d=%.3fs(wall %.3fs)" % [int(fraction * 100.0), row[0], row[0] / pace]
				break
	print(line)
	Engine.time_scale = 1.0
	demo.queue_free()
	await _boot_frames(2)
	print("X1 EXPAND DONE")
	quit(0)


const CAP_HOT_K := 1200.0
const CAP_SHOT_TIMES_S := [2.0, 5.0, 10.0, 15.0, 20.0, 30.0, 40.0, 60.0, 90.0]
const CAP_VIEWS := {"high": {pitch = -35.0, fov = 50.0}, "edge": {pitch = 0.0, fov = 70.0}}
const CAP_CONFIG_KEYS := ["vorticity_strength", "radiation_coefficient", "cell_size_m", "soot_half_life_s", "lid_base_m", "lid_thickness_m", "lid_damping_per_s", "tile_keep_scale", "velocity_clamp_mps"]
const CAP_VARIANTS := {
	"aw_0": {"dust_afterwind_mps": 0.0},
	"aw_15": {"dust_afterwind_mps": 15.0, "dust_afterwind_radius_m": 700.0, "dust_afterwind_height_m": 90.0, "dust_afterwind_tau_s": 2.0},
	"aw_22": {"dust_afterwind_mps": 22.0, "dust_afterwind_radius_m": 700.0, "dust_afterwind_height_m": 90.0, "dust_afterwind_tau_s": 2.0},
	"aw_30": {"dust_afterwind_mps": 30.0, "dust_afterwind_radius_m": 700.0, "dust_afterwind_height_m": 90.0, "dust_afterwind_tau_s": 2.0},
	"aw_50": {"dust_afterwind_mps": 50.0, "dust_afterwind_radius_m": 700.0, "dust_afterwind_height_m": 90.0, "dust_afterwind_tau_s": 2.0},
	"on_0": {"dust_onset_s": 0.0},
	"on_20": {"dust_onset_s": 20.0},
	"on_30": {"dust_onset_s": 30.0},
	"ring_soot_3": {"ring_soot_fraction": 0.3},
	"ring_t600": {"ring_temperature_k": 600.0},
	"dome_t900": {"dust_temperature_k": 900.0},
	"dome_soot_2": {"dust_soot_fraction": 0.2},
}


func _cap_read(solver: FireGpuSolver, out: Dictionary, hot_k: float) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var scal2 := rd.texture_get_data(solver._tex["scal2" + suffix], 0).to_float32_array()
	var scal := rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	var stats := solver.read_pool_stats()
	var relief := float(stats["relief"])
	var floor_soot := solver.soot_floor()
	var cells := pool.atlas_cells()
	var tile := FireTilePool.TILE
	var cell_m := solver.cell_size
	var rows := []
	var ext := {}
	var ext_v := {}
	var low := INF
	var high := -INF
	var peak := 0.0
	var hot_cells := 0
	var cap_rows_t := []
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		var vt := FireTilePool.vt_of(vti)
		var origin := pool.atlas_origin(indir[vti])
		for lz in tile:
			for ly in tile:
				var y := float(vt.y * tile + ly) * cell_m
				var row_sum := 0.0
				var row_raw := 0.0
				for lx in tile:
					var cell_i := (((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx) * 4
					var soot := scal2[cell_i + 1]
					if scal[cell_i] >= hot_k:
						hot_cells += 1
					if soot > solver.blast_soot_keep:
						cap_rows_t.append(Vector2(y, scal[cell_i] - solver.ambient_temperature))
					row_raw += soot
					row_sum += maxf(soot - floor_soot, 0.0)
					peak = maxf(peak, soot)
					if soot > solver.blast_soot_keep:
						var yi := vt.y * tile + ly
						var e: Vector4 = ext.get(yi, Vector4(INF, -INF, INF, -INF))
						var xi := float(vt.x * tile + lx)
						var zi := float(vt.z * tile + lz)
						ext[yi] = Vector4(minf(e.x, xi), maxf(e.y, xi), minf(e.z, zi), maxf(e.w, zi))
						if soot >= 0.05:
							var ev: Vector4 = ext_v.get(yi, Vector4(INF, -INF, INF, -INF))
							ext_v[yi] = Vector4(minf(ev.x, xi), maxf(ev.y, xi), minf(ev.z, zi), maxf(ev.w, zi))
				if row_raw > solver.blast_soot_keep:
					low = minf(low, y)
					high = maxf(high, y)
				rows.append(Vector3(y, row_sum, row_raw))
	var split := low + 0.55 * (high - low) if high > low else INF
	var vis_cap := 0.0
	var vis_rest := 0.0
	var raw_cap := 0.0
	var raw_rest := 0.0
	for r: Vector3 in rows:
		if r.x >= split:
			vis_cap += r.y
			raw_cap += r.z
		else:
			vis_rest += r.y
			raw_rest += r.z
	var excess_sum := 0.0
	var excess_n := 0
	for e2: Vector2 in cap_rows_t:
		if e2.x >= split:
			excess_sum += e2.y
			excess_n += 1
	out["cap_excess_k"] = excess_sum / float(excess_n) if excess_n > 0 else 0.0
	var cap_w := 0.0
	var stem_w := 0.0
	for yi: int in ext:
		var e: Vector4 = ext[yi]
		var wd := maxf(e.y - e.x, e.w - e.z) * cell_m
		if float(yi) * cell_m >= split:
			cap_w = maxf(cap_w, wd)
		elif float(yi) * cell_m >= low + 0.15 * (split - low):
			stem_w = maxf(stem_w, wd)
	var cap_wv := 0.0
	var stem_wv := 0.0
	var stem_rows := []
	for yi: int in ext_v:
		var ev: Vector4 = ext_v[yi]
		var wdv := maxf(ev.y - ev.x, ev.w - ev.z) * cell_m
		if float(yi) * cell_m >= split:
			cap_wv = maxf(cap_wv, wdv)
		elif float(yi) * cell_m >= low + 0.15 * (split - low):
			stem_wv = maxf(stem_wv, wdv)
			stem_rows.append(wdv)
	stem_rows.sort()
	out["stem_wm"] = float(stem_rows[stem_rows.size() / 2]) if not stem_rows.is_empty() else 0.0
	out["hot_m3"] = float(hot_cells) * cell_m * cell_m * cell_m
	out["cap_wv"] = cap_wv
	out["stem_wv"] = stem_wv
	out["cap_w"] = cap_w
	out["stem_w"] = stem_w
	out["resident"] = int(stats["resident"])
	out["free"] = int(stats["free"])
	out["relief"] = relief
	out["floor"] = floor_soot
	out["peak"] = peak
	out["top_m"] = high
	out["split_m"] = split
	out["vis_cap"] = vis_cap * cell_m * cell_m * cell_m
	out["vis_rest"] = vis_rest * cell_m * cell_m * cell_m
	out["raw_cap"] = raw_cap * cell_m * cell_m * cell_m
	out["raw_rest"] = raw_rest * cell_m * cell_m * cell_m
	out["exhausted"] = int(stats["exhausted"])
	out["done"] = true


# explosion_cap <base|CAP_VARIANTS key> <scale|max> <out_dir> [sim_s=90]: scene 2 timeline every 2 s; base is the shipped mushroom config and charge.
func _run_explosion_cap() -> void:
	var variant := String(_extra[0])
	var scale_arg := String(_extra[1])
	var out_dir := ProjectSettings.globalize_path(String(_extra[2]))
	var sim_len_s := float(_extra[3]) if _extra.size() > 3 else 90.0
	var overrides: Dictionary = CAP_VARIANTS.get(variant, {})
	DirAccess.make_dir_recursive_absolute(out_dir)
	var demo := await _settings_boot()
	demo.set_scene(ExplosionMenu.SCENE_MUSHROOM)
	var config := ExplosionScenery.config_for(ExplosionMenu.SCENE_MUSHROOM).duplicate() as ExplosionConfig
	config.billow = config.billow.duplicate()
	for key: String in overrides:
		if key.begins_with("billow_"):
			assert(key.trim_prefix("billow_") in config.billow, "unknown billow key " + key)
			config.billow.set(key.trim_prefix("billow_"), overrides[key])
		elif key in CAP_CONFIG_KEYS:
			assert(key in config, "unknown config key " + key)
			config.set(key, overrides[key])
	print("EXPLOSION CAP variant=%s config_error=%s cell=%.1f half_life=%.1f keep=%.1f clamp=%.0f band=%.2f" % [
		variant, config.validate(), config.cell_size_m, config.soot_half_life_s, config.tile_keep_scale,
		config.velocity_clamp_mps, config.band_cells(config.velocity_clamp_mps)])
	demo.set_scene(ExplosionMenu.SCENE_MUSHROOM)
	var rebuilt: bool = demo._build_simulation(config)
	var scale := 1.0
	if scale_arg == "max":
		scale = demo._menu_builder.limit_charge_scale(demo.explosion, ExplosionMenu.SCENE_MUSHROOM, 99.0)
	else:
		scale = float(scale_arg)
	var charge := ExplosionActions.scaled_charge(ExplosionScenery.base_charge(ExplosionMenu.SCENE_MUSHROOM), scale)
	for key: String in overrides:
		if key.begins_with("dust_"):
			assert(key.trim_prefix("dust_") in charge.companion.companion, "unknown dust key " + key)
			charge.companion.companion.set(key.trim_prefix("dust_"), overrides[key])
		elif key.begins_with("ring_"):
			assert(key.trim_prefix("ring_") in charge.companion, "unknown ring key " + key)
			charge.companion.set(key.trim_prefix("ring_"), overrides[key])
		elif not key in CAP_CONFIG_KEYS and not key.begins_with("billow_"):
			assert(key in charge, "unknown charge key " + key)
			charge.set(key, overrides[key])
	demo.set_charge_scale(scale)
	ExplosionScenery.apply_framing(demo.orbit_cam, demo.camera, ExplosionMenu.SCENE_MUSHROOM)
	if _extra.size() > 4:
		var view: Dictionary = CAP_VIEWS[String(_extra[4])]
		demo.orbit_cam.pitch = view.pitch
		demo.orbit_cam.distance = demo.orbit_cam.max_distance
		demo.camera.fov = view.fov
	print("EXPLOSION CAP cam applied target=%s distance=%.1f pitch=%.1f fov=%.1f pos=%s" % [demo.orbit_cam.target, demo.orbit_cam.distance, demo.orbit_cam.pitch, demo.camera.fov, demo.camera.global_position])
	demo.reset_simulation()
	var refusal: String = demo.explosion.refusal(charge)
	print("EXPLOSION CAP rebuilt=%s charge_radius=%.1f divergence=%.1f peak_source=%.1f refusal=%s" % [
		str(rebuilt), charge.radius_m, charge.divergence_per_s, demo.explosion.peak_source_mps(charge), refusal])
	var solver: FireGpuSolver = demo.explosion.solver
	demo.set_capture_fixed_delta(float(config.max_substeps_per_frame) / float(config.simulation_hz))
	demo.explosion.detonate(Vector3(0.0, charge.final_radius_m() * demo.BURST_HEIGHT, 0.0), charge)
	var sim_s := 0.0
	var next_sample := 0.0
	var shot := 0
	var shot_times: Array = CAP_SHOT_TIMES_S
	if _extra.size() > 5:
		shot_times = []
		for part in String(_extra[5]).split(","):
			shot_times.append(float(part))
	while sim_s <= sim_len_s:
		await process_frame
		sim_s += demo.explosion.fixed_delta_s
		if sim_s >= next_sample:
			var out := {}
			RenderingServer.call_on_render_thread(_cap_read.bind(solver, out, CAP_HOT_K))
			if not await _fire_parity_wait(out, 60000):
				print("EXPLOSION CAP FAIL readback")
				quit(1)
				return
			print("EXPLOSION CAP t=%.0f resident=%d free=%d relief=%.2f floor=%.4f max_soot=%.3f top_m=%.0f split_m=%.0f cap_w=%.0f stem_w=%.0f cap_wv=%.0f stem_wv=%.0f stem_wm=%.0f cap_excess_k=%.1f hot_m3=%.0f vis_cap=%.0f vis_rest=%.0f raw_cap=%.0f raw_rest=%.0f exhausted=%d" % [
				next_sample, out["resident"], out["free"], out["relief"], out["floor"], out["peak"], out["top_m"], out["split_m"], out["cap_w"], out["stem_w"], out["cap_wv"], out["stem_wv"], out["stem_wm"], out["cap_excess_k"], out["hot_m3"],
				out["vis_cap"], out["vis_rest"], out["raw_cap"], out["raw_rest"], out["exhausted"]])
			next_sample += 2.0
		if shot < shot_times.size() and sim_s >= shot_times[shot]:
			root.get_viewport().get_texture().get_image().save_png("%s/%s_%s_%02d.png" % [out_dir, variant, scale_arg, int(shot_times[shot])])
			shot += 1
	print("EXPLOSION CAP cam end target=%s distance=%.1f pitch=%.1f fov=%.1f pos=%s" % [demo.orbit_cam.target, demo.orbit_cam.distance, demo.orbit_cam.pitch, demo.camera.fov, demo.camera.global_position])
	print("EXPLOSION CAP DONE")
	quit(0)


const TRAIL_STEP_S := 0.1
const TRAIL_FLIGHT_FRAMES := 6
const TRAIL_SCREEN := Vector2(0.5, 0.35)
const TRAIL_HOT_K := 500.0
const TRAIL_BEHIND_M := Vector2(0.5, 4.0)
const TRAIL_SAMPLE_M := 0.1
const TRAIL_BALLS := 8


func _trail_followed(system: ExplosionSystem) -> Array:
	return system._slots.filter(func(slot: Dictionary) -> bool: return slot.has("node"))


func _trail_dead(system: ExplosionSystem) -> int:
	return _trail_followed(system).filter(func(slot: Dictionary) -> bool:
		return not is_instance_valid(slot.node) or slot.node.is_queued_for_deletion()).size()


func _trail_read(solver: FireGpuSolver, points: PackedVector3Array, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var scal := rd.texture_get_data(solver._tex["scal" + ("_a" if solver._parity == 0 else "_b")], 0).to_float32_array()
	var cells := pool.atlas_cells()
	var dims := solver.sim_dims()
	var tile := FireTilePool.TILE
	var half := Vector3(dims.x, 0.0, dims.z) * solver.cell_size * 0.5
	var temps := PackedFloat32Array()
	for p in points:
		var c := Vector3i(((p + half) / solver.cell_size).floor())
		var slot := indir[FireTilePool.vti_of(c / tile)]
		var temp := solver.ambient_temperature
		if slot >= 0:
			var at := pool.atlas_origin(slot) + c % tile
			temp = scal[((at.z * cells.y + at.y) * cells.x + at.x) * 4]
		temps.append(temp)
	out["temps"] = temps
	out["done"] = true


# explosion_trail: one throw moved by hand at fixed steps, gas temperature read along the flight line; then the slot reserve, pause, Clear smoke and Reset.
func _run_explosion_trail() -> void:
	var demo := await _settings_boot()
	demo.set_scene(0)
	for i in 30:
		await process_frame
	var system: ExplosionSystem = demo.explosion
	var solver: FireGpuSolver = system.solver
	var screen := Vector2(root.size) * TRAIL_SCREEN
	solver.max_catchup_steps = ceili(TRAIL_STEP_S / solver.timestep)
	system.fixed_delta_s = TRAIL_STEP_S
	demo.launcher.fire(screen)
	var ball: RigidBody3D = demo.projectile_root.get_child(0)
	ball.freeze = true
	var velocity: Vector3 = ball.get_meta("launch_velocity")
	_check(_trail_followed(system).size() == 1, "explosion_trail: a thrown ball holds one source slot")
	for i in TRAIL_FLIGHT_FRAMES:
		await process_frame
		ball.global_position += velocity * TRAIL_STEP_S
	await process_frame
	system.fixed_delta_s = 0.0
	for i in 3:
		await process_frame
	var points := PackedVector3Array()
	var behind := TRAIL_BEHIND_M.x
	while behind <= TRAIL_BEHIND_M.y + 1e-3:
		points.append(ball.global_position - velocity.normalized() * behind)
		behind += TRAIL_SAMPLE_M
	var out := {}
	RenderingServer.call_on_render_thread(_trail_read.bind(solver, points, out))
	await _fire_parity_wait(out, 60000)
	var temps: PackedFloat32Array = out.get("temps", PackedFloat32Array())
	var cold := 0
	var lowest := INF
	for temp in temps:
		lowest = minf(lowest, temp)
		cold += 1 if temp <= TRAIL_HOT_K else 0
	print("EXPLOSION TRAIL ball=%s samples=%d cold=%d min_k=%.0f" % [ball.global_position, temps.size(), cold, lowest])
	_check(temps.size() == points.size() and cold == 0,
		"explosion_trail: every sample from %.1f to %.1f m behind the ball is above %.0f K (%d cold)" % [TRAIL_BEHIND_M.x, TRAIL_BEHIND_M.y, TRAIL_HOT_K, cold])

	system.fixed_delta_s = -1.0
	for i in TRAIL_BALLS - 1:
		demo.launcher.fire(screen + Vector2(40.0 * (i - 3), 0.0))
	await process_frame
	await process_frame
	var followed := _trail_followed(system).size()
	var free_slots := system._slots.count({})
	print("EXPLOSION TRAIL flying=%d followed=%d free=%d" % [demo.launcher.flying_count(), followed, free_slots])
	_check(demo.launcher.flying_count() == TRAIL_BALLS and followed == FireGpuSolver.MAX_BLASTS - ExplosionSystem.SOURCE_RESERVED_SLOTS
		and free_slots == ExplosionSystem.SOURCE_RESERVED_SLOTS, "explosion_trail: %d balls in flight never take the reserved slots" % TRAIL_BALLS)

	demo.set_paused(true)
	for i in 3:
		await process_frame
	var before: Array = _trail_followed(system).map(func(slot: Dictionary) -> Vector3: return slot.origin)
	var simulated := solver.simulation_time
	for slot: Dictionary in _trail_followed(system):
		(slot.node as RigidBody3D).freeze = true
		(slot.node as Node3D).global_position += Vector3(0.0, 1.0, 0.0)
	for i in 5:
		await process_frame
	var after: Array = _trail_followed(system).map(func(slot: Dictionary) -> Vector3: return slot.origin)
	print("EXPLOSION TRAIL paused events=%d simulated_s=%.4f" % [solver._events.size(), solver.simulation_time - simulated])
	_check(solver._events.is_empty() and solver.simulation_time == simulated and before == after,
		"explosion_trail: a paused frame injects nothing and keeps the sweep start")
	demo.set_paused(false)

	demo.reset_simulation()
	await process_frame
	demo.launcher.fire(screen)
	demo.detonate_scene()
	await process_frame
	var with_fragments := _trail_followed(system).size()
	demo.clear_smoke()
	for i in 3:
		await process_frame
	print("EXPLOSION TRAIL clear followed_before=%d after=%d dead=%d fragments=%d" % [with_fragments,
		_trail_followed(system).size(), _trail_dead(system), demo._fx.fragments.get_child_count()])
	_check(with_fragments > 1 and _trail_followed(system).size() == 1 and _trail_dead(system) == 0 and demo._fx.fragments.get_child_count() == 0,
		"explosion_trail: Clear smoke frees the fragment slots and leaves no slot of a dead node")

	demo.launcher.fire(screen)
	for i in 3:
		await process_frame
	var mid_flight := _trail_followed(system).size()
	demo.reset_simulation()
	var at_reset := FireGpuSolver.MAX_BLASTS - system._slots.count({})
	for i in 3:
		await process_frame
	var active := FireGpuSolver.MAX_BLASTS - system._slots.count({})
	print("EXPLOSION TRAIL reset followed_before=%d active_at_reset=%d active_after=%d" % [mid_flight, at_reset, active])
	_check(mid_flight > 0 and at_reset == 0 and active == 0, "explosion_trail: Reset in mid flight leaves no active slot")
	_finish("explosion_trail")


# explosion_spam <interval_s> <count> <override 0|1> [speed=,temp=,half=,scale=,soot= overrides] [scene, default 0]: one throw per interval of game time at spread range points; override bypasses cooldown and in-flight cap. Stats every 0.5 s.
func _run_explosion_spam() -> void:
	var interval_s := float(_extra[0]) if _extra.size() > 0 else 0.3
	var count := int(_extra[1]) if _extra.size() > 1 else 30
	var override := _extra.size() > 2 and int(_extra[2]) == 1
	var scene_index := int(_extra[4]) if _extra.size() > 4 else 0
	var demo := await _settings_boot()
	demo.set_scene(scene_index)
	for i in 60:
		await process_frame
	demo.set_capture_ui(false)
	var system: ExplosionSystem = demo.explosion
	var solver: FireGpuSolver = system.solver
	if _extra.size() > 3:
		for term in String(_extra[3]).split(","):
			var kv := term.split("=")
			match kv[0]:
				"speed":
					solver.blast_keep_speed_mps = float(kv[1])
				"half":
					solver.blast_soot_half_life_s = float(kv[1])
				"scale":
					solver.tile_keep_scale = float(kv[1])
				"soot":
					solver.blast_soot_keep = float(kv[1])
				"budget":
					solver.tile_budget = int(kv[1])
				"relief":
					solver.blast_relief_max = float(kv[1])
		print("SPAM ablation %s speed=%.2f half=%.2f scale=%.1f soot=%.6f" % [_extra[3], solver.blast_keep_speed_mps, solver.blast_soot_half_life_s, solver.tile_keep_scale, solver.blast_soot_keep])
	var base_stats := solver.get_debug_pool_stats()
	var baseline := int(base_stats.get("resident", 0))
	var center := ExplosionActions.aim_point(demo.camera, Vector2(root.size) * Vector2(0.5, 0.62), 20.0)
	print("SPAM cfg interval=%.2f count=%d override=%d baseline_resident=%d budget=%d cell=%.2f pulse=%.2f max_blasts=%d center=%s time_scale=%.2f" % [
		interval_s, count, int(override), baseline, int(base_stats.get("budget", 0)), solver.cell_size,
		ExplosionScenery.base_charge(scene_index).pulse_duration_s, FireGpuSolver.MAX_BLASTS, center, Engine.time_scale])
	var thrown := 0
	var refused := 0
	var det_box := [0]
	system.detonated.connect(func(_o, _c, _v): det_box[0] += 1)
	var t_s := 0.0
	var next_throw_s := 0.0
	var next_print_s := 0.0
	var last_us := Time.get_ticks_usec()
	var peak_res := 0
	var peak_slots := 0
	var peak_pending := 0
	var slots_full_s := 0.0
	var relief_max := 1.0
	var max_exh := 0
	var last_throw_s := -1.0
	var calm_since_s := -1.0
	var end_s := interval_s * count + 60.0
	while t_s < end_s:
		await process_frame
		var now_us := Time.get_ticks_usec()
		var dt := float(now_us - last_us) / 1e6 * Engine.time_scale
		last_us = now_us
		t_s += dt
		if thrown < count and t_s >= next_throw_s:
			var angle := float(thrown) * 2.399963
			var r := 1.0 + float(thrown % 3)
			var ground := center + Vector3(cos(angle) * r, 0.0, sin(angle) * r) * (1.0 + float(thrown / 3) * 0.3)
			var screen: Vector2 = demo.camera.unproject_position(ground)
			var before: int = demo.projectile_root.get_child_count()
			if override:
				demo.launcher.fire(screen)
			else:
				demo._throw_at(screen)
			if demo.projectile_root.get_child_count() > before:
				thrown += 1
				last_throw_s = t_s
				next_throw_s = t_s + interval_s
			else:
				refused += 1
		var stats := solver.get_debug_pool_stats()
		var res := int(stats.get("resident", 0))
		var free := int(stats.get("free", 0))
		var exh := int(stats.get("exhausted", 0))
		var relief := float(stats.get("relief", 1.0))
		var used := 0
		for s in system._slots:
			if not s.is_empty():
				used += 1
		peak_res = maxi(peak_res, res)
		peak_slots = maxi(peak_slots, used)
		peak_pending = maxi(peak_pending, system.pending_count())
		relief_max = maxf(relief_max, relief)
		max_exh = maxi(max_exh, exh)
		if used >= FireGpuSolver.MAX_BLASTS:
			slots_full_s += dt
		if t_s >= next_print_s:
			var det: int = det_box[0]
			print("SPAM t=%.1f thrown=%d refused=%d det=%d flying=%d resident=%d free=%d relief=%.2f exhausted=%d slots=%d pending=%d" % [
				t_s, thrown, refused, det, demo.launcher.flying_count(), res, free, relief, exh, used, system.pending_count()])
			next_print_s += 0.5
		if thrown >= count and last_throw_s >= 0.0 and used == 0 and system.pending_count() == 0 and res <= baseline + 8:
			if calm_since_s < 0.0:
				calm_since_s = t_s
			elif t_s - calm_since_s > 2.0:
				break
		else:
			calm_since_s = -1.0
	print("SPAM SUMMARY interval=%.2f count=%d override=%d thrown=%d refused=%d detonations=%d peak_resident=%d peak_slots=%d peak_pending=%d slots_full_s=%.2f relief_max=%.2f exhausted=%d last_throw_s=%.1f resident_back_s=%.1f" % [
		interval_s, count, int(override), thrown, refused, det_box[0], peak_res, peak_slots, peak_pending, slots_full_s, relief_max, max_exh, last_throw_s, calm_since_s - last_throw_s])
	demo.queue_free()
	await _boot_frames(2)
	print("SPAM DONE")
	quit(0)


# explosion_k1_shots <out_dir> [speed=,temp=,half=,scale=,soot= overrides]: scene 0, one thrown ball at the spam centre, default framing, PNG 2 s and 5 s after the detonation plus resident count.
func _run_explosion_k1_shots() -> void:
	var out_dir := ProjectSettings.globalize_path(String(_extra[0]))
	DirAccess.make_dir_recursive_absolute(out_dir)
	var demo := await _settings_boot()
	demo.set_scene(0)
	for i in 60:
		await process_frame
	demo.set_capture_ui(false)
	var system: ExplosionSystem = demo.explosion
	var solver: FireGpuSolver = system.solver
	if _extra.size() > 1:
		for term in String(_extra[1]).split(","):
			var kv := term.split("=")
			match kv[0]:
				"speed":
					solver.blast_keep_speed_mps = float(kv[1])
				"half":
					solver.blast_soot_half_life_s = float(kv[1])
				"scale":
					solver.tile_keep_scale = float(kv[1])
				"soot":
					solver.blast_soot_keep = float(kv[1])
				"budget":
					solver.tile_budget = int(kv[1])
				"relief":
					solver.blast_relief_max = float(kv[1])
	var det_box := [-1.0]
	system.detonated.connect(func(_o, _c, _v): det_box[0] = solver.simulation_time)
	demo._throw_at(demo.camera.unproject_position(ExplosionActions.aim_point(demo.camera, Vector2(root.size) * Vector2(0.5, 0.62), 20.0)))
	var times := [2.0, 5.0, 8.0]
	var shot := 0
	while shot < times.size():
		await process_frame
		if det_box[0] >= 0.0 and solver.simulation_time - det_box[0] >= times[shot]:
			var path := "%s/shot_%02d.png" % [out_dir, int(times[shot])]
			root.get_viewport().get_texture().get_image().save_png(path)
			print("K1 SHOT t=%.1f resident=%d path=%s" % [times[shot], int(solver.get_debug_pool_stats().get("resident", 0)), path])
			shot += 1
	demo.queue_free()
	await _boot_frames(2)
	print("K1 SHOTS DONE")
	quit(0)


# explosion_samespot <scene> <interval_s> <count> <clamp_mps|0> <out_dir> [speed=,scale=,soot=,budget=,relief= overrides]: one charge detonated at a single point every interval of solver time; PNGs 0.1, 0.2 and 0.3 s after each detonation from the second on. clamp_mps > 0 overrides the solver clamp at runtime only.
func _run_explosion_samespot() -> void:
	var scene_index := int(_extra[0])
	var interval_s := float(_extra[1])
	var count := int(_extra[2])
	var clamp_mps := float(_extra[3])
	var out_dir := ProjectSettings.globalize_path(String(_extra[4]))
	DirAccess.make_dir_recursive_absolute(out_dir)
	var demo := await _settings_boot()
	demo.set_scene(scene_index)
	for i in 60:
		await process_frame
	demo.set_capture_ui(false)
	var system: ExplosionSystem = demo.explosion
	var solver: FireGpuSolver = system.solver
	if clamp_mps > 0.0:
		solver.blast_velocity_clamp_mps = clamp_mps
	var audit_dir := ""
	var gate := false
	var growth := 0.0
	var top_view := false
	if _extra.size() > 5:
		for term in String(_extra[5]).split(","):
			var kv := term.split("=")
			match kv[0]:
				"growth":
					growth = float(kv[1])
				"top":
					top_view = true
				"speed":
					solver.blast_keep_speed_mps = float(kv[1])
				"scale":
					solver.tile_keep_scale = float(kv[1])
				"soot":
					solver.blast_soot_keep = float(kv[1])
				"budget":
					solver.tile_budget = int(kv[1])
				"relief":
					solver.blast_relief_max = float(kv[1])
				"half":
					solver.blast_soot_half_life_s = float(kv[1])
				"pin":
					RenderingServer.call_on_render_thread(_audit_pin.bind(solver))
				"audit":
					audit_dir = String(kv[1])
				"gate":
					gate = true
	var charge := ExplosionActions.scaled_charge(ExplosionScenery.base_charge(scene_index), 1.0)
	if growth > 0.0:
		charge.growth_ratio = growth
	var origin := ExplosionActions.aim_point(demo.camera, Vector2(root.size) * Vector2(0.5, 0.62), 20.0)
	origin.y = charge.radius_m
	demo.set_capture_fixed_delta(float(system.config.max_substeps_per_frame) / float(system.config.simulation_hz))
	print("SAMESPOT cfg scene=%d interval=%.2f count=%d clamp=%.1f peak_source=%.1f settled_offset=%.3f origin=%s" % [
		scene_index, interval_s, count, solver.blast_velocity_clamp_mps, system.peak_source_mps(system.settled_charge(charge)), system.settled_charge(charge).formation_offset_s, origin])
	var det_times: Array[float] = []
	system.detonated.connect(func(_o, _c, _v): det_times.append(solver.simulation_time))
	var fired := 0
	var next_s := solver.simulation_time
	var shots_done := {}
	var end_s := solver.simulation_time + interval_s * count + 1.0
	var next_print_s := 0.0
	var audit_state := {"resident": {}, "released": {}, "worst_hot": 0, "worst_soot": 0, "sample": 0}
	var audit_frame := 0
	var audit_images := 0
	while solver.simulation_time < end_s:
		await process_frame
		var now := solver.simulation_time
		if fired < count and now >= next_s:
			system.detonate(origin, charge)
			fired += 1
			next_s += interval_s
		for k in det_times.size():
			if k < 1:
				continue
			for delay_s in [0.1, 0.2, 0.3]:
				var key := "%d_%d" % [k, int(delay_s * 10.0)]
				if not shots_done.has(key) and now - det_times[k] >= delay_s:
					shots_done[key] = true
					await RenderingServer.frame_post_draw
					var path := "%s/s%d_det%d_%dms.png" % [out_dir, scene_index, k + 1, int(delay_s * 1000.0)]
					root.get_viewport().get_texture().get_image().save_png(path)
					print("SAMESPOT SHOT det=%d delay=%.1f resident=%d path=%s" % [k + 1, now - det_times[k], int(solver.get_debug_pool_stats().get("resident", 0)), path])
		if top_view and det_times.size() == count and now - det_times[count - 1] >= 0.2:
			top_view = false
			demo.orbit_cam.yaw += 45.0
			demo.orbit_cam.pitch = -60.0
			demo.orbit_cam.min_pitch = -90.0
			await process_frame
			await process_frame
			await RenderingServer.frame_post_draw
			root.get_viewport().get_texture().get_image().save_png("%s/top.png" % out_dir)
		if audit_dir != "" and det_times.size() > 0:
			audit_frame += 1
			if audit_frame % 1 == 0:
				var last_delay := now - det_times[det_times.size() - 1]
				var want_image := det_times.size() == count and (audit_images == 0 and last_delay >= 0.1 or audit_images == 1 and last_delay >= 0.2 or audit_images == 2 and last_delay >= 0.3)
				if want_image:
					audit_images += 1
				await _tile_audit(solver, origin, audit_state, audit_dir, "s%d_det%d_%dms" % [scene_index, det_times.size(), int(last_delay * 1000.0)] if want_image else "", now)
		if now >= next_print_s:
			var stats := solver.get_debug_pool_stats()
			var relief := float(stats.get("relief", 1.0))
			print("SAMESPOT t=%.2f det=%d resident=%d cores=%d free=%d relief=%.2f exhausted=%d" % [now, det_times.size(), int(stats.get("resident", 0)), int(stats.get("cores", 0)), int(stats.get("free", 0)), relief, int(stats.get("exhausted", 0))])
			next_print_s += 0.25
	if audit_dir != "":
		print("SAMESPOT AUDIT worst_hot_face_cells=%d worst_soot_face_cells=%d" % [audit_state.worst_hot, audit_state.worst_soot])
		if gate:
			var faces: int = audit_state.worst_hot + audit_state.worst_soot
			print("%s explosion_faces visible face cells %d" % ["TEST PASS" if faces == 0 and audit_state.sample > 0 else "TEST FAIL", faces])
			demo.queue_free()
			await _boot_frames(2)
			quit(0 if faces == 0 and audit_state.sample > 0 else 1)
			return
	demo.queue_free()
	await _boot_frames(2)
	print("SAMESPOT DONE")
	quit(0)


const AUDIT_HOT_DISPLAY := 0.2
const AUDIT_SOOT_DISPLAY := 0.02
const AUDIT_RELEASE_WINDOW := 40


func _audit_pin(solver: FireGpuSolver) -> void:
	var dims := solver.sim_dims()
	var half := Vector3(dims.x, 0.0, dims.z) * solver.cell_size * 0.5
	var lo := Vector3i((Vector3(-FireGpuSolver.PIN_HALF_XZ, 0.0, -FireGpuSolver.PIN_HALF_XZ) + half) / solver.cell_size) / FireTilePool.TILE
	var hi := Vector3i((Vector3(FireGpuSolver.PIN_HALF_XZ, FireGpuSolver.PIN_HEIGHT, FireGpuSolver.PIN_HALF_XZ) + half) / solver.cell_size) / FireTilePool.TILE
	var vtis := PackedInt32Array()
	for z in range(lo.z, hi.z + 1):
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				vtis.append(FireTilePool.vti_of(Vector3i(x, y, z)))
	solver._pool.bootstrap(vtis, lo, hi)


func _audit_read(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var suffix := "_a" if solver._parity == 0 else "_b"
	out["meta"] = solver._pool.read_slot_meta()
	out["scal"] = rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	out["scal2"] = rd.texture_get_data(solver._tex["scal2" + suffix], 0).to_float32_array()
	out["display"] = rd.texture_get_data(solver._tex["display"], 0)
	out["done"] = true


## Counts visible cells (hot gas, soot) on faces of resident tiles that touch a non-resident tile, split by whether that neighbour was released within the last AUDIT_RELEASE_WINDOW samples; writes a z-slice through [param origin] when [param image_name] is set.
func _tile_audit(solver: FireGpuSolver, origin: Vector3, state: Dictionary, out_dir: String, image_name: String, now_s: float) -> void:
	var read := {}
	RenderingServer.call_on_render_thread(_audit_read.bind(solver, read))
	if not await _fire_parity_wait(read, 20000):
		print("SAMESPOT AUDIT read timeout")
		return
	var pool: FireTilePool = solver._pool
	var cells := pool.atlas_cells()
	var meta: PackedInt32Array = read.meta
	var scal: PackedFloat32Array = read.scal
	var scal2: PackedFloat32Array = read.scal2
	var display: PackedByteArray = read.display
	var resident := {}
	for slot in meta.size() / 4:
		if meta[slot * 4 + 2] == 1:
			resident[meta[slot * 4]] = slot
	var prev: Dictionary = state.resident
	var released: Dictionary = state.released
	var sample: int = int(state.get("sample", 0)) + 1
	state["sample"] = sample
	for vti in prev:
		if not resident.has(vti):
			released[vti] = sample
	for vti in resident:
		released.erase(vti)
	state.resident = resident
	var tile := FireTilePool.TILE
	var amb := solver.ambient_temperature
	var pool_stats := solver.get_debug_pool_stats()
	var relief := float(pool_stats.get("relief", 1.0))
	var hot := [0, 0]
	var soot := [0, 0]
	var dirs := [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]
	for vti in resident:
		var vt := FireTilePool.vt_of(vti)
		var org := pool.atlas_origin(resident[vti])
		for d in dirs:
			var nvt: Vector3i = vt + d
			if nvt.y < 0 or resident.has(FireTilePool.vti_of(nvt)):
				continue
			var recent: int = 0 if released.has(FireTilePool.vti_of(nvt)) and sample - int(released[FireTilePool.vti_of(nvt)]) <= AUDIT_RELEASE_WINDOW else 1
			for a in tile:
				for b in tile:
					var l := Vector3i(a, b, 0)
					if d.x != 0:
						l = Vector3i(0 if d.x < 0 else tile - 1, a, b)
					elif d.y != 0:
						l = Vector3i(a, 0 if d.y < 0 else tile - 1, b)
					else:
						l = Vector3i(a, b, 0 if d.z < 0 else tile - 1)
					var c := org + l
					var idx := (c.z * cells.y + c.y) * cells.x + c.x
					if display.decode_half(idx * 8) > AUDIT_HOT_DISPLAY:
						hot[recent] += 1
					if display.decode_half(idx * 8 + 2) > AUDIT_SOOT_DISPLAY:
						soot[recent] += 1
	state.worst_hot = maxi(state.worst_hot, hot[0] + hot[1])
	state.worst_soot = maxi(state.worst_soot, soot[0] + soot[1])
	if hot[0] + hot[1] + soot[0] + soot[1] > 0 or image_name != "":
		print("SAMESPOT AUDIT t=%.2f relief=%.1f resident=%d released_recent=%d hot_face_cells(after_release=%d other=%d) soot_face_cells(after_release=%d other=%d)" % [now_s, relief, resident.size(), released.size(), hot[0], hot[1], soot[0], soot[1]])
	if image_name != "":
		_audit_image(solver, origin, resident, released, scal, scal2, out_dir + "/" + image_name + "_tiles.png")


func _audit_image(solver: FireGpuSolver, origin: Vector3, resident: Dictionary, released: Dictionary, scal: PackedFloat32Array, scal2: PackedFloat32Array, path: String) -> void:
	var pool: FireTilePool = solver._pool
	var cells := pool.atlas_cells()
	var dims := solver.sim_dims()
	var tile := FireTilePool.TILE
	var half := Vector3(dims.x, 0.0, dims.z) * solver.cell_size * 0.5
	var oc := Vector3i((origin + half) / solver.cell_size)
	var ovt := oc / tile
	var radius := 10
	var rows := 16
	var scale := 4
	var width := (2 * radius + 1) * tile
	var height := rows * tile
	var image := Image.create(width * scale, height * scale, false, Image.FORMAT_RGB8)
	var amb := solver.ambient_temperature
	for ty in rows:
		for tx in range(-radius, radius + 1):
			var vt := Vector3i(ovt.x + tx, ty, ovt.z)
			var vti := FireTilePool.vti_of(vt)
			var bg := Color(0.0, 0.0, 0.0)
			var org := Vector3i.ZERO
			var live := resident.has(vti)
			if live:
				bg = Color(0.14, 0.14, 0.14)
				org = pool.atlas_origin(resident[vti])
			elif released.has(vti):
				bg = Color(0.0, 0.3, 0.0)
			for ly in tile:
				for lx in tile:
					var col := bg
					if live:
						var c := org + Vector3i(lx, ly, oc.z % tile)
						var idx := (c.z * cells.y + c.y) * cells.x + c.x
						col.r = clampf(col.r + (scal[idx * 4] - amb) / 1500.0, 0.0, 1.0)
						col.g = clampf(col.g + (scal[idx * 4] - amb) / 3000.0, 0.0, 1.0)
						col.b = clampf(col.b + scal2[idx * 4 + 1] * 2.0, 0.0, 1.0)
					var px := ((tx + radius) * tile + lx) * scale
					var py := (height - 1 - (ty * tile + ly)) * scale
					for oy in scale:
						for ox in scale:
							var edge := (lx == 0 or ly == 0) and ox == 0 and oy == 0
							image.set_pixel(px + ox, py + oy, Color(0.5, 0.5, 0.5) if edge and live else col)
	image.save_png(path)
	print("SAMESPOT AUDIT image=%s origin_vt=%s" % [path, ovt])


# explosion_faces: 16 charges 0.15 s apart on one spot, scene 0; fails when the display still shows hot gas or soot on a face of a resident tile with no tile behind it, which is the cut the explosion clip report shows.
func _run_explosion_faces() -> void:
	_extra = PackedStringArray(["0", "0.15", "16", "0", "res://tmp/probe_faces", "audit=res://tmp/probe_faces,gate=1"])
	await _run_explosion_samespot()


# explosion_leak <step,...>: boots the demo, runs the steps (scene0|scene1|scene2|next|throw|detonate|barrels|reset|wait), frees it and quits; run with --verbose to list leaked objects at exit.
func _run_explosion_leak() -> void:
	var steps := String(_extra[0]).split(",") if _extra.size() > 0 else PackedStringArray()
	var demo := await _settings_boot()
	for step in steps:
		match step:
			"scene0", "scene1", "scene2":
				demo.set_scene(int(step.right(1)))
			"next":
				demo.next_scene()
			"throw":
				demo.launcher.fire(Vector2(root.size) * Vector2(0.5, 0.62))
			"detonate":
				demo.detonate_scene()
			"barrels":
				demo.add_barrels()
			"reset":
				demo.reset_simulation()
		for i in 90:
			await process_frame
		print("LEAK step=%s scene=%d" % [step, demo.scene_index])
	if _extra.size() > 1 and String(_extra[1]) == "keep":
		print("LEAK DONE")
		quit(0)
		return
	demo.queue_free()
	await _boot_frames(5)
	print("LEAK DONE")
	quit(0)


const LIGHT_OUT_DIR := "res://tmp/visual_plan/lot1a"
const LIGHT_RUN_S := 30.0
const LIGHT_SETTLE_S := 15.0
const LIGHT_MEAN_S := 20.0


# explosion_light [scene|campfire] [tag]: the fire light driven for LIGHT_RUN_S after a detonation in [scene], one CSV row per fixed step.
# campfire: mean light energy of the established fire demo, wood mode then gas mode.
func _run_explosion_light() -> void:
	var mode := String(_extra[0]) if _extra.size() > 0 else "0"
	var tag := String(_extra[1]) if _extra.size() > 1 else "run"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LIGHT_OUT_DIR))
	if mode == "campfire":
		await _light_campfire(tag)
	else:
		await _light_blast(int(mode), tag)
	_finish("explosion_light")


func _light_blast(scene_index: int, tag: String) -> void:
	var demo := await _settings_boot()
	var dt := 1.0 / 30.0 if scene_index == ExplosionMenu.SCENE_MUSHROOM else 1.0 / 60.0
	demo.set_capture_scene(scene_index)
	demo.set_capture_fixed_delta(dt)
	demo.set_frozen(true)
	# The probe feeds the presentation itself, so the smoothing runs on simulated time.
	demo.set_process(false)
	for i in 3:
		await process_frame
	var origins: Array[Vector3] = []
	demo.explosion.detonated.connect(func(origin: Vector3, _charge: ExplosionCharge, _carry: Vector3) -> void:
		origins.append(origin))
	demo.set_frozen(false)
	var csv := FileAccess.open("%s/light_s%d_%s.csv" % [LIGHT_OUT_DIR, scene_index, tag], FileAccess.WRITE)
	csv.store_line("t_s,energy,light_y_m,max_temperature_k,light_power")
	var energies := PackedFloat64Array()
	var heights := PackedFloat64Array()
	var last_flame := -1
	var peak := 0.0
	var peak_power := 0.0
	for i in roundi(LIGHT_RUN_S / dt):
		await process_frame
		var stats: Dictionary = demo.explosion.solver.get_stats()
		demo.presentation.update_effects(stats, dt)
		var energy: float = demo.fire_light.light_energy
		var height: float = demo.fire_light.global_position.y
		var power := float(stats.get("light_power", 0.0))
		energies.append(energy)
		heights.append(height)
		peak = maxf(peak, energy)
		peak_power = maxf(peak_power, power)
		if stats["max_temperature"] > FireGpuSolver.DRAPER_POINT_K:
			last_flame = i
		csv.store_line("%.4f,%.5f,%.3f,%.0f,%s" % [float(i + 1) * dt, energy, height, stats["max_temperature"], String.num_scientific(power)])
	csv.close()
	var origin_y := origins[0].y if not origins.is_empty() else 0.0
	var after := 0.0
	var from := last_flame + roundi(1.0 / dt)
	for i in range(maxi(from, 0), energies.size()):
		after = maxf(after, energies[i])
	var rise := 0.0
	for i in energies.size():
		if energies[i] > 0.1 * peak:
			rise = maxf(rise, heights[i] - origin_y)
	print("EXPLOSION LIGHT scene=%d peak_energy=%.3f peak_light_power=%s flames_end_s=%.2f energy_1s_after=%.4f (%.2f %% of peak) origin_y=%.2f rise_m=%.2f end_energy=%.4f" % [
		scene_index, peak, String.num_scientific(peak_power), float(last_flame + 1) * dt, after, 100.0 * after / maxf(peak, 1e-9), origin_y, rise, energies[-1]])
	if scene_index != 0:
		return
	_check(last_flame >= 0 and from < energies.size(), "explosion_light: the flames end at least 1 s before the run does")
	_check(peak > 0.0 and after < 0.01 * peak, "explosion_light: one second after the flames the light is under 1 %% of its peak (%.2f %%)" % (100.0 * after / maxf(peak, 1e-9)))
	_check(rise >= 1.0, "explosion_light: the light rises at least 1 m while above 10 %% of its peak (%.2f m)" % rise)
	await _light_emptied_pool(demo, dt)


# A pool that frees every tile at once leaves no workgroup to rewrite the stats: the light must still go out.
func _light_emptied_pool(demo: Node, dt: float) -> void:
	var solver: FireGpuSolver = demo.explosion.solver
	demo.detonate_scene()
	for i in roundi(0.5 / dt):
		await process_frame
	var burning := float(solver.get_stats()["light_power"])
	solver.tile_keep_scale = 1e9
	for i in roundi(1.5 / dt):
		await process_frame
	var stats := solver.get_stats()
	var resident := int(solver.get_debug_pool_stats().get("resident", -1))
	print("EXPLOSION LIGHT emptied pool burning=%.4f after=%.4f max_temperature=%.0f resident=%d" % [
		burning, stats["light_power"], stats["max_temperature"], resident])
	_check(burning > 0.0 and resident == 0, "explosion_light: the emptied pool case ran")
	_check(stats["light_power"] == 0.0 and stats["max_temperature"] == 0.0, "explosion_light: no stale glow once the pool is empty")


func _light_campfire(tag: String) -> void:
	root.size = Vector2i(1280, 720)
	var demo: Node = (load("res://scenes/fire_demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	var deadline := Time.get_ticks_msec() + 60000
	while not demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(demo.capture_ready(), "explosion_light: fire demo did not initialise")
	if not demo.capture_ready():
		return
	var dt := 1.0 / 60.0
	demo.set_capture_fixed_delta(dt)
	for gas: bool in [false, true]:
		if gas:
			demo.set_fuel_mode(true)
		for i in roundi(LIGHT_SETTLE_S / dt):
			await process_frame
		var energy_sum := 0.0
		var energy_max := 0.0
		var power_sum := 0.0
		var count := roundi(LIGHT_MEAN_S / dt)
		for i in count:
			await process_frame
			var energy: float = demo.fire_light.light_energy
			energy_sum += energy
			energy_max = maxf(energy_max, energy)
			power_sum += float(demo.solver.get_stats().get("light_power", 0.0))
		print("EXPLOSION LIGHT %s %s mean_energy=%.3f max_energy=%.3f mean_light_power=%s" % [
			tag, "gas" if gas else "wood", energy_sum / count, energy_max, String.num_scientific(power_sum / count)])


# blast_radiation: the radiation stages and the temperature update alone, on a sphere written into a resident box of
# still tiles. No advection, combustion or topology pass runs, so only radiation (and the molecular conduction
# of fire_diffusion) moves the temperature. The reference is the shipped law: a solver without FIRE_BLAST.
const RAD_OUT_DIR := "res://tmp/visual_plan/lot2"
const RAD_CENTRE := Vector3(0.0, 3.3, 0.0)
const RAD_HZ := 60
const RAD_CELL_M := 0.15
const RAD_SOOT_ABSORPTION_PER_M := 4.5


func _run_blast_radiation() -> void:
	await _boot_frames(2)
	var dir := ProjectSettings.globalize_path(RAD_OUT_DIR)
	DirAccess.make_dir_recursive_absolute(dir)

	# a. soot-free sphere against the shipped law.
	var clear := {radius_m = 0.5, temperature_k = 2000.0, soot = 0.0}
	var new_a := await _rad_case(true, 1.0, clear, 30, 3, 0.0)
	var old_a := await _rad_case(false, 1.0, clear, 30, 3, 0.0)
	var csv := FileAccess.open(dir + "/rad_a.csv", FileAccess.WRITE)
	csv.store_line("t_s,centre_new_k,centre_old_k")
	var worst := 0.0
	for i in mini(new_a.size(), old_a.size()):
		var diff: float = absf(new_a[i].centre - old_a[i].centre) / old_a[i].centre
		worst = maxf(worst, diff)
		csv.store_line("%.4f,%.2f,%.2f" % [new_a[i].t, new_a[i].centre, old_a[i].centre])
	csv.close()
	print("BLAST_RADIATION a t=%.2f centre_new=%.1f centre_old=%.1f worst_diff=%.3f%%" % [
		new_a[-1].t, new_a[-1].centre, old_a[-1].centre, 100.0 * worst])
	_check(worst < 0.02 and old_a[-1].centre < 1900.0, "blast_radiation a: soot-free centre within 2 %% of the shipped law (%.3f %%)" % (100.0 * worst))

	# b. clean air 1 m outside a hot sooty ball.
	var ball := {radius_m = 1.5, temperature_k = 2400.0, soot = 0.9}
	var run_b := await _rad_case(true, 1.0, ball, 60, 6, 0.0)
	var air_max := 0.0
	for row in run_b:
		air_max = maxf(air_max, row.air_max - 300.0)
	print("BLAST_RADIATION b air_1m_max_rise=%.3f K skin_end=%.0f" % [air_max, run_b[-1].skin])
	_check(air_max < 5.0 and run_b[-1].skin < 1800.0, "blast_radiation b: clean air 1 m out stays within 5 K (%.3f K)" % air_max)

	# c. sooty sphere: core against skin. d. G stays in its bounds.
	var big := {radius_m = 3.0, temperature_k = 2400.0, soot = 0.9}
	var run_c := await _rad_case(true, 1.0, big, 360, 6, 1000.0)
	_rad_csv(dir + "/rad_c_new.csv", run_c)
	var loss_new := _rad_core_loss("new", run_c)
	# A converged 1D P-1 solve of this sphere loses 33 % at this cell size; without trapping it is 58 %.
	_check(loss_new >= 0.0 and loss_new < 0.40, "blast_radiation c: core lost under 40 %% when the skin passed 1000 K (%.1f %%)" % (100.0 * loss_new))
	for eps: float in [1.0, 3.5]:
		var run_old := await _rad_case(false, eps, big, 360, 6, 1000.0)
		_rad_csv(dir + "/rad_c_old_eps%.1f.csv" % eps, run_old)
		var loss_old := _rad_core_loss("old eps=%.1f" % eps, run_old)
		_check(loss_old > 0.40, "blast_radiation c: the old cooling fails the core criterion (%.1f %%)" % (100.0 * loss_old))
	var bad := 0
	var g_lo := INF
	var g_hi := 0.0
	for run: Array in [new_a, run_b, run_c]:
		for row in run:
			bad += int(row.bad)
			g_lo = minf(g_lo, row.g_min)
			g_hi = maxf(g_hi, row.g_max)
	var ambient_g := 4.0 * FireGpuSolver.SIGMA_SB * pow(300.0, 4.0)
	var top_g := 4.0 * FireGpuSolver.SIGMA_SB * pow(2400.0, 4.0)
	print("BLAST_RADIATION d g_min=%.1f g_max=%.1f bounds=[%.1f, %.1f] nonfinite=%d" % [g_lo, g_hi, ambient_g, top_g, bad])
	_check(bad == 0 and g_lo >= ambient_g * 0.9999 and g_hi <= top_g * 1.0001, "blast_radiation d: G finite and within [ambient, max emission]")
	_finish("blast_radiation")


## Core loss share at the first sample whose skin is under 1000 K, -1 when the skin never gets there.
func _rad_core_loss(label: String, rows: Array) -> float:
	for row in rows:
		if row.skin < 1000.0:
			var loss := 1.0 - float(row.centre) / 2400.0
			print("BLAST_RADIATION c %s skin<1000 at t=%.2f skin=%.0f core=%.0f loss=%.1f%%" % [label, row.t, row.skin, row.centre, 100.0 * loss])
			return loss
	print("BLAST_RADIATION c %s skin never under 1000: skin=%.0f core=%.0f t=%.2f" % [label, rows[-1].skin, rows[-1].centre, rows[-1].t])
	return -1.0


func _rad_csv(path: String, rows: Array) -> void:
	var csv := FileAccess.open(path, FileAccess.WRITE)
	csv.store_line("t_s,centre_k,skin_k,half_radius_k,air_1m_max_k,g_min,g_max")
	for row in rows:
		csv.store_line("%.4f,%.1f,%.1f,%.1f,%.2f,%.1f,%.1f" % [row.t, row.centre, row.skin, row.half, row.air_max, row.g_min, row.g_max])
	csv.close()


## One solver, one sphere, [param samples] samples of [param steps] substeps; stops early once the skin is under [param stop_skin_k].
func _rad_case(blast: bool, emissivity: float, sphere: Dictionary, samples: int, steps: int, stop_skin_k: float) -> Array:
	var solver := FireGpuSolver.new()
	solver.blast_enabled = blast
	solver.cell_size = RAD_CELL_M
	solver.set_simulation_hz(RAD_HZ)
	solver.radiation_coefficient = emissivity
	solver.blast_soot_absorption_per_m = RAD_SOOT_ABSORPTION_PER_M
	RenderingServer.call_on_render_thread(solver.init_render)
	var deadline := Time.get_ticks_msec() + 60000
	while not solver.initialized and Time.get_ticks_msec() < deadline:
		await process_frame
	var rows: Array = []
	if not solver.initialized:
		_check(false, "blast_radiation: solver not initialized")
		return rows
	var state := {}
	var out := {}
	RenderingServer.call_on_render_thread(_rad_setup.bind(solver, sphere, state, out))
	await _fire_parity_wait(out, 60000)
	for i in samples:
		var sample := {}
		RenderingServer.call_on_render_thread(_rad_step.bind(solver, sphere, state, steps, sample))
		if not await _fire_parity_wait(sample, 60000):
			_check(false, "blast_radiation: readback timed out")
			break
		sample.t = float((i + 1) * steps) / RAD_HZ
		rows.append(sample)
		if stop_skin_k > 0.0 and sample.skin < stop_skin_k:
			break
		await process_frame
	var freed := {}
	RenderingServer.call_on_render_thread(func():
		solver.free_render()
		freed["done"] = true)
	await _fire_parity_wait(freed, 10000)
	return rows


func _rad_setup(solver: FireGpuSolver, sphere: Dictionary, state: Dictionary, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	# One topology pass: the bootstrap leaves the active list the stages are dispatched over empty.
	solver.prepare_topology_render()
	var indir := rd.texture_get_data(pool._tex["indir"], 0).to_int32_array()
	var cells := pool.atlas_cells()
	var dims := solver.sim_dims()
	var h := solver.cell_size
	var half := Vector3(dims.x, 0.0, dims.z) * h * 0.5
	var ambient_g := 4.0 * FireGpuSolver.SIGMA_SB * pow(300.0, 4.0)
	var scal := PackedFloat32Array()
	var scal2 := PackedFloat32Array()
	var incident := PackedFloat32Array()
	var total := cells.x * cells.y * cells.z
	scal.resize(total * 4)
	scal2.resize(total * 4)
	incident.resize(total)
	incident.fill(ambient_g)
	for i in total:
		scal[i * 4] = 300.0
		scal[i * 4 + 2] = FireGpuSolver.Y_O2_AIR
	var centre_idx := -1
	var centre_d := INF
	var skin := PackedInt32Array()
	var half_shell := PackedInt32Array()
	var air := PackedInt32Array()
	var all := PackedInt32Array()
	var radius: float = sphere.radius_m
	for vti in indir.size():
		if indir[vti] < 0:
			continue
		var vt := FireTilePool.vt_of(vti)
		var origin := pool.atlas_origin(indir[vti])
		for lz in FireTilePool.TILE:
			for ly in FireTilePool.TILE:
				for lx in FireTilePool.TILE:
					var idx := ((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x + lx
					var p := (Vector3(vt * FireTilePool.TILE + Vector3i(lx, ly, lz)) + Vector3.ONE * 0.5) * h - half
					var d := p.distance_to(RAD_CENTRE)
					all.append(idx)
					if d < centre_d:
						centre_d = d
						centre_idx = idx
					if d <= radius:
						scal[idx * 4] = sphere.temperature_k
						scal2[idx * 4 + 1] = sphere.soot
						# What fire_inject seeds.
						if solver.blast_enabled:
							incident[idx] = maxf(ambient_g, minf(sphere.soot, 1.0) * 4.0 * FireGpuSolver.SIGMA_SB * pow(sphere.temperature_k, 4.0))
						if d > radius - h:
							skin.append(idx)
						elif absf(d - 0.5 * radius) < 0.5 * h:
							half_shell.append(idx)
					elif absf(d - (radius + 1.0)) < 0.5 * h:
						air.append(idx)
	var suffix := "_a" if solver._parity == 0 else "_b"
	rd.texture_update(solver._tex["scal" + suffix], 0, scal.to_byte_array())
	rd.texture_update(solver._tex["scal2" + suffix], 0, scal2.to_byte_array())
	if solver.blast_enabled:
		rd.texture_update(solver._tex["rad_g"], 0, incident.to_byte_array())
	state.merge({centre = centre_idx, skin = skin, half = half_shell, air = air, all = all})
	out["done"] = true


func _rad_step(solver: FireGpuSolver, sphere: Dictionary, state: Dictionary, steps: int, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	solver._upload_config()
	var cl := rd.compute_list_begin()
	var pc := solver._push_constant(0, Vector3.ZERO, 1.0, 0.0)
	for i in steps:
		if solver.blast_enabled:
			solver._dispatch_radiation(cl, solver._parity, pc)
		solver._dispatch(cl, "diffusion", solver._parity, pc)
		solver._parity = 1 - solver._parity
	rd.compute_list_end()
	var suffix := "_a" if solver._parity == 0 else "_b"
	var scal := rd.texture_get_data(solver._tex["scal" + suffix], 0).to_float32_array()
	var bad := 0
	var g_min := INF
	var g_max := 0.0
	if solver.blast_enabled:
		var incident := rd.texture_get_data(solver._tex["rad_g"], 0).to_float32_array()
		for idx: int in state.all:
			if not is_finite(incident[idx]) or not is_finite(scal[idx * 4]):
				bad += 1
				continue
			g_min = minf(g_min, incident[idx])
			g_max = maxf(g_max, incident[idx])
	out.bad = bad
	out.g_min = g_min
	out.g_max = g_max
	out.centre = scal[state.centre * 4]
	for key: String in ["skin", "half", "air"]:
		var sum := 0.0
		var top := 0.0
		for idx: int in state[key]:
			sum += scal[idx * 4]
			top = maxf(top, scal[idx * 4])
		out[key] = sum / maxf(float(state[key].size()), 1.0)
		out[key + "_max"] = top
	out["done"] = true


# fire_slab
const FIRE_SLAB_INCLUDE := "res://shaders/fire/fire_volume.gdshaderinc"
const SLAB_CELL_M := 0.15
const SLAB_CELLS := 14
const SLAB_STEP_CELLS := [0.5, 1.0, 2.0]
const SLAB_TOLERANCE := 0.02


## A homogeneous cold smoke slab, then a steam slab, marched by the shared accumulate(): radiance and
## transmittance must not depend on the step and must match J / sigma (1 - exp(-sigma L)).
## include=res://... swaps the file under test.
func _run_fire_slab() -> void:
	var include := FIRE_SLAB_INCLUDE
	for arg in _extra:
		if arg.begins_with("include="):
			include = arg.trim_prefix("include=")
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, cull_disabled;
#include "%s"
uniform vec4 slab_sample;
uniform float slab_step_m;
uniform int slab_steps;

void fragment() {
	vec3 col = vec3(0.0);
	float trans = 1.0;
	float blue;
	for (int i = 0; i < slab_steps; i++) {
		accumulate(slab_sample, vec3(0.0), vec3(0.0), 1.0, slab_step_m, 0.0, vec4(0.0), vec4(0.0), 1.0,
			1.0, 1.0, 1.0, 0.0, col, trans, blue);
	}
	ALBEDO = UV.x < 0.5 ? col : vec3(trans);
}
""" % include
	var ambient := Vector3(0.1, 0.1, 0.1)
	var sun_rgb := Vector3(1.0, 0.9, 0.8)
	var albedo := Vector3(0.25, 0.24, 0.23)
	var soot := 0.6
	var absorption_per_m := 4.5
	var marker := 0.1
	var steam_strength := 6.0
	var steam_absorption := 4.0
	var material := ShaderMaterial.new()
	material.shader = shader
	var values := {
		smoke_ambient_rgb = ambient, sun_rgb = sun_rgb, smoke_albedo = albedo, fire_light_rgb = Vector3.ZERO,
		smoke_absorption = absorption_per_m, steam_strength = steam_strength, steam_absorption = steam_absorption,
		billow_mode = 0, noise_detail = 0.0, cold_detail = 0.0,
		glow_visible_from_k = 700.0, glow_visible_full_k = 800.0,
	}
	for key: String in values:
		material.set_shader_parameter(key, values[key])
	var view := SubViewport.new()
	view.size = Vector2i(64, 32)
	view.own_world_3d = true
	view.use_hdr_2d = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 1.0
	camera.position = Vector3(0.0, 0.0, 2.0)
	view.add_child(camera)
	camera.make_current()
	var quad := MeshInstance3D.new()
	var mesh := QuadMesh.new()
	mesh.size = Vector2(2.0, 1.0)
	mesh.material = material
	quad.mesh = mesh
	view.add_child(quad)
	var weights := Vector3(0.2126, 0.7152, 0.0722)
	var slabs := [
		{name = "smoke", sample = Vector4(0.0, soot, 0.0, 0.0), sigma = soot * absorption_per_m,
			source = (ambient + albedo * sun_rgb) * soot},
		{name = "steam", sample = Vector4(0.0, 0.0, 0.0, marker), sigma = marker * steam_strength * steam_absorption,
			source = Vector3(0.85, 0.88, 0.92) * marker * steam_strength},
	]
	for slab: Dictionary in slabs:
		var length_m := SLAB_CELLS * SLAB_CELL_M
		var expected_trans := exp(-slab.sigma * length_m)
		var expected_lum: float = slab.source.dot(weights) / slab.sigma * (1.0 - expected_trans)
		var lums: Array[float] = []
		var transmittances: Array[float] = []
		for step_cells: float in SLAB_STEP_CELLS:
			material.set_shader_parameter("slab_sample", slab.sample)
			material.set_shader_parameter("slab_step_m", step_cells * SLAB_CELL_M)
			material.set_shader_parameter("slab_steps", roundi(SLAB_CELLS / step_cells))
			await _boot_frames(3)
			await RenderingServer.frame_post_draw
			var image := view.get_texture().get_image()
			var radiance := image.get_pixel(16, 16)
			var lum := Vector3(radiance.r, radiance.g, radiance.b).dot(weights)
			var trans := image.get_pixel(48, 16).g
			lums.append(lum)
			transmittances.append(trans)
			print("FIRE_SLAB %s step_cells=%.1f luminance=%.5f expected=%.5f ratio=%.4f transmittance=%.6f expected=%.6f ratio=%.4f" % [
				slab.name, step_cells, lum, expected_lum, lum / expected_lum, trans, expected_trans, trans / expected_trans])
			_check(absf(lum / expected_lum - 1.0) <= SLAB_TOLERANCE,
				"fire_slab: %s luminance at step %.1f is %.4f of the closed form" % [slab.name, step_cells, lum / expected_lum])
			_check(absf(trans / expected_trans - 1.0) <= SLAB_TOLERANCE,
				"fire_slab: %s transmittance at step %.1f is %.4f of the closed form" % [slab.name, step_cells, trans / expected_trans])
		_check(lums.max() / lums.min() - 1.0 <= SLAB_TOLERANCE and transmittances.max() / transmittances.min() - 1.0 <= SLAB_TOLERANCE,
			"fire_slab: %s depends on the step (luminance %.4f, transmittance %.4f max/min)" % [
				slab.name, lums.max() / lums.min(), transmittances.max() / transmittances.min()])
	_finish("fire_slab")
