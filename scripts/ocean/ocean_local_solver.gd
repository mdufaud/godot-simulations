class_name OceanLocalSolver
extends RefCounted
## Waves that floating bodies make, in a window that follows the camera: linear
## waves over a flat sea bed, stepped exactly in Fourier space.

const SHADER_DIR := "res://shaders/ocean/"
const FIXED_DT := 1.0 / 30.0
const MAX_SUBSTEPS_PER_RENDER := 8
const MAX_IMPULSES := 8
const NUM_SPECTRA := 2
const WAKE_DOMAIN_M := 64.0
const MIN_WAKE_WAVELENGTH_M := 2.0
const GRID_SIZES := [128, 256]
const STAGES := ["butterfly", "pack", "fft", "transpose", "spectral", "assemble", "output"]

var _rd: RenderingDevice
var _size := 0
var _water_depth_m := 80.0
var _shaders := {}
var _pipelines := {}
var _uniform_sets := {}
var _butterfly_buffer := RID()
var _fft_buffer := RID()
var _force_buffer := RID()
var _pressure_buffer := RID()
var _states: Array[RID] = []
var _output := RID()
var _previous_index := 0
var _current_index := 1
var _previous_center := Vector2.ZERO
var _state_center := Vector2.ZERO
var _from_rest := true
var _pending_impulses := PackedVector4Array()
var _pressure_forces := PackedVector4Array()
var _accumulator_s := 0.0
var _simulation_time_s := 0.0
var _previous_time_s := 0.0
var _clock_started := false
var _wake_center_xz := Vector2.ZERO
var _current_m_s := Vector2.ZERO
var _initialized := false
var _reset_pending := false


func init_render(wake_n: int, depth_m: float) -> bool:
	free_render()
	if depth_m <= 0.0 or not GRID_SIZES.has(wake_n):
		push_error("OceanLocalSolver requires a water depth and a supported grid")
		return false
	_rd = GpuPreflight.device("OceanLocalSolver")
	if _rd == null:
		return false
	_size = wake_n
	_water_depth_m = maxf(depth_m, 2.0)
	if not _compile_stages():
		free_render()
		return false
	var log2n := int(log(float(_size)) / log(2.0) + 0.5)
	_force_buffer = _rd.storage_buffer_create(MAX_IMPULSES * 16)
	_pressure_buffer = _rd.storage_buffer_create(MAX_IMPULSES * 16)
	_butterfly_buffer = _rd.storage_buffer_create(log2n * _size * 16)
	_fft_buffer = _rd.storage_buffer_create(_size * _size * 2 * NUM_SPECTRA * 8)
	for _index in 3:
		_states.append(_create_texture(RenderingDevice.DATA_FORMAT_R32G32_SFLOAT))
	_output = _create_texture(RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT)
	for source in 3:
		for target in 3:
			if source == target:
				continue
			for stage in STAGES:
				_uniform_sets["%s_%d_%d" % [stage, source, target]] = _create_uniform_set(
					stage, _states[source], _states[target])
	_reset_state()
	var cl := _rd.compute_list_begin()
	_dispatch(cl, "butterfly", 0, 1, _pack_params(Vector2.ZERO, 0.0, 0),
		maxi(_size / 128, 1), log2n, 1)
	_rd.compute_list_end()
	_initialized = true
	return true


func step_render(delta_s: float, time_s: float, center_xz: Vector2,
		current_m_s: Vector2, wake_impulses: PackedVector4Array,
		pressure_forces: PackedVector4Array = PackedVector4Array()) -> void:
	if not _initialized:
		return
	if _reset_pending:
		_reset_state()
	_current_m_s = current_m_s
	_wake_center_xz = center_xz
	_pressure_forces.clear()
	for force in pressure_forces:
		if _pressure_forces.size() >= MAX_IMPULSES:
			break
		if not is_finite(force.x) or not is_finite(force.y) \
				or not is_finite(force.z) or not is_finite(force.w) \
				or force.z <= 0.0:
			continue
		_pressure_forces.append(Vector4(force.x, force.y, force.z, maxf(force.w, 0.6)))
	_upload_pressure_forces()
	for impulse in wake_impulses:
		if not is_finite(impulse.x) or not is_finite(impulse.y) \
				or not is_finite(impulse.z) or not is_finite(impulse.w):
			continue
		_accumulate_impulse(impulse)
	if not _clock_started:
		_simulation_time_s = time_s - maxf(delta_s, 0.0)
		_previous_time_s = _simulation_time_s
		_clock_started = true
	_accumulator_s += maxf(delta_s, 0.0)
	var substeps := 0
	var impulse_count := mini(_pending_impulses.size(), MAX_IMPULSES)
	if impulse_count > 0 and _accumulator_s >= FIXED_DT:
		_upload_impulses()
	while _accumulator_s >= FIXED_DT and substeps < MAX_SUBSTEPS_PER_RENDER:
		var first_substep := substeps == 0
		_simulation_time_s += FIXED_DT
		_previous_time_s = _simulation_time_s - FIXED_DT
		_advance(impulse_count if first_substep else 0)
		if first_substep:
			_pending_impulses.clear()
		_accumulator_s -= FIXED_DT
		substeps += 1
	var alpha := clampf(_accumulator_s / FIXED_DT, 0.0, 1.0)
	var cl := _rd.compute_list_begin()
	_dispatch(cl, "output", _previous_index, _current_index,
		_pack_params(_wake_center_xz, alpha, 0), _size / 16, _size / 16, 1)
	_rd.compute_list_end()


func get_wake_texture_rid() -> RID:
	return _output


func wake_center() -> Vector2:
	return _wake_center_xz


func state() -> Dictionary:
	return {
		"initialized": _initialized,
		"wake_center": _wake_center_xz,
		"previous_time_s": _previous_time_s,
		"current_time_s": _simulation_time_s,
		"interpolation_alpha": clampf(_accumulator_s / FIXED_DT, 0.0, 1.0),
	}


func request_reset() -> void:
	_reset_pending = true


func set_water_depth(depth_m: float) -> void:
	var next_depth := maxf(depth_m, 2.0)
	if absf(next_depth - _water_depth_m) <= 0.001:
		return
	_water_depth_m = next_depth
	if _initialized:
		request_reset()


func get_water_depth() -> float:
	return _water_depth_m


static func shader_header(size: int) -> String:
	return "#version 450\n#define LOCAL_N %du\n#define LOCAL_N_I %d\n#define LOCAL_SPECTRA %du\n#define MAX_IMPULSES %du\n#define WATER_DENSITY %.6f\n\n" % [
		size, size, NUM_SPECTRA, MAX_IMPULSES, OceanSolver.WATER_DENSITY_KG_M3]


static func domain_defines() -> String:
	return "#define LOCAL_WAKE_DOMAIN_M %.6f\n" % WAKE_DOMAIN_M


func estimate_vram_bytes() -> int:
	if _size == 0:
		return 0
	var pixels := _size * _size
	var butterfly_bytes := int(log(float(_size)) / log(2.0)) * _size * 16
	return pixels * (3 * 8 + 8 + 2 * NUM_SPECTRA * 8) + butterfly_bytes + 2 * MAX_IMPULSES * 16


func free_render() -> void:
	_initialized = false
	if _rd != null:
		var owned: Array = _uniform_sets.values()
		owned.append_array([_butterfly_buffer, _fft_buffer, _force_buffer, _pressure_buffer, _output])
		owned.append_array(_states)
		owned.append_array(_pipelines.values())
		owned.append_array(_shaders.values())
		for rid: RID in owned:
			if rid.is_valid():
				_rd.free_rid(rid)
	_uniform_sets.clear()
	_pipelines.clear()
	_shaders.clear()
	_states.clear()
	_butterfly_buffer = RID()
	_fft_buffer = RID()
	_force_buffer = RID()
	_pressure_buffer = RID()
	_output = RID()
	_size = 0
	_pending_impulses.clear()
	_pressure_forces.clear()
	_accumulator_s = 0.0
	_simulation_time_s = 0.0
	_previous_time_s = 0.0
	_clock_started = false
	_reset_pending = false
	_rd = null


func _compile_stages() -> bool:
	var common := shader_header(_size) + FileAccess.get_file_as_string(SHADER_DIR + "ocean_local_common.comp")
	for stage in STAGES:
		var spirv := ShaderCache.compile(_rd, "ocean_local_%s_%d" % [stage, _size],
			common + "\n" + FileAccess.get_file_as_string(SHADER_DIR + "ocean_local_" + stage + ".comp"))
		if not spirv.compile_error_compute.is_empty():
			push_error("Ocean local stage '%s' compile error:\n%s" % [stage, spirv.compile_error_compute])
			return false
		_shaders[stage] = _rd.shader_create_from_spirv(spirv)
		_pipelines[stage] = _rd.compute_pipeline_create(_shaders[stage])
	return true


func _reset_state() -> void:
	_reset_pending = false
	_accumulator_s = 0.0
	_simulation_time_s = 0.0
	_previous_time_s = 0.0
	_clock_started = false
	_pending_impulses.clear()
	for texture in _states:
		_rd.texture_clear(texture, Color(0, 0, 0, 0), 0, 1, 0, 1)
	_rd.texture_clear(_output, Color(0, 0, 0, 0), 0, 1, 0, 1)
	_previous_index = 0
	_current_index = 1
	_previous_center = _wake_center_xz
	_state_center = _wake_center_xz
	_from_rest = true


func _accumulate_impulse(impulse: Vector4) -> void:
	for i in _pending_impulses.size():
		var pending := _pending_impulses[i]
		if Vector2(pending.x, pending.y).distance_to(Vector2(impulse.x, impulse.y)) <= 1.0:
			_pending_impulses[i] = _merge_impulses(pending, impulse)
			return
	if _pending_impulses.size() < MAX_IMPULSES:
		_pending_impulses.append(impulse)
		return
	var nearest_index := 0
	var nearest_distance := INF
	for i in _pending_impulses.size():
		var pending := _pending_impulses[i]
		var distance := Vector2(pending.x, pending.y).distance_squared_to(
			Vector2(impulse.x, impulse.y))
		if distance < nearest_distance:
			nearest_distance = distance
			nearest_index = i
	_pending_impulses[nearest_index] = _merge_impulses(
		_pending_impulses[nearest_index], impulse)


func _merge_impulses(a: Vector4, b: Vector4) -> Vector4:
	var a_weight := Vector2(a.z, a.w).length()
	var b_weight := Vector2(b.z, b.w).length()
	var total_weight := a_weight + b_weight
	var position := (Vector2(a.x, a.y) * a_weight + Vector2(b.x, b.y) * b_weight) \
		/ total_weight if total_weight > 1.0e-8 else (Vector2(a.x, a.y) + Vector2(b.x, b.y)) * 0.5
	return Vector4(position.x, position.y, a.z + b.z, a.w + b.w)


func _advance(impulse_count: int) -> void:
	var source := _current_index
	var target := 3 - _previous_index - _current_index
	_previous_center = _state_center
	_state_center = _wake_center_xz
	var forward := _pack_params(_state_center, FIXED_DT, impulse_count, true)
	var inverse := _pack_params(_state_center, FIXED_DT, impulse_count)
	var cl := _rd.compute_list_begin()
	_dispatch(cl, "pack", source, target, forward, _size / 16, _size / 16, 1)
	_transform(cl, source, target, forward)
	_dispatch(cl, "spectral", source, target, forward, _size / 16, _size / 16, 1)
	_transform(cl, source, target, inverse)
	_dispatch(cl, "assemble", source, target, forward, _size / 16, _size / 16, 1)
	_rd.compute_list_end()
	_previous_index = source
	_current_index = target
	_from_rest = false


func _transform(cl: int, source: int, target: int, params: PackedByteArray) -> void:
	_dispatch(cl, "fft", source, target, params, 1, _size, NUM_SPECTRA)
	_dispatch(cl, "transpose", source, target, params, _size / 32, _size / 32, NUM_SPECTRA)
	_dispatch(cl, "fft", source, target, params, 1, _size, NUM_SPECTRA)


func _pack_params(window_center: Vector2, step: float, impulse_count: int, forward := false) -> PackedByteArray:
	var params := PackedFloat32Array([
		WAKE_DOMAIN_M, _water_depth_m, step, MIN_WAKE_WAVELENGTH_M,
		_state_center.x, _state_center.y, _previous_center.x, _previous_center.y,
		_current_m_s.x, _current_m_s.y, window_center.x, window_center.y]).to_byte_array()
	params.append_array(PackedInt32Array([impulse_count, _pressure_forces.size(),
		1 if forward else 0, 1 if _from_rest else 0]).to_byte_array())
	return params


func _upload_impulses() -> void:
	var bytes := PackedByteArray()
	bytes.resize(MAX_IMPULSES * 16)
	for i in mini(_pending_impulses.size(), MAX_IMPULSES):
		var impulse := _pending_impulses[i]
		bytes.encode_float(i * 16, impulse.x)
		bytes.encode_float(i * 16 + 4, impulse.y)
		bytes.encode_float(i * 16 + 8, impulse.z)
		bytes.encode_float(i * 16 + 12, impulse.w)
	_rd.buffer_update(_force_buffer, 0, bytes.size(), bytes)


func _upload_pressure_forces() -> void:
	var bytes := PackedByteArray()
	bytes.resize(MAX_IMPULSES * 16)
	for i in _pressure_forces.size():
		var force := _pressure_forces[i]
		bytes.encode_float(i * 16, force.x)
		bytes.encode_float(i * 16 + 4, force.y)
		bytes.encode_float(i * 16 + 8, force.z)
		bytes.encode_float(i * 16 + 12, force.w)
	_rd.buffer_update(_pressure_buffer, 0, bytes.size(), bytes)


func _dispatch(cl: int, stage: String, source: int, target: int,
		params: PackedByteArray, groups_x: int, groups_y: int, groups_z: int) -> void:
	_rd.compute_list_bind_compute_pipeline(cl, _pipelines[stage])
	_rd.compute_list_bind_uniform_set(cl, _uniform_sets["%s_%d_%d" % [stage, source, target]], 0)
	_rd.compute_list_set_push_constant(cl, params, params.size())
	_rd.compute_list_dispatch(cl, groups_x, groups_y, groups_z)
	_rd.compute_list_add_barrier(cl)


func _create_uniform_set(stage: String, source: RID, target: RID) -> RID:
	var uniforms: Array[RDUniform] = [
		_image_uniform(0, source),
		_image_uniform(1, target),
		_image_uniform(2, _output),
		_buffer_uniform(3, _butterfly_buffer),
		_buffer_uniform(4, _fft_buffer),
		_buffer_uniform(5, _force_buffer),
		_buffer_uniform(6, _pressure_buffer),
		_image_uniform(7, target),
	]
	return _rd.uniform_set_create(uniforms, _shaders[stage], 0)


func _create_texture(format: RenderingDevice.DataFormat) -> RID:
	var settings := RDTextureFormat.new()
	settings.width = _size
	settings.height = _size
	settings.format = format
	settings.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	return _rd.texture_create(settings, RDTextureView.new(), [])


func _image_uniform(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform.binding = binding
	uniform.add_id(texture)
	return uniform


func _buffer_uniform(binding: int, buffer: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uniform.binding = binding
	uniform.add_id(buffer)
	return uniform
