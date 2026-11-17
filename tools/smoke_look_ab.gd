extends SceneTree
## Smoke look A/B on one frozen field: boots smoke_demo at a tier and preset, runs
## a fixed-step warmup, pauses the solver, then renders every variant (shader text
## swap, march step, render scale) on that same field. Per variant it saves the
## full frame plus 512x512 1:1 crops of a dense core, a thin wispy edge and a
## shadowed region, and prints the median GPU ms of 60 frames.
##
##   SCRIPT=res://tools/smoke_look_ab.gd PASS_PATTERN='^LOOKAB DONE' \
##     OUT_PATTERN='^LOOKAB ' TIMEOUT=600 tools/fire_perf_probe.sh \
##     tier=1 preset=0 out=tmp/p3/smoke label=med variants=base,new
##
## Variants: base (HEAD shader, light interpolated as transmittance), base_march05,
## base_nojit, base_scale1, new, new_nocubic, new_nojit, new_march05, new_scale1.
## ds=N overrides the light downsample (rebuilds, so a separate run per value).

const BASE_SHADER := "res://tmp/p3/smoke/volume_base.gdshader"
## `head` variants: the committed shader saved here (git show HEAD:...), same parameters.
const HEAD_SHADER := "res://tmp/p3/smoke/volume_head.gdshader"
const NEW_SHADER := "res://shaders/smoke/smoke_volume.gdshader"
const JITTER_LINE := "float jitter = texelFetch(jitter_noise, ivec2(FRAGCOORD.xy) % textureSize(jitter_noise, 0), 0).r;"
const CROP := 512
const GPU_FRAMES := 60

var _size := Vector2i(2560, 1440)
var _tier := 1
var _preset := 0
var _warmup := 420
var _ds := 0
var _budget := 0
var _vort := -1.0
var _clip := 0
var _thr := -1.0
var _action_every := 0
var _label := "ab"
var _out := "tmp/p3/smoke"
var _variants := PackedStringArray(["base", "new"])
var _demo: Node = null
var _crops := {}


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var split: PackedStringArray = arg.split("=", true, 1)
		if split.size() != 2:
			continue
		match String(split[0]):
			"tier": _tier = int(split[1])
			"preset": _preset = int(split[1])
			"warmup": _warmup = int(split[1])
			"ds": _ds = int(split[1])
			"budget": _budget = int(split[1])
			"vort": _vort = float(split[1])
			"clip": _clip = int(split[1])
			"thr": _thr = float(split[1])
			"action_every": _action_every = int(split[1])
			"label": _label = split[1]
			"out": _out = split[1]
			"variants": _variants = split[1].split(",")
			"size":
				var dims := split[1].split("x")
				_size = Vector2i(int(dims[0]), int(dims[1]))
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
	if _ds > 0:
		_demo.set_quality_value("light_downsample", _ds)
	if _budget > 0:
		_demo.set_quality_value("grid_cell_budget", _budget)
	if _vort >= 0.0:
		_demo.solver.config.vorticity_confinement = _vort
	for i in 5:
		await process_frame
	if not await _wait_ready():
		return
	root.size = _size
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	_demo.set_capture_fixed_delta(1.0 / 60.0)
	for i in _warmup:
		if _action_every > 0 and i % _action_every == 30:
			_demo.scene_action()
		await process_frame
	if _clip > 0:
		await _record_clip()
		return
	_demo.paused = true
	for i in 4:
		await process_frame
	var root_rid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(root_rid, true)
	var half_rid: RID = _demo._half_res._vp.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(half_rid, true)
	var config: SmokeConfig = _demo.solver.config
	var tier_march := config.march_step_cells
	var tier_detail := config.detail_erosion_fraction
	var tier_thr := config.detail_threshold_per_m if _thr < 0.0 else _thr
	var tier_scale := root.scaling_3d_scale
	var tier_mode := root.scaling_3d_mode
	print("LOOKAB INFO adapter=\"%s\" tier=%d preset=%d grid=%s cell_m=%.4f light_ds=%d march=%.2f scale=%.2f mode=%d msaa=%d" % [
		RenderingServer.get_video_adapter_name(), _tier, _preset, str(_demo.solver.grid_dims()),
		config.cell_size_m(), config.light_downsample, tier_march, tier_scale, int(tier_mode),
		int(root.msaa_3d)])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://" + _out))
	_pick_crops()
	for variant in _variants:
		config.march_step_cells = tier_march
		config.detail_erosion_fraction = tier_detail
		config.detail_threshold_per_m = tier_thr
		_demo.set_render_scale(tier_scale)
		root.scaling_3d_mode = tier_mode
		root.scaling_3d_scale = tier_scale
		_demo.volume.visible = true
		_apply_variant(variant, tier_march)
		for i in 150:
			await process_frame
		var gpu := PackedFloat64Array()
		for i in GPU_FRAMES:
			await process_frame
			gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(root_rid)
				+ RenderingServer.viewport_get_measured_render_time_gpu(half_rid))
		gpu.sort()
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		_save(image, variant)
		print("LOOKAB VARIANT %s_%s gpu_ms_p50=%.3f gpu_ms_min=%.3f" % [_label, variant,
			gpu[gpu.size() / 2], gpu[0]])
	print("LOOKAB DONE")
	quit(0)


func _apply_variant(variant: String, tier_march: float) -> void:
	var is_base := variant.begins_with("base")
	var code := FileAccess.get_file_as_string(BASE_SHADER) if is_base \
		else (load(NEW_SHADER) as Shader).code
	if variant.begins_with("head"):
		code = FileAccess.get_file_as_string(HEAD_SHADER)
	if variant.ends_with("nojit"):
		code = code.replace(JITTER_LINE, "float jitter = 0.5;") if is_base \
			else code.replace("const bool JITTER = true;", "const bool JITTER = false;")
	if variant.contains("nocubic"):
		code = code.replace("const bool CUBIC_FILTER = true;", "const bool CUBIC_FILTER = false;")
	if variant.ends_with("nodetail"):
		_demo.solver.config.detail_erosion_fraction = 0.0
	_demo.set_quality_value("volume_half_res", variant.contains("half"))
	if variant.ends_with("novol"):
		_demo.volume.visible = false
	if variant.ends_with("march15"):
		_demo.solver.config.march_step_cells = 1.5
	if variant.contains("min1e3"):
		code = code.replace("const float CUBIC_MIN_DENSITY = 1e-4;", "const float CUBIC_MIN_DENSITY = 1e-3;")
	if variant.contains("min3e3"):
		code = code.replace("const float CUBIC_MIN_DENSITY = 1e-4;", "const float CUBIC_MIN_DENSITY = 3e-3;")
	if variant.ends_with("march1"):
		_demo.solver.config.march_step_cells = 1.0
	if variant.contains("nolights"):
		code = code.replace("for (int l = 0; l < light_count; l++)", "for (int l = 0; l < 0; l++)")
	if variant.ends_with("march05"):
		_demo.solver.config.march_step_cells = 0.5
	if variant.ends_with("scale1"):
		_demo.set_render_scale(1.0)
		root.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		root.scaling_3d_scale = 1.0
	if variant.ends_with("scale05"):
		_demo.set_render_scale(0.5)
		root.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		root.scaling_3d_scale = 0.5
	if is_base:
		_demo.solver.config.detail_threshold_per_m = 0.0
		_demo.volume.material.set_shader_parameter("detail_erosion", _demo.solver.config.detail_erosion_fraction)
	var shader := Shader.new()
	shader.code = code
	_demo.volume.material.shader = shader


func _pick_crops() -> void:
	var solver: SmokeSolver = _demo.solver
	var dims := solver.grid_dims()
	var field := solver.read_field("scalar")
	var light := solver.read_field("light")
	var light_dims: Vector3i = solver.config.light_dims()
	var ds: int = solver.config.light_downsample
	var dump := FileAccess.open(ProjectSettings.globalize_path("res://%s/%s_scalar.f32" % [_out, _label]), FileAccess.WRITE)
	if dump != null:
		dump.store_buffer(field.to_byte_array())
		dump.close()
	var peak := 0.0
	for i in range(0, field.size(), 2):
		peak = maxf(peak, field[i])
	var cell_m: float = solver.config.cell_size_m()
	var core_sum := Vector2.ZERO
	var core_n := 0
	var cells: Array = []
	for z in dims.z:
		for y in dims.y:
			for x in dims.x:
				var d: float = field[((z * dims.y + y) * dims.x + x) * 2]
				if d < 0.03 * peak:
					continue
				var world: Vector3 = solver.config.domain_origin_m + (Vector3(x, y, z) + Vector3.ONE * 0.5) * cell_m
				var px: Vector2 = _demo.camera.unproject_position(world)
				cells.append([d / peak, px, Vector3i(x, y, z)])
				if d > 0.2 * peak:
					core_sum += px
					core_n += 1
	var core: Vector2 = core_sum / maxf(core_n, 1) if core_n > 0 else Vector2(640, 360)
	var edge := core
	var edge_far := -1.0
	var shade := core
	var shade_best := -1.0
	for cell in cells:
		var px: Vector2 = cell[1]
		var dist := px.distance_to(core)
		if cell[0] < 0.15 and dist > edge_far and dist < 150.0:
			edge_far = dist
			edge = px
		var c: Vector3i = cell[2]
		if c.y <= 4 and cell[0] > 0.1:
			var li := (((c.z / ds) * light_dims.y + c.y / ds) * light_dims.x + c.x / ds) * 2
			if light[li] > shade_best:
				shade_best = light[li]
				shade = px
	_crops = {"core": core, "edge": edge, "shadow": shade}
	for key in _crops:
		print("LOOKAB CROP %s px=%s" % [key, str(_crops[key])])
	print("LOOKAB INFO density_peak=%.3f shade_od=%.3f" % [peak, shade_best])


func _save(image: Image, variant: String) -> void:
	var base := ProjectSettings.globalize_path("res://%s/%s_%s" % [_out, _label, variant])
	image.save_png(base + "_full.png")
	for key in _crops:
		var center: Vector2 = _crops[key] * Vector2(image.get_size()) / root.get_visible_rect().size
		var x := clampi(int(center.x) - CROP / 2, 0, image.get_width() - CROP)
		var y := clampi(int(center.y) - CROP / 2, 0, image.get_height() - CROP)
		image.get_region(Rect2i(x, y, CROP, CROP)).save_png("%s_%s.png" % [base, key])


func _wait_ready() -> bool:
	var deadline := Time.get_ticks_msec() + 30000
	while not _demo.capture_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	if not _demo.capture_ready():
		print("LOOKAB FAIL: smoke demo did not become ready")
		quit(1)
		return false
	return true


func _record_clip() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://" + _out))
	for frame in _clip:
		for i in 6:
			await process_frame
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		image.save_png(ProjectSettings.globalize_path("res://%s/%s_clip%02d.png" % [_out, _label, frame]))
	print("LOOKAB DONE")
	quit(0)
