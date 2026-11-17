extends SceneTree
## Flow-map look A/B and stability run. Boots smoke_demo at a tier and preset with
## flow_maps on or off, steps the solver at a fixed 1/60 s per frame, and at each
## sim time in `times` saves the full frame plus three 512x512 1:1 crops at fixed
## world points (so both variants crop the same place). Every `stats_every`
## seconds it prints density sum, max |velocity| and the count of non-finite
## values, until `until` seconds.
##
##   SCRIPT=res://tools/smoke_lfm_ab.gd PASS_PATTERN='^LFMAB DONE' \
##     OUT_PATTERN='^LFMAB ' TIMEOUT=600 tools/fire_perf_probe.sh \
##     tier=2 preset=0 flow_maps=1 times=6,12 until=12 out=tmp/lfm label=fm1

const CROP := 512

var _size := Vector2i(2560, 1440)
var _tier := 2
var _preset := 0
var _flow_maps := 0
var _times := PackedFloat64Array([6.0, 12.0])
var _until := 12.0
var _stats_every := 3.0
var _out := "tmp/lfm"
var _label := "ab"
var _demo: Node = null
var _diag := 0
var _action_every := 0.0
var _budget := 0
var _env_lo := Vector3(INF, INF, INF)
var _env_hi := Vector3(-INF, -INF, -INF)
var _env_face := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0])


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"tier": _tier = int(split[1])
			"preset": _preset = int(split[1])
			"flow_maps": _flow_maps = int(split[1])
			"diag": _diag = int(split[1])
			"action_every": _action_every = float(split[1])
			"budget": _budget = int(split[1])
			"until": _until = float(split[1])
			"stats_every": _stats_every = maxf(0.5, float(split[1]))
			"out": _out = split[1]
			"label": _label = split[1]
			"times":
				_times = PackedFloat64Array()
				for t in split[1].split(","):
					_times.append(float(t))
	var packed := load("res://scenes/smoke_demo.tscn") as PackedScene
	root.size = _size
	_demo = packed.instantiate()
	root.add_child(_demo)
	call_deferred("_run")


func _run() -> void:
	await process_frame
	if not await _wait_ready():
		return
	_demo.set_quality_profile(_tier)
	_demo.apply_preset(_preset)
	_demo.set_quality_value("flow_maps", _flow_maps == 1)
	if _budget > 0:
		_demo.set_quality_value("grid_cell_budget", _budget)
	for i in 5:
		await process_frame
	if not await _wait_ready():
		return
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	_demo.set_capture_fixed_delta(1.0 / 60.0)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://" + _out))
	var config: SmokeConfig = _demo.solver.config
	print("LFMAB INFO label=%s adapter=\"%s\" tier=%d preset=%d flow_maps=%d grid=%s cell_m=%.4f" % [
		_label, RenderingServer.get_video_adapter_name(), _tier, _preset, _flow_maps,
		str(_demo.solver.grid_dims()), config.cell_size_m()])
	var next_shot := 0
	var next_stat := _stats_every
	var next_action := 0.5 if _action_every > 0.0 else INF
	var target: Vector3 = _demo.orbit_cam.target
	_demo._time = 0.0
	while _demo._time < _until:
		await process_frame
		if _demo._time >= next_action:
			_demo.scene_action()
			next_action += _action_every
		if _diag == 4 and _demo._time >= next_stat:
			_envelope(next_stat)
		if next_shot < _times.size() and _demo._time >= _times[next_shot]:
			if _diag == 1:
				_edge_table(_times[next_shot])
			await _shot(_times[next_shot], target)
			next_shot += 1
		if _demo._time >= next_stat:
			if _diag == 2:
				while _demo.solver._flow_step != 0:
					await process_frame
			if _diag == 2 or _diag == 3:
				_divergence()
			_stats(next_stat)
			next_stat += _stats_every
	_stats(_until)
	if _diag == 4:
		print("LFMAB ENVELOPE %s lo_m=%s hi_m=%s size_m=%s face_mass_max(x-,x+,z-,z+,y+)=%s" % [
			_label, str(_env_lo.snappedf(0.05)), str(_env_hi.snappedf(0.05)),
			str((_env_hi - _env_lo).snappedf(0.05)), str(_env_face)])
	print("LFMAB DONE")
	quit(0)


func _shot(sim_t: float, target: Vector3) -> void:
	_demo.paused = true
	for i in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var base := ProjectSettings.globalize_path("res://%s/%s_t%02d" % [_out, _label, int(sim_t)])
	image.save_png(base + "_full.png")
	var offsets := {"low": 0.0, "mid": 2.0, "high": 4.0}
	for key in offsets:
		var world: Vector3 = target + Vector3(0.0, offsets[key], 0.0)
		var px: Vector2 = _demo.camera.unproject_position(world)
		var center := px * Vector2(image.get_size()) / root.get_visible_rect().size
		var x := clampi(int(center.x) - CROP / 2, 0, image.get_width() - CROP)
		var y := clampi(int(center.y) - CROP / 2, 0, image.get_height() - CROP)
		image.get_region(Rect2i(x, y, CROP, CROP)).save_png("%s_%s.png" % [base, key])
	print("LFMAB SHOT %s_t%02d sim_time=%.2f" % [_label, int(sim_t), _demo._time])
	_demo.paused = false


func _stats(at: float) -> void:
	var solver: SmokeSolver = _demo.solver
	var scalar: PackedFloat32Array = solver.read_field("scalar")
	var density := 0.0
	var bad := 0
	for i in range(0, scalar.size(), 2):
		if is_finite(scalar[i]):
			density += scalar[i]
		else:
			bad += 1
	var vmax := 0.0
	for axis in ["velocity_x", "velocity_y", "velocity_z"]:
		var vel: PackedFloat32Array = solver.read_field(axis)
		for v in vel:
			if is_finite(v):
				vmax = maxf(vmax, absf(v))
			else:
				bad += 1
	print("LFMAB STAT %s at=%.1f sim_time=%.2f density_sum=%.2f vmax_mps=%.3f non_finite=%d" % [
		_label, at, _demo._time, density, vmax, bad])


func _wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while not _demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	if not _demo.capture_ready():
		print("LFMAB FAIL: smoke demo did not become ready")
		quit(1)
		return false
	return true


## Interface length L = rho / |grad rho| in cells (median) over the visible band
## extinction * rho * cell in [0.02, 0.5], binned by height above the lowest emitter.
func _edge_table(sim_t: float) -> void:
	var solver: SmokeSolver = _demo.solver
	var config: SmokeConfig = solver.config
	var dims: Vector3i = solver.grid_dims()
	var cell := config.cell_size_m()
	var scalar: PackedFloat32Array = solver.read_field("scalar")
	var base_y := INF
	var radius_cells := INF
	for e in _demo.PRESETS[_preset].emitters:
		if e.density_per_s > 0.0:
			base_y = minf(base_y, e.position_m.y)
			radius_cells = minf(radius_cells, minf(e.extent_m.x, e.extent_m.z) / cell)
	var edges := [0.0, 0.5, 1.0, 2.0, 3.0, 4.0, 6.0, 1000.0]
	var bins: Array = []
	for i in edges.size() - 1:
		bins.append(PackedFloat32Array())
	var plane := dims.x * 2
	var slab := plane * dims.y
	for z in range(1, dims.z - 1):
		for y in range(1, dims.y - 1):
			var h := config.domain_origin_m.y + (y + 0.5) * cell - base_y
			var bin := 0
			while bin < edges.size() - 2 and h >= edges[bin + 1]:
				bin += 1
			var row := z * slab + y * plane
			for x in range(1, dims.x - 1):
				var i := row + x * 2
				var rho := scalar[i]
				var tau := config.extinction_per_m * rho * cell
				if tau < 0.02 or tau > 0.5:
					continue
				var gx := 0.5 * (scalar[i + 2] - scalar[i - 2])
				var gy := 0.5 * (scalar[i + plane] - scalar[i - plane])
				var gz := 0.5 * (scalar[i + slab] - scalar[i - slab])
				var g := sqrt(gx * gx + gy * gy + gz * gz)
				if g > 1e-9:
					bins[bin].append(rho / g)
	var lo := Vector3i(dims)
	var hi := Vector3i.ZERO
	var live := 0
	for z in dims.z:
		for y in dims.y:
			var row := z * slab + y * plane
			for x in dims.x:
				if scalar[row + x * 2] > 0.01:
					live += 1
					lo = Vector3i(mini(lo.x, x), mini(lo.y, y), mini(lo.z, z))
					hi = Vector3i(maxi(hi.x, x), maxi(hi.y, y), maxi(hi.z, z))
	var box := Vector3(hi - lo + Vector3i.ONE) * cell
	var cells := dims.x * dims.y * dims.z
	print("LFMAB BBOX %s t=%d domain_m=%s smoke_bbox_m=%s bbox_share=%.3f live_cells=%d live_share=%.4f" % [
		_label, int(sim_t), str(config.domain_size_m), str(box.snappedf(0.1)),
		box.x * box.y * box.z / (config.domain_size_m.x * config.domain_size_m.y * config.domain_size_m.z),
		live, float(live) / cells])
	var line := ""
	for b in bins.size():
		var arr: PackedFloat32Array = bins[b]
		arr.sort()
		line += " h%.1f-%s:L=%s(n=%d)" % [edges[b], "inf" if edges[b + 1] > 100.0 else "%.1f" % edges[b + 1],
			"%.2f" % arr[arr.size() / 2] if arr.size() > 20 else "na", arr.size()]
	print("LFMAB EDGE %s t=%d cell_m=%.4f emitter_radius_cells=%.2f base_y=%.2f%s" % [
		_label, int(sim_t), cell, radius_cells, base_y, line])


## RMS and max divergence (1/s) over interior cells of the velocity just after a
## reinitialisation (the cycle's start velocity u0).
func _divergence() -> void:
	var solver: SmokeSolver = _demo.solver
	var dims: Vector3i = solver.grid_dims()
	var h: float = solver.config.cell_size_m()
	var u: PackedFloat32Array = solver.read_field("velocity_x")
	var v: PackedFloat32Array = solver.read_field("velocity_y")
	var w: PackedFloat32Array = solver.read_field("velocity_z")
	var fx := dims.x + 1
	var fy := dims.y + 1
	var sum := 0.0
	var peak := 0.0
	var n := 0
	for z in range(2, dims.z - 2):
		for y in range(2, dims.y - 2):
			for x in range(2, dims.x - 2):
				var d := (u[(z * fy + y) * fx + x + 1] - u[(z * fy + y) * fx + x]
					+ v[(z * fy + y + 1) * fx + x] - v[(z * fy + y) * fx + x]
					+ w[((z + 1) * fy + y) * fx + x] - w[(z * fy + y) * fx + x]) / h
				sum += d * d
				peak = maxf(peak, absf(d))
				n += 1
	print("LFMAB DIV %s at=%.2f rms=%.4f max=%.4f" % [_label, _demo._time, sqrt(sum / n), peak])


## Visible-smoke envelope in world metres: per axis the 0.2 % / 99.8 % mass quantiles of
## the density above a 2 % per metre opacity, unioned over samples, plus the share of that
## mass within two cells of each open face (a tight domain shows up there first).
func _envelope(sim_t: float) -> void:
	var solver: SmokeSolver = _demo.solver
	var config: SmokeConfig = solver.config
	var dims: Vector3i = solver.grid_dims()
	var cell := config.cell_size_m()
	var rho_vis := 0.02 / maxf(config.extinction_per_m, 1e-3)
	var scalar: PackedFloat32Array = solver.read_field("scalar")
	var hx := PackedFloat64Array()
	var hy := PackedFloat64Array()
	var hz := PackedFloat64Array()
	hx.resize(dims.x)
	hy.resize(dims.y)
	hz.resize(dims.z)
	var face := PackedFloat64Array([0.0, 0.0, 0.0, 0.0, 0.0])
	var total := 0.0
	var plane := dims.x * 2
	var slab := plane * dims.y
	for z in dims.z:
		for y in dims.y:
			var row := z * slab + y * plane
			for x in dims.x:
				var rho := scalar[row + x * 2]
				if not (rho > rho_vis):
					continue
				hx[x] += rho
				hy[y] += rho
				hz[z] += rho
				total += rho
				if x < 2: face[0] += rho
				if x >= dims.x - 2: face[1] += rho
				if z < 2: face[2] += rho
				if z >= dims.z - 2: face[3] += rho
				if y >= dims.y - 2: face[4] += rho
	if total <= 0.0:
		return
	var lo := Vector3.ZERO
	var hi := Vector3.ZERO
	var hists := [hx, hy, hz]
	for axis in 3:
		var h: PackedFloat64Array = hists[axis]
		var acc := 0.0
		var a := -1
		var b := h.size() - 1
		for i in h.size():
			acc += h[i]
			if a < 0 and acc >= 0.002 * total:
				a = i
			if acc >= 0.998 * total:
				b = i
				break
		lo[axis] = config.domain_origin_m[axis] + a * cell
		hi[axis] = config.domain_origin_m[axis] + (b + 1) * cell
	_env_lo = _env_lo.min(lo)
	_env_hi = _env_hi.max(hi)
	for i in 5:
		_env_face[i] = snappedf(maxf(_env_face[i], face[i] / total), 0.001)
	print("LFMAB ENV %s t=%.0f lo_m=%s hi_m=%s face_share=%s" % [_label, sim_t,
		str(lo.snappedf(0.05)), str(hi.snappedf(0.05)),
		str(PackedFloat32Array([face[0] / total, face[1] / total, face[2] / total, face[3] / total, face[4] / total]))])
