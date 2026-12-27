extends Node3D
## 3D Fractal Explorer — raymarching controller.
## Drives the ShaderMaterial on a viewport-filling BoxMesh, a captured-mouse
## FreeFlyCamera, and a SimMenu whose params are scoped to the selected fractal.
## Selecting a fractal loads its first preset (params + camera pose) so it is
## always framed and never a black void. FractalDE mirrors the DE for adaptive speed.

@onready var _fractal_box: MeshInstance3D = $FractalBox
@onready var _camera: FreeFlyCamera = $FreeFlyCamera
@onready var _menu: SimMenu = $UI/SimMenu
@onready var _post_process: ColorRect = $PostProcess/ColorRect
@onready var _world_environment: WorldEnvironment = $WorldEnvironment
@onready var _viewport := ViewportGuard.attach(self)

const FRACTAL_NAMES := ["Apollonian", "Infinite Menger", "Jos Leys Kleinian", "Mandelbox", "Amazing Surface"]
const PALETTE_NAMES := ["Nacre", "Rainbow", "Fire", "Ocean", "Gold"]
const QUALITY_PROFILE_NAMES := ["Quality · 30 FPS", "Balanced · 45 FPS", "Performance · 60 FPS"]
const QUALITY_PROFILES := [
	{"target_fps": 30.0, "start_scales": [0.75, 0.75, 0.55, 0.6, 0.6], "scale_floors": [0.6, 0.65, 0.45, 0.5, 0.5], "step_floors": [200, 140, 480, 200, 200], "iteration_floors": [10, 6, 20, 8, 24], "ao_samples": 3, "pixel_tolerance": 0.18},
	{"target_fps": 45.0, "start_scales": [0.75, 0.75, 0.45, 0.55, 0.55], "scale_floors": [0.5, 0.55, 0.4, 0.45, 0.45], "step_floors": [160, 120, 420, 160, 160], "iteration_floors": [9, 5, 18, 7, 22], "ao_samples": 2, "pixel_tolerance": 0.22},
	{"target_fps": 60.0, "start_scales": [0.75, 0.75, 0.4, 0.5, 0.5], "scale_floors": [0.45, 0.45, 0.4, 0.4, 0.4], "step_floors": [120, 100, 380, 120, 120], "iteration_floors": [8, 5, 16, 6, 20], "ao_samples": 1, "pixel_tolerance": 0.28},
]
## Iterations the shader may add past the preset count where their features
## are larger than a pixel (its per-fractal loop bounds cap the total).
const DETAIL_ITERATIONS := 64
## Param group of the Mandelbox-only fixed radius; the groups listed show for their fractal and these.
const GROUP_MBOX_FIXED := 5
const GROUP_FRACTALS := {3: [3, 4], GROUP_MBOX_FIXED: [3]}
const QUALITY_WARMUP_FRAMES := 120
const QUALITY_INTERVAL := 0.25
const QUALITY_RECOVERY_DELAY := 1.5
## Share of the target under which quality is raised. One scale step costs up to
## 27 % more GPU time (0.40 to 0.45 squared): nearer the target it is undone at once.
const QUALITY_HEADROOM := 0.75
enum Antialiasing { OFF, STILL, ALWAYS }
const ANTIALIASING_NAMES := ["Off", "Still view", "Always"]
## Frames averaged on a still view, fewer while the palette scrolls: the average
## spans this much scrolling at most, in color_speed seconds.
const STILL_FRAMES := 64
const STILL_SCROLL := 0.1

# Shader-uniform-keyed parameter state. Keys match uniform names exactly and are
# also read by FractalDE.evaluate (extra keys ignored). The Amazing Surface shares the
# mbox_* keys; its rotation is set by the mbox_rot_*_deg angles. Vector3 for vec3 uniforms.
const BASE_PARAMS := {
	"fractal_type": 0,
	"iterations": 12,
	"detail_iterations": DETAIL_ITERATIONS,
	"max_steps": 480,
	"max_dist": 60.0,
	"epsilon": 0.0001,
	"apollonian_scale": 1.3,
	"klein_r": 1.95859103011179,
	"klein_i": 0.0112785606117658,
	"klein_box_x": 1.0,
	"klein_box_z": 1.0,
	"mbox_scale": -1.5,
	"mbox_min_scale": FractalDE.MBOX_MIN_SCALE,
	"mbox_fold_limit": 1.0,
	"mbox_min_radius": 0.5,
	"mbox_fixed_radius": 1.0,
	"mbox_rot_x_deg": 0.0,
	"mbox_rot_y_deg": 0.0,
	"mbox_rot_z_deg": 0.0,
	"mbox_rotation": Basis.IDENTITY,
	"palette": 0,
	"color_speed": 0.3,
	"color_offset": 0.0,
}

# 2 curated presets per fractal: known-good params + a camera start pose ("cam").
const PRESETS := {
	0: [
		{"name": "Gasket", "apollonian_scale": 1.15, "iterations": 16, "max_steps": 600, "max_dist": 60.0, "palette": 3, "cam": Vector3(0.35, 0.35, 0.85)},
		{"name": "Bubbles", "apollonian_scale": 1.3, "iterations": 12, "max_steps": 480, "max_dist": 60.0, "palette": 0, "cam": Vector3(0.4, 0.4, 0.8)},
		{"name": "Dense", "apollonian_scale": 1.6, "iterations": 14, "max_steps": 480, "max_dist": 60.0, "palette": 1, "cam": Vector3(0.5, 0.5, 1.0)},
		{"name": "Coral", "apollonian_scale": 1.9, "iterations": 16, "max_steps": 600, "max_dist": 60.0, "palette": 3, "cam": Vector3(0.45, 0.45, 0.95)},
	],
	1: [
		{"name": "Tunnels", "iterations": 6, "max_steps": 320, "max_dist": 60.0, "palette": 4, "cam": Vector3(0, 0, 0)},
		{"name": "Deep", "iterations": 9, "max_steps": 320, "max_dist": 60.0, "palette": 2, "cam": Vector3(0, 0, 0)},
	],
	2: [
		{"name": "Labyrinth", "klein_r": 1.95859103011179, "klein_i": 0.0112785606117658, "klein_box_x": 1.0, "klein_box_z": 1.0, "iterations": 32, "max_steps": 1000, "max_dist": 30.0, "palette": 1, "cam": Vector3(0.5, 1.0, 0.5)},
		{"name": "Seahorse", "klein_r": 1.89, "klein_i": 0.1, "klein_box_x": 0.8089, "klein_box_z": 0.68, "iterations": 32, "max_steps": 1000, "max_dist": 30.0, "palette": 0, "cam": Vector3(0.4, 1.0, 0.3)},
		{"name": "Organic", "klein_r": 1.84, "klein_i": 0.18, "klein_box_x": 0.55, "klein_box_z": 1.45, "iterations": 32, "max_steps": 1000, "max_dist": 30.0, "palette": 0, "cam": Vector3(0.3, 0.92, 0.25)},
	],
	3: [
		{"name": "Classic", "mbox_scale": -1.5, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.5, "mbox_fixed_radius": 1.0, "iterations": 12, "max_steps": 400, "max_dist": 60.0, "palette": 1, "cam": Vector3(-4.8, 4.0, 5.7), "yaw": -40.0, "pitch": -28.0},
		{"name": "Box city", "mbox_scale": 2.0, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.5, "mbox_fixed_radius": 1.0, "iterations": 12, "max_steps": 400, "max_dist": 60.0, "palette": 3, "cam": Vector3(-12.5, 10.3, 14.9), "yaw": -40.0, "pitch": -28.0},
		{"name": "Folded", "mbox_scale": -2.0, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.5, "mbox_fixed_radius": 1.0, "iterations": 12, "max_steps": 400, "max_dist": 60.0, "palette": 2, "cam": Vector3(-4.5, 3.7, 5.4), "yaw": -40.0, "pitch": -28.0},
	],
	4: [
		{"name": "Flyover", "mbox_scale": 1.15, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.7, "mbox_rot_x_deg": 25.0, "mbox_rot_y_deg": 0.0, "mbox_rot_z_deg": 25.0, "iterations": 32, "max_steps": 500, "max_dist": 60.0, "palette": 2, "cam": Vector3(-3.0, 0.8, 1.5), "yaw": -30.0, "pitch": -9.0},
		{"name": "Craters", "mbox_scale": 1.15, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.7, "mbox_rot_x_deg": 30.0, "mbox_rot_y_deg": 0.0, "mbox_rot_z_deg": -30.0, "iterations": 32, "max_steps": 500, "max_dist": 60.0, "palette": 2, "cam": Vector3(-6.0, 3.0, 6.0), "yaw": -40.0, "pitch": -18.0},
		{"name": "Dunes", "mbox_scale": 1.1, "mbox_fold_limit": 1.0, "mbox_min_radius": 0.7, "mbox_rot_x_deg": -25.0, "mbox_rot_y_deg": 0.0, "mbox_rot_z_deg": 25.0, "iterations": 32, "max_steps": 500, "max_dist": 60.0, "palette": 4, "cam": Vector3(-0.5, 1.2, 3.5), "yaw": 0.0, "pitch": -12.0},
	],
}

var _renderer := FractalRenderer.new()
var _reference := FractalReference.new()
var config: Fractal3DConfig = Fractal3DConfig.new()
var _params: Dictionary = {}

var _sliders: Dictionary = {}          # uniform name -> HSlider (for preset sync)
var _param_groups: Dictionary = {}     # fractal index -> VBoxContainer
var _fractal_option: OptionButton
var _preset_option: OptionButton
var _palette_option: OptionButton
var _speed_slider: HSlider
var _quality_label: Label

var _antialiasing := Antialiasing.ALWAYS
var _adaptive := true
var _render_scale := 0.75
var _effective_scale := 0.75
var _effective_steps := 480
var _effective_iterations := 12
var _quality_profile := 0
var _preset_index := 0
var _quality_warmup := QUALITY_WARMUP_FRAMES
var _quality_timer := 0.0
var _headroom_time := 0.0
var _gpu_time_ema_ms := 0.0
var _quality_cache: Dictionary = {}
var _animate_packing := false
var _packing_animation_time := 0.0
var _packing_center := 1.3
var _updating_packing := false
var _post_enabled := true
var _base_glow_intensity := 0.0
var _post := {"aberration_strength": 0.0, "vignette_strength": 0.35, "grain_strength": 0.0}


func _ready() -> void:
	var config_error := config.validate()
	if config_error != "":
		push_error("Fractal 3D config: %s" % config_error)
		return
	_render_scale = config.render_scale
	_quality_profile = config.quality_profile
	_renderer.setup(_fractal_box, _post_process, _world_environment)
	_camera.de_query = _evaluate_de
	_camera.move_speed = config.flight_speed_per_s
	_camera.min_flight_distance = config.min_flight_distance_m
	# After the camera: the reference orbit has to be the one of this frame's pose.
	process_priority = 1

	# FSR remains available for manual/adaptive scaling; maximum quality uses
	# native resolution. UI/post-process always stay at native resolution.
	_viewport.set_render_scale(Viewport.SCALING_3D_MODE_FSR, _render_scale)
	# One box fills the view: MSAA has no edge to smooth and only takes memory.
	_viewport.set_msaa(Viewport.MSAA_DISABLED)
	_viewport.set_measure_render_time(true)
	get_viewport().size_changed.connect(_apply_effective_quality)
	# The scene resource is shared between instances of the demo.
	_world_environment.environment = _world_environment.environment.duplicate()
	_base_glow_intensity = _world_environment.environment.glow_intensity

	_params = BASE_PARAMS.duplicate(true)
	_params["iterations"] = config.iterations
	_params["max_steps"] = config.max_steps
	_params["max_dist"] = config.max_distance_m
	_params["epsilon"] = config.epsilon_m
	_setup_ui()
	_add_hint_label()
	_add_crosshair()
	_select_fractal(0)
	_apply_post()


func _add_hint_label() -> void:
	var hint := Label.new()
	hint.text = "Esc: release/capture mouse   •   WASD + Space/Ctrl: fly   •   Shift: boost   •   Wheel: speed"
	hint.add_theme_font_size_override("font_size", 13)
	hint.modulate = Color(1, 1, 1, 0.55)
	hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 12)
	hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	$UI.add_child(hint)


## Flight goes where the view centre points; with the cursor captured nothing
## else shows it.
func _add_crosshair() -> void:
	# Dark ring around a white dot: readable on light and dark surfaces alike.
	for layer in [[3.0, Color(0, 0, 0, 0.55)], [1.0, Color(1, 1, 1, 0.9)]]:
		var half: float = layer[0]
		var dot := ColorRect.new()
		dot.color = layer[1]
		dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dot.set_anchors_preset(Control.PRESET_CENTER)
		dot.offset_left = -half
		dot.offset_top = -half
		dot.offset_right = half
		dot.offset_bottom = half
		$UI.add_child(dot)


func _process(delta: float) -> void:
	# The raymarch box only gives the shader fragments to run: keep the camera
	# inside it however far it flies.
	_fractal_box.global_position = _camera.global_position
	var eye := _camera.precise_position
	_reference.update(eye[0], eye[1], eye[2], _params)
	_renderer.push_reference(_reference,
		config.orbit_precision * maxf(1.0, maxf(absf(eye[0]), maxf(absf(eye[1]), absf(eye[2])))))
	if absf(_speed_slider.value - _camera.move_speed) > 0.01:
		_speed_slider.value = _camera.move_speed
	_update_packing_animation(delta)
	_accumulate(delta)
	if _quality_warmup > 0:
		_quality_warmup -= 1
		return
	var blend := 1.0 - exp(-delta / 0.5)
	# The frame time never drops under the display refresh, so it hides the headroom.
	var time_ms := RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
	if time_ms <= 0.0:
		time_ms = delta * 1000.0
	_gpu_time_ema_ms = time_ms if _gpu_time_ema_ms <= 0.0 else lerpf(_gpu_time_ema_ms, time_ms, blend)
	_quality_timer += delta
	if _quality_timer < QUALITY_INTERVAL:
		return
	_quality_timer = 0.0
	if _adaptive:
		_update_adaptive_quality()
	_update_quality_label()


func _accumulate(delta: float) -> void:
	var look := hash([_camera.fov, _params, _antialiasing, _effective_scale, _effective_steps,
		_effective_iterations, _quality_profile, _adaptive, get_viewport().get_visible_rect().size])
	var scroll := maxf(float(_params["color_speed"]) * delta, 1e-6)
	var window := clampi(int(STILL_SCROLL / scroll), 1, STILL_FRAMES)
	_renderer.accumulate(_camera.precise_position, _camera.global_basis, _camera.fov, look,
		1 if _antialiasing == Antialiasing.OFF else window, _antialiasing == Antialiasing.ALWAYS)


func _exit_tree() -> void:
	_renderer.stop()


func _evaluate_de(x: float, y: float, z: float) -> float:
	return FractalDE.evaluate_at(x, y, z, _params)


# --- UI ------------------------------------------------------------------------

func _setup_ui() -> void:
	_menu.title = "3D Fractal"

	_menu.add_section("Fractal")
	_fractal_option = _menu.add_option_button("Type", FRACTAL_NAMES, 0, _select_fractal)
	_preset_option = _menu.add_option_button("Preset", ["-"], 0, _on_preset_selected)

	_menu.add_section("Look")
	_palette_option = _menu.add_option_button("Palette", PALETTE_NAMES, _params["palette"], _on_palette_selected)
	_sliders["color_speed"] = _menu.add_slider("Color speed", 0.0, 3.0, _params["color_speed"], func(v: float) -> void: _set_param("color_speed", v))
	_sliders["color_offset"] = _menu.add_slider("Hue", 0.0, 1.0, _params["color_offset"], func(v: float) -> void: _set_param("color_offset", v))
	_menu.add_slider("Glow", 0.0, 3.0, 1.0, _set_glow)
	_sliders["iterations"] = _menu.add_slider("Detail (iter.)", 2.0, 40.0, _params["iterations"], func(v: float) -> void: _set_param("iterations", int(round(v))), false)
	_menu.add_toggle("Endless detail", true, func(on: bool) -> void:
		_set_param("detail_iterations", DETAIL_ITERATIONS if on else 0))

	_menu.add_section("Parameters")
	_build_param_groups()

	_menu.add_section("Navigation")
	_speed_slider = _menu.add_slider("Speed", 0.1, 15.0, _camera.move_speed, func(v: float) -> void: _camera.move_speed = v, true, 0.01)
	_menu.add_slider("Sensitivity", 0.02, 0.5, _camera.mouse_sensitivity, func(v: float) -> void: _camera.mouse_sensitivity = v)
	_menu.add_slider("FOV", 50.0, 110.0, _camera.fov, _set_fov)

	_menu.add_section("Quality")
	_menu.add_option_button("Quality profile", QUALITY_PROFILE_NAMES, _quality_profile, _set_quality_profile)
	_menu.add_option_button("Anti-aliasing", ANTIALIASING_NAMES, _antialiasing,
		func(index: int) -> void: _antialiasing = index as Antialiasing)
	_menu.add_slider("Render scale", 0.4, 1.0, _render_scale, func(v: float) -> void: _set_render_scale(v))
	_sliders["max_steps"] = _menu.add_slider("Max steps", 30.0, 1200.0, _params["max_steps"], func(v: float) -> void: _set_param("max_steps", int(round(v))), false)
	_sliders["max_dist"] = _menu.add_slider("Max distance", 5.0, 200.0, _params["max_dist"], func(v: float) -> void: _set_param("max_dist", v), false)
	_sliders["epsilon"] = _menu.add_slider("Precision", 0.00002, 0.01, _params["epsilon"], func(v: float) -> void: _set_param("epsilon", v))
	_quality_label = _menu.add_label("")

	_menu.add_section("Effects (comfort)")
	_menu.add_slider("Aberration", 0.0, 0.02, _post["aberration_strength"], func(v: float) -> void: _set_post("aberration_strength", v))
	_menu.add_slider("Vignette", 0.0, 2.0, _post["vignette_strength"], func(v: float) -> void: _set_post("vignette_strength", v))
	_menu.add_slider("Grain", 0.0, 0.2, _post["grain_strength"], func(v: float) -> void: _set_post("grain_strength", v))

	# Free flight makes it easy to drift into empty space; Reset flies back to the preset pose.
	_menu.add_action("↺", "Reset", _reset_view)
	_menu.add_action("🔷", "Scene", func() -> void: _cycle_option(_fractal_option))
	_menu.add_action("🎲", "Preset", func() -> void: _cycle_option(_preset_option))
	_menu.add_action("🎨", "Colors", func() -> void: _cycle_option(_palette_option))

	_menu.add_debug_toggle("⚡", "Adaptive quality", _adaptive,
		_set_adaptive)
	_menu.add_debug_toggle("🎞", "Post-FX", _post_enabled,
		func(on: bool) -> void: _set_post_enabled(on))


func _reset_view() -> void:
	var list: Array = PRESETS[_params["fractal_type"]]
	_apply_preset(list[clampi(_preset_option.selected, 0, list.size() - 1)])


## Selects the next item of a menu dropdown, as if picked by hand.
func _cycle_option(option: OptionButton) -> void:
	var index := (option.selected + 1) % option.item_count
	option.select(index)
	option.item_selected.emit(index)


func _build_param_groups() -> void:
	var g0 := _menu.add_group()
	_sliders["apollonian_scale"] = _menu.add_slider("Packing", 1.0, 2.5, _params["apollonian_scale"], _set_packing, false, 0.001)
	_menu.add_toggle("Animate packing", _animate_packing, _set_animate_packing)
	_menu.end_group()
	_param_groups[0] = g0

	var g1 := _menu.add_group()
	_menu.add_label("Menger: adjust Detail.")
	_menu.end_group()
	_param_groups[1] = g1

	var g2 := _menu.add_group()
	_sliders["klein_r"] = _menu.add_slider("Klein R", 1.8, 1.96, _params["klein_r"], func(v: float) -> void: _set_param("klein_r", v), false)
	_sliders["klein_i"] = _menu.add_slider("Klein I", -0.2, 0.2, _params["klein_i"], func(v: float) -> void: _set_param("klein_i", v), false)
	_sliders["klein_box_x"] = _menu.add_slider("Box X", 0.3, 2.0, _params["klein_box_x"], func(v: float) -> void: _set_param("klein_box_x", v), false)
	_sliders["klein_box_z"] = _menu.add_slider("Box Z", 0.3, 2.0, _params["klein_box_z"], func(v: float) -> void: _set_param("klein_box_z", v), false)
	_menu.end_group()
	_param_groups[2] = g2

	var g3 := _menu.add_group()
	_sliders["mbox_scale"] = _menu.add_slider("Scale", -3.0, 3.0, _params["mbox_scale"], _set_mbox_scale, false)
	_sliders["mbox_fold_limit"] = _menu.add_slider("Fold limit", 0.2, 2.0, _params["mbox_fold_limit"], func(v: float) -> void: _set_param("mbox_fold_limit", v), false)
	_sliders["mbox_min_radius"] = _menu.add_slider("Min radius", 0.1, 0.95, _params["mbox_min_radius"], func(v: float) -> void: _set_param("mbox_min_radius", v), false)
	_menu.end_group()
	_param_groups[3] = g3

	var g_fixed := _menu.add_group()
	_sliders["mbox_fixed_radius"] = _menu.add_slider("Fixed radius", 1.0, 2.0, _params["mbox_fixed_radius"], func(v: float) -> void: _set_param("mbox_fixed_radius", v), false)
	_menu.end_group()
	_param_groups[GROUP_MBOX_FIXED] = g_fixed

	var g4 := _menu.add_group()
	for axis in ["x", "y", "z"]:
		var key := "mbox_rot_%s_deg" % axis
		_sliders[key] = _menu.add_slider("Rotation %s" % axis.to_upper(), -180.0, 180.0, _params[key], func(v: float) -> void: _set_param(key, v), false)
	_menu.end_group()
	_param_groups[4] = g4


func _select_fractal(idx: int) -> void:
	_cache_quality()
	_reference.force_absolute = false
	_params["fractal_type"] = idx
	var amazing := idx == 4
	_set_slider_range("mbox_scale", FractalDE.AMAZING_MIN_SCALE if amazing else -3.0, FractalDE.AMAZING_MAX_SCALE if amazing else 3.0)
	_set_slider_range("mbox_min_radius", FractalDE.AMAZING_MIN_RADIUS if amazing else 0.1, FractalDE.AMAZING_MAX_RADIUS if amazing else 0.95)
	for key in _param_groups:
		(_param_groups[key] as Control).visible = idx in GROUP_FRACTALS.get(key, [key])

	_preset_option.clear()
	var list: Array = PRESETS[idx]
	for i in list.size():
		_preset_option.add_item(str(list[i]["name"]), i)
	_preset_index = 0
	_preset_option.select(0)
	_apply_preset(list[0])


func _set_slider_range(key: String, low: float, high: float) -> void:
	var slider := _sliders[key] as HSlider
	slider.step = (high - low) / 100.0
	slider.min_value = low
	slider.max_value = high


func _on_preset_selected(idx: int) -> void:
	var list: Array = PRESETS[_params["fractal_type"]]
	if idx >= 0 and idx < list.size():
		_cache_quality()
		_preset_index = idx
		_apply_preset(list[idx])


func _on_palette_selected(idx: int) -> void:
	_set_param("palette", idx)


func _apply_preset(preset: Dictionary) -> void:
	for key in preset:
		if key == "cam" or key == "name" or key == "yaw" or key == "pitch":
			continue
		_params[key] = preset[key]
		# Display only: a slider rounds to its step, and the presets are finer than that.
		if _sliders.has(key):
			_menu.set_slider_value(_sliders[key], preset[key])
	if preset.has("palette"):
		_palette_option.select(int(preset["palette"]))
	var cam: Vector3 = preset.get("cam", Vector3(0, 0, 3))
	_camera.set_pose(cam, float(preset.get("yaw", 0.0)), float(preset.get("pitch", 0.0)))
	_packing_center = float(_params["apollonian_scale"])
	_reset_effective_quality()
	_push()


func set_capture_scene(index: int) -> void:
	var fractal := clampi(index, 0, FRACTAL_NAMES.size() - 1)
	_fractal_option.select(fractal)
	_select_fractal(fractal)


func apply_preset(index: int) -> void:
	var list: Array = PRESETS[_params["fractal_type"]]
	var preset := clampi(index, 0, list.size() - 1)
	_preset_option.select(preset)
	_on_preset_selected(preset)


## Capture overrides. zoom_m: march the current view ray to the surface with the
## float64 estimator and put the camera that far from it, facing it.
## mbox_force_absolute: 1 iterates the Mandelbox from the absolute point (A/B).
func set_capture_params(overrides: Dictionary) -> void:
	if overrides.has("mbox_force_absolute"):
		_reference.force_absolute = float(overrides["mbox_force_absolute"]) > 0.5
	if overrides.has("zoom_m"):
		_zoom_to_surface(float(overrides["zoom_m"]))
	await get_tree().process_frame
	await get_tree().process_frame


func _zoom_to_surface(zoom_m: float) -> void:
	var basis := Basis.from_euler(Vector3(deg_to_rad(_camera.pitch), deg_to_rad(_camera.yaw), 0.0))
	var dir := basis * Vector3.FORWARD
	var origin := _camera.precise_position.duplicate()
	var max_dist: float = _params["max_dist"]
	var t := 0.0
	for i in 20000:
		var dist := FractalDE.evaluate_at(origin[0] + dir.x * t, origin[1] + dir.y * t,
			origin[2] + dir.z * t, _params)
		if dist < 0.02 * zoom_m:
			t -= zoom_m
			_camera.set_precise_pose(origin[0] + dir.x * t, origin[1] + dir.y * t,
				origin[2] + dir.z * t, _camera.yaw, _camera.pitch)
			return
		t += 0.5 * dist
		if t > max_dist:
			break
	push_error("zoom_m: the view ray does not reach a surface")


# --- Parameter push ------------------------------------------------------------

func _set_param(key: String, value: Variant) -> void:
	_params[key] = value
	if key == "iterations" or key == "max_steps":
		_reset_effective_quality(true)
	_push()


func _set_mbox_scale(value: float) -> void:
	var clamped := FractalDE.mbox_clamp_scale(value, int(_params["fractal_type"]) == 4)
	if clamped != value:
		(_sliders["mbox_scale"] as HSlider).value = clamped
		return
	_set_param("mbox_scale", value)


func _set_packing(value: float) -> void:
	if not _updating_packing:
		_packing_center = value
	_set_param("apollonian_scale", value)


func _set_animate_packing(on: bool) -> void:
	_animate_packing = on
	_packing_animation_time = 0.0
	_packing_center = float(_params["apollonian_scale"])


func _update_packing_animation(delta: float) -> void:
	if not _animate_packing or int(_params.get("fractal_type", 0)) != 0:
		return
	_packing_animation_time += delta
	var value := clampf(_packing_center + sin(_packing_animation_time * 0.55) * 0.3, 1.0, 2.5)
	_updating_packing = true
	(_sliders["apollonian_scale"] as HSlider).value = value
	_updating_packing = false


func _set_glow(value: float) -> void:
	var environment := _world_environment.environment
	environment.glow_enabled = value > 0.0
	environment.glow_intensity = _base_glow_intensity * value


func _set_render_scale(v: float) -> void:
	_render_scale = v
	_reset_effective_quality(true)
	_apply_effective_quality()


func _set_fov(v: float) -> void:
	_camera.set_fov(v)
	_apply_effective_quality()


func _push() -> void:
	_params["mbox_rotation"] = FractalDE.amazing_rotation(_params["mbox_rot_x_deg"],
		_params["mbox_rot_y_deg"], _params["mbox_rot_z_deg"])
	_renderer.push_params(_params)
	_apply_effective_quality()


func _set_quality_profile(index: int) -> void:
	_cache_quality()
	_quality_profile = clampi(index, 0, QUALITY_PROFILES.size() - 1)
	_reset_effective_quality()
	_apply_effective_quality()


func _set_adaptive(on: bool) -> void:
	_adaptive = on
	_reset_effective_quality(true)
	_apply_effective_quality()


func _quality_key() -> String:
	return "%d:%d:%d" % [_params.get("fractal_type", 0), _preset_index, _quality_profile]


func _cache_quality() -> void:
	if _params.is_empty():
		return
	_quality_cache[_quality_key()] = {
		"scale": _effective_scale,
		"steps": _effective_steps,
		"iterations": _effective_iterations,
	}


func _reset_effective_quality(keep_current := false) -> void:
	var requested_steps: int = _params.get("max_steps", 160)
	var requested_iterations: int = _params.get("iterations", 12)
	if not _adaptive:
		_effective_scale = _render_scale
		_effective_steps = requested_steps
		_effective_iterations = requested_iterations
	elif keep_current:
		_effective_scale = minf(_effective_scale, _render_scale)
		_effective_steps = mini(_effective_steps, requested_steps)
		_effective_iterations = mini(_effective_iterations, requested_iterations)
	elif _quality_cache.has(_quality_key()):
		var cached: Dictionary = _quality_cache[_quality_key()]
		_effective_scale = minf(float(cached["scale"]), _render_scale)
		_effective_steps = mini(int(cached["steps"]), requested_steps)
		_effective_iterations = mini(int(cached["iterations"]), requested_iterations)
	elif int(_params.get("fractal_type", 0)) == 2:
		var profile: Dictionary = QUALITY_PROFILES[_quality_profile]
		var fractal_type: int = _params.get("fractal_type", 0)
		_effective_scale = minf(_render_scale, float((profile["start_scales"] as Array)[fractal_type]))
		_effective_steps = mini(requested_steps, int((profile["step_floors"] as Array)[fractal_type]))
		_effective_iterations = mini(requested_iterations, int((profile["iteration_floors"] as Array)[2]))
	else:
		_effective_scale = _render_scale
		_effective_steps = requested_steps
		_effective_iterations = requested_iterations
	_quality_warmup = QUALITY_WARMUP_FRAMES
	_quality_timer = 0.0
	_headroom_time = 0.0
	_gpu_time_ema_ms = 0.0


func _update_adaptive_quality() -> void:
	var profile: Dictionary = QUALITY_PROFILES[_quality_profile]
	var target_ms := 1000.0 / float(profile["target_fps"])
	var slow_limit := target_ms * (1.0 if _camera.motion_intensity > 0.05 else 1.1)
	if _gpu_time_ema_ms > slow_limit:
		_headroom_time = 0.0
		_lower_quality(profile)
	elif _gpu_time_ema_ms < target_ms * QUALITY_HEADROOM:
		_headroom_time += QUALITY_INTERVAL
		if _headroom_time >= QUALITY_RECOVERY_DELAY:
			_raise_quality()
			_headroom_time = 0.0
	else:
		_headroom_time = 0.0


func _lower_quality(profile: Dictionary) -> void:
	var changed := false
	var fractal_type: int = _params["fractal_type"]
	var min_scale: float = (profile["scale_floors"] as Array)[fractal_type]
	var min_steps: int = (profile["step_floors"] as Array)[fractal_type]
	if _effective_scale > min_scale + 0.001:
		_effective_scale = maxf(min_scale, _effective_scale - 0.05)
		changed = true
	elif _effective_steps > min_steps:
		_effective_steps = maxi(min_steps, _effective_steps - 10)
		changed = true
	else:
		var floor_iterations: int = (profile["iteration_floors"] as Array)[fractal_type]
		if _effective_iterations > floor_iterations:
			_effective_iterations -= 1
			changed = true
	if changed:
		_apply_effective_quality()
		_cache_quality()


func _raise_quality() -> void:
	var requested_iterations: int = _params["iterations"]
	var requested_steps: int = _params["max_steps"]
	if _effective_scale < _render_scale - 0.001:
		_effective_scale = minf(_render_scale, _effective_scale + 0.05)
	elif _effective_steps < requested_steps:
		_effective_steps = mini(requested_steps, _effective_steps + 20)
	elif _effective_iterations < requested_iterations:
		_effective_iterations += 1
	else:
		return
	_apply_effective_quality()
	_cache_quality()


func _apply_effective_quality() -> void:
	var profile: Dictionary = QUALITY_PROFILES[_quality_profile]
	_renderer.apply_quality(get_viewport(), _viewport, _effective_scale, _effective_steps,
		_effective_iterations, profile, _adaptive, _camera.fov)
	_update_quality_label()


func _update_quality_label() -> void:
	if not _quality_label:
		return
	_quality_label.text = "Effective: %d%% · %d steps · %d iter · GPU %.1f ms" % [
		int(round(_effective_scale * 100.0)), _effective_steps, _effective_iterations, _gpu_time_ema_ms]


# --- Post-process --------------------------------------------------------------

func _set_post(key: String, value: float) -> void:
	_post[key] = value
	_apply_post()


func _set_post_enabled(on: bool) -> void:
	_post_enabled = on
	_apply_post()


func _apply_post() -> void:
	_renderer.set_post(_post, _post_enabled)
