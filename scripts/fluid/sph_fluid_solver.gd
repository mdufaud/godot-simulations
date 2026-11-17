class_name SphFluidSolver
extends RefCounted
## GPU SPH after SebLague's fluid simulation: force-based double-density
## relaxation (Clavet et al. 2005's density and near-density pressures with
## spiky kernels), sub-stepped symplectic Euler on predicted positions. The
## materials add published models on top:
## - viscosity: XSPH (Monaghan 1989), integrated exactly over each sub-step; the
##   viscous materials relax by increment toward the neighbour mean, with
##   no-slip boundary viscosity (after Akinci et al. 2012);
## - Light Paste and Prismatic Slime: Bingham yield stress with Papanastasiou
##   regularisation, solved implicitly (Jacobi sweeps, Picard on the strain rate);
## - Water + Oil: a two-phase mixture, with per-particle mass from the oil
##   fraction (Solenthaler & Pajarola 2008) and sub-particle drift
##   (Ren et al. 2014);
## - cohesion: Akinci et al. 2013; foam: Ihmsen et al. 2012 diffuse particles.
## Look models without a physical reference, kept as such: honey's stretch
## term, the gel's rest springs, the astral and slime stress parameters, and
## lava's heat, crust and bed drag.
## It uses a dense counting-sort grid, a Texture2DRD position buffer and GPU
## profiling. Particle velocity is reordered with position and preserved
## between frames.

const SHADER_DIR := "res://shaders/sph/"
const SHARED_GRID_DIR := "res://shaders/fluid/"
const GRID_STAGES := ["grid_clear", "grid_scan", "grid_scan_blocks", "grid_add_back"]
const STAGES: Array[String] = [
	"grid_clear", "grid_scan", "grid_scan_blocks", "grid_add_back", "grid_scatter",
	"sph_vel_snap", "sph_external", "sph_density", "sph_pressure", "sph_viscosity",
	"sph_vel_star", "sph_yield_iter",
	"sph_emit", "foam_prepare", "foam_update", "foam_compact",
]
## Stages compiled from another stage's source with a define prepended.
const STAGE_VARIANTS := {"sph_yield_iter": ["sph_viscosity", "#define YIELD_ITERATION\n"]}
## Jacobi sweeps per sub-step of the implicit yield-stress viscosity solve. The
## velocity carries over between sub-steps, so the solve is warm-started.
const YIELD_SWEEPS := 12
const WG := 256
const MATERIAL_SPECTRAL_GEL := 6
const FOAM_UBO_SIZE := 112
const PLANET_UBO_SIZE := 48
const MAX_SCENE_OBSTACLES := 14
const SCENE_UBO_SIZE := 1264

# Tuning defaults; _configure_solver() restores them on every material/scene
# switch so a preset change cannot inherit the previous liquid's slider state.
const DEFAULT_PRESSURE_MULT := 180.0
const DEFAULT_NEAR_PRESSURE_MULT := 12.0
const DEFAULT_SUBSTEPS := 3

var config: FluidConfig = FluidConfig.new()
var particle_count := 65536
## How many of those slots are live. Buffers are always allocated at
## particle_count; the kernels only ever see the first `active_count`, so a demo
## can start empty and fill up as fluid is poured in. -1 means "all of them".
var active_count := -1
var grid_dims := Vector3i(64, 64, 64)
var grid_origin := Vector3(-8.0, 0.0, -8.0)
var cell_size := 0.25
var h := 0.25
var spacing := 0.12
var gravity := Vector3(0.0, -9.8, 0.0)
var pressure_mult := DEFAULT_PRESSURE_MULT
var near_pressure_mult := DEFAULT_NEAR_PRESSURE_MULT
var viscosity_strength := 0.14
var extension_strength := 0.0
var yield_stress := 0.0
## Two-phase oil: mixture-model drift relaxation time (s), see FluidMaterial.
var drift_relaxation_s := 0.0
var material_density_kg_m3 := 1000.0
# Derived kernel constants from FluidMaterial; packed into the SceneParams
# block (density, stiffness, inflation) and the push constant (cohesion scale).
var stiffness_scale := 1.0
var cohesion_kernel_scale := 1.0
var collision_inflation := 0.14
var freeze_heat := 0.0
# Akinci-style cohesion multiplier. 0 disables the term entirely (no kernel
# work in the pressure pass); see sph_cohesion_k in sph_common.comp.
var cohesion_strength := 0.0
var collision_damping := 0.15
## FluidSystem.FluidKind value (0 water, 1 lava, 2 mercury, 3 honey, 4 oil).
## Plain int on purpose: the solver must not depend on FluidSystem.
var material := 0
## FluidSystem.Scenario value for the loaded tank (0 pool, 1 cascade, 2 basin);
## the shaders use it for the cascade's soft chute walls.
var scene_id := 0
var substeps := DEFAULT_SUBSTEPS
var hash_grid_enabled := false
var hash_grid_load_factor := 2.0
var adaptive_substeps := false
var min_substeps := 12
var max_substeps := 16
var stability_speed := 0.0
var last_substeps := 0
## Particles whose velocity.w is 0 are inert: parked in a far cell, no neighbour work.
var skip_dead_particles := false
## Drops the pressure pass when pressure, near pressure and cohesion are all 0 and
## runs the airborne drag in the density pass instead, which then only counts
## neighbours up to the drag threshold: densities are not computed. Water, no foam.
var fuse_airborne_drag := false
## Hash grid only: neighbour loops read at most 64 particles per cell.
var cap_bucket_neighbours := false

var tex_width := 256

# White particles (foam / spray / bubbles). Spawning is driven by the trapped-air
# metric computed in the pressure pass, so it is part of this solver rather than
# a standalone pass. Values come from SebLague's "Fluid ScreenSpace 2" scene (his
# C# field defaults are NOT what he ships with). Only the trapped-air threshold is
# ours: measured here, that metric peaks around 32 and sits at 10 for the 99th
# percentile, so his 15 gates all but a handful of particles out.
var foam_enabled := false
var foam_tex_width := 1024
var foam_spawn_rate := 120.0
# SebLague budgets 2.5 white particles per fluid particle (1.024M against 411k in
# "Fluid ScreenSpace 2"). Foam only reads as froth when sprites overlap into a
# sheet, and that needs the pool to outnumber the fluid several times over. At the
# default 65k particles this is ~164k slots, i.e. 10 MB of buffers.
var foam_budget_ratio := 2.5
# Spawning is held off entirely for the first `fade_start` seconds and then eased
# in over `fade_time`, squared (SebLague: spawnRateFadeStartTime / InTime). The
# initial drop is the most violent event the sim ever sees, and without this gate
# it alone produces more foam than the whole rest of the run.
var foam_spawn_fade_start := 0.2
var foam_spawn_fade_time := 0.35
var foam_trapped_min := 3.0
var foam_trapped_max := 25.0
var foam_ke_min := 15.0
var foam_ke_max := 30.0
var foam_life_min := 5.0
var foam_life_max := 15.0
# Remaining lifetime at which a particle starts shrinking away.
var foam_dissolve_time := 3.0
var foam_spawn_radius_scale := 1.0
# Surface gate: only particles below this fraction of rest density spawn foam
# (0 disables). Interior particles carry full kernel support, so their trapped-air
# comes from wall shear or bulk turbulence rather than free-surface churn — foam
# spawned there reads as frost on the tank walls.
var foam_surface_gate := 0.0
var foam_bubble_buoyancy := 1.4
var foam_spray_drag := 0.04
var foam_bubble_scale := 0.3
var foam_scale_speed := 7.0
var foam_spray_max_neighbours := 5
var foam_bubble_min_neighbours := 15
# Lifetime consumption rate per class, in lifetimes per second. Every class
# ages: particles trapped at a settled interface oscillate between the spray
# and bubble classes, so any non-aging class crusts over permanently. Bubbles
# are mostly hidden behind the surface, so they drain at half rate.
var foam_spray_aging := 1.0
var foam_foam_aging := 1.0
var foam_bubble_aging := 0.5

# Planet mode. Zero gravity leaves the solver on its flat-world path: constant
# downward gravity and an axis-aligned box. Set planet_field to the density texture
# of a PlanetGenerator to collide against real terrain instead.
var planet_centre := Vector3.ZERO
var planet_gravity := 0.0
var planet_field := RID()
var planet_field_world_size := 0.0
var planet_skin := 0.1
var planet_normal_offset := 0.5

var emitter_enabled := false
var recycle_emission := true
var emission_per_second := 0.0
var emitter_width := 6
var emitter_origin := Vector3(-5.0, 13.6, 0.0)
var emitter_velocity := Vector3(0.0, -2.0, 0.0)
var scene_obstacles: Array[Dictionary] = []

var initialized := false
## Bumped on the render thread after each init_render returns — the main
## thread's "this queued re-init has landed" signal (see FluidSystem).
var init_generation := 0
var profiling := false

var _rd: RenderingDevice
var _shaders := {}
var _pipelines := {}
var _uniform_sets := {}
var _buffers := {}
var _tex_rid := RID()
var _foam_tex_rid := RID()
var _foam_ubo := RID()
var _planet_ubo := RID()
var _planet_params_hash := 0
var _scene_ubo := RID()
var _scene_ubo_cache := PackedByteArray()
var _scene_ubo_cache_hash := 0
var _planet_sampler := RID()
## Bound at binding 18 when planet mode is off, since the shader declares the
## sampler unconditionally and every declared binding must be satisfied.
var _dummy_field := RID()
var _frame := 0
var _sim_time := 0.0
var _emit_cursor := 0
var _emit_fraction := 0.0
var _target_density := 1.0
## Rest density over rest near-density of the spawn lattice (1 in the continuum
## limit, 1.11 at h / spacing = 2.08). Near pressure now divides by the particle's
## own density like the regular term (SebLague); this keeps the near stiffness of
## a particle at rest exactly what it was when it divided by the near density.
var _near_calibration := 1.0
## Neighbours a particle of the spawn lattice has within h: the constant that
## normalises pairwise terms so both partners of a pair get the same push.
var _rest_neighbours := 1.0
var _seed_data := PackedFloat32Array()
var _parity := 0
var _gel_cohort := 0
var _timing_store := GpuTimingStore.new()


func get_position_tex_rid() -> RID:
	return _tex_rid


func get_foam_tex_rid() -> RID:
	return _foam_tex_rid


func live_count() -> int:
	return particle_count if active_count < 0 else mini(active_count, particle_count)


func foam_cap() -> int:
	return mini(foam_tex_width * foam_tex_width, int(float(particle_count) * foam_budget_ratio))


## The particle buffers for a given parity, for callers that cache one uniform set
## per parity rather than rebuilding one every frame.
##
## The sort ping-pongs: each sub-step reads the src pair and writes the cell-sorted
## dst pair, then flips, so the freshly written data is the src of the new parity
## (see the binding orders in _build_uniform_sets). A reader that binds the wrong
## one gets last sub-step's positions in a different slot order. Pair these with
## [method current_parity], sampled after [method step_render].
func parity_positions_rid(parity: int) -> RID:
	return _buffers.get("positions_a" if parity == 0 else "positions_b", RID())


func parity_velocities_rid(parity: int) -> RID:
	return _buffers.get("velocities_a" if parity == 0 else "velocities_b", RID())


func current_parity() -> int:
	return _parity


func set_seed_positions(seed: PackedFloat32Array) -> void:
	_seed_data = seed


func set_scene_obstacles(value: Array[Dictionary]) -> void:
	scene_obstacles = value


## Teleports a contiguous slice of particle slots to new positions with zero
## velocity. Both parities are written, so the caller need not know which buffers
## are canonical this sub-step; the next sort re-bins them either way. Because the
## slots are cell-sorted, a slice is a spatially coherent clump, so this lifts a
## blob of fluid from wherever it was sitting and drops it somewhere new.
## Render-thread only.
func respawn_range(from: int, data: PackedFloat32Array) -> void:
	if not initialized:
		return
	@warning_ignore("integer_division")
	var count := data.size() / 4
	if from < 0 or count <= 0 or from + count > particle_count:
		return
	var bytes := data.to_byte_array()
	var velocities := PackedFloat32Array()
	velocities.resize(count * 4)
	var off := from * 16
	var previous := PackedFloat32Array()
	var references := PackedFloat32Array()
	if material == MATERIAL_SPECTRAL_GEL:
		previous = _rd.buffer_get_data(parity_velocities_rid(_parity), off, count * 16).to_float32_array()
		references = _rd.buffer_get_data(_buffers["gel_reference"]).to_float32_array()
		_gel_cohort += 1
	for i in count:
		var id := int(previous[i * 4 + 3]) if not previous.is_empty() else from + i
		velocities[i * 4 + 3] = float(id)
		if not references.is_empty():
			for axis in 3:
				references[id * 4 + axis] = data[i * 4 + axis]
			references[id * 4 + 3] = float(_gel_cohort)
	if not references.is_empty():
		var reference_bytes := references.to_byte_array()
		_rd.buffer_update(_buffers["gel_reference"], 0, reference_bytes.size(), reference_bytes)
	var velocity_bytes := velocities.to_byte_array()
	for key in ["positions_a", "positions_b", "predicted_a", "predicted_b"]:
		_rd.buffer_update(_buffers[key], off, bytes.size(), bytes)
	for key in ["velocities_a", "velocities_b"]:
		_rd.buffer_update(_buffers[key], off, velocity_bytes.size(), velocity_bytes)


func init_render() -> void:
	var config_error := config.validate()
	if config_error != "":
		push_error("SPH config: %s" % config_error)
		return
	grid_dims = config.grid_dims
	grid_origin = config.grid_origin
	cell_size = config.cell_size_m
	h = config.cell_size_m
	tex_width = config.texture_width
	_rd = GpuPreflight.device("SphFluidSolver")
	if _rd == null:
		return
	_target_density = _compute_rest_density()
	_near_calibration = _target_density / _compute_rest_near_density()
	_rest_neighbours = _count_rest_neighbours()

	var common := FileAccess.get_file_as_string(SHADER_DIR + "sph_common.comp")
	for stage in STAGES:
		var stage_dir := SHARED_GRID_DIR if GRID_STAGES.has(stage) else SHADER_DIR
		var source_name: String = STAGE_VARIANTS[stage][0] if STAGE_VARIANTS.has(stage) else stage
		var defines: String = STAGE_VARIANTS[stage][1] if STAGE_VARIANTS.has(stage) else ""
		var stage_src := FileAccess.get_file_as_string(stage_dir + source_name + ".comp")
		var spirv := ShaderCache.compile(_rd, "sph_" + stage,
			"#version 450\n" + defines + "\n" + common + "\n" + stage_src)
		if not spirv.compile_error_compute.is_empty():
			push_error("SPH stage '%s' compile error:\n%s" % [stage, spirv.compile_error_compute])
			return
		var shader := _rd.shader_create_from_spirv(spirv)
		_shaders[stage] = shader
		_pipelines[stage] = _rd.compute_pipeline_create(shader)

	var n := particle_count
	var cells := _grid_cell_count()
	var num_blocks := ceili(float(cells) / WG)
	var vec4_bytes := n * 16
	var zero_vec4 := PackedByteArray()
	zero_vec4.resize(vec4_bytes)
	var velocity_seed := PackedFloat32Array()
	velocity_seed.resize(n * 4)
	for i in n:
		velocity_seed[i * 4 + 3] = float(i)
	var velocity_bytes := velocity_seed.to_byte_array()
	var zero_f := PackedByteArray()
	zero_f.resize(n * 4)
	var zero_cells := PackedByteArray()
	zero_cells.resize(cells * 4)
	var zero_blocks := PackedByteArray()
	zero_blocks.resize(num_blocks * 4)

	var seed_bytes := _seed_data.to_byte_array()
	if seed_bytes.size() != vec4_bytes:
		push_error("SPH seed size mismatch: %d != %d" % [seed_bytes.size(), vec4_bytes])
		return

	_buffers["positions_a"] = _rd.storage_buffer_create(vec4_bytes, seed_bytes)
	_buffers["positions_b"] = _rd.storage_buffer_create(vec4_bytes, zero_vec4)
	_buffers["velocities_a"] = _rd.storage_buffer_create(vec4_bytes, velocity_bytes)
	_buffers["velocities_b"] = _rd.storage_buffer_create(vec4_bytes, velocity_bytes)
	_buffers["predicted_a"] = _rd.storage_buffer_create(vec4_bytes, seed_bytes)
	_buffers["predicted_b"] = _rd.storage_buffer_create(vec4_bytes, zero_vec4)
	_buffers["densities"] = _rd.storage_buffer_create(n * 4, zero_f)
	_buffers["near_densities"] = _rd.storage_buffer_create(n * 4, zero_f)
	# Race-free neighbour reads: refreshed from `velocities` after grid_scatter
	# each sub-step, read by sph_pressure (foam metric) and sph_viscosity (XSPH).
	_buffers["velocities_snap"] = _rd.storage_buffer_create(vec4_bytes, zero_vec4)
	_buffers["velocities_star"] = _rd.storage_buffer_create(vec4_bytes, zero_vec4)
	_buffers["gel_reference"] = _rd.storage_buffer_create(vec4_bytes, seed_bytes)
	_gel_cohort = 0
	_buffers["cell_count"] = _rd.storage_buffer_create(cells * 4, zero_cells)
	_buffers["cell_start"] = _rd.storage_buffer_create(cells * 4, zero_cells)
	_buffers["block_sums"] = _rd.storage_buffer_create(num_blocks * 4, zero_blocks)

	var foam_n := foam_cap()
	var zero_foam := PackedByteArray()
	zero_foam.resize(foam_n * 16)
	# 8 ints: [0] spawn cursor, [1] survivor counter, [2..4] indirect dims,
	# [5] previous live count, [6] published-texel high-water mark (see
	# foam_compact.comp), [7] pad. The indirect dispatches read the dims at
	# byte offset 8, so the extra words must not move them.
	var zero_counter := PackedByteArray()
	zero_counter.resize(32)
	_buffers["foam_pos"] = _rd.storage_buffer_create(foam_n * 16, zero_foam)
	_buffers["foam_vel"] = _rd.storage_buffer_create(foam_n * 16, zero_foam)
	_buffers["foam_pos_c"] = _rd.storage_buffer_create(foam_n * 16, zero_foam)
	_buffers["foam_vel_c"] = _rd.storage_buffer_create(foam_n * 16, zero_foam)
	_buffers["foam_count"] = _rd.storage_buffer_create(32, zero_counter,
		RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT)
	_foam_ubo = _rd.uniform_buffer_create(FOAM_UBO_SIZE, _pack_foam_ubo(1.0 / 60.0))
	var planet_bytes := _pack_planet_ubo()
	_planet_ubo = _rd.uniform_buffer_create(PLANET_UBO_SIZE, planet_bytes)
	_planet_params_hash = _current_planet_params_hash()
	_scene_ubo = _rd.uniform_buffer_create(SCENE_UBO_SIZE, _pack_scene_ubo(0, 0))
	_dummy_field = _create_dummy_field()
	_planet_sampler = _create_field_sampler()

	var fmt := RDTextureFormat.new()
	fmt.width = tex_width
	fmt.height = tex_width
	fmt.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	_tex_rid = _rd.texture_create(fmt, RDTextureView.new(), [])
	var texture_seed := seed_bytes.duplicate()
	texture_seed.resize(tex_width * tex_width * 16)
	_rd.texture_update(_tex_rid, 0, texture_seed)

	var foam_fmt := RDTextureFormat.new()
	foam_fmt.width = foam_tex_width
	foam_fmt.height = foam_tex_width
	foam_fmt.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	foam_fmt.usage_bits = fmt.usage_bits
	_foam_tex_rid = _rd.texture_create(foam_fmt, RDTextureView.new(), [])
	_rd.texture_clear(_foam_tex_rid, Color(0, 0, 0, 0), 0, 1, 0, 1)

	_build_uniform_sets()

	_parity = 0
	_frame = 0
	_sim_time = 0.0
	_emit_cursor = 0
	_emit_fraction = 0.0
	last_substeps = 0
	_timing_store.clear()
	initialized = true


func _build_uniform_sets() -> void:
	# Bindings 0/1/2 = src (canonical this sub-step), 8/9/11 = dst (cell-sorted);
	# parity swaps positions/velocities/predicted src<->dst each sub-step.
	# Bindings 10/15 are images, 16/17 uniform buffers and 18 a sampled texture; the
	# foam pool does not ping-pong, so both parities bind the same foam resources.
	var binding_orders := [
		["positions_a", "velocities_a", "predicted_a", "densities", "near_densities",
			"cell_count", "cell_start", "block_sums", "positions_b", "velocities_b",
			"", "predicted_b", "foam_pos", "foam_vel", "foam_count", "", "", "", "",
			"foam_pos_c", "foam_vel_c", "", "velocities_snap", "gel_reference",
			"velocities_star"],
		["positions_b", "velocities_b", "predicted_b", "densities", "near_densities",
			"cell_count", "cell_start", "block_sums", "positions_a", "velocities_a",
			"", "predicted_a", "foam_pos", "foam_vel", "foam_count", "", "", "", "",
			"foam_pos_c", "foam_vel_c", "", "velocities_snap", "gel_reference",
			"velocities_star"],
	]
	var field: RID = planet_field if planet_field.is_valid() else _dummy_field
	for stage in _uniform_sets:
		for set_rid in _uniform_sets[stage]:
			if _rd.uniform_set_is_valid(set_rid):
				_rd.free_rid(set_rid)
	_uniform_sets.clear()
	for stage in STAGES:
		var sets := []
		for parity in 2:
			var uniforms: Array[RDUniform] = []
			var order: Array = binding_orders[parity]
			for bi in order.size():
				var u := RDUniform.new()
				if bi == 10 or bi == 15:
					u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
					u.add_id(_tex_rid if bi == 10 else _foam_tex_rid)
				elif bi == 16 or bi == 17:
					u.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
					u.add_id(_foam_ubo if bi == 16 else _planet_ubo)
				elif bi == 18:
					u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
					u.add_id(_planet_sampler)
					u.add_id(field)
				elif bi == 21:
					u.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
					u.add_id(_scene_ubo)
				else:
					u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
					u.add_id(_buffers[order[bi]])
				u.binding = bi
				uniforms.append(u)
			sets.append(_rd.uniform_set_create(uniforms, _shaders[stage], 0))
		_uniform_sets[stage] = sets


## Point the solver at a new terrain field. The RID changes whenever the planet's
## resolution changes, which invalidates every uniform set that referenced it.
func set_planet_field(field: RID) -> void:
	if field == planet_field:
		return
	planet_field = field
	if initialized:
		_build_uniform_sets()


func _create_dummy_field() -> RID:
	var fmt := RDTextureFormat.new()
	fmt.format = RenderingDevice.DATA_FORMAT_R32_SFLOAT
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	fmt.width = 1
	fmt.height = 1
	fmt.depth = 1
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	# One texel of "outside the terrain", so a stray planet-mode dispatch collides
	# with nothing rather than pushing every particle somewhere arbitrary.
	var one := PackedFloat32Array([1.0]).to_byte_array()
	return _rd.texture_create(fmt, RDTextureView.new(), [one])


func _create_field_sampler() -> RID:
	var s := RDSamplerState.new()
	s.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	s.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	s.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	s.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	s.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	return _rd.sampler_create(s)


func step_render(dt: float) -> void:
	if not initialized:
		return
	_read_timings()
	dt = minf(dt, 1.0 / 60.0)
	var step_count := _effective_substeps(dt)
	last_substeps = step_count
	var dt_sub := dt / float(step_count)
	_frame += 1
	_sim_time += dt
	_rd.buffer_update(_foam_ubo, 0, FOAM_UBO_SIZE, _pack_foam_ubo(dt))
	var emit_count := 0
	var emit_start := _emit_cursor
	if emitter_enabled:
		_emit_fraction += emission_per_second * dt
		emit_count = mini(int(_emit_fraction), particle_count)
		_emit_fraction = minf(_emit_fraction - float(emit_count), 1.0)
		if active_count >= 0 and active_count < particle_count:
			emit_start = active_count
			emit_count = mini(emit_count, particle_count - active_count)
			active_count += emit_count
			_emit_cursor = active_count % particle_count
		elif recycle_emission:
			emit_count = mini(emit_count, live_count())
			_emit_cursor = (_emit_cursor + emit_count) % maxi(live_count(), 1)
		else:
			emit_count = 0
			_emit_fraction = 0.0
	_rd.buffer_update(_scene_ubo, 0, SCENE_UBO_SIZE, _pack_scene_ubo(emit_start, emit_count))
	var planet_hash := _current_planet_params_hash()
	if planet_hash != _planet_params_hash:
		_rd.buffer_update(_planet_ubo, 0, PLANET_UBO_SIZE, _pack_planet_ubo())
		_planet_params_hash = planet_hash
	# Nothing poured yet: every stage below would dispatch zero groups, which the
	# rendering device rejects once per stage per frame.
	if live_count() == 0:
		return
	var n_groups := ceili(float(live_count()) / WG)
	var cells := _grid_cell_count()
	var cell_groups := ceili(float(cells) / WG)

	if profiling:
		_rd.capture_timestamp("sph/start")
	var cl := _rd.compute_list_begin()
	if emitter_enabled and emit_count > 0:
		var emit_pc := _pack_push_constant(dt_sub, 0, _frame * step_count)
		_dispatch(cl, "sph_emit", emit_pc, n_groups)
		cl = _mark(cl, "sph/emit")
	for s in step_count:
		var last := s == step_count - 1
		# Salting the seed per (frame, sub-step) stops every sub-step from
		# drawing the same random numbers and stacking foam on the same spots.
		var pc := _pack_push_constant(dt_sub, 1 if last else 0, _frame * step_count + s)
		_dispatch(cl, "grid_clear", pc, cell_groups)
		_dispatch(cl, "sph_external", pc, n_groups)
		_dispatch(cl, "grid_scan", pc, cell_groups)
		_dispatch(cl, "grid_scan_blocks", pc, 1)
		_dispatch(cl, "grid_add_back", pc, cell_groups)
		_dispatch(cl, "grid_scatter", pc, n_groups)
		# Snapshot velocities before any in-place writes this sub-step: the
		# pressure foam metric and the XSPH sum read neighbours from it.
		_dispatch(cl, "sph_vel_snap", pc, n_groups)
		cl = _mark(cl, "sph/grid")
		_dispatch(cl, "sph_density", pc, n_groups)
		cl = _mark(cl, "sph/density")
		if not _pressure_pass_fused():
			_dispatch(cl, "sph_pressure", pc, n_groups)
			cl = _mark(cl, "sph/pressure")
		if yield_stress > 0.0:
			# Implicit yield-stress viscosity: Jacobi sweeps from the post-pressure
			# velocity v* (see sph_viscosity.comp), then a snapshot of the solution
			# for the strain rate the final pass reads. Without a yield, viscosity
			# keeps relaxing by increment against the pre-pressure snapshot.
			_dispatch(cl, "sph_vel_star", pc, n_groups)
			for _sweep in YIELD_SWEEPS:
				_dispatch(cl, "sph_vel_snap", pc, n_groups)
				_dispatch(cl, "sph_yield_iter", pc, n_groups)
			_dispatch(cl, "sph_vel_snap", pc, n_groups)
			cl = _mark(cl, "sph/yield")
		_dispatch(cl, "sph_viscosity", pc, n_groups)
		cl = _mark(cl, "sph/viscosity")
		# White particles advance once per frame (full dt) against the grid the
		# last sub-step just built, so this must run before the parity flip.
		if last and foam_enabled:
			_dispatch(cl, "foam_prepare", pc, 1)
			cl = _mark(cl, "sph/foam_prepare")
			_dispatch_indirect(cl, "foam_update", pc)
			cl = _mark(cl, "sph/foam_update")
			_dispatch_indirect(cl, "foam_compact", pc)
			cl = _mark(cl, "sph/foam_compact")
		_parity = 1 - _parity
	_rd.compute_list_end()
	if profiling:
		_rd.capture_timestamp("sph/end")


# Timestamps cannot be captured inside an open compute list; split the list at
# group boundaries when profiling (the render graph re-merges adjacent lists).
func _mark(cl: int, name: String) -> int:
	if not profiling:
		return cl
	_rd.compute_list_end()
	_rd.capture_timestamp(name)
	return _rd.compute_list_begin()


# Render thread. Repeated names sum across sub-steps.
func _read_timings() -> void:
	var out: Dictionary = GpuTimings.read(_rd, "sph/")
	if out.is_empty():
		return
	_timing_store.publish(out)


# Main thread. GPU times in milliseconds, lagging 1-2 frames.
func get_timings() -> Dictionary:
	return _timing_store.snapshot()


func read_current_particle_state_render() -> Dictionary:
	if not initialized:
		return {}
	var count := live_count()
	var snapshot := {"positions_m": PackedFloat32Array(), "velocities_m_s": PackedFloat32Array(),
		"kernel_density_m_inv3": PackedFloat32Array(), "particle_count": count,
		"physical_time_s": _sim_time, "state_revision": _frame}
	if count == 0:
		return snapshot
	var pc := _pack_push_constant(0.0, 0)
	var particle_groups := ceili(float(live_count()) / WG)
	var cell_groups := ceili(float(_grid_cell_count()) / WG)
	var cl := _rd.compute_list_begin()
	_dispatch(cl, "grid_clear", pc, cell_groups)
	_dispatch(cl, "sph_external", pc, particle_groups)
	_dispatch(cl, "grid_scan", pc, cell_groups)
	_dispatch(cl, "grid_scan_blocks", pc, 1)
	_dispatch(cl, "grid_add_back", pc, cell_groups)
	_dispatch(cl, "grid_scatter", pc, particle_groups)
	_dispatch(cl, "sph_density", pc, particle_groups)
	_rd.compute_list_end()
	var suffix := "b" if _parity == 0 else "a"
	snapshot.positions_m = _rd.buffer_get_data(_buffers["positions_" + suffix], 0, count * 16).to_float32_array()
	snapshot.velocities_m_s = _rd.buffer_get_data(_buffers["velocities_" + suffix], 0, count * 16).to_float32_array()
	snapshot.kernel_density_m_inv3 = _rd.buffer_get_data(_buffers.densities, 0, count * 4).to_float32_array()
	return snapshot


func capture_validation_stats(result: Dictionary) -> void:
	if not initialized:
		result["done"] = true
		return
	var position_key := "positions_a" if _parity == 0 else "positions_b"
	var velocity_key := "velocities_a" if _parity == 0 else "velocities_b"
	var positions := _rd.buffer_get_data(_buffers[position_key]).to_float32_array()
	var velocities := _rd.buffer_get_data(_buffers[velocity_key]).to_float32_array()
	var densities := _rd.buffer_get_data(_buffers["densities"]).to_float32_array()
	var foam_counts := _rd.buffer_get_data(_buffers["foam_count"]).to_int32_array()
	_fill_validation_stats(result, positions, velocities, densities, foam_counts)


func _fill_validation_stats(result: Dictionary, positions: PackedFloat32Array,
		velocities: PackedFloat32Array, densities: PackedFloat32Array,
		foam_counts: PackedInt32Array) -> void:
	var count := live_count()
	if count == 0:
		result.merge({"particles": 0, "invalid": 0, "outside": 0, "max_speed": 0.0,
			"density_ratio_mean": 0.0, "density_ratio_p99": 0.0, "foam_live": 0,
			"done": true}, true)
		return
	var invalid := 0
	var outside := 0
	var max_speed := 0.0
	var density_sum := 0.0
	var density_ratios := PackedFloat32Array()
	density_ratios.resize(count)
	var lo := grid_origin - Vector3.ONE * 0.001
	var hi := grid_origin + Vector3(grid_dims) * cell_size + Vector3.ONE * 0.001
	for i in count:
		var p := Vector3(positions[i * 4], positions[i * 4 + 1], positions[i * 4 + 2])
		var v := Vector3(velocities[i * 4], velocities[i * 4 + 1], velocities[i * 4 + 2])
		var ratio := densities[i] / _target_density
		if not is_finite(p.x) or not is_finite(p.y) or not is_finite(p.z) \
				or not is_finite(v.x) or not is_finite(v.y) or not is_finite(v.z) \
				or not is_finite(ratio):
			invalid += 1
			continue
		if p.x < lo.x or p.y < lo.y or p.z < lo.z or p.x > hi.x or p.y > hi.y or p.z > hi.z:
			outside += 1
		max_speed = maxf(max_speed, v.length())
		density_ratios[i] = ratio
		density_sum += ratio
	density_ratios.sort()
	result["particles"] = count
	result["invalid"] = invalid
	result["outside"] = outside
	result["max_speed"] = max_speed
	result["density_ratio_mean"] = density_sum / float(count)
	result["density_ratio_p99"] = density_ratios[clampi(int(count * 0.99), 0, count - 1)]
	result["foam_live"] = mini(foam_counts[0], foam_cap()) if not foam_counts.is_empty() else 0
	result["done"] = true


func free_render() -> void:
	initialized = false
	if _rd == null:
		return
	for stage in _uniform_sets:
		for s in _uniform_sets[stage]:
			if s.is_valid():
				_rd.free_rid(s)
	for key in _buffers:
		if _buffers[key].is_valid():
			_rd.free_rid(_buffers[key])
	if _foam_ubo.is_valid():
		_rd.free_rid(_foam_ubo)
	if _planet_ubo.is_valid():
		_rd.free_rid(_planet_ubo)
	if _scene_ubo.is_valid():
		_rd.free_rid(_scene_ubo)
	if _planet_sampler.is_valid():
		_rd.free_rid(_planet_sampler)
	if _dummy_field.is_valid():
		_rd.free_rid(_dummy_field)
	if _tex_rid.is_valid():
		_rd.free_rid(_tex_rid)
	if _foam_tex_rid.is_valid():
		_rd.free_rid(_foam_tex_rid)
	for stage in _pipelines:
		if _pipelines[stage].is_valid():
			_rd.free_rid(_pipelines[stage])
	for stage in _shaders:
		if _shaders[stage].is_valid():
			_rd.free_rid(_shaders[stage])
	_uniform_sets.clear()
	_buffers.clear()
	_pipelines.clear()
	_shaders.clear()
	_tex_rid = RID()
	_foam_tex_rid = RID()
	_foam_ubo = RID()
	_planet_ubo = RID()
	_planet_params_hash = 0
	_scene_ubo = RID()
	_planet_sampler = RID()
	_dummy_field = RID()


func _dispatch(cl: int, stage: String, pc: PackedByteArray, groups: int) -> void:
	_rd.compute_list_bind_compute_pipeline(cl, _pipelines[stage])
	_rd.compute_list_bind_uniform_set(cl, _uniform_sets[stage][_parity], 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch(cl, groups, 1, 1)
	_rd.compute_list_add_barrier(cl)


func _dispatch_indirect(cl: int, stage: String, pc: PackedByteArray) -> void:
	_rd.compute_list_bind_compute_pipeline(cl, _pipelines[stage])
	_rd.compute_list_bind_uniform_set(cl, _uniform_sets[stage][_parity], 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch_indirect(cl, _buffers["foam_count"], 8)
	_rd.compute_list_add_barrier(cl)


func _pack_push_constant(dt: float, last: int, seed: int = 0) -> PackedByteArray:
	var cells := _grid_cell_count()
	var num_blocks := ceili(float(cells) / WG)
	var h2 := h * h
	var k_sp2 := 15.0 / (2.0 * PI * pow(h, 5))
	var k_sp3 := 15.0 / (PI * pow(h, 6))
	var k_sp2_grad := 15.0 / (PI * pow(h, 5))
	var k_sp3_grad := 45.0 / (PI * pow(h, 6))
	var k_poly6 := 315.0 / (64.0 * PI * pow(h, 9))
	var k_cohesion := 32.0 / (PI * pow(h, 9))

	var pc := PackedByteArray()
	pc.resize(128)
	pc.encode_float(0, grid_origin.x)
	pc.encode_float(4, grid_origin.y)
	pc.encode_float(8, grid_origin.z)
	pc.encode_float(12, cell_size)
	pc.encode_s32(16, grid_dims.x)
	pc.encode_s32(20, grid_dims.y)
	pc.encode_s32(24, grid_dims.z)
	pc.encode_s32(28, live_count())
	pc.encode_float(32, h)
	pc.encode_float(36, h2)
	pc.encode_float(40, k_sp2)
	pc.encode_float(44, k_sp3)
	pc.encode_float(48, k_sp2_grad)
	pc.encode_float(52, k_sp3_grad)
	pc.encode_float(56, k_poly6)
	pc.encode_float(60, k_cohesion)
	pc.encode_float(64, dt)
	pc.encode_float(68, _target_density)
	pc.encode_float(72, pressure_mult)
	pc.encode_float(76, near_pressure_mult * _near_calibration)
	pc.encode_float(80, viscosity_strength)
	pc.encode_float(84, collision_damping)
	# The cohesion slider value is unscaled; the mercury kernel boost lives here,
	# so the shader reads one plain strength with no per-material re-derivation.
	pc.encode_float(88, cohesion_strength * cohesion_kernel_scale)
	pc.encode_float(92, extension_strength)
	pc.encode_float(96, gravity.x)
	pc.encode_float(100, gravity.y)
	pc.encode_float(104, gravity.z)
	pc.encode_s32(108, material)
	pc.encode_s32(112, tex_width)
	pc.encode_s32(116, -num_blocks if hash_grid_enabled else num_blocks)
	var flags := last
	if skip_dead_particles:
		flags |= 2
	if _pressure_pass_fused():
		flags |= 4
	if cap_bucket_neighbours and hash_grid_enabled:
		flags |= 8
	pc.encode_s32(120, flags)
	pc.encode_s32(124, seed)
	return pc


func _pressure_pass_fused() -> bool:
	return fuse_airborne_drag and pressure_mult == 0.0 and near_pressure_mult == 0.0 \
		and cohesion_strength == 0.0 and material == 0 and not foam_enabled


func _grid_cell_count() -> int:
	if not hash_grid_enabled:
		return grid_dims.x * grid_dims.y * grid_dims.z
	var target := maxi(WG, ceili(float(particle_count) * hash_grid_load_factor))
	var cells := WG
	while cells < target:
		cells *= 2
	return cells


func _effective_substeps(dt: float) -> int:
	if not adaptive_substeps:
		return maxi(substeps, 1)
	var lo := clampi(min_substeps, 1, maxi(max_substeps, 1))
	var hi := maxi(max_substeps, lo)
	var speed := maxf(stability_speed, gravity.length() * dt)
	var cfl_steps := ceili(speed * dt / maxf(h * 0.4, 1e-5))
	return clampi(maxi(cfl_steps, lo), lo, hi)


# std140: three 16-byte rows. Mirrors the PlanetParams block in sph_common.comp.
func _pack_planet_ubo() -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(PLANET_UBO_SIZE)
	b.encode_float(0, planet_centre.x)
	b.encode_float(4, planet_centre.y)
	b.encode_float(8, planet_centre.z)
	b.encode_float(12, planet_gravity)
	b.encode_float(16, planet_field_world_size)
	b.encode_float(20, planet_skin)
	b.encode_float(24, planet_normal_offset)
	b.encode_s32(32, 1 if planet_mode() else 0)
	return b


func _current_planet_params_hash() -> int:
	return hash([planet_centre.x, planet_centre.y, planet_centre.z, planet_gravity,
		planet_field_world_size, planet_skin, planet_normal_offset, planet_mode()])


func planet_mode() -> bool:
	return planet_gravity > 0.0 and planet_field.is_valid()


func _pack_scene_ubo(emit_start: int, emit_count: int) -> PackedByteArray:
	# Only the emit window and the live count change per step; the 1.2 KB pack
	# (13 affine_inverse on the cascade) reruns only when a static input does.
	var static_hash := hash([material, emitter_origin, emitter_velocity, emitter_enabled,
		spacing, emitter_width, scene_obstacles, material_density_kg_m3,
		stiffness_scale, collision_inflation, freeze_heat, yield_stress, _rest_neighbours,
		drift_relaxation_s, scene_id, config.domain_origin,
		config.domain_size_m])
	if static_hash != _scene_ubo_cache_hash:
		_scene_ubo_cache = _pack_scene_ubo_static()
		_scene_ubo_cache_hash = static_hash
	var b := _scene_ubo_cache.duplicate()
	b.encode_s32(48, emit_start)
	b.encode_s32(52, emit_count)
	b.encode_s32(56, live_count())
	return b


func _pack_scene_ubo_static() -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(SCENE_UBO_SIZE)
	# emitter_origin.w stays pad: the material id used to be smuggled there.
	b.encode_float(0, emitter_origin.x)
	b.encode_float(4, emitter_origin.y)
	b.encode_float(8, emitter_origin.z)
	b.encode_float(16, emitter_velocity.x)
	b.encode_float(20, emitter_velocity.y)
	b.encode_float(24, emitter_velocity.z)
	b.encode_float(28, 1.0 if emitter_enabled else 0.0)
	b.encode_float(32, spacing)
	b.encode_float(36, float(emitter_width))
	# Tail of the block (after half_extents[14]): per-material kernel constants
	# and the scene id the shaders key their scene-specific behavior on.
	b.encode_float(1184, material_density_kg_m3)
	b.encode_float(1188, stiffness_scale)
	b.encode_float(1192, collision_inflation)
	b.encode_float(1196, freeze_heat)
	b.encode_float(1248, yield_stress)
	b.encode_float(1252, _rest_neighbours)
	b.encode_float(1256, drift_relaxation_s)
	b.encode_s32(1200, scene_id)
	var upper := config.domain_origin + config.domain_size_m
	for axis in 3:
		b.encode_float(1216 + axis * 4, config.domain_origin[axis])
		b.encode_float(1232 + axis * 4, upper[axis])
	b.encode_s32(60, mini(scene_obstacles.size(), MAX_SCENE_OBSTACLES))
	for i in mini(scene_obstacles.size(), MAX_SCENE_OBSTACLES):
		var obstacle: Dictionary = scene_obstacles[i]
		var inverse: Transform3D = (obstacle.transform as Transform3D).affine_inverse()
		var columns := [inverse.basis.x, inverse.basis.y, inverse.basis.z]
		var matrix_offset := 64 + i * 64
		for column in 3:
			var v: Vector3 = columns[column]
			b.encode_float(matrix_offset + column * 16, v.x)
			b.encode_float(matrix_offset + column * 16 + 4, v.y)
			b.encode_float(matrix_offset + column * 16 + 8, v.z)
		b.encode_float(matrix_offset + 48, inverse.origin.x)
		b.encode_float(matrix_offset + 52, inverse.origin.y)
		b.encode_float(matrix_offset + 56, inverse.origin.z)
		b.encode_float(matrix_offset + 60, 1.0)
		var half_extents: Vector3 = (obstacle.size as Vector3) * 0.5
		var extents_offset := 960 + i * 16
		b.encode_float(extents_offset, half_extents.x)
		b.encode_float(extents_offset + 4, half_extents.y)
		b.encode_float(extents_offset + 8, half_extents.z)
		b.encode_float(extents_offset + 12, float(obstacle.get("retention", 0.985)))
	return b


# std140: seven 16-byte rows. Mirrors the FoamParams block in sph_common.comp.
func _pack_foam_ubo(frame_dt: float) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(FOAM_UBO_SIZE)
	var fade := 1.0
	if foam_spawn_fade_time > 0.0:
		fade = clampf((_sim_time - foam_spawn_fade_start) / foam_spawn_fade_time, 0.0, 1.0)
	b.encode_float(0, foam_spawn_rate * fade * fade)
	b.encode_float(4, foam_trapped_min)
	b.encode_float(8, foam_trapped_max)
	b.encode_float(12, foam_ke_min)
	b.encode_float(16, foam_ke_max)
	b.encode_float(20, foam_life_min)
	b.encode_float(24, foam_life_max)
	b.encode_float(28, frame_dt)
	b.encode_float(32, foam_bubble_buoyancy)
	b.encode_float(36, foam_spray_drag)
	b.encode_float(40, foam_bubble_scale)
	b.encode_float(44, foam_scale_speed)
	b.encode_float(48, foam_spray_aging)
	b.encode_float(52, foam_foam_aging)
	b.encode_float(56, foam_bubble_aging)
	b.encode_float(60, 0.0)
	b.encode_float(64, foam_dissolve_time)
	b.encode_float(68, foam_spawn_radius_scale)
	b.encode_float(72, foam_surface_gate)
	b.encode_s32(80, foam_spray_max_neighbours)
	b.encode_s32(84, foam_bubble_min_neighbours)
	b.encode_s32(88, foam_cap())
	b.encode_s32(92, foam_tex_width)
	b.encode_s32(96, 1 if foam_enabled else 0)
	return b


# Rest density = sum of the SpikyPow2 density kernel over a regular lattice at
# the spawn spacing. Auto-scales the pressure target to h/spacing.
func _compute_rest_density() -> float:
	var k_sp2 := 15.0 / (2.0 * PI * pow(h, 5))
	var sum := 0.0
	var steps := int(ceil(h / spacing))
	for x in range(-steps, steps + 1):
		for y in range(-steps, steps + 1):
			for z in range(-steps, steps + 1):
				var r := (Vector3(x, y, z) * spacing).length()
				if r < h:
					var v := h - r
					sum += k_sp2 * v * v
	return sum


# Neighbours of a rest-lattice particle within h, itself excluded.
func _count_rest_neighbours() -> float:
	var count := 0
	var steps := int(ceil(h / spacing))
	for x in range(-steps, steps + 1):
		for y in range(-steps, steps + 1):
			for z in range(-steps, steps + 1):
				var r := (Vector3(x, y, z) * spacing).length()
				if r > 0.0 and r < h:
					count += 1
	return float(maxi(count, 1))


# Near density (SpikyPow3 kernel) of the same rest lattice.
func _compute_rest_near_density() -> float:
	var k_sp3 := 15.0 / (PI * pow(h, 6))
	var sum := 0.0
	var steps := int(ceil(h / spacing))
	for x in range(-steps, steps + 1):
		for y in range(-steps, steps + 1):
			for z in range(-steps, steps + 1):
				var r := (Vector3(x, y, z) * spacing).length()
				if r < h:
					var v := h - r
					sum += k_sp3 * v * v * v
	return sum
