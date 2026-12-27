class_name Fractal3DMenu extends RefCounted
## 3D fractal panel and action bar, the key hint and the crosshair. Rows of the
## Parameters section and the march limits belong to the preset: not persisted,
## rewritten by [method show_preset].

const FRACTAL_NAMES := ["Apollonian", "Infinite Menger", "Jos Leys Kleinian", "Mandelbox", "Amazing Surface"]
const PALETTE_NAMES := ["Nacre", "Rainbow", "Fire", "Ocean", "Gold"]
const ANTIALIASING_NAMES := ["Off", "Still view", "Always"]
const HINT := "Esc: release/capture mouse   •   WASD + Space/Ctrl: fly   •   Shift: boost   •   Wheel: speed"

const APOLLONIAN := Fractal3DPreset.Type.APOLLONIAN
const MENGER := Fractal3DPreset.Type.MENGER
const KLEINIAN := Fractal3DPreset.Type.KLEINIAN
const MANDELBOX := Fractal3DPreset.Type.MANDELBOX
const AMAZING := Fractal3DPreset.Type.AMAZING_SURFACE

var _menu: SimMenu
var _host
var _fractal_option: OptionButton
var _preset_option: OptionButton
var _palette_option: OptionButton
var _speed_slider: HSlider
var _quality_label: Label
var _sliders: Dictionary = {}   # uniform name -> HSlider
var _groups: Array[Dictionary] = []   # {control, types}


func build(menu: SimMenu, host) -> void:
	_menu = menu
	_host = host
	menu.title = "3D Fractal"

	menu.add_section("Fractal")
	_fractal_option = menu.add_option_button("Type", FRACTAL_NAMES, 0, host.select_fractal)
	_preset_option = menu.add_option_button("Preset", ["-"], 0, host.select_preset)

	menu.add_section("Look")
	_palette_option = menu.add_option_button("Palette", PALETTE_NAMES, 0,
		func(index: int) -> void: host.set_param("palette", index))
	_add_param("color_speed", "Color speed", 0.0, 3.0, true)
	_add_param("color_offset", "Hue", 0.0, 1.0, true)
	menu.add_slider("Glow", 0.0, 3.0, 1.0, host.set_glow)
	_add_count("iterations", "Detail (iter.)", 2.0, 40.0)
	menu.add_toggle("Endless detail", true, func(on: bool) -> void:
		host.set_param("detail_iterations", Fractal3DPreset.DETAIL_ITERATIONS if on else 0))

	menu.add_section("Parameters")
	_build_params()

	menu.add_section("Navigation")
	var camera: FreeFlyCamera = host.camera
	_speed_slider = menu.add_slider("Speed", 0.1, 15.0, camera.move_speed,
		func(v: float) -> void: camera.move_speed = v, true, 0.01)
	menu.add_slider("Sensitivity", 0.02, 0.5, camera.mouse_sensitivity,
		func(v: float) -> void: camera.mouse_sensitivity = v)
	menu.add_slider("FOV", 50.0, 110.0, camera.fov, host.set_fov)

	menu.add_section("Quality")
	menu.add_option_button("Quality profile", FractalAdaptiveQuality.PROFILE_NAMES,
		host.quality.profile, host.set_quality_profile)
	menu.add_option_button("Anti-aliasing", ANTIALIASING_NAMES, host.antialiasing,
		func(index: int) -> void: host.antialiasing = index)
	menu.add_slider("Render scale", 0.4, 1.0, host.config.render_scale, host.set_render_scale)
	_add_count("max_steps", "Max steps", 30.0, 1200.0)
	_add_param("max_dist", "Max distance", 5.0, 200.0)
	_add_param("epsilon", "Precision", 0.00002, 0.01, true)
	_quality_label = menu.add_label("")

	menu.add_section("Effects (comfort)")
	menu.add_slider("Aberration", 0.0, 0.02, host.post["aberration_strength"],
		func(v: float) -> void: host.set_post("aberration_strength", v))
	menu.add_slider("Vignette", 0.0, 2.0, host.post["vignette_strength"],
		func(v: float) -> void: host.set_post("vignette_strength", v))
	menu.add_slider("Grain", 0.0, 0.2, host.post["grain_strength"],
		func(v: float) -> void: host.set_post("grain_strength", v))

	# Free flight makes it easy to drift into empty space; Reset flies back to the preset pose.
	menu.add_action("↺", "Reset", host.reset_view)
	menu.add_action("🔷", "Scene", func() -> void: _cycle(_fractal_option))
	menu.add_action("🎲", "Preset", func() -> void: _cycle(_preset_option))
	menu.add_action("🎨", "Colors", func() -> void: _cycle(_palette_option))

	menu.add_debug_toggle("⚡", "Adaptive quality", host.quality.enabled, host.set_adaptive)
	menu.add_debug_toggle("🎞", "Post-FX", true, host.set_post_enabled)


func _build_params() -> void:
	_begin_group([APOLLONIAN])
	_sliders["apollonian_scale"] = _menu.add_slider("Packing", 1.0, 2.5,
		_host.params["apollonian_scale"], _host.set_packing, false, 0.001)
	_menu.add_toggle("Animate packing", false, _host.set_animate_packing)
	_menu.end_group()

	_begin_group([MENGER])
	_menu.add_label("Menger: adjust Detail.")
	_menu.end_group()

	_begin_group([KLEINIAN])
	_add_param("klein_r", "Klein R", 1.8, 1.96)
	_add_param("klein_i", "Klein I", -0.2, 0.2)
	_add_param("klein_box_x", "Box X", 0.3, 2.0)
	_add_param("klein_box_z", "Box Z", 0.3, 2.0)
	_menu.end_group()

	_begin_group([MANDELBOX, AMAZING])
	_sliders["mbox_scale"] = _menu.add_slider("Scale", -3.0, 3.0, _host.params["mbox_scale"],
		_host.set_mbox_scale, false)
	_add_param("mbox_fold_limit", "Fold limit", 0.2, 2.0)
	_add_param("mbox_min_radius", "Min radius", 0.1, 0.95)
	_menu.end_group()

	_begin_group([MANDELBOX])
	_add_param("mbox_fixed_radius", "Fixed radius", 1.0, 2.0)
	_menu.end_group()

	_begin_group([AMAZING])
	for axis: String in ["x", "y", "z"]:
		_add_param("mbox_rot_%s_deg" % axis, "Rotation %s" % axis.to_upper(), -180.0, 180.0)
	_menu.end_group()


func _begin_group(types: Array) -> void:
	_groups.append({control = _menu.add_group(), types = types})


func _add_param(key: String, label: String, low: float, high: float, persist := false) -> void:
	_sliders[key] = _menu.add_slider(label, low, high, _host.params[key],
		func(v: float) -> void: _host.set_param(key, v), persist)


func _add_count(key: String, label: String, low: float, high: float) -> void:
	_sliders[key] = _menu.add_slider(label, low, high, _host.params[key],
		func(v: float) -> void: _host.set_param(key, roundi(v)), false)


## Shows the rows and presets of a fractal; the two Mandelbox kernels share rows
## whose useful range differs.
func show_fractal(fractal_type: int, preset_names: Array) -> void:
	var amazing := fractal_type == AMAZING
	_set_range("mbox_scale", FractalDE.AMAZING_MIN_SCALE if amazing else -3.0,
		FractalDE.AMAZING_MAX_SCALE if amazing else 3.0)
	_set_range("mbox_min_radius", FractalDE.AMAZING_MIN_RADIUS if amazing else 0.1,
		FractalDE.AMAZING_MAX_RADIUS if amazing else 0.95)
	for group in _groups:
		(group.control as Control).visible = fractal_type in group.types
	_fractal_option.select(fractal_type)
	_preset_option.clear()
	for preset_name: String in preset_names:
		_preset_option.add_item(preset_name)


## Display only: a slider rounds to its step, and the presets are finer than that.
func show_preset(index: int, params: Dictionary) -> void:
	_preset_option.select(index)
	_palette_option.select(int(params["palette"]))
	for key: String in _sliders:
		show_param(key, params[key])


func show_param(key: String, value: float) -> void:
	_menu.set_slider_value(_sliders[key], value)


func show_speed(speed: float) -> void:
	if absf(_speed_slider.value - speed) > 0.01:
		_speed_slider.value = speed


func show_quality(text: String) -> void:
	_quality_label.text = text


func _set_range(key: String, low: float, high: float) -> void:
	var slider: HSlider = _sliders[key]
	slider.step = (high - low) / 100.0
	slider.min_value = low
	slider.max_value = high


## Selects the next item of a menu dropdown, as if picked by hand.
func _cycle(option: OptionButton) -> void:
	var index := (option.selected + 1) % option.item_count
	option.select(index)
	option.item_selected.emit(index)


static func add_overlay(ui: CanvasLayer) -> void:
	var hint := Label.new()
	hint.text = HINT
	hint.add_theme_font_size_override("font_size", 13)
	hint.modulate = Color(1, 1, 1, 0.55)
	hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 12)
	hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	ui.add_child(hint)

	# Flight goes where the view centre points; with the cursor captured nothing else shows it.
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
		ui.add_child(dot)
