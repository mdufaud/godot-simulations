class_name OceanShoreSolver
extends RefCounted

const SHADER_DIR := "res://shaders/ocean/"
const CoastalConfig := preload("res://scripts/ocean/ocean_coastal_config.gd")
const RING_DEPTH_M := CoastalConfig.DEFAULT_OFFSHORE_DEPTH_M
const DRY_DEPTH_M := CoastalConfig.DEFAULT_DRY_DEPTH_M
const GRAVITY := CoastalConfig.DEFAULT_GRAVITY_M_S2
const MAX_FORCES := 32
const SAND_DRYING_S := 12.0
const CONTROL_BYTES := 64
const STAGES := ["init", "schedule", "cfl", "reconstruct", "update", "output", "relax"]
const CFL := 0.40
## The signal speed is read back late: substeps are sized for a faster one.
const CFL_SPEED_MARGIN := 1.2

var enabled := false
var profiling := false
var config: CoastalConfig = CoastalConfig.new()
var grid_size := 0
var _rd: RenderingDevice
var _drawn_sampler := RID()
var _surface_rid := RID()
var _foam_rid := RID()
var _drift_rid := RID()
var _derivative_rid := RID()
var _breaker_rid := RID()
var _cover_rid := RID()
## The built OceanDrawnWaves that force it.
var drawn: OceanDrawnWaves
var _drawn_rids: Array[RID] = []
var _far_bed := PackedFloat32Array()
var _far_domain_m := 0.0
var _far_bed_rid := RID()
var _bed := PackedFloat32Array()
## The bed without what stands on it, cell for cell; empty when nothing does.
## Taken by the next init_render.
var bare_land := PackedFloat32Array()
var _buffers: Dictionary = {}
var _shaders: Dictionary = {}
var _pipelines: Dictionary = {}
var _sets: Dictionary = {}
var _initialized := false
var _reset_pending := false
var _progress_mutex := Mutex.new()
var _progress_pending := false
var _progress_signal_m_s := 0.0
var _progress_generation := 0
var _progress_interval_s := 0.0
## The unstarted time of the GPU clock, in its float32 arithmetic.
var _clock_owed := PackedFloat32Array([0.0, 0.0])
var _substeps_owed := 0
var _progress_unfinished_s := 0.0
## Substeps of the last step_render.
var substeps_dispatched := 0


func init_render(tier: int, bed: PackedFloat32Array) -> bool:
	free_render()
	if drawn == null or tier < 0 or tier >= config.grid_sizes_cells.size():
		push_error("OceanShoreSolver requires drawn waves and a supported tier")
		return false
	grid_size = config.resolution_cells(tier)
	config.selected_resolution_cells = grid_size
	config.bathymetry_elevation_m = bed.duplicate()
	var config_error := config.validate()
	if config_error != "":
		push_error("OceanCoastalConfig: " + config_error)
		grid_size = 0
		return false
	_rd = GpuPreflight.device("OceanShoreSolver")
	if _rd == null:
		return false
	_bed = bed.duplicate()
	if not _create_resources():
		free_render()
		return false
	_initialized = true
	enabled = true
	_reset_render()
	return true


func step_render(delta_s: float, time_s: float, impulses: PackedVector4Array,
		pressures: PackedVector4Array = PackedVector4Array()) -> void:
	if not _initialized or not enabled:
		return
	if _reset_pending:
		_reset_render()
	var events := _inside_forces(impulses, false)
	var supports := _inside_forces(pressures, true)
	if not events.is_empty():
		var bytes := events.to_byte_array()
		_rd.buffer_update(_buffers.events, 0, bytes.size(), bytes)
	if not supports.is_empty():
		var bytes := supports.to_byte_array()
		_rd.buffer_update(_buffers.pressures, 0, bytes.size(), bytes)
	var pc := _push_constants(maxf(delta_s, 0.0), time_s, events.size(), supports.size())
	if profiling:
		_rd.capture_timestamp("shore/start")
	var cl := _rd.compute_list_begin()
	_dispatch_schedule(cl, pc, 0)
	_progress_mutex.lock()
	var unfinished_s := _progress_unfinished_s
	var signal_m_s := _progress_signal_m_s
	_progress_mutex.unlock()
	substeps_dispatched = _due_substeps(maxf(delta_s, 0.0), unfinished_s, signal_m_s)
	for substep in substeps_dispatched:
		_dispatch_schedule(cl, pc, 1)
		_dispatch_indirect(cl, "cfl", pc)
		_dispatch_schedule(cl, pc, 2)
		cl = _dispatch_stage(cl, pc, 0)
		_dispatch_schedule(cl, pc, 4)
		cl = _dispatch_stage(cl, pc, 1)
		_dispatch_schedule(cl, pc, 3)
	_dispatch(cl, "output", pc, grid_size / 8, grid_size / 8, 1)
	_rd.compute_list_end()
	if profiling:
		_rd.capture_timestamp("shore/output")
		_rd.capture_timestamp("shore/end")
	_progress_interval_s += maxf(delta_s, 0.0)
	if _progress_interval_s >= 0.25:
		_read_progress_render()


## Substeps the macro steps now due need by CFL, plus one; none when no step is due or left unfinished.
func _due_substeps(delta_s: float, unfinished_s: float, signal_m_s: float) -> int:
	var macro := config.macro_step_s
	var per_macro := maxi(ceili(macro * signal_m_s * CFL_SPEED_MARGIN
		/ (CFL * config.domain_m / float(grid_size))), 1)
	# Mirrors ocean_shore_schedule.comp: [0] owed time, [1] the macro step.
	_clock_owed[1] = macro
	_clock_owed[0] += PackedFloat32Array([delta_s])[0]
	_clock_owed[0] = minf(_clock_owed[0], config.max_backlog_s)
	var due := 0
	while PackedFloat32Array([_clock_owed[0] + 1.0e-6])[0] >= _clock_owed[1]:
		_clock_owed[0] = maxf(_clock_owed[0] - _clock_owed[1], 0.0)
		due += 1
	var cap := config.max_substeps_per_render
	var work := due * per_macro + maxi(_substeps_owed, ceili(unfinished_s / macro) * per_macro)
	_substeps_owed = clampi(work - cap, 0, cap)
	return mini(work + 1, cap) if work > 0 else 0


func reset() -> void:
	_reset_pending = true


func request_reset() -> void:
	reset()


func set_bathymetry(bed: PackedFloat32Array) -> void:
	var selected_size := grid_size if grid_size > 0 else config.selected_resolution_cells
	config.selected_resolution_cells = selected_size
	if bed.size() != selected_size * selected_size:
		return
	for height in bed:
		if not is_finite(height):
			return
	var previous_bathymetry := config.bathymetry_elevation_m
	config.bathymetry_elevation_m = bed.duplicate()
	var config_error := config.validate()
	if config_error != "":
		config.bathymetry_elevation_m = previous_bathymetry
		return
	_bed = config.bathymetry_elevation_m.duplicate()
	if _initialized:
		var bytes := _bed_bytes()
		_rd.buffer_update(_buffers.bed, 0, bytes.size(), bytes)
		reset()


func _bed_bytes() -> PackedByteArray:
	return (_bed + (bare_land if bare_land.size() == _bed.size() else _bed)).to_byte_array()


## Cell-centred bed heights of a ground of OceanGround, never under `floor_m`.
static func bed_from(ground: Callable, size: int, domain: float, floor_m: float) -> PackedFloat32Array:
	var at := PackedFloat32Array()
	for index in size:
		at.append(((Vector2(index, index) + Vector2(0.5, 0.5)) * (domain / float(size)) - Vector2.ONE * domain * 0.5).x)
	var heights: PackedFloat32Array = ground.call(at, at)
	for index in heights.size():
		heights[index] = maxf(heights[index], floor_m)
	return heights


## Host bed over domain_m around the world origin (square, cell-centred),
## taken by the next init_render.
func set_far_bed(heights: PackedFloat32Array, domain_m: float) -> void:
	_far_bed = heights
	_far_domain_m = domain_m


func get_far_bed_rid() -> RID:
	return _far_bed_rid


## 0 the wave profile, 1 the travel map; and the wave table.
func get_drawn_texture_rid(index: int) -> RID:
	return _drawn_rids[index]


func get_drawn_table_rid() -> RID:
	return _buffers.drawn


func get_far_domain_m() -> float:
	return _far_domain_m if not _far_bed.is_empty() else 0.0


## The textures ocean_water.gdshaderinc reads, and their window.
func get_water_state_rid() -> RID:
	return _surface_rid


func get_water_shape_rid() -> RID:
	return _derivative_rid


func get_water_cover_rid() -> RID:
	return _cover_rid


## (origin x, origin z, domain m, cell m).
func get_window() -> Vector4:
	return Vector4(0.0, 0.0, config.domain_m,
		config.domain_m / float(maxi(grid_size, 1)))


func get_texture_rid() -> RID:
	return _surface_rid


func get_foam_texture_rid() -> RID:
	return _foam_rid


func get_drift_texture_rid() -> RID:
	return _drift_rid


func get_derivative_texture_rid() -> RID:
	return _derivative_rid


func get_breaker_texture_rid() -> RID:
	return _breaker_rid


func estimate_vram_bytes() -> int:
	if not _initialized:
		return 0
	var pixels := grid_size * grid_size
	var buffers := pixels * (8 + 16 + 64 + 6 * 32) + CONTROL_BYTES + MAX_FORCES * 48
	return buffers + pixels * (4 * 16 + 2 * 8)


func free_render() -> void:
	enabled = false
	_initialized = false
	if _rd != null:
		for uniform_set: RID in _sets.values():
			if uniform_set.is_valid() and _rd.uniform_set_is_valid(uniform_set):
				_rd.free_rid(uniform_set)
		for buffer: RID in _buffers.values():
			if buffer.is_valid():
				_rd.free_rid(buffer)
		if _drawn_sampler.is_valid():
			_rd.free_rid(_drawn_sampler)
		for texture: RID in _drawn_rids:
			if texture.is_valid():
				_rd.free_rid(texture)
		_drawn_rids.clear()
		for texture: RID in [_surface_rid, _foam_rid, _drift_rid, _derivative_rid, _breaker_rid, _cover_rid, _far_bed_rid]:
			if texture.is_valid():
				_rd.free_rid(texture)
		for pipeline: RID in _pipelines.values():
			if pipeline.is_valid():
				_rd.free_rid(pipeline)
		for shader: RID in _shaders.values():
			if shader.is_valid():
				_rd.free_rid(shader)
	_sets.clear()
	_buffers.clear()
	_pipelines.clear()
	_shaders.clear()
	_surface_rid = RID()
	_foam_rid = RID()
	_drift_rid = RID()
	_derivative_rid = RID()
	_breaker_rid = RID()
	_cover_rid = RID()
	_far_bed_rid = RID()
	_drawn_sampler = RID()
	grid_size = 0
	_bed.clear()
	_reset_pending = false
	_progress_mutex.lock()
	_progress_generation += 1
	_progress_pending = false
	_progress_signal_m_s = 0.0
	_progress_mutex.unlock()
	_progress_interval_s = 0.0
	_rd = null


func _shader_defines() -> String:
	return "#version 450\n" \
		+ "#define WATER_DENSITY %.6f\n" % OceanSolver.WATER_DENSITY_KG_M3 \
		+ "#define SHORE_FOAM_RETENTION_S %.3f\n" % config.foam_retention_s \
		+ "#define SHORE_MAX_BACKLOG_S %.6f\n" % config.max_backlog_s \
		+ "#define SHORE_RELAXATION_RATE_HZ %.4f\n" % config.relaxation_rate_hz \
		+ "#define SHORE_RAMP_S %.3f\n" % config.relaxation_ramp_s \
		+ "#define SHORE_DRAG %.5f\n" % config.drag_coefficient \
		+ "#define SHORE_INFILTRATION_M_S %.5f\n" % config.infiltration_rate_m_s \
		+ "#define SHORE_INFILTRATION_FILM_M %.4f\n" % config.infiltration_film_m \
		+ "#define SHORE_SAND_DRYING_S %.3f\n" % SAND_DRYING_S \
		+ "layout(set = 0, binding = 33) uniform sampler2D drawn_profile;\n" \
		+ "layout(set = 0, binding = 34) uniform sampler2D drawn_travel;\n" \
		+ "layout(std430, set = 0, binding = 35) readonly buffer DrawnTable { vec4 drawn_params[5]; vec4 drawn_waves[32]; };\n"


func _create_resources() -> bool:
	var common := _shader_defines()
	for file: String in ["ocean_drawn_wave.gdshaderinc", "ocean_deformation.gdshaderinc", "ocean_shore_common.comp"]:
		common += FileAccess.get_file_as_string(SHADER_DIR + file) + "\n"
	for stage: String in STAGES:
		var spirv := ShaderCache.compile(_rd, "ocean_shore_" + stage,
			common + FileAccess.get_file_as_string(SHADER_DIR + "ocean_shore_" + stage + ".comp"))
		if not spirv.compile_error_compute.is_empty():
			push_error("Ocean shore stage '%s' compile error:\n%s" % [stage, spirv.compile_error_compute])
			return false
		_shaders[stage] = _rd.shader_create_from_spirv(spirv)
		_pipelines[stage] = _rd.compute_pipeline_create(_shaders[stage])
	var pixels := grid_size * grid_size
	_buffers.bed = _rd.storage_buffer_create(pixels * 8, _bed_bytes())
	_buffers.balance = _rd.storage_buffer_create(pixels * 16)
	_buffers.slopes = _rd.storage_buffer_create(pixels * 64)
	for name: String in ["state", "foam", "drift", "completed_state", "completed_foam", "completed_drift"]:
		_buffers[name] = _rd.storage_buffer_create(pixels * 32)
	_buffers.control = _rd.storage_buffer_create(CONTROL_BYTES, PackedByteArray(),
		RenderingDevice.STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT)
	_buffers.events = _rd.storage_buffer_create(MAX_FORCES * 32)
	_buffers.pressures = _rd.storage_buffer_create(MAX_FORCES * 16)
	_surface_rid = _texture()
	_foam_rid = _texture()
	_drift_rid = _texture()
	_derivative_rid = _texture()
	_breaker_rid = _texture(true)
	_cover_rid = _texture(true)
	_drawn_rids = [_data_texture(OceanDrawnWaves.PROFILE_SIZE, drawn.profile_data),
		_data_texture(OceanDrawnWaves.TRAVEL_SIZE, drawn.travel_data)]
	var table := drawn.buffer_bytes()
	_buffers.drawn = _rd.storage_buffer_create(table.size(), table)
	_far_bed_rid = _create_far_bed()
	_drawn_sampler = _rd.sampler_create(_linear_clamp_state())
	for stage: String in STAGES:
		var uniforms: Array[RDUniform] = [
			_uniform(1, _buffers.bed),
			_uniform(2, _buffers.state), _uniform(3, _buffers.foam),
			_uniform(4, _buffers.completed_state), _uniform(5, _buffers.completed_foam),
			_uniform(6, _buffers.control),
			_uniform(10, _surface_rid, true), _uniform(11, _foam_rid, true),
			_uniform(12, _buffers.events), _uniform(13, _buffers.pressures),
			_uniform(14, _derivative_rid, true),
			_uniform(15, _buffers.balance),
			_uniform(16, _buffers.slopes),
			_uniform(24, _breaker_rid, true),
			_uniform(25, _cover_rid, true),
			_uniform(36, _buffers.drift), _uniform(37, _buffers.completed_drift),
			_uniform(38, _drift_rid, true),
			_sampler_uniform(33, _drawn_sampler, _drawn_rids[0]),
			_sampler_uniform(34, _drawn_sampler, _drawn_rids[1]),
			_uniform(35, _buffers.drawn),
		]
		_sets[stage] = _rd.uniform_set_create(uniforms, _shaders[stage], 0)
	return true


func _reset_render() -> void:
	_reset_pending = false
	_progress_mutex.lock()
	_progress_generation += 1
	_progress_pending = false
	_progress_unfinished_s = 0.0
	_clock_owed[0] = 0.0
	_substeps_owed = 0
	_progress_signal_m_s = 2.0 * sqrt(config.gravity_m_s2 * config.offshore_depth_m)
	_progress_mutex.unlock()
	_progress_interval_s = 0.0
	_rd.buffer_clear(_buffers.control, 0, CONTROL_BYTES)
	var pc := _push_constants(0.0, 0.0, 0, 0)
	var cl := _rd.compute_list_begin()
	_dispatch(cl, "init", pc, grid_size / 8, grid_size / 8, 1)
	_dispatch(cl, "output", pc, grid_size / 8, grid_size / 8, 1)
	_rd.compute_list_end()


func _read_progress_render() -> void:
	_progress_mutex.lock()
	if _progress_pending:
		_progress_mutex.unlock()
		return
	_progress_pending = true
	var generation := _progress_generation
	_progress_mutex.unlock()
	_progress_interval_s = 0.0
	_rd.buffer_get_data_async(_buffers.control, _store_progress.bind(generation), 0, 64)


func _store_progress(data: PackedByteArray, generation: int) -> void:
	_progress_mutex.lock()
	if generation == _progress_generation:
		_progress_pending = false
		if data.size() == 64:
			# Time the clock had left after that frame: a macro step cut short, or one never started.
			var owed_s := data.decode_float(8)
			_progress_unfinished_s = data.decode_float(4) \
				+ (owed_s if owed_s + 1.0e-6 >= config.macro_step_s else 0.0)
			# No substep has measured it yet: keep the bound the reset set.
			if data.decode_float(36) > 0.0:
				_progress_signal_m_s = data.decode_float(36)
	_progress_mutex.unlock()


func _inside_forces(forces: PackedVector4Array, pressure: bool) -> PackedVector4Array:
	var inside := PackedVector4Array()
	for force in forces:
		if not is_finite(force.x) or not is_finite(force.y) \
				or not is_finite(force.z) or not is_finite(force.w) \
			or absf(force.x) >= config.domain_m * 0.5 or absf(force.y) >= config.domain_m * 0.5:
			continue
		if pressure and force.z <= 0.0:
			continue
		inside.append(Vector4(force.x, force.y, force.z, maxf(force.w, 0.6)) if pressure else force)
		if inside.size() == MAX_FORCES:
			break
	return inside


func _push_constants(delta_s: float, time_s: float, impulses: int, pressures: int) -> PackedByteArray:
	var pc := PackedFloat32Array([
		config.domain_m, config.domain_m / float(grid_size), config.gravity_m_s2, config.dry_depth_m,
		delta_s, time_s, config.macro_step_s, config.sponge_width_m]).to_byte_array()
	pc.append_array(PackedInt32Array([grid_size, impulses, pressures, MAX_FORCES,
		0, 0, 1 if config.open_boundaries_enabled else 0, 0]).to_byte_array())
	return pc


func _dispatch(cl: int, stage: String, pc: PackedByteArray, x: int, y: int, z: int) -> void:
	_rd.compute_list_bind_compute_pipeline(cl, _pipelines[stage])
	_rd.compute_list_bind_uniform_set(cl, _sets[stage], 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch(cl, x, y, z)
	_rd.compute_list_add_barrier(cl)


func _dispatch_schedule(cl: int, pc: PackedByteArray, mode: int) -> void:
	pc.encode_s32(48, mode)
	_dispatch(cl, "schedule", pc, 1, 1, 1)


## One Heun stage: fluxes, then the ring pulled to the drawn waves.
func _dispatch_stage(cl: int, pc: PackedByteArray, stage: int) -> int:
	pc.encode_s32(52, stage)
	_dispatch_indirect(cl, "reconstruct", pc)
	_dispatch_indirect(cl, "update", pc)
	cl = _mark(cl, "shore/finite_volume")
	_dispatch_indirect(cl, "relax", pc)
	return _mark(cl, "shore/relaxation")


func _mark(cl: int, name: String) -> int:
	if not profiling:
		return cl
	_rd.compute_list_end()
	_rd.capture_timestamp(name)
	return _rd.compute_list_begin()


## Over the grid while a substep is active, over nothing past the last one.
func _dispatch_indirect(cl: int, stage: String, pc: PackedByteArray) -> void:
	_rd.compute_list_bind_compute_pipeline(cl, _pipelines[stage])
	_rd.compute_list_bind_uniform_set(cl, _sets[stage], 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch_indirect(cl, _buffers.control, 48)
	_rd.compute_list_add_barrier(cl)


func _texture(half_precision: bool = false) -> RID:
	var format := RDTextureFormat.new()
	format.width = grid_size
	format.height = grid_size
	format.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT if half_precision \
		else RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	return _rd.texture_create(format, RDTextureView.new(), [])


func _data_texture(size: Vector2i, data: PackedByteArray) -> RID:
	var format := RDTextureFormat.new()
	format.width = size.x
	format.height = size.y
	format.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	return _rd.texture_create(format, RDTextureView.new(), [data])


## One deep texel when the host declares no bed: get_far_domain_m() is 0 then.
func _create_far_bed() -> RID:
	var heights := _far_bed if not _far_bed.is_empty() else PackedFloat32Array([0.0])
	var format := RDTextureFormat.new()
	format.width = int(sqrt(float(heights.size())))
	format.height = format.width
	format.format = RenderingDevice.DATA_FORMAT_R32_SFLOAT
	format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	return _rd.texture_create(format, RDTextureView.new(), [heights.to_byte_array()])


func _uniform(binding: int, rid: RID, image: bool = false) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE if image else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uniform.binding = binding
	uniform.add_id(rid)
	return uniform


static func _linear_clamp_state() -> RDSamplerState:
	var state := RDSamplerState.new()
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	return state


func _sampler_uniform(binding: int, sampler: RID, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform.binding = binding
	uniform.add_id(sampler)
	uniform.add_id(texture)
	return uniform
