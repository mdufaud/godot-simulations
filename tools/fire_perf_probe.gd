extends SceneTree
## Fire performance probe for the lot-K baseline: p50/p95 frame times at a fixed
## window size with vsync off, plus video memory, solver state, pool occupancy
## and the GPU stage breakdown at the end. Read-only with respect to
## persistence; quits when done.
##
##   godot -s res://tools/fire_perf_probe.gd -- label=wood tier=2
##   godot -s res://tools/fire_perf_probe.gd -- label=p32 pressure=32 size=2560x1440
##   godot -s res://tools/fire_perf_probe.gd -- label=atlas4096 pool=3 warmup=450

var _label := "fire"
var _size := Vector2i(2560, 1440)
var _substeps := -1
var _legacy := false
var _tier := 2 # High: the playable default
var _seconds := 8.0
var _warmup := 450 # frames to an established flame at fixed dt (lot 1 protocol)
var _pressure := -1
var _pool := -1
var _fuel := ""
var _jet := -1
var _scale := 1.0
var _msaa := -1
var _water_scale := -1.0
var _volume_half := -1
var _budget := -1
var _temp_filter := -1
var _billows := -1
var _advection := -1
var _vorticity := -1
var _vort_interval := -1
var _sim_hz := -1
var _max_fps := 0
var _keep := -1.0
var _windx := 0.0
var _jet_late := false
var _t0_usec := 0
var _trace_s := 0.0
var _demo: Node = null


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"label": _label = split[1]
			"size":
				var dims := split[1].split("x")
				if dims.size() == 2:
					_size = Vector2i(maxi(16, int(dims[0])), maxi(16, int(dims[1])))
			"tier": _tier = int(split[1])
			"substeps": _substeps = int(split[1])
			"legacy": _legacy = int(split[1]) == 1
			"seconds": _seconds = clampf(float(split[1]), 1.0, 60.0)
			"warmup": _warmup = maxi(0, int(split[1]))
			"pressure": _pressure = int(split[1])
			"pool": _pool = int(split[1])
			"fuel": _fuel = split[1]
			"jet": _jet = int(split[1])
			"scale": _scale = float(split[1])
			"advection": _advection = int(split[1])
			"vorticity": _vorticity = int(split[1])
			"vort_interval": _vort_interval = int(split[1])
			"sim_hz": _sim_hz = int(split[1])
			"max_fps": _max_fps = int(split[1])
			"keep": _keep = float(split[1])
			"windx": _windx = float(split[1])
			"jet_late": _jet_late = int(split[1]) == 1
			"trace": _trace_s = float(split[1])
			"msaa": _msaa = int(split[1])
			"water_scale": _water_scale = float(split[1])
			"volume_half": _volume_half = int(split[1])
			"budget": _budget = int(split[1])
			"temperature_filter": _temp_filter = int(split[1])
			"billows": _billows = int(split[1])
	var packed := load("res://scenes/fire_demo.tscn") as PackedScene
	if packed == null:
		push_error("PERF FAIL: cannot load fire_demo.tscn")
		quit(1)
		return
	root.size = _size
	_demo = packed.instantiate()
	root.add_child(_demo)
	call_deferred("_run")


func _run() -> void:
	await process_frame
	if not await _wait_ready():
		return
	# The preset first (it owns the pool key), then the explicit overrides.
	_demo.set_quality_profile(_tier)
	if _legacy:
		_demo.water.sph.skip_dead_particles = false
		_demo.water.sph.fuse_airborne_drag = false
		_demo.water.sph.cap_bucket_neighbours = false
		_demo.set_water_substeps(16.0)
		_demo.set_water_adaptive_substeps(false)
	if _substeps > 0:
		_demo.set_water_substeps(float(_substeps))
		_demo.set_water_adaptive_substeps(false)
	if _pool >= 0:
		_demo.set_pool_budget(_pool)
	if not await _wait_ready():
		return
	var solver = _demo.solver
	if _pressure > 0:
		solver.pressure_iterations = _pressure
	if not _fuel.is_empty():
		_demo.set_capture_fuel(_fuel == "gas")
	if _jet >= 0 and not _jet_late:
		_demo.set_capture_jet(_jet)
	if _windx != 0.0:
		_demo.set_capture_wind_x(_windx)
	if _scale > 0.0:
		_demo.set_render_scale(_scale)
	if _msaa >= 0:
		_demo.set_msaa(_msaa)
	if _water_scale > 0.0:
		_demo.presentation.set_water_render_scale(_water_scale)
	if _volume_half >= 0:
		_demo.presentation.set_half_res(_volume_half == 1)
	if _budget >= 0:
		solver.tile_budget = _budget
	if _temp_filter >= 0:
		_demo.presentation.set_temperature_filter(_temp_filter)
	if _billows >= 0:
		_demo.set_capture_params({"billows": _billows})
	if _advection >= 0:
		_demo.set_advection_mode(_advection)
	if _vorticity >= 0:
		_demo.set_vorticity_mode(_vorticity)
	if _vort_interval > 0:
		solver.vorticity_interval = _vort_interval
	if _keep > 0.0:
		solver.tile_keep_scale = _keep
	if _sim_hz > 0:
		solver.set_simulation_hz(_sim_hz)
	solver.profiling = true
	_demo.water.profiling = true
	if _demo.water.sph != null:
		_demo.water.sph.profiling = true
	if not await _wait_ready():
		return
	var gpu_rids := _gpu_viewports()
	for entry in gpu_rids:
		RenderingServer.viewport_set_measure_render_time(entry.rid, true)
	# UserSettings restores the persisted window size once the autoloads are in;
	# force the requested size back so the measurement is deterministic.
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = _max_fps
	for frame in _warmup:
		await process_frame

	if _jet >= 0 and _jet_late:
		_demo.set_capture_jet(_jet)
	var clock_start: Dictionary = solver.get_clock_stats()
	var deltas := PackedFloat64Array()
	var gpu_samples := {}
	for entry in gpu_rids:
		gpu_samples[entry.name] = PackedFloat64Array()
	var solver_gpu := PackedFloat64Array()
	var sph_gpu := PackedFloat64Array()
	var coupling_gpu := PackedFloat64Array()
	var last := Time.get_ticks_usec()
	var deadline := last + int(_seconds * 1_000_000.0)
	_t0_usec = last
	var next_trace := last + int(_trace_s * 1_000_000.0)
	while Time.get_ticks_usec() < deadline:
		await process_frame
		if _trace_s > 0.0 and Time.get_ticks_usec() >= next_trace:
			next_trace += int(_trace_s * 1_000_000.0)
			await _print_trace(float(Time.get_ticks_usec() - last) / 1e6 + (_seconds - float(deadline - last) / 1e6), solver_gpu)
		var now := Time.get_ticks_usec()
		deltas.append(float(now - last) / 1000.0)
		last = now
		for entry in gpu_rids:
			var idle: bool = entry.vp is SubViewport \
				and entry.vp.render_target_update_mode == SubViewport.UPDATE_DISABLED
			gpu_samples[entry.name].append(0.0 if idle else
				RenderingServer.viewport_get_measured_render_time_gpu(entry.rid))
		solver_gpu.append(_sum(solver.get_timings()))
		sph_gpu.append(_sum(_demo.water.sph.get_timings()) if _demo.water.sph != null else 0.0)
		coupling_gpu.append(_sum(_demo.water.get_coupling_timings()))

	var sorted := deltas.duplicate()
	sorted.sort()
	var total := 0.0
	for ms in deltas:
		total += ms
	var p50 := sorted[int(sorted.size() * 0.5)]
	var p95 := sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)]
	var missed := 0
	for ms in deltas:
		if ms > 1000.0 / 30.0 * 1.1:
			missed += 1
	print("PERF MISS30 label=%s missed=%d/%d (%.1f%%)" % [
		_label, missed, deltas.size(), 100.0 * missed / maxf(deltas.size(), 1.0)])
	var mem_mb := float(RenderingServer.get_rendering_info(
		RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)) / 1048576.0
	var stats: Dictionary = solver.get_stats()
	var pool: Dictionary = solver.get_debug_pool_stats()
	print("PERF label=%s p50=%.2f p95=%.2f mean=%.2f min=%.2f max=%.2f frames=%d size=%dx%d tier=%d pressure=%d slots=%d budget=%s tiles=%d/%d mem_mb=%.1f temp=%d react=%.3f div=%.4f" % [
		_label, p50, p95, total / deltas.size(), sorted[0], sorted[-1],
		deltas.size(), _size.x, _size.y, _tier,
		solver.pressure_iterations, solver.atlas_slots,
		str(solver.pool_budget),
		int(pool.get("resident", 0)), int(pool.get("budget", solver.pool_budget)),
		mem_mb, int(stats["max_temperature"]), stats["total_reaction"],
		stats["max_divergence"]])
	var clock_end: Dictionary = solver.get_clock_stats()
	var sim_span := float(clock_end["simulation_time"]) - float(clock_start["simulation_time"])
	var wall_span := float(clock_end["wall_time"]) - float(clock_start["wall_time"])
	print("PERF CLOCK label=%s ratio=%.3f scale=%.2f advection=%d vorticity=%d interval=%d sim_hz=%d" % [
		_label, sim_span / maxf(wall_span, 1e-6), _scale, solver.advection_mode,
		solver.vorticity_mode, solver.vorticity_interval, solver.simulation_hz])
	var timings: Dictionary = solver.get_timings()
	if not timings.is_empty():
		var pairs := []
		for key in timings:
			pairs.append("%s=%.2f" % [key, timings[key]])
		pairs.sort_custom(func(a, b): return float(a.split("=")[1]) > float(b.split("=")[1]))
		print("PERF STAGES label=%s %s" % [_label, " ".join(pairs)])
	for pair in [["SPH", _demo.water.sph.get_timings() if _demo.water.sph != null else {}],
			["COUPLING", _demo.water.get_coupling_timings()]]:
		var items := []
		for key in pair[1]:
			items.append("%s=%.2f" % [key, pair[1][key]])
		print("PERF %s label=%s %s" % [pair[0], _label, " ".join(items)])
	var parts := []
	for entry in gpu_rids:
		parts.append("%s=%.2f" % [entry.name, _median(gpu_samples[entry.name])])
	var pool_end: Dictionary = solver.get_debug_pool_stats()
	var vol_on: bool = _demo.presentation._volume_half_res
	print("PERF GPU label=%s adapter=\"%s\" %s solver=%.2f sph=%.2f coupling=%.2f scale=%.2f msaa=%d water_scale=%.2f volume_half=%d temp_filter=%d billows=%d budget=%d tiles=%d exhausted=%d" % [
		_label, RenderingServer.get_video_adapter_name(), " ".join(parts),
		_median(solver_gpu), _median(sph_gpu), _median(coupling_gpu),
		root.scaling_3d_scale, int(root.msaa_3d), _demo.presentation.fluid_renderer.render_scale,
		1 if vol_on else 0, _demo.presentation.temperature_filter,
		1 if _demo.flame_billows else 0, solver.tile_budget,
		int(pool_end.get("resident", 0)), int(pool_end.get("exhausted", 0))])
	quit(0)


## Root viewport, the half-res volume viewport and every screen-space fluid
## viewport; disabled ones report 0 so the columns stay comparable.
func _gpu_viewports() -> Array:
	var out := [{"name": "root", "rid": root.get_viewport_rid(), "vp": root}]
	var presentation = _demo.presentation
	if presentation.volume_viewport() != null:
		out.append({"name": "volume", "rid": presentation.volume_viewport().get_viewport_rid(),
			"vp": presentation.volume_viewport()})
	if presentation.fluid_renderer != null:
		var names := ["depth", "thick", "filter_h", "filter_v", "foam", "thick_h", "thick_v"]
		var vps: Array = presentation.fluid_renderer.profiled_viewports()
		for i in vps.size():
			if vps[i] != null:
				out.append({"name": "fluid_" + names[i], "rid": vps[i].get_viewport_rid(),
					"vp": vps[i]})
	return out


func _sum(values: Dictionary) -> float:
	if values.has("total"):
		return float(values["total"])
	var total := 0.0
	for key in values:
		total += float(values[key])
	return total


func _median(values: PackedFloat64Array) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[sorted.size() / 2]


## Same readiness contract as capture_demo: the demo reports capture_ready()
## when its GPU resources are up, and a pool switch rebuilds them.
func _wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while _demo.has_method("capture_ready") and not _demo.capture_ready() \
			and Time.get_ticks_msec() < deadline:
		await process_frame
	if _demo.has_method("capture_ready") and not _demo.capture_ready():
		push_error("PERF FAIL: demo did not become ready")
		quit(1)
		return false
	return true


## Every trace=N seconds: SPH stage timings plus how many droplets are live, how
## many sit on the floor clamp (y < 0.05) and the worst per-cell pile-up.
func _print_trace(_unused: float, _solver_gpu: PackedFloat64Array) -> void:
	var water = _demo.water
	var sph: SphFluidSolver = water.sph
	var out := {}
	RenderingServer.call_on_render_thread(_trace_render.bind(sph, out))
	var guard := 0
	while not out.has("done") and guard < 600:
		await process_frame
		guard += 1
	var floor_count := 0
	var dead := 0
	var dead_floor := 0
	var worst_cell := 0
	var occupied := 0
	var y_max := -INF
	var v_max := 0.0
	var alive := 0
	if out.has("positions"):
		var pos: PackedFloat32Array = out["positions"]
		var cells := {}
		for i in range(0, pos.size() - 3, 4):
			var key := Vector3i(floori(pos[i] / 0.25), floori(pos[i + 1] / 0.25), floori(pos[i + 2] / 0.25))
			cells[key] = int(cells.get(key, 0)) + 1
			var is_dead := out.has("velocities") and (out["velocities"] as PackedFloat32Array)[i + 3] == 0.0
			if pos[i + 1] < 0.05:
				floor_count += 1
				if is_dead:
					dead_floor += 1
			if is_dead:
				dead += 1
			else:
				alive += 1
				y_max = maxf(y_max, pos[i + 1])
				var vv: PackedFloat32Array = out["velocities"]
				v_max = maxf(v_max, Vector3(vv[i], vv[i + 1], vv[i + 2]).length())
		occupied = cells.size()
		for key in cells:
			worst_cell = maxi(worst_cell, cells[key])
	var items := []
	var timings: Dictionary = sph.get_timings()
	for key in timings:
		items.append("%s=%.2f" % [key, timings[key]])
	print("PERF SPHTRACE label=%s t=%.1f active=%d budget=%d live=%d last_substeps=%d floor=%d dead=%d dead_on_floor=%d occupied_cells=%d worst_cell=%d y_max=%.3f v_max=%.2f alive=%d sph_total=%.2f | %s" % [
		_label, float(Time.get_ticks_usec() - _t0_usec) / 1e6, water.particles_active, water.particle_count,
		sph.live_count(), sph.last_substeps, floor_count, dead, dead_floor, occupied, worst_cell, y_max, v_max, alive,
		_sum(timings), " ".join(items)])


func _trace_render(sph: SphFluidSolver, out: Dictionary) -> void:
	var count := sph.live_count()
	if count > 0:
		var key := "positions_a" if sph._parity == 0 else "positions_b"
		out["positions"] = sph._rd.buffer_get_data(sph._buffers[key], 0, count * 16).to_float32_array()
		var vkey := "velocities_a" if sph._parity == 0 else "velocities_b"
		out["velocities"] = sph._rd.buffer_get_data(sph._buffers[vkey], 0, count * 16).to_float32_array()
	out["done"] = true
