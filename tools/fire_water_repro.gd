extends SceneTree
## Deterministic repro of the water-on-gas-fire bug: gas campfire, fixed dt, fixed
## camera pose, warm-up to an established flame, water jet level 2 at the burner
## base for spray_s, then dry_s dry. cut=1 stops the gas injection when the spray
## starts (set_gas_reinjection(false)), the fuel-cut A/B for the "unburnt fuel
## drifts and ignites away from the pit" hypothesis.
##
## Output under res://tmp/p0/repro_<label>/: frames.csv (every frame),
## readback.csv (atlas readback every 10 frames), shot_<t>s.png, summary.txt.
##
##   SCRIPT=res://tools/fire_water_repro.gd PASS_PATTERN='^REPRO ' \
##     OUT_PATTERN='^REPRO ' tools/fire_perf_probe.sh label=base cut=0

const DT := 1.0 / 30.0
const BURNER_RADIUS_M := 1.2
const READBACK_EVERY := 10
const PRE_SPRAY_READBACKS_S := 2.0
const SHOT_TIMES_S := [0.0, 3.0, 6.0, 9.0, 15.0, 26.0]
const BLOB_OFF_FRACTION := 0.20
const BLOB_BURNER_FRACTION := 0.05
const MIN_TOTAL_FRACTION := 0.05

var _label := "base"
var _cut := 0
var _valve_s := -1.0
var _substeps := -1
var _legacy := false
var _tier := 2
var _smother_s := 0.0
var _spray_s := 6.0
var _dry_s := 20.0
var _wind := 0
var _closures := 0
var _prev_gas := ""
var _min_sensor := 1000000
var _warmup := 450
var _size := Vector2i(1600, 900)
var _demo: Node = null
var _dir := ""
var _readback_busy := false
var _readback_out := {}
var _readback_frame := 0
var _readback_phase := ""
var _rows: Array = []
var _csv: FileAccess
var _rb_csv: FileAccess
var _prev_exhausted := 0
var _pre_reaction := PackedFloat64Array()
var _pre_fuel := PackedFloat64Array()
var _pre_reaction_mean := 0.0
var _pre_fuel_mean := 0.0
var _peak_off_fraction := 0.0
var _peak_off_abs := 0.0
var _peak_fuel := 0.0
var _blob_frames := 0
var _blob_first_t := -1.0
var _stats_vs_readback := ""
var _readbacks := 0
var _level := 2
var _aim := "base"
var _cam_z := 4.0
var _sweep_hz := 0.5
var _pre_in := PackedFloat64Array()
var _pre_in_mean := 0.0
var _min_in := INF
var _max_liq_v := 0.0
var _peak_liq_v_blob := 0.0
var _cam_pos := Vector3.ZERO
var _images: Array = []


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"label": _label = split[1]
			"cut": _cut = int(split[1])
			"valve": _valve_s = float(split[1])
			"tier": _tier = int(split[1])
			"smother": _smother_s = float(split[1])
			"spray_s": _spray_s = float(split[1])
			"dry_s": _dry_s = float(split[1])
			"wind": _wind = int(split[1])
			"substeps": _substeps = int(split[1])
			"legacy": _legacy = int(split[1]) == 1
			"level": _level = clampi(int(split[1]), 1, 3)
			"aim": _aim = split[1]
			"camz": _cam_z = float(split[1])
			"sweep_hz": _sweep_hz = float(split[1])
			"warmup": _warmup = maxi(0, int(split[1]))
			"size":
				var dims := split[1].split("x")
				if dims.size() == 2:
					_size = Vector2i(maxi(16, int(dims[0])), maxi(16, int(dims[1])))
	var packed := load("res://scenes/fire_demo.tscn") as PackedScene
	if packed == null:
		print("REPRO FAIL: cannot load fire_demo.tscn")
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
	if _legacy:
		_demo.water.sph.skip_dead_particles = false
		_demo.water.sph.fuse_airborne_drag = false
		_demo.water.sph.cap_bucket_neighbours = false
		_demo.set_water_substeps(16.0)
		_demo.set_water_adaptive_substeps(false)
	if _substeps > 0:
		_demo.set_water_substeps(float(_substeps))
		_demo.set_water_adaptive_substeps(false)
	if not await _wait_ready():
		return
	var solver: FireGpuSolver = _demo.solver
	_demo.set_capture_fuel(true)
	if _wind != 0:
		_demo.set_wind_enabled(true)
		_demo.set_wind_x(5.0)
		_demo.set_wind_z(5.0)
	_demo.player.set_pose(Vector3(0.0, 1.2, _cam_z), 0.0, _pitch_base())
	_cam_pos = _demo.player.get_camera().global_position
	_demo.set_render_scale(1.0)
	_demo.set_capture_ui(false)
	_demo.set_capture_fixed_delta(DT)
	if not await _wait_ready():
		return
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	_dir = ProjectSettings.globalize_path("res://tmp/p0/repro_%s" % _label)
	DirAccess.make_dir_recursive_absolute(_dir)
	_csv = FileAccess.open("%s/frames.csv" % _dir, FileAccess.WRITE)
	_rb_csv = FileAccess.open("%s/readback.csv" % _dir, FileAccess.WRITE)
	if _csv == null or _rb_csv == null:
		print("REPRO FAIL: cannot write %s" % _dir)
		quit(1)
		return
	_csv.store_line("frame,sim_t,spray_t,phase,max_T,total_reaction,tiles_resident,exhausted_delta,droplets_active,gas,sensor_K")
	_rb_csv.store_line("frame,spray_t,phase,react_in,react_out,react_total,off_frac,burner_frac,react_cx,react_cy,react_cz,off_cx,off_cy,off_cz,off_cam_dist,liq_v_max_reacting,fuel_mass,fuel_cx,fuel_cy,fuel_cz,max_T_atlas")
	print("REPRO adapter=\"%s\" label=%s cut=%d tier=%d level=%d aim=%s camz=%.1f size=%dx%d scale=%.2f" % [
		RenderingServer.get_video_adapter_name(), _label, _cut, _tier, _level, _aim, _cam_z,
		_size.x, _size.y, root.scaling_3d_scale])

	var frame := 0
	for i in _warmup:
		await process_frame
		frame += 1
		var pre_window := _warmup - i <= int(PRE_SPRAY_READBACKS_S / DT)
		_log_frame(frame, "warm", -1.0)
		if pre_window and i % READBACK_EVERY == 0:
			_request_readback(frame, "warm")
		_consume_readback(-1.0)
	while _readback_busy:
		await process_frame
		_consume_readback(-1.0)
	_pre_in_mean = _mean(_pre_in)
	_pre_reaction_mean = _mean(_pre_reaction)
	_pre_fuel_mean = _mean(_pre_fuel)

	# Spray start: frame 0 of the spray clock.
	_demo.player.set_pose(Vector3(0.0, 1.2, _cam_z), 0.0, _pitch_base() if _aim != "mid" else _pitch_mid())
	if _spray_s > 0.0:
		_demo.set_water_level(_level, true)
	if _cut == 1:
		_demo.set_gas_reinjection(false)
	if _valve_s == 0.0:
		_demo.gas_valve.dropout_s = 1e9
		_demo.gas_valve.ignition_grace_s = 1e9
	elif _valve_s > 0.0:
		_demo.gas_valve.dropout_s = _valve_s
	var spray_frames := int(_spray_s / DT)
	var total_frames := int((_spray_s + _dry_s) / DT)
	var shots := []
	for t in SHOT_TIMES_S:
		shots.append(int(round(t / DT)))
	for k in range(0, total_frames + 1):
		if k > 0:
			await process_frame
			frame += 1
		if _aim == "sweep" and k < spray_frames:
			var w := 0.5 * (1.0 - cos(TAU * _sweep_hz * float(k) * DT))
			_demo.player.set_pose(Vector3(0.0, 1.2, _cam_z), 0.0,
				lerpf(_pitch_base(), _pitch_mid(), w))
		if k == spray_frames:
			_demo.set_water_level(_level, false)
		_demo.interaction.is_smothering = float(k) * DT < _smother_s
		var t_spray := float(k) * DT
		var phase := "spray" if k < spray_frames else "dry"
		_log_frame(frame, phase, t_spray)
		if k % READBACK_EVERY == 0:
			_request_readback(frame, phase, t_spray)
		_consume_readback(t_spray)
		if shots.has(k):
			await RenderingServer.frame_post_draw
			var image := root.get_texture().get_image()
			var path := "%s/shot_%02ds.png" % [_dir, int(round(t_spray))]
			image.save_png(path)
			_images.append(image)
			print("REPRO SHOT %s" % path)
	while _readback_busy:
		await process_frame
		_consume_readback(float(total_frames) * DT)

	_write_sheet()
	var blob := _blob_frames > 0
	var summary := "REPRO label=%s cut=%d adapter=\"%s\" peak_off_pit_fraction=%.3f peak_off_pit_abs_vs_pre=%.3f peak_fuel_vs_pre=%.2f blob=%s blob_samples=%d blob_first_t=%.1f min_burner_vs_pre=%.3f peak_liq_v_reacting=%.1f pre_react=%.3f pre_fuel=%.5f readbacks=%d valve_closures=%d min_sensor_k=%d %s" % [
		_label, _cut, RenderingServer.get_video_adapter_name(), _peak_off_fraction,
		_peak_off_abs / maxf(_pre_reaction_mean, 1e-9), _peak_fuel / maxf(_pre_fuel_mean, 1e-12),
		"YES" if blob else "no", _blob_frames, _blob_first_t,
		_min_in / maxf(_pre_in_mean, 1e-9), _max_liq_v,
		_pre_reaction_mean, _pre_fuel_mean, _readbacks, _closures, _min_sensor, _stats_vs_readback]
	print(summary)
	var file := FileAccess.open("%s/summary.txt" % _dir, FileAccess.WRITE)
	file.store_line(summary)
	file.close()
	_csv.close()
	_rb_csv.close()
	quit(0)


func _log_frame(frame: int, phase: String, t_spray: float) -> void:
	var solver: FireGpuSolver = _demo.solver
	var stats: Dictionary = solver.get_stats()
	var pool: Dictionary = solver.get_debug_pool_stats()
	var exhausted := int(pool.get("exhausted", 0))
	var delta := exhausted - _prev_exhausted
	_prev_exhausted = exhausted
	var clock: Dictionary = solver.get_clock_stats()
	var gas: String = _demo.gas_valve.state_name()
	if gas == "closed" and _prev_gas != "closed":
		_closures += 1
		print("REPRO VALVE closed at frame %d phase %s t_spray %.2f" % [frame, phase, t_spray])
	_prev_gas = gas
	if phase != "warm":
		_min_sensor = mini(_min_sensor, int(stats["sensor_temperature"]))
	_csv.store_line("%d,%.4f,%.4f,%s,%d,%.4f,%d,%d,%d,%s,%d" % [
		frame, float(clock["simulation_time"]), t_spray, phase,
		int(stats["max_temperature"]), stats["total_reaction"],
		int(pool.get("resident", 0)), delta, _demo.water.particles_active,
		_demo.gas_valve.state_name(), int(stats["sensor_temperature"])])


func _request_readback(frame: int, phase: String, t_spray := -1.0) -> void:
	if _readback_busy:
		return
	_readback_busy = true
	_readback_out = {}
	_readback_frame = frame
	_readback_phase = phase
	RenderingServer.call_on_render_thread(_readback_render.bind(_demo.solver, _readback_out))


## Render thread: only copies the bytes, the main thread does the arithmetic.
func _readback_render(solver: FireGpuSolver, out: Dictionary) -> void:
	var rd: RenderingDevice = solver._rd
	var pool: FireTilePool = solver._pool
	var suffix := "_a" if solver._parity == 0 else "_b"
	out["indir"] = rd.texture_get_data(pool._tex["indir"], 0)
	out["scal"] = rd.texture_get_data(solver._tex["scal" + suffix], 0)
	out["scal2"] = rd.texture_get_data(solver._tex["scal2" + suffix], 0)
	out["liq"] = rd.texture_get_data(solver.get_liquid_velocity_tex_rid(), 0)
	out["done"] = true


func _consume_readback(t_spray: float) -> void:
	if not _readback_busy or not _readback_out.has("done"):
		return
	_readback_busy = false
	var solver: FireGpuSolver = _demo.solver
	var pool: FireTilePool = solver._pool
	var indir: PackedInt32Array = (_readback_out["indir"] as PackedByteArray).to_int32_array()
	var scal: PackedFloat32Array = (_readback_out["scal"] as PackedByteArray).to_float32_array()
	var scal2: PackedFloat32Array = (_readback_out["scal2"] as PackedByteArray).to_float32_array()
	var dims := solver.sim_dims()
	var tile := FireTilePool.TILE
	var tdims := Vector3i(ceili(float(dims.x) / tile), ceili(float(dims.y) / tile),
		ceili(float(dims.z) / tile))
	if indir.size() != tdims.x * tdims.y * tdims.z:
		print("REPRO FAIL: indirection size %d != tile grid %s" % [indir.size(), tdims])
		quit(1)
		return
	var cells := pool.atlas_cells()
	var cs := solver.cell_size
	var cell_volume := cs * cs * cs
	var half_x := float(dims.x) * cs * 0.5
	var half_z := float(dims.z) * cs * 0.5
	var r2 := BURNER_RADIUS_M * BURNER_RADIUS_M
	var r_in := 0.0
	var r_out := 0.0
	var rc := Vector3.ZERO
	var fuel := 0.0
	var fc := Vector3.ZERO
	var max_t := 0.0
	var liq: PackedByteArray = _readback_out["liq"]
	var half_liq := liq.size() == (scal.size() / 4) * 8
	var liq_max := 0.0
	var oc := Vector3.ZERO
	for vti in indir.size():
		var slot := indir[vti]
		if slot < 0:
			continue
		var origin := pool.atlas_origin(slot)
		var tx := vti % tdims.x
		var ty := (vti / tdims.x) % tdims.y
		var tz := vti / (tdims.x * tdims.y)
		for lz in tile:
			var wz := (float(tz * tile + lz) + 0.5) * cs - half_z
			for ly in tile:
				var wy := (float(ty * tile + ly) + 0.5) * cs
				var base := (((origin.z + lz) * cells.y + origin.y + ly) * cells.x + origin.x) * 4
				for lx in tile:
					var idx := base + lx * 4
					var reaction := scal2[idx + 2]
					var y_fuel := scal[idx + 1]
					max_t = maxf(max_t, scal[idx])
					if reaction <= 0.0 and y_fuel <= 0.0:
						continue
					var wx := (float(tx * tile + lx) + 0.5) * cs - half_x
					var p := Vector3(wx, wy, wz)
					if reaction > 0.0:
						if wx * wx + wz * wz <= r2:
							r_in += reaction
						else:
							r_out += reaction
							oc += p * reaction
						var li := idx / 4
						var lv := Vector3.ZERO
						if half_liq:
							lv = Vector3(liq.decode_half(li * 8), liq.decode_half(li * 8 + 2),
								liq.decode_half(li * 8 + 4))
						else:
							lv = Vector3(liq.decode_float(li * 16), liq.decode_float(li * 16 + 4),
								liq.decode_float(li * 16 + 8))
						liq_max = maxf(liq_max, lv.length())
						rc += p * reaction
					if y_fuel > 0.0:
						fuel += y_fuel * cell_volume
						fc += p * (y_fuel * cell_volume)
	var total := r_in + r_out
	var rcen := rc / total if total > 0.0 else Vector3.ZERO
	var fcen := fc / fuel if fuel > 0.0 else Vector3.ZERO
	var ocen := oc / r_out if r_out > 0.0 else Vector3.ZERO
	var odist := ocen.distance_to(_cam_pos) if r_out > 0.0 else -1.0
	var off_frac := r_out / total if total > 0.0 else 0.0
	var burner_frac := r_in / total if total > 0.0 else 0.0
	_readbacks += 1
	_rb_csv.store_line("%d,%.4f,%s,%.4f,%.4f,%.4f,%.4f,%.4f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.2f,%.6f,%.3f,%.3f,%.3f,%d" % [
		_readback_frame, t_spray, _readback_phase, r_in, r_out, total, off_frac, burner_frac,
		rcen.x, rcen.y, rcen.z, ocen.x, ocen.y, ocen.z, odist, liq_max, fuel, fcen.x, fcen.y, fcen.z, int(max_t)])
	if _readback_phase == "warm":
		_pre_reaction.append(total)
		_pre_fuel.append(fuel)
		_pre_in.append(r_in)
		if _stats_vs_readback.is_empty():
			var stats: Dictionary = solver.get_stats()
			_stats_vs_readback = "check_react_readback=%.3f_vs_stats=%.3f" % [
				total, float(stats["total_reaction"])]
	else:
		if total >= MIN_TOTAL_FRACTION * _pre_reaction_mean:
			_peak_off_fraction = maxf(_peak_off_fraction, off_frac)
			if off_frac > BLOB_OFF_FRACTION and burner_frac < BLOB_BURNER_FRACTION:
				_blob_frames += 1
				if _blob_first_t < 0.0:
					_blob_first_t = t_spray
		_peak_off_abs = maxf(_peak_off_abs, r_out)
		_min_in = minf(_min_in, r_in)
		_max_liq_v = maxf(_max_liq_v, liq_max)
		_peak_fuel = maxf(_peak_fuel, fuel)
	_readback_out = {}


func _mean(values: PackedFloat64Array) -> float:
	if values.is_empty():
		return 0.0
	var total := 0.0
	for v in values:
		total += v
	return total / values.size()


func _wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while _demo.has_method("capture_ready") and not _demo.capture_ready() \
			and Time.get_ticks_msec() < deadline:
		await process_frame
	if _demo.has_method("capture_ready") and not _demo.capture_ready():
		print("REPRO FAIL: demo did not become ready")
		quit(1)
		return false
	return true


func _pitch_base() -> float:
	return -rad_to_deg(atan(0.9 / _cam_z))


func _pitch_mid() -> float:
	return -rad_to_deg(atan(-0.1 / _cam_z))


func _write_sheet() -> void:
	if _images.is_empty():
		return
	var w := int(_images[0].get_width() * 0.35)
	var h := int(_images[0].get_height() * 0.35)
	var sheet := Image.create(w * 3, h * 2, false, Image.FORMAT_RGB8)
	for i in mini(_images.size(), 6):
		var img: Image = _images[i].duplicate()
		img.convert(Image.FORMAT_RGB8)
		img.resize(w, h, Image.INTERPOLATE_BILINEAR)
		sheet.blit_rect(img, Rect2i(0, 0, w, h), Vector2i((i % 3) * w, (i / 3) * h))
	var sheets := ProjectSettings.globalize_path("res://tmp/p0/sheets")
	DirAccess.make_dir_recursive_absolute(sheets)
	sheet.save_png("%s/%s.png" % [sheets, _label])
