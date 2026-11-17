extends SceneTree
## Smoke demo frame cost at a fixed window size, vsync off: p50/p95 frame ms and
## the root viewport GPU ms at a quality tier (tier=1 Medium, tier=2 High), the
## demo's default preset. Run through the perf launcher:
##
##   SCRIPT=res://tools/smoke_perf_probe.gd PASS_PATTERN='^PERF SMOKE ' \
##     OUT_PATTERN='^PERF ' tools/fire_perf_probe.sh tier=2 flow_maps=1 preset=0

var _label := "smoke"
var _size := Vector2i(2560, 1440)
var _tier := 1
var _warmup := 300
var _seconds := 8.0
var _flow_maps := -1
var _preset := -1
var _profile_s := 3.0
var _fixed := true
var _demo: Node = null


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"label": _label = split[1]
			"tier": _tier = int(split[1])
			"flow_maps": _flow_maps = int(split[1])
			"preset": _preset = int(split[1])
			"profile_seconds": _profile_s = clampf(float(split[1]), 0.0, 30.0)
			"fixed": _fixed = int(split[1]) != 0
			"warmup": _warmup = maxi(0, int(split[1]))
			"seconds": _seconds = clampf(float(split[1]), 1.0, 60.0)
			"size":
				var dims := split[1].split("x")
				if dims.size() == 2:
					_size = Vector2i(maxi(16, int(dims[0])), maxi(16, int(dims[1])))
	var packed := load("res://scenes/smoke_demo.tscn") as PackedScene
	if packed == null:
		print("PERF FAIL: cannot load smoke_demo.tscn")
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
	_demo.set_quality_profile(_tier)
	if _preset >= 0:
		_demo.apply_preset(_preset)
	if _flow_maps >= 0:
		_demo.set_quality_value("flow_maps", _flow_maps == 1)
	for i in 5:
		await process_frame
	if not await _wait_ready():
		return
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	if _fixed:
		_demo.set_capture_fixed_delta(1.0 / 60.0)
	var root_rid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(root_rid, true)
	for i in _warmup:
		await process_frame

	var density_before := _density_sum()
	var time_before: float = _demo._time
	var deltas := PackedFloat64Array()
	var gpu := PackedFloat64Array()
	var last := Time.get_ticks_usec()
	var deadline := last + int(_seconds * 1_000_000.0)
	while Time.get_ticks_usec() < deadline:
		await process_frame
		var now := Time.get_ticks_usec()
		deltas.append(float(now - last) / 1000.0)
		last = now
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(root_rid))
	var density_after := _density_sum()
	var config: SmokeConfig = _demo.solver.config
	var ref_step: float = _demo._clock.reference_step
	var sim_dt := float(_demo._time - time_before)
	var steps_per_frame := sim_dt / ref_step / maxf(deltas.size(), 1)
	var lfm_inner := ceili(SmokeSolver.FLOW_MAP_RATE_HZ * ref_step - 1e-3) if config.flow_maps else 0
	var cells := config.grid_dims().x * config.grid_dims().y * config.grid_dims().z
	var vram_mb := float(SmokeSolver.bytes_per_cell(config.maccormack, config.flow_maps)) * cells / 1048576.0
	if config.detail_erosion_fraction > 0.0:
		vram_mb += (float(SmokeSolver.REST_BYTES_PER_CELL) * cells + SmokeSolver.DETAIL_NOISE_BYTES) / 1048576.0
	print("PERF SMOKECFG label=%s flow_maps=%d preset=%d grid=%s cell_m=%.4f cells=%d sim_steps_per_frame=%.2f sim_over_real=%.2f lfm_inner_per_sim_step=%d lfm_inner_per_frame=%.2f solver_vram_mb_est=%.0f vcycles=%d" % [
		_label, int(config.flow_maps), _demo.preset_idx, str(config.grid_dims()),
		config.cell_size_m(), cells, steps_per_frame, sim_dt / _seconds, lfm_inner,
		lfm_inner * steps_per_frame, vram_mb, config.pressure_vcycles])
	var stage_samples := {}
	var profile_frames := 0
	if _profile_s > 0.0:
		_demo.solver.profiling = true
		for i in 30:
			await process_frame
		var end := Time.get_ticks_usec() + int(_profile_s * 1_000_000.0)
		while Time.get_ticks_usec() < end:
			await process_frame
			profile_frames += 1
			var sample: Dictionary = _demo.solver.get_timings()
			for key in sample:
				if not stage_samples.has(key):
					stage_samples[key] = PackedFloat64Array()
				stage_samples[key].append(sample[key])
		_demo.solver.profiling = false
		var parts := PackedStringArray()
		var keys := stage_samples.keys()
		keys.sort_custom(func(a, b): return _mean(stage_samples[a]) > _mean(stage_samples[b]))
		for key in keys:
			var sum := 0.0
			for v in stage_samples[key]:
				sum += v
			parts.append("%s=%.3f(%.3f/occ,n=%d)" % [key, sum / maxf(profile_frames, 1),
				_mean(stage_samples[key]), stage_samples[key].size()])
		print("PERF SMOKESTAGES label=%s fixed=%d frames=%d (ms averaged over all frames (mean per occurrence), profiling on) %s" % [_label, int(_fixed), profile_frames, " ".join(parts)])
	print("PERF SMOKESIM label=%s sim_time_before=%.2f sim_time_after=%.2f density_sum_before=%.2f density_sum_after=%.2f sim_rate_hz=%.0f grid=%s" % [
		_label, time_before, _demo._time, density_before, density_after,
		_demo.solver.config.sim_rate_hz, str(_demo.solver.grid_dims())])
	var sorted := deltas.duplicate()
	sorted.sort()
	var gpu_sorted := gpu.duplicate()
	gpu_sorted.sort()
	var p50 := sorted[int(sorted.size() * 0.5)]
	var p95 := sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)]
	var gpu_mean := 0.0
	for v in gpu:
		gpu_mean += v
	print("PERF SMOKE label=%s root_gpu_mean=%.2f tier=%d adapter=\"%s\" p50=%.2f p95=%.2f root_gpu_p50=%.2f frames=%d size=%dx%d scale=%.2f msaa=%d" % [
		_label, gpu_mean / maxf(gpu.size(), 1), _tier, RenderingServer.get_video_adapter_name(), p50, p95,
		gpu_sorted[gpu_sorted.size() / 2], deltas.size(), _size.x, _size.y,
		root.scaling_3d_scale, int(root.msaa_3d)])
	quit(0)


func _mean(values: PackedFloat64Array) -> float:
	var total := 0.0
	for v in values:
		total += v
	return total / maxf(values.size(), 1)


func _median(values: PackedFloat64Array) -> float:
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[sorted.size() / 2] if sorted.size() > 0 else 0.0


func _wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while not _demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	if not _demo.capture_ready():
		print("PERF FAIL: smoke demo did not become ready")
		quit(1)
		return false
	return true


func _density_sum() -> float:
	var field: PackedFloat32Array = _demo.solver.read_field("scalar")
	var total := 0.0
	for i in range(0, field.size(), 2):
		total += field[i]
	return total
