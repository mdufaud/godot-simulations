extends "res://tests/test_case.gd"

const ShoreSolver := preload("res://scripts/ocean/ocean_shore_solver.gd")
const TextureReadback := preload("res://scripts/core/texture_readback.gd")
const N := 128
const DOMAIN := 160.0
const GRID_SIZES: Array[int] = [N, 192, 256, 384]
const STEPS_PER_FRAME := 8

var _solver: OceanShoreSolver
var _drawn: OceanDrawnWaves
var _rd: RenderingDevice
var _bed := PackedFloat32Array()
var _result := {"ready": false, "ok": false}


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await process_frame
	await process_frame
	_drawn = _still_sea()
	RenderingServer.call_on_render_thread(_create_render)
	for frame in 120:
		await process_frame
		if _result.ready:
			break
	_check(_result.ready and _result.ok, "shore solver did not initialize on the GPU")
	if not _result.ok:
		_finish("ocean_shore")
		return
	await _lake_at_rest()
	await _uniform_flow_foam()
	await _mass_and_positivity()
	await _runup_and_rock()
	await _render_rate_parity()
	await _wave_propagation()
	await _tier_sizing()
	RenderingServer.call_on_render_thread(_solver.free_render)
	await RenderingServer.frame_post_draw
	_finish("ocean_shore")


func _create_render() -> void:
	_rd = GpuPreflight.device("OceanShoreTest")
	if _rd == null:
		_result.ready = true
		return
	_solver = ShoreSolver.new()
	_solver.config.domain_m = DOMAIN
	_solver.config.grid_sizes_cells = GRID_SIZES
	_solver.config.sponge_width_m = 16.0
	_solver.config.offshore_depth_m = 4.0
	# Mass is only conserved while the sand drinks nothing.
	_solver.config.infiltration_rate_m_s = 0.0
	_solver.drawn = _drawn
	_bed.resize(N * N)
	for y in N:
		for x in N:
			var p := _world(x, y)
			_bed[y * N + x] = -4.0 + 5.5 * exp(-p.length_squared() / 350.0)
	_result.ok = _solver.init_render(0, _bed)
	_result.ready = true


## A sea without waves, held to by the outer ring alone.
func _still_sea() -> OceanDrawnWaves:
	var waves := OceanDrawnWaves.new()
	waves.config = OceanSurfConfig.new()
	waves.config.height_m = 1.0e-6
	waves.config.height_spread_m = 0.0
	waves.config.handover_shallow_per_height = 1.0e8
	waves.config.handover_deep_per_height = 2.0e8
	waves.build(OceanGround.of_points(func(_world: Vector2) -> float: return -4.0))
	return waves


func _lake_at_rest() -> void:
	await _advance(0.6, 30)
	var surface := await _surface()
	var foam := await _foam()
	var max_height := 0.0
	var max_speed := 0.0
	var max_foam := 0.0
	for i in N * N:
		if surface[i * 4 + 3] > ShoreSolver.DRY_DEPTH_M:
			max_height = maxf(max_height, absf(surface[i * 4]))
		max_speed = maxf(max_speed, Vector2(surface[i * 4 + 1], surface[i * 4 + 2]).length())
		max_foam = maxf(max_foam, maxf(foam[i * 4], foam[i * 4 + 1]))
	_check(max_height < 0.00002 and max_speed < 0.0001,
		"lake at rest drifted (height %.9f, speed %.9f)" % [max_height, max_speed])
	_check(max_foam < 0.00001, "still water generated shoreline foam")
	print("OCEAN SHORE lake height=%.9f speed=%.9f foam=%.9f" % [max_height, max_speed, max_foam])


func _mass_and_positivity() -> void:
	var bed := _closed_bed(false)
	await _reset_bed(bed, true)
	var initial := _initial_water(bed, false)
	await _seed(initial)
	var before := _mass(initial)
	await _advance(1.0, 30, PackedVector4Array([Vector4(-10.0, 0.0, 7000.0, 1500.0)]))
	var surface := await _state()
	var after := _mass(surface)
	var minimum := INF
	var invalid := 0
	for i in N * N:
		minimum = minf(minimum, surface[i * 4])
		for channel in 4:
			if not is_finite(surface[i * 4 + channel]):
				invalid += 1
	var error := absf(after - before) / before
	_check(minimum >= 0.0 and invalid == 0, "wet/dry solver produced negative or non-finite water")
	_check(error < 0.00002, "closed shoreline mass drifted by %.9f" % error)
	print("OCEAN SHORE mass relative-error=%.9f minimum-depth=%.9f invalid=%d" % [error, minimum, invalid])


func _uniform_flow_foam() -> void:
	var bed := PackedFloat32Array()
	bed.resize(N * N)
	bed.fill(-0.1)
	await _reset_bed(bed)
	var water := PackedFloat32Array()
	water.resize(N * N * 4)
	for i in N * N:
		water[i * 4] = 0.1
		water[i * 4 + 1] = 0.05
	await _seed(water)
	for frame in 30:
		RenderingServer.call_on_render_thread(_solver.step_render.bind(
			1.0 / 30.0, float(frame + 1) / 30.0, PackedVector4Array()))
		await RenderingServer.frame_post_draw
	var foam := await _foam()
	var maximum := 0.0
	for i in N * N:
		maximum = maxf(maximum, maxf(foam[i * 4], foam[i * 4 + 1]))
	_check(maximum < 0.00001, "uniform shallow flow generated a stationary foam sheet")
	print("OCEAN SHORE uniform-flow foam=%.9f" % maximum)


func _runup_and_rock() -> void:
	var bed := _closed_bed(true)
	await _reset_bed(bed, true)
	await _seed(_initial_water(bed, true))
	await _advance(3.0, 30)
	var surface := await _surface()
	var state := await _state()
	var foam := await _foam()
	var inland_depth := 0.0
	var rock_depth := 0.0
	var wetness := 0.0
	var moving_foam := 0.0
	for y in N:
		for x in N:
			var i := y * N + x
			var p := _world(x, y)
			if p.x > 0.0 and p.x < 12.0 and absf(p.y) < 10.0:
				inland_depth = maxf(inland_depth, surface[i * 4 + 3])
				wetness = maxf(wetness, foam[i * 4 + 3])
			if bed[i] > 5.0:
				rock_depth = maxf(rock_depth, state[i * 4])
			moving_foam = maxf(moving_foam, maxf(foam[i * 4], foam[i * 4 + 1]))
	_check(inland_depth > 0.01 and wetness > 0.2,
		"traveling pulse did not run up the positive sand bed (depth %.6f, wetness %.6f)" % [inland_depth, wetness])
	_check(rock_depth <= ShoreSolver.DRY_DEPTH_M, "water flowed through elevated rock bathymetry")
	_check(moving_foam > 0.001, "wet fronts generated no transported foam")
	print("OCEAN SHORE runup depth=%.6f wetness=%.6f rock-depth=%.9f foam=%.6f" % [inland_depth, wetness, rock_depth, moving_foam])
	await _advance(7.0, 30)
	var retreat := await _surface()
	var retained := await _foam()
	var retreat_depth := 0.0
	var backwash := 0.0
	var deposit := 0.0
	var retained_wetness := 0.0
	for y in N:
		for x in N:
			var i := y * N + x
			var p := _world(x, y)
			if p.x > 0.0 and p.x < 12.0 and absf(p.y) < 10.0:
				retreat_depth = maxf(retreat_depth, retreat[i * 4 + 3])
				deposit = maxf(deposit, retained[i * 4 + 2])
				retained_wetness = maxf(retained_wetness, retained[i * 4 + 3])
			if p.x > -15.0 and p.x < 10.0 and absf(p.y) < 10.0 \
					and retreat[i * 4 + 3] > ShoreSolver.DRY_DEPTH_M:
				backwash = minf(backwash, retreat[i * 4 + 1])
	_check(retreat_depth < inland_depth * 0.75 and backwash < -0.01,
		"runup pulse did not retreat with backwash (depth %.6f, velocity %.6f)" % [retreat_depth, backwash])
	_check(deposit > 0.001 and retained_wetness > 0.2,
		"retreating front did not leave persistent sand foam/wetness")
	print("OCEAN SHORE retreat depth=%.6f backwash=%.6f deposit=%.6f wetness=%.6f" % [retreat_depth, backwash, deposit, retained_wetness])


func _render_rate_parity() -> void:
	var bed := _closed_bed(false)
	var initial := _initial_water(bed, false)
	var outputs: Array[PackedFloat32Array] = []
	for fps: int in [30, 60, 120]:
		await _reset_bed(bed, true)
		await _seed(initial)
		await _advance(0.5, fps, PackedVector4Array([Vector4(-8.0, 0.0, 3000.0, 0.0)]))
		outputs.append(await _surface())
	var maximum := 0.0
	for rate in [1, 2]:
		for i in outputs[0].size():
			maximum = maxf(maximum, absf(outputs[0][i] - outputs[rate][i]))
	_check(maximum < 0.00001, "shoreline output changed at 30/60/120 Hz (max %.9f)" % maximum)
	print("OCEAN SHORE render-rate max-difference=%.9f" % maximum)


func _wave_propagation() -> void:
	var bed := PackedFloat32Array()
	bed.resize(N * N)
	bed.fill(-4.0)
	await _reset_bed(bed)
	var wave := PackedFloat32Array()
	wave.resize(N * N * 4)
	var initial_amplitude := 0.0
	for y in N:
		for x in N:
			var i := y * N + x
			var z := _world(x, y).y + 25.0
			var eta := 0.1 * cos(TAU * z / 37.0) * exp(-pow(z / 28.0, 2.0))
			wave[i * 4] = 4.0 + eta
			wave[i * 4 + 2] = wave[i * 4] * sqrt(ShoreSolver.GRAVITY / 4.0) * eta
			initial_amplitude = maxf(initial_amplitude, absf(eta))
	await _seed(wave)
	await _advance(8.0, 30)
	var surface := await _surface()
	var propagated_amplitude := 0.0
	for y in N:
		for x in N:
			var p := _world(x, y)
			if absf(p.x) < 10.0 and p.y > 0.0 and p.y < 60.0:
				propagated_amplitude = maxf(propagated_amplitude, absf(surface[(y * N + x) * 4]))
	var retained := propagated_amplitude / initial_amplitude
	_check(retained > 0.75 and retained < 1.1,
		"37 m wave lost excessive amplitude over 50 m (retained %.4f)" % retained)
	print("OCEAN SHORE propagation wavelength=37m distance=50m amplitude-retained=%.6f" % retained)


func _tier_sizing() -> void:
	for tier in 4:
		var size: int = GRID_SIZES[tier]
		var bed := PackedFloat32Array()
		bed.resize(size * size)
		bed.fill(-4.0)
		var result := {"ok": false, "stable": false, "width": 0}
		RenderingServer.call_on_render_thread(func():
			result.ok = _solver.init_render(tier, bed)
			var surface := _solver.get_texture_rid()
			var foam := _solver.get_foam_texture_rid()
			var derivative := _solver.get_derivative_texture_rid()
			_solver.step_render(1.0 / 30.0, 1.0 / 30.0, PackedVector4Array())
			result.stable = surface == _solver.get_texture_rid() \
				and foam == _solver.get_foam_texture_rid() and derivative == _solver.get_derivative_texture_rid()
			result.width = _rd.texture_get_format(surface).width
		)
		await RenderingServer.frame_post_draw
		_check(result.ok and result.stable and result.width == size,
			"tier %d did not produce stable %d-square shore maps" % [tier, size])
		print("OCEAN SHORE tier=%d grid=%d stable=%s" % [tier, result.width, result.stable])


func _closed_bed(rock: bool) -> PackedFloat32Array:
	var bed := PackedFloat32Array()
	bed.resize(N * N)
	for y in N:
		for x in N:
			var p := _world(x, y)
			var height := clampf(p.x * 0.045, -3.0, 3.0)
			if maxf(absf(p.x), absf(p.y)) > 62.0:
				height = 10.0
			if rock and p.distance_to(Vector2(-3.0, 8.0)) < 3.0:
				height = 10.0
			bed[y * N + x] = height
	return bed


func _initial_water(bed: PackedFloat32Array, traveling: bool) -> PackedFloat32Array:
	var data := PackedFloat32Array()
	data.resize(N * N * 4)
	for y in N:
		for x in N:
			var i := y * N + x
			var p := _world(x, y)
			var pulse := 0.6 * exp(-pow((p.x + 12.0) / 7.0, 2.0) - pow(p.y / 10.0, 2.0)) if traveling else 0.0
			var h := maxf(pulse - bed[i], 0.0)
			data[i * 4] = h
			data[i * 4 + 1] = h * pulse * sqrt(ShoreSolver.GRAVITY / maxf(h, 0.01)) if traveling else 0.0
	return data


func _reset_bed(bed: PackedFloat32Array, closed: bool = false) -> void:
	_bed = bed.duplicate()
	RenderingServer.call_on_render_thread(func():
		_solver.config.open_boundaries_enabled = not closed
		_solver.set_bathymetry(bed)
		_solver.step_render(0.0, 0.0, PackedVector4Array())
	)
	await RenderingServer.frame_post_draw


func _seed(data: PackedFloat32Array) -> void:
	var bytes := data.to_byte_array()
	var doubled := bytes.duplicate()
	doubled.append_array(bytes)
	RenderingServer.call_on_render_thread(func():
		for name in ["state", "completed_state"]:
			_rd.buffer_update(_solver._buffers[name], 0, doubled.size(), doubled)
		_solver.step_render(0.0, 0.0, PackedVector4Array())
	)
	await RenderingServer.frame_post_draw


func _advance(duration: float, fps: int, first_impulse := PackedVector4Array()) -> void:
	var frames := int(round(duration * float(fps)))
	var dt := 1.0 / float(fps)
	for frame in frames:
		var impulses := first_impulse if frame == 0 else PackedVector4Array()
		RenderingServer.call_on_render_thread(_solver.step_render.bind(dt, float(frame + 1) * dt, impulses))
		# Steps carry their own dt, so several share one rendered frame.
		if frame % STEPS_PER_FRAME == STEPS_PER_FRAME - 1 or frame == frames - 1:
			await RenderingServer.frame_post_draw


func _surface() -> PackedFloat32Array:
	var bytes: PackedByteArray = await TextureReadback.new().read_layer(_solver.get_texture_rid(), 0, N * N * 16)
	_check(bytes.size() == N * N * 16, "shore surface readback failed")
	return bytes.to_float32_array()


## What is simulated, before the display carries the water level into the rocks: (depth, flow x, flow z).
func _state() -> PackedFloat32Array:
	var result := {}
	RenderingServer.call_on_render_thread(func():
		var front := _rd.buffer_get_data(_solver._buffers.control).decode_u32(16)
		result.state = _rd.buffer_get_data(_solver._buffers.state, front * N * N * 16, N * N * 16))
	await RenderingServer.frame_post_draw
	return result.state.to_float32_array()


func _foam() -> PackedFloat32Array:
	var bytes: PackedByteArray = await TextureReadback.new().read_layer(_solver.get_foam_texture_rid(), 0, N * N * 16)
	_check(bytes.size() == N * N * 16, "shore foam readback failed")
	return bytes.to_float32_array()


func _mass(data: PackedFloat32Array) -> float:
	var mass := 0.0
	for i in range(0, data.size(), 4):
		mass += data[i]
	return mass * pow(DOMAIN / float(N), 2.0)


func _world(x: int, y: int) -> Vector2:
	return (Vector2(x, y) + Vector2(0.5, 0.5)) * (DOMAIN / float(N)) - Vector2.ONE * DOMAIN * 0.5
