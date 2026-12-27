extends "res://tests/test_case.gd"
## GPU contract of the coast water (ocean_water.gdshaderinc): the simulation near the sand under the drawn waves.

const TextureReadback := preload("res://scripts/core/texture_readback.gd")
const STORM := preload("res://resources/ocean/presets/storm.tres")
const BREEZE := preload("res://resources/ocean/presets/breeze.tres")
const SHADER_DIR := "res://shaders/ocean/"
const FRAME_S := 1.0 / 30.0
const STEPS_PER_FRAME := 6
## The ring takes the incoming wave only: what returns from the beach still passes over it.
const RING_RETURN_SHARE := 0.3
const SPIKE_S := 0.25
## Largest height change after a new spectrum, against the usual one.
const RECOVERY_RATIO := 1.5
const SPIKES := 4
const SPIKE_SLICES := 10
const SPIKE_AFTER_S := 6.0
const SPIKE_TOLERANCE_M := 0.02
const FINE_STEP_S := 1.0 / 120.0
## d eta/dt is the slope of the segment the display interpolates on.
const RATE_TOLERANCE_M_S := 0.01
## Steeper ground is a solid: the display shows the level of the water around it.
const SOLID_SLOPE := 0.35
const VOLUME_DRIFT := 0.02
## Include decode against the texel, at cell centres.
const SAMPLE_TOLERANCE := 0.001
const ROCK_CENTER_M := Vector2(-28.0, 0.0)
const ROCK_RADIUS_M := 4.0
const ROCK_TOP_M := 10.0
## Height of the beach island above the deep bed.
const BEACH_CREST_M := 24.0
const QUERY_TOLERANCE_M := 0.03
const VELOCITY_TOLERANCE_M_S := 0.05
const QUERIES_PER_KIND := 40
## Height wave of the wind sea riding on the simulation.
const QUERY_WAVE_M := 0.8
const QUERY_WAVE_CYCLES := 2.0
## Height of the swell put into cascade 0, which a coast query must not see.
const HIDDEN_SWELL_M := 2.0
## (frames per second, simulated seconds) the coast clock must keep up with.
const CLOCK_RATES: Array[Vector2] = [Vector2(30, 2), Vector2(60, 2), Vector2(144, 1)]
const WETNESS_SAMPLE_S := 0.5
## Ground this high stays above a breeze's run-up.
const DRY_SAND_M := 1.5

var _solver: OceanSolver
var _rd: RenderingDevice
var _time := 0.0
var _size := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await process_frame
	await process_frame
	_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		_check(false, "no RenderingDevice")
		_finish("ocean_water_contract")
		return
	_check_gdshader_include()
	await _check_frame_spikes()
	if await _start(STORM):
		await _check_ring_and_target()
		await _check_rate()
		await _check_spectrum_change()
		await _check_clock()
		await _check_include_read()
		await _stop()
	if await _start(STORM, true):
		await _advance(10.0)
		await _check_wetness()
		await _check_budget()
		# Overwrites the FFT textures: nothing steps the solver after it.
		await _check_queries()
		await _stop()
	if await _start(BREEZE):
		await _check_volume()
		await _stop()
	await _check_controller()
	_finish("ocean_water_contract")


## Island with a dry top, and a shallow spit that reaches the window edge. The
## reader checks need dry sand and a dry rock above the storm surge: beach.
static func _bed_height(local: Vector2, beach: bool) -> float:
	var height := -16.0 + (BEACH_CREST_M if beach else 17.5) * exp(-local.length_squared() / 1800.0)
	if local.x > 0.0:
		height = maxf(height, -0.5 - 16.0 * smoothstep(8.0, 30.0, absf(local.y)))
	if beach and local.distance_to(ROCK_CENTER_M) < ROCK_RADIUS_M:
		height = maxf(height, ROCK_TOP_M)
	return height


func _start(preset: OceanPreset, beach := false) -> bool:
	_time = 0.0
	_solver = OceanSolver.new()
	_solver.map_size = 256
	_solver.quality_tier = OceanQualityProfile.Tier.LOW
	_solver.water_depth = OceanShoreSolver.RING_DEPTH_M
	_solver.foam_near_enabled = false
	preset.over_coast().apply_to(_solver)
	_solver.shore_enabled = true
	var shore := _solver.shore_solver
	shore.config.use_sim_surface()
	_size = shore.config.resolution_cells(_solver.quality_tier)
	var bed := OceanGround.of_points(func(world: Vector2) -> float: return _bed_height(world, beach))
	_solver.shore_bathymetry = OceanShoreSolver.bed_from(bed, _size, shore.config.domain_m,
		-OceanShoreSolver.RING_DEPTH_M)
	shore.drawn = OceanDrawnWaves.new()
	shore.drawn.config = preset.surf
	shore.drawn.build(bed)
	shore.significant_height_m = _solver.dominant_wave().significant_height_m
	RenderingServer.call_on_render_thread(_solver.init_render)
	for frame in 240:
		await process_frame
		if _solver.initialized:
			break
	_check(_solver.initialized and shore.get_water_state_rid().is_valid(),
		"%s coast did not initialize" % preset.display_name)
	return _solver.initialized


func _stop() -> void:
	RenderingServer.call_on_render_thread(_solver.free_render)
	await RenderingServer.frame_post_draw
	_solver = null


func _step(delta_s: float) -> void:
	_time += delta_s
	_solver.sim_time = _time
	RenderingServer.call_on_render_thread(_solver.step_render.bind(delta_s, _time))


func _advance(seconds: float) -> void:
	var frames := roundi(seconds / FRAME_S)
	for frame in frames:
		_step(FRAME_S)
		if frame % STEPS_PER_FRAME == STEPS_PER_FRAME - 1 or frame == frames - 1:
			await process_frame


## state and shape as rgba32f, cover as its rgba16f decoded, all four floats per cell.
func _water() -> Dictionary:
	await RenderingServer.frame_post_draw
	var shore := _solver.shore_solver
	var pixels := _size * _size
	var state: PackedByteArray = await TextureReadback.new().read_layer(shore.get_water_state_rid(), 0, pixels * 16)
	var shape: PackedByteArray = await TextureReadback.new().read_layer(shore.get_water_shape_rid(), 0, pixels * 16)
	var half: PackedByteArray = await TextureReadback.new().read_layer(shore.get_water_cover_rid(), 0, pixels * 8)
	if state.size() != pixels * 16 or shape.size() != pixels * 16 or half.size() != pixels * 8:
		_check(false, "water texture readback failed")
		return {}
	var cover := PackedFloat32Array()
	cover.resize(pixels * 4)
	for index in pixels * 4:
		cover[index] = half.decode_half(index * 2)
	return {"state": state.to_float32_array(), "shape": shape.to_float32_array(), "cover": cover}


func _invalid(water: Dictionary) -> int:
	var count := 0
	for key: String in water:
		for value: float in water[key]:
			if not is_finite(value):
				count += 1
	return count


## (lowest ring weight, largest |eta - long wave| on the wet ring, largest |long wave|)
func _ring(water: Dictionary) -> Vector3:
	var lowest := INF
	var error := 0.0
	var amplitude := 0.0
	for y in _size:
		for x in _size:
			if x > 0 and y > 0 and x < _size - 1 and y < _size - 1:
				continue
			var i := (y * _size + x) * 4
			lowest = minf(lowest, water.cover[i])
			if water.state[i + 3] > 0.05:
				error = maxf(error, absf(water.state[i] - water.cover[i + 1]))
				amplitude = maxf(amplitude, absf(water.cover[i + 1]))
	return Vector3(lowest, error, amplitude)


func _check_ring_and_target() -> void:
	var lowest := INF
	var error := 0.0
	var amplitude := 0.0
	var invalid := 0
	for second in 10:
		await _advance(1.0)
		var water := await _water()
		if water.is_empty():
			return
		var ring := _ring(water)
		lowest = minf(lowest, ring.x)
		error = maxf(error, ring.y)
		amplitude = maxf(amplitude, ring.z)
		invalid += _invalid(water)
	print("OCEAN WATER storm ring weight-min=%.4f long-target-error=%.5f long-max=%.3f invalid=%d" % [
		lowest, error, amplitude, invalid])
	_check(lowest > 0.999, "outer ring weight fell to %.4f" % lowest)
	_check(error < RING_RETURN_SHARE * amplitude, "the ring left the drawn wave by %.4f m" % error)
	_check(amplitude > 0.1, "storm long wave is flat: the target check proves nothing")
	_check(invalid == 0, "%d non-finite water values" % invalid)


## Largest displayed height change over the cells wet in both frames.
func _change(before: Dictionary, water: Dictionary) -> float:
	var change := 0.0
	for cell in _size * _size:
		var i := cell * 4
		if water.state[i + 3] > 0.05 and before.state[i + 3] > 0.05:
			change = maxf(change, absf(water.state[i] - before.state[i]))
	return change


## A slow frame leaves the very water that the same time in small steps leaves.
func _check_frame_spikes() -> void:
	var ends: Array[PackedFloat32Array] = []
	for slices: int in [1, SPIKE_SLICES]:
		if not await _start(STORM):
			return
		await _advance(SPIKE_AFTER_S)
		for frame in SPIKES:
			for slice in slices:
				_step(SPIKE_S / slices)
				if slice % STEPS_PER_FRAME == STEPS_PER_FRAME - 1 or slice == slices - 1:
					await process_frame
			_step(FRAME_S)
			await process_frame
		var water := await _water()
		_check(_invalid(water) == 0, "%d non-finite water values after slow frames" % _invalid(water))
		ends.append(water.state)
		await _stop()
	var apart := 0.0
	for i in range(0, ends[0].size(), 4):
		apart = maxf(apart, absf(ends[0][i] - ends[1][i]))
	print("OCEAN WATER slow frames against small steps: %.4f m apart at most" % apart)
	_check(apart < SPIKE_TOLERANCE_M, "slow frames leave the surface %.3f m from where small steps do" % apart)


func _steep_cells() -> PackedByteArray:
	const REACH := 4
	var steep := PackedByteArray()
	steep.resize(_size * _size)
	var bed := _solver.shore_bathymetry
	var run := float(REACH) * _solver.shore_solver.get_window().w
	for y in _size:
		for x in _size:
			var cell := y * _size + x
			for side: Vector2i in [Vector2i(REACH, 0), Vector2i(-REACH, 0), Vector2i(0, REACH), Vector2i(0, -REACH)]:
				var beside := clampi(y + side.y, 0, _size - 1) * _size + clampi(x + side.x, 0, _size - 1)
				if bed[cell] - bed[beside] > SOLID_SLOPE * run:
					steep[cell] = 1
	return steep


func _check_rate() -> void:
	# The spikes leave a backlog that pins the interpolation: drain it first.
	await _advance(2.0)
	_step(FINE_STEP_S)
	await process_frame
	var before := await _water()
	var steep := _steep_cells()
	var compared := 0
	var worst := 0.0
	var square := 0.0
	for frame in 8:
		_step(FINE_STEP_S)
		await process_frame
		var water := await _water()
		if water.is_empty() or before.is_empty():
			return
		for cell in _size * _size:
			var i := cell * 4
			# An unchanged rate marks the same pair of solver states.
			if steep[cell] == 1 or water.state[i + 3] <= 0.05 or before.state[i + 3] <= 0.05 \
					or water.shape[i + 2] != before.shape[i + 2]:
				continue
			var difference: float = (water.state[i] - before.state[i]) / FINE_STEP_S
			worst = maxf(worst, absf(difference - water.shape[i + 2]))
			square += difference * difference
			compared += 1
		before = water
	var rms := sqrt(square / float(maxi(compared, 1)))
	print("OCEAN WATER rate compared=%d rms=%.4f worst-error=%.5f" % [compared, rms, worst])
	_check(compared > _size * _size / 2 and rms > 0.05, "too little moving water to check d eta/dt")
	_check(worst < RATE_TOLERANCE_M_S, "d eta/dt is off the finite difference by %.4f m/s" % worst)


## A sea slider or a preset with the same surf leaves the water where it is.
func _check_spectrum_change() -> void:
	await _advance(1.0)
	var before := await _water()
	_step(FRAME_S)
	await process_frame
	var middle := await _water()
	_solver.mark_spectrum_dirty()
	_step(FRAME_S)
	await process_frame
	var after := await _water()
	if before.is_empty() or middle.is_empty() or after.is_empty():
		return
	var usual := _change(before, middle)
	var change := _change(middle, after)
	print("OCEAN WATER spectrum-change eta-change usual=%.4f after=%.4f" % [usual, change])
	_check(change < usual * RECOVERY_RATIO, "a spectrum change moved the coast water by %.3f m" % change)


## (clock time, unfinished macro step, unstarted time)
func _clock() -> Vector3:
	var result := {}
	var shore := _solver.shore_solver
	RenderingServer.call_on_render_thread(func():
		result.data = _rd.buffer_get_data(shore._buffers.control, 0, 12))
	await RenderingServer.frame_post_draw
	var data: PackedByteArray = result.data
	return Vector3(data.decode_float(0), data.decode_float(4), data.decode_float(8))


func _check_clock() -> void:
	var shore := _solver.shore_solver
	var macro := shore.config.macro_step_s
	for rate in CLOCK_RATES:
		var frame_s := 1.0 / rate.x
		var worst := 0.0
		var idle := 0
		var substeps := 0
		var frames := roundi(rate.x * rate.y)
		for frame in frames:
			_step(frame_s)
			await process_frame
			idle += int(shore.substeps_dispatched == 0)
			substeps += shore.substeps_dispatched
			if frame % 8 == 7:
				var clock := await _clock()
				worst = maxf(worst, clock.y + clock.z)
		print("OCEAN WATER clock fps=%d behind-max=%.4f substeps-per-frame=%.2f idle-frames=%d/%d" % [
			int(rate.x), worst, float(substeps) / float(frames), idle, frames])
		_check(worst < macro + 0.001, "the coast clock fell %.3f s behind at %d fps" % [worst, int(rate.x)])
	_step(SPIKE_S)
	for frame in 8:
		_step(FRAME_S)
		await process_frame
	var spike := await _clock()
	var spike_lag := _time - (spike.x + spike.y + spike.z)
	print("OCEAN WATER clock after-0.25s-frame behind=%.4f drift=%.5f" % [spike.y + spike.z, spike_lag])
	_check(spike.y + spike.z < macro + 0.001 and absf(spike_lag) < 0.001, "the clock did not catch up after a 0.25 s frame")
	# Far slower than the substep cap can follow: the clock gives time up, never the match with the display.
	for frame in 6:
		_step(1.0)
		await process_frame
	var slow := await _clock()
	var drift := _time - (slow.x + slow.y + slow.z)
	print("OCEAN WATER clock 1-fps behind=%.4f drift=%.5f" % [slow.y + slow.z, drift])
	_check(slow.y + slow.z < shore.config.max_backlog_s + macro + 0.001,
		"the clock backlog grew to %.3f s" % (slow.y + slow.z))
	_check(absf(drift) < 0.001, "the simulated time left the display time by %.3f s" % drift)
	await _advance(2.0)


func _check_include_read() -> void:
	var water := await _water()
	var result := {}
	RenderingServer.call_on_render_thread(_sample_render.bind(result))
	await RenderingServer.frame_post_draw
	if water.is_empty() or not result.has("data"):
		_check(false, "include read back nothing")
		return
	var sampled: PackedFloat32Array = result.data
	var shore := _solver.shore_solver
	var worst := 0.0
	for cell in _size * _size:
		var i := cell * 4
		var expected := [water.state[i], water.state[i + 1], water.state[i + 2], water.state[i + 3],
			water.shape[i], water.shape[i + 1], water.shape[i + 2], water.shape[i + 3],
			water.cover[i], water.cover[i + 1], water.cover[i + 2], water.cover[i + 3]]
		for channel in 12:
			worst = maxf(worst, absf(sampled[cell * 12 + channel] - expected[channel]))
	var bed_error := 0.0
	for cell in _size * _size:
		bed_error = maxf(bed_error, absf(water.shape[cell * 4 + 3] - _solver.shore_bathymetry[cell]))
	print("OCEAN WATER include window=%s sample-error=%.6f bed-error=%.6f" % [
		shore.get_window(), worst, bed_error])
	_check(worst < SAMPLE_TOLERANCE, "include decode differs from the textures by %.5f" % worst)
	_check(bed_error < 0.0001, "window origin shifted the bed by %.4f m" % bed_error)


func _sample_render(result: Dictionary) -> void:
	var source := OceanShoreSolver.shader_header() \
		+ FileAccess.get_file_as_string(SHADER_DIR + "ocean_deformation.gdshaderinc") \
		+ FileAccess.get_file_as_string(SHADER_DIR + "ocean_water.gdshaderinc") + """
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D state_map;
layout(set = 0, binding = 1) uniform sampler2D shape_map;
layout(set = 0, binding = 2) uniform sampler2D cover_map;
layout(set = 0, binding = 3, std430) writeonly buffer Result { float result[]; };
layout(push_constant, std430) uniform Params { vec4 window; };
void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    vec2 world = (vec2(p) + 0.5) * window.w - window.z * 0.5 + window.xy;
    OceanWater water = ocean_water_at(state_map, shape_map, cover_map, window, state_map, 0.0, world);
    float values[12] = float[](water.eta, water.velocity.x, water.velocity.y, water.thickness,
        water.slope.x, water.slope.y, water.eta_rate, water.bed,
        water.weight, water.long_eta, water.foam, water.wetness);
    int base = (p.y * int(window.z / window.w + 0.5) + p.x) * 12;
    for (int i = 0; i < 12; ++i) result[base + i] = values[i];
}
"""
	var spirv := ShaderCache.compile(_rd, "ocean_water_contract", source)
	if not spirv.compile_error_compute.is_empty():
		push_error(spirv.compile_error_compute)
		return
	var shader := _rd.shader_create_from_spirv(spirv)
	var pipeline := _rd.compute_pipeline_create(shader)
	var state := RDSamplerState.new()
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	var sampler := _rd.sampler_create(state)
	var shore := _solver.shore_solver
	var buffer := _rd.storage_buffer_create(_size * _size * 48)
	var uniforms: Array[RDUniform] = []
	for rid: RID in [shore.get_water_state_rid(), shore.get_water_shape_rid(), shore.get_water_cover_rid()]:
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		uniform.binding = uniforms.size()
		uniform.add_id(sampler)
		uniform.add_id(rid)
		uniforms.append(uniform)
	var out := RDUniform.new()
	out.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	out.binding = 3
	out.add_id(buffer)
	uniforms.append(out)
	var uniform_set := _rd.uniform_set_create(uniforms, shader, 0)
	var window := shore.get_window()
	var push := PackedFloat32Array([window.x, window.y, window.z, window.w]).to_byte_array()
	var cl := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(cl, pipeline)
	_rd.compute_list_bind_uniform_set(cl, uniform_set, 0)
	_rd.compute_list_set_push_constant(cl, push, push.size())
	_rd.compute_list_dispatch(cl, _size / 8, _size / 8, 1)
	_rd.compute_list_end()
	result.data = _rd.buffer_get_data(buffer).to_float32_array()
	for rid: RID in [uniform_set, buffer, sampler, pipeline, shader]:
		_rd.free_rid(rid)


## The .gdshader side only has to compile: a failed Shader exposes no uniforms.
func _check_gdshader_include() -> void:
	var shader := Shader.new()
	shader.code = """shader_type spatial;
#include "res://shaders/ocean/ocean_deformation.gdshaderinc"
#include "res://shaders/ocean/ocean_water.gdshaderinc"
uniform sampler2D state_map;
uniform sampler2D shape_map;
uniform sampler2D cover_map;
uniform sampler2D far_bed;
void fragment() {
	OceanWater water = ocean_water_at(state_map, shape_map, cover_map, vec4(0.0, 0.0, 256.0, 1.0),
		far_bed, 1024.0, UV);
	ALBEDO = vec3(ocean_water_is_dry(water, 0.0) ? 1.0 : 0.0, ocean_water_chop(water.weight, water.thickness),
		ocean_water_short_fade(water.thickness, water.foam));
}
"""
	_check(shader.get_shader_uniform_list().size() == 4, "ocean_water.gdshaderinc does not compile in a .gdshader")


## Every litre gained or lost is on record: V - V0 = inflow + relaxation + clipping - infiltration.
func _check_budget() -> void:
	var shore := _solver.shore_solver
	var result := {}
	RenderingServer.call_on_render_thread(func():
		result.control = _rd.buffer_get_data(shore._buffers.control)
		result.state = _rd.buffer_get_data(shore._buffers.state)
		result.balance = _rd.buffer_get_data(shore._buffers.balance))
	await RenderingServer.frame_post_draw
	var state: PackedFloat32Array = result.state.to_float32_array()
	var balance: PackedFloat32Array = result.balance.to_float32_array()
	var front: int = result.control.decode_u32(16) * _size * _size
	var area := pow(shore.config.domain_m / float(_size), 2.0)
	var gained := 0.0
	var recorded := 0.0
	var infiltrated := 0.0
	for cell in _size * _size:
		gained += (state[(front + cell) * 4] - maxf(-_solver.shore_bathymetry[cell], 0.0)) * area
		recorded += balance[cell * 4] + balance[cell * 4 + 1] + balance[cell * 4 + 2] - balance[cell * 4 + 3]
		infiltrated += balance[cell * 4 + 3]
	print("OCEAN WATER budget gained-m3=%.2f recorded-m3=%.2f infiltrated-m3=%.2f" % [gained, recorded, infiltrated])
	_check(infiltrated > 1.0, "no infiltration on record (%.3f m3)" % infiltrated)
	_check(absf(gained - recorded) < 0.1 * infiltrated + 0.005 * absf(gained),
		"%.2f m3 of water left no record" % (recorded - gained))


class Errors extends Logger:
	var count := 0
	var first := ""
	var _mutex := Mutex.new()

	func _log_error(_function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		_mutex.lock()
		if count == 0:
			first = "%s:%d %s %s" % [file, line, code, rationale]
		count += 1
		_mutex.unlock()


func _boot_ready(demo: Node) -> bool:
	for frame in 900:
		await process_frame
		if demo.solver.initialized and demo.texture_bound and not demo.scene_loading():
			return true
	return false


## Wet and dry sand of the island as its materials receive them.
func _check_island_water(demo: Node, label: String) -> void:
	var shore: OceanShoreSolver = demo.solver.shore_solver
	_size = shore.grid_size
	var state_rid := shore.get_water_state_rid()
	_check(state_rid.is_valid() and shore.get_water_shape_rid().is_valid()
		and shore.get_water_cover_rid().is_valid(), "%s: water textures are invalid" % label)
	for material: ShaderMaterial in [demo.coast.island.terrain_material, demo.coast.island.rock_wet_material]:
		# A shader that failed to compile exposes no uniforms.
		var names := material.shader.get_shader_uniform_list().map(
			func(uniform: Dictionary) -> String: return uniform.name)
		_check(names.has("water_cover"), "%s: a simulated-water material did not compile" % label)
		var bound: Texture2DRD = material.get_shader_parameter("water_state")
		_check(bound != null and bound.texture_rd_rid == state_rid,
			"%s: a material does not read the live water state" % label)
	var pixels := _size * _size
	await RenderingServer.frame_post_draw
	var state_bytes: PackedByteArray = await TextureReadback.new().read_layer(state_rid, 0, pixels * 16)
	var shape_bytes: PackedByteArray = await TextureReadback.new().read_layer(
		shore.get_water_shape_rid(), 0, pixels * 16)
	var cover: PackedByteArray = await TextureReadback.new().read_layer(
		shore.get_water_cover_rid(), 0, pixels * 8)
	if state_bytes.size() != pixels * 16 or shape_bytes.size() != pixels * 16 or cover.size() != pixels * 8:
		_check(false, "%s: water readback failed" % label)
		return
	var state := state_bytes.to_float32_array()
	var shape := shape_bytes.to_float32_array()
	var dry := 0
	var wet := 0
	var wet_low := 1.0
	for cell in pixels:
		var bed := shape[cell * 4 + 3]
		var wetness := cover.decode_half(cell * 8 + 6)
		if bed > DRY_SAND_M:
			dry += int(wetness < 0.05)
		elif bed > -0.5 and _covered(state[cell * 4], state[cell * 4 + 3], bed):
			wet += 1
			wet_low = minf(wet_low, wetness)
	print("OCEAN WATER boot %s grid=%d dry-sand=%d wet-sand=%d min-wetness=%.3f" % [
		label, _size, dry, wet, wet_low])
	_check(dry > 20, "%s: no high sand is dry" % label)
	_check(wet > 20 and wet_low > 0.95, "%s: wet sand reads dry (%.3f)" % [label, wet_low])


## The real controller on the island: boot, open ocean and back, one quality change.
func _check_controller() -> void:
	var manager := root.get_node("GameManager")
	var old_tier: int = manager.get_setting("ocean_quality_profile", 2)
	var old_scene: int = manager.get_setting("ocean_scene_mode", 0)
	manager.set_setting("ocean_quality_profile", OceanQualityProfile.Tier.LOW)
	manager.set_setting("ocean_scene_mode", 1)
	var errors := Errors.new()
	OS.add_logger(errors)
	var demo: Node = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(demo)
	var steps: Array[Callable] = [
		func() -> void: pass,
		func() -> void:
			demo.set_scene_mode(0, false)
			await _boot_ready(demo)
			demo.set_scene_mode(1, false),
		func() -> void: demo.set_quality_profile(OceanQualityProfile.Tier.MEDIUM),
	]
	var labels := ["boot", "open-and-back", "quality"]
	for index in steps.size():
		await steps[index].call()
		var ready := await _boot_ready(demo)
		_check(ready, "%s: the controller never became ready" % labels[index])
		if not ready:
			break
		# The persisted sliders must not decide which sea this judges.
		BREEZE.apply_to(demo.solver)
		demo.solver.mark_spectrum_dirty()
		await _sim_seconds(12.0)
		await _check_island_water(demo, labels[index])
	OS.remove_logger(errors)
	_check(errors.count == 0, "%d errors on the controller path, first: %s" % [errors.count, errors.first])
	demo.queue_free()
	await process_frame
	await RenderingServer.frame_post_draw
	manager.set_setting("ocean_quality_profile", old_tier)
	manager.set_setting("ocean_scene_mode", old_scene)


## Bilinear read of one channel at a world point, as a clamped linear sampler does.
func _bilinear(data: PackedFloat32Array, channel: int, world: Vector2) -> float:
	var window := _solver.shore_solver.get_window()
	var grid := (world - Vector2(window.x, window.y)) / window.w + Vector2.ONE * (float(_size) * 0.5 - 0.5)
	var x := floori(grid.x)
	var y := floori(grid.y)
	var f := grid - Vector2(x, y)
	var x0 := clampi(x, 0, _size - 1)
	var x1 := clampi(x + 1, 0, _size - 1)
	var y0 := clampi(y, 0, _size - 1)
	var y1 := clampi(y + 1, 0, _size - 1)
	return lerpf(lerpf(data[(y0 * _size + x0) * 4 + channel], data[(y0 * _size + x1) * 4 + channel], f.x),
		lerpf(data[(y1 * _size + x0) * 4 + channel], data[(y1 * _size + x1) * 4 + channel], f.x), f.y)


func _cell_world(cell: int) -> Vector2:
	var window := _solver.shore_solver.get_window()
	return (Vector2(cell % _size, cell / _size) + Vector2(0.5, 0.5)) * window.w \
		- Vector2.ONE * window.z * 0.5 + Vector2(window.x, window.y)


## Water over the ground: that shown under an overhanging rock leaves its top dry.
static func _covered(level_m: float, thickness_m: float, bed_m: float) -> bool:
	return thickness_m > 0.0 and level_m > bed_m - 0.03


func _check_wetness() -> void:
	var decay := exp(-WETNESS_SAMPLE_S / OceanShoreSolver.SAND_DRYING_S)
	var before := await _water()
	var wet_low := 1.0
	var fresh_low := 1.0
	var ratio_low := 1.0
	var drying := 0
	var on_pace := 0
	var rock_wetness := 0.0
	for sample in 20:
		await _advance(WETNESS_SAMPLE_S)
		var water := await _water()
		if water.is_empty() or before.is_empty():
			return
		for cell in _size * _size:
			var i := cell * 4
			var wetness: float = water.cover[i + 3]
			if _cell_world(cell).distance_to(ROCK_CENTER_M) < ROCK_RADIUS_M - 2.0:
				rock_wetness = maxf(rock_wetness, wetness)
			if _covered(water.state[i], water.state[i + 3], water.shape[i + 3]):
				wet_low = minf(wet_low, wetness)
			elif _covered(before.state[i], before.state[i + 3], before.shape[i + 3]):
				fresh_low = minf(fresh_low, wetness)
			elif before.cover[i + 3] > 0.05:
				var ratio: float = wetness / before.cover[i + 3]
				ratio_low = minf(ratio_low, ratio)
				drying += 1
				if absf(ratio - decay) < 0.008:
					on_pace += 1
		before = water
	print("OCEAN WATER wetness wet-min=%.4f just-left-min=%.4f drying=%d on-pace=%d ratio-min=%.4f decay=%.4f rock-top=%.4f" % [
		wet_low, fresh_low, drying, on_pace, ratio_low, decay, rock_wetness])
	_check(wet_low > 0.999, "a cell holding water is not fully wet (%.3f)" % wet_low)
	_check(fresh_low > 0.9, "a cell the water just left is already dry (%.3f)" % fresh_low)
	_check(drying > 200 and on_pace > drying / 2, "dry cells do not lose their wetness")
	_check(ratio_low > decay - 0.008, "wetness falls faster than it dries (%.4f)" % ratio_low)
	_check(rock_wetness == 0.0, "the rock top the water never reached is wet")


## Replaces cascade 1 of one FFT map by rgba16f values from a func(x) of the column; cascade 0
## gets the constant hidden, the other cascades nothing.
func _write_cascades(texture: RID, column: Callable, hidden := Color(0, 0, 0, 0)) -> void:
	var n := _solver.map_size
	var image := Image.create(n, n, false, Image.FORMAT_RGBAH)
	for x in n:
		var value: Color = column.call(x)
		for y in n:
			image.set_pixel(x, y, value)
	var bytes := image.get_data()
	RenderingServer.call_on_render_thread(func():
		for layer in _solver.num_cascades():
			_rd.texture_clear(texture, hidden if layer == 0 else Color(0, 0, 0, 0), 0, 1, layer, 1)
		_rd.texture_update(texture, 1, bytes))


func _wave_height(x: int) -> float:
	return QUERY_WAVE_M * cos(TAU * QUERY_WAVE_CYCLES * (float(x) + 0.5) / float(_solver.map_size))


## (valid, height, velocity) the contract gives at p where the simulation rules, from the textures alone.
func _expected(water: Dictionary, p: Vector2) -> Dictionary:
	var grid := fposmod(p.x / _solver.tile_lengths[1], 1.0) * float(_solver.map_size) - 0.5
	var ripple := lerpf(_wave_height(floori(grid)), _wave_height(floori(grid) + 1), grid - floorf(grid))
	var thickness := _bilinear(water.state, 3, p)
	var fade := smoothstep(0.1, 1.4, thickness) * (1.0 - 0.7 * _bilinear(water.cover, 2, p))
	var u := Vector2(_bilinear(water.state, 1, p), _bilinear(water.state, 2, p))
	var slope := Vector2(_bilinear(water.shape, 0, p), _bilinear(water.shape, 1, p))
	return {"valid": thickness > 0.0005, "height": _bilinear(water.state, 0, p) + ripple * fade,
		"velocity": Vector3(u.x, _bilinear(water.shape, 2, p) + u.dot(slope), u.y), "thickness": thickness}


## Cells of each kind of water the buoyancy must agree on.
func _query_cells(water: Dictionary) -> Dictionary:
	var kinds := {"deep": [], "surf": [], "thin": [], "sand": [], "rock": []}
	for y in range(2, _size - 2):
		for x in range(2, _size - 2):
			var cell := y * _size + x
			var i := cell * 4
			var weight: float = water.cover[i]
			var thickness: float = water.state[i + 3]
			if _cell_world(cell).distance_to(ROCK_CENTER_M) < ROCK_RADIUS_M + 1.5:
				kinds.rock.append(cell)
			elif weight > 0.999:
				kinds.deep.append(cell)
			elif weight > 0.0:
				continue
			elif thickness > 0.3:
				kinds.surf.append(cell)
			elif thickness > 0.005 and thickness < 0.15:
				kinds.thin.append(cell)
			elif water.shape[i + 3] > 0.3:
				var wet := false
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						wet = wet or water.state[((y + dy) * _size + x + dx) * 4 + 3] > 0.0
				if not wet:
					kinds.sand.append(cell)
	return kinds


func _check_queries() -> void:
	var water := await _water()
	if water.is_empty():
		return
	_write_cascades(_solver.get_displacement_tex_rid(), func(x: int) -> Color:
		return Color(0.0, _wave_height(x), 0.0, 0.0), Color(0.0, HIDDEN_SWELL_M, 0.0, 0.0))
	_write_cascades(_solver.get_derivative_tex_rid(), func(_x: int) -> Color: return Color(0, 0, 0, 0))
	RenderingServer.call_on_render_thread(func():
		for layer in _solver.num_cascades():
			_rd.texture_clear(_solver.velocity_solver.get_texture_rid(),
				Color(1, 1, 1, 0) if layer == 0 else Color(0, 0, 0, 0), 0, 1, layer, 1))
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var points := PackedVector2Array()
	var kind_of := PackedStringArray()
	var cells := _query_cells(water)
	var cell_m := _solver.shore_solver.get_window().w
	for kind: String in cells:
		var list: Array = cells[kind]
		_check(list.size() > 0, "no %s water to query" % kind)
		for index in mini(QUERIES_PER_KIND, list.size()):
			var jitter := Vector2(random.randf() - 0.5, random.randf() - 0.5) * cell_m * 0.8
			points.append(_cell_world(list[random.randi() % list.size()]) + jitter)
			kind_of.append(kind)
	var tallest := 2.0 * _solver.shore_solver.drawn.config.height_m + QUERY_WAVE_M
	var compared := 0
	var wet := 0
	var dry := 0
	var disagree := 0
	var worst := 0.0
	var worst_kind := ""
	var worst_velocity := 0.0
	var worst_velocity_kind := ""
	for start in range(0, points.size(), OceanSolver.MAX_QUERY_POINTS):
		var batch_points := points.slice(start, start + OceanSolver.MAX_QUERY_POINTS)
		_solver.submit_queries(batch_points)
		RenderingServer.call_on_render_thread(_solver.query_render)
		var batch: OceanQueryBatch
		for frame in 60:
			await process_frame
			batch = _solver.take_query_batch()
			if batch != null:
				break
		if batch == null:
			_check(false, "query results never landed")
			return
		for index in batch_points.size():
			if kind_of[start + index] == "deep":
				_check(batch.results[index].w > 0.5 and absf(batch.results[index].x) < tallest,
					"a query on the drawn waves is dry or out of bounds")
				continue
			if _bilinear(water.cover, 0, batch_points[index]) > 0.0:
				continue
			var expected := _expected(water, batch_points[index])
			# A film this thin is dry or wet by the sampler's own rounding.
			if expected.thickness > 0.0001 and expected.thickness < 0.002:
				continue
			compared += 1
			var valid := batch.results[index].w > 0.5
			if valid != expected.valid:
				disagree += 1
				continue
			if not valid:
				dry += 1
				continue
			wet += 1
			var error := absf(batch.results[index].x - expected.height)
			if error > worst:
				worst = error
				worst_kind = kind_of[start + index]
			var velocity_error: float = batch.velocities[index].distance_to(expected.velocity)
			if velocity_error > worst_velocity:
				worst_velocity = velocity_error
				worst_velocity_kind = "%s, %.2f m deep, %s for %s" % [kind_of[start + index], expected.thickness,
					batch.velocities[index], expected.velocity]
	print("OCEAN WATER query points=%d compared=%d wet=%d dry=%d disagree=%d height-error=%.5f (%s) velocity-error=%.5f (%s)" % [
		points.size(), compared, wet, dry, disagree, worst, worst_kind, worst_velocity, worst_velocity_kind])
	_check(compared >= 100 and wet > 50 and dry > 20, "the query points miss a kind of water")
	_check(disagree == 0, "%d queries disagree on dry or wet" % disagree)
	_check(worst < QUERY_TOLERANCE_M, "query height is off the blended surface by %.4f m" % worst)
	_check(worst_velocity < VELOCITY_TOLERANCE_M_S, "query velocity is off by %.4f m/s" % worst_velocity)


func _check_volume() -> void:
	var cell_m := _solver.shore_solver.config.domain_m / float(_size)
	var first := 0.0
	var drift := 0.0
	var lowest := INF
	for sample in 7:
		if sample > 0:
			await _advance(5.0)
		var water := await _water()
		if water.is_empty():
			return
		var volume := 0.0
		for cell in _size * _size:
			volume += water.state[cell * 4 + 3] * cell_m * cell_m
		if sample == 0:
			first = volume
		drift = maxf(drift, absf(volume - first) / first)
		lowest = minf(lowest, _ring(water).x)
		_check(_invalid(water) == 0, "non-finite breeze water")
	print("OCEAN WATER breeze volume-m3=%.1f drift-max=%.5f ring-weight-min=%.4f" % [first, drift, lowest])
	_check(drift < VOLUME_DRIFT, "water volume drifted by %.4f" % drift)
	_check(lowest > 0.999, "outer ring weight fell to %.4f" % lowest)
