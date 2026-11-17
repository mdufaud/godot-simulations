extends SceneTree
## Smoke demo frame cost at a fixed window size, vsync off: p50/p95 frame ms and
## the root viewport GPU ms at a quality tier (tier=1 Medium, tier=2 High), the
## demo's default preset. Run through the perf launcher:
##
##   SCRIPT=res://tools/smoke_perf_probe.gd PASS_PATTERN='^PERF SMOKE ' \
##     OUT_PATTERN='^PERF ' tools/fire_perf_probe.sh tier=2

var _label := "smoke"
var _size := Vector2i(2560, 1440)
var _tier := 1
var _warmup := 300
var _seconds := 8.0
var _demo: Node = null


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"label": _label = split[1]
			"tier": _tier = int(split[1])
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
	for i in 5:
		await process_frame
	if not await _wait_ready():
		return
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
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
	print("PERF SMOKESIM label=%s sim_time_before=%.2f sim_time_after=%.2f density_sum_before=%.2f density_sum_after=%.2f sim_rate_hz=%.0f grid=%s" % [
		_label, time_before, _demo._time, density_before, density_after,
		_demo.solver.config.sim_rate_hz, str(_demo.solver.grid_dims())])
	var sorted := deltas.duplicate()
	sorted.sort()
	var gpu_sorted := gpu.duplicate()
	gpu_sorted.sort()
	var p50 := sorted[int(sorted.size() * 0.5)]
	var p95 := sorted[mini(int(sorted.size() * 0.95), sorted.size() - 1)]
	print("PERF SMOKE label=%s tier=%d adapter=\"%s\" p50=%.2f p95=%.2f root_gpu_p50=%.2f frames=%d size=%dx%d scale=%.2f msaa=%d" % [
		_label, _tier, RenderingServer.get_video_adapter_name(), p50, p95,
		gpu_sorted[gpu_sorted.size() / 2], deltas.size(), _size.x, _size.y,
		root.scaling_3d_scale, int(root.msaa_3d)])
	quit(0)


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
