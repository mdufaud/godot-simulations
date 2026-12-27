class_name OceanMenu extends RefCounted
## SimMenu panel of the ocean demo. Every widget writes one named field, so the
## sea-state sliders are the single path a preset travels through: applying a
## preset moves the sliders, and the sliders move the solver.

const MOOD_LEVELS: Array[float] = [0.0, 0.5, 1.0]

var solver: OceanSolver
var surface_mat: ShaderMaterial
var world_env: WorldEnvironment
var storm: OceanStorm
var profiler: SimProfiler
## The controller. Duck-typed to keep this file out of its type graph; it must
## provide SCENES, set_scene_mode, next_scene, reset_scene,
## apply_preset, apply_look, current_look_index, set_time_scale,
## set_frozen, throw_crate, clear_crates, set_foam_distance,
## set_detail_distance, set_spray_amount, set_sun_elevation,
## set_sun_azimuth, set_render_scale and a SimQualityState named quality.
var host: Node

var _menu: SimMenu
var _preset_option: OptionButton
var _look_option: OptionButton
var _scene_option: OptionButton
var _foam_texture_option: OptionButton
var _wind_direction: HSlider
var _loading_label: Label
var _wind_speed: HSlider
var _fetch: HSlider
var _swell: HSlider
var _swell_height: HSlider
var _swell_period: HSlider
var _swell_direction: HSlider
var _swell_spread: HSlider
var _current_x: HSlider
var _current_z: HSlider
var _spread: HSlider
var _detail: HSlider
var _jonswap_gamma: HSlider
var _choppiness: HSlider
var _height_gain: HSlider
var _crest_bias: HSlider
var _crest_gain: HSlider
var _foam_coverage: HSlider
var _foam_amount: HSlider
var _foam_persistence: HSlider
var _spray_amount: HSlider
var _foam_strength: HSlider
var _foam_distance: HSlider
var _foam_layout: Label
var _detail_distance: HSlider
var _sun_glitter_intensity: HSlider
var _mood: HSlider
var _sun_elevation: HSlider
var _sun_azimuth: HSlider
## Set once the user moves "Foam strength": presets stop overwriting it from
## then on (docs/ocean_foam_injection_fix.md §5.3).
var _foam_strength_override := false
var _foam_distance_override := false
var _detail_distance_override := false


func build(menu: SimMenu, presets: Array, looks: Array, sun_elevation: float, sun_azimuth: float,
		time_scale: float) -> void:
	_menu = menu
	var names: Array = []
	for preset in presets:
		var typed: OceanPreset = preset
		names.append(typed.display_name)

	menu.add_section("Scene")
	menu.add_action("🎬", "Scene", host.next_scene)
	menu.add_action("↺", "Reset", host.reset_scene)
	var scene_names: Array = []
	for scene: OceanSceneConfig in host.SCENES:
		scene_names.append(scene.display_name)
	_scene_option = menu.add_option_button("Scene", scene_names, 0, host.set_scene_mode, false)
	var foam_names: Array = []
	for texture in host.FOAM_TEXTURES:
		foam_names.append(texture.name)
	var settings = host.get_node("/root/UserSettings")
	if not menu.persist_id.is_empty() \
			and not settings.has_sim_value(menu.persist_id, "Scene/Foam texture v2"):
		settings.set_sim_value(menu.persist_id, "Scene/Foam texture", 0)
		settings.set_sim_value(menu.persist_id, "Scene/Foam texture v2", true)
	_foam_texture_option = menu.add_option_button("Foam texture", foam_names,
		host.current_foam_texture_index, host.set_foam_texture)
	_foam_texture_option.tooltip_text = "Fine foam patterns are visible at Medium quality and above."
	menu.add_section("Sea state")
	_preset_option = menu.add_option_button("Preset", names, 1, host.apply_preset)
	# A picked preset replaces the stored sliders; the menu's restore never emits item_selected.
	_preset_option.item_selected.connect(func(_index: int): _store_preset_values())
	_wind_direction = _open_sea_slider(menu, "Wind direction", 0.0, TAU,
		func() -> float: return solver.wind_direction,
		func(v: float): solver.wind_direction = v)
	_wind_speed = _spectrum_slider(menu, "Wind speed (m/s)", 0.5, 35.0, solver.wind_speed,
		func(v: float): solver.wind_speed = v)
	_fetch = _spectrum_slider(menu, "Fetch (km)", 5.0, 1000.0, solver.fetch_km,
		func(v: float): solver.fetch_km = v)
	_swell = _spectrum_slider(menu, "Directional concentration", 0.0, 2.0, solver.swell,
		func(v: float): solver.swell = v)
	_spread = _spectrum_slider(menu, "Spread", 0.0, 1.0, solver.spread,
		func(v: float): solver.spread = v)
	_detail = _spectrum_slider(menu, "Detail", 0.5, 1.0, solver.detail,
		func(v: float): solver.detail = v)
	_detail.step = 0.01
	_jonswap_gamma = _spectrum_slider(menu, "Peak enhancement (γ)", 1.0, 7.0,
		solver.jonswap_gamma, func(v: float): solver.jonswap_gamma = v)
	_jonswap_gamma.step = 0.1
	menu.add_separator()
	menu.add_section("Swell and current")
	_swell_height = _open_sea_slider(menu, "Swell height Hs (m)", 0.0, 12.0,
		func() -> float: return solver.swell_height_m,
		func(v: float): solver.swell_height_m = v)
	_swell_period = _open_sea_slider(menu, "Swell period (s)", 2.0, 30.0,
		func() -> float: return solver.swell_period_s,
		func(v: float): solver.swell_period_s = v)
	_swell_direction = _open_sea_slider(menu, "Swell direction (rad)", -PI, PI,
		func() -> float: return solver.swell_direction_rad,
		func(v: float): solver.swell_direction_rad = v)
	_swell_spread = _open_sea_slider(menu, "Swell spread (rad)", 0.05, 1.0,
		func() -> float: return solver.swell_spread,
		func(v: float): solver.swell_spread = v)
	_current_x = menu.add_slider("Current X (m/s)", -5.0, 5.0,
		solver.current_velocity_m_s.x, func(v: float):
			solver.current_velocity_m_s.x = v
			solver.request_render_refresh())
	_current_z = menu.add_slider("Current Z (m/s)", -5.0, 5.0,
		solver.current_velocity_m_s.y, func(v: float):
			solver.current_velocity_m_s.y = v
			solver.request_render_refresh())
	menu.add_separator()

	menu.add_section("Waves")
	_choppiness = menu.add_slider("Choppiness", 0.0, OceanSolver.JONSWAP_MAX_CHOPPINESS,
		solver.choppiness,
		func(v: float):
			solver.choppiness = v
			solver.request_render_refresh(true))
	_height_gain = _spectrum_slider(menu, "Wave height", 0.0,
		OceanSolver.JONSWAP_MAX_HEIGHT_GAIN, solver.height_gain,
		func(v: float): solver.height_gain = v)
	_crest_bias = menu.add_slider("Crest threshold", 0.0, 0.8, solver.crest_bias,
		func(v: float):
			solver.crest_bias = v
			solver.request_render_refresh())
	_crest_gain = menu.add_slider("Crest gain", 0.1, 8.0, solver.crest_gain,
		func(v: float):
			solver.crest_gain = v
			solver.request_render_refresh())
	menu.add_slider("Time scale", 0.0, 2.0, time_scale, host.set_time_scale)
	menu.add_separator()

	menu.add_action("🌊", "Sea", cycle_preset)
	menu.add_action("🌗", "Mood", cycle_mood)
	menu.add_action("🎨", "Palette", cycle_look)
	menu.add_action("📦", "Throw", host.throw_crate)
	menu.add_action("🧹", "Clear", host.clear_crates)
	menu.add_action_toggle("⏸", "Freeze", false, host.set_frozen)

	menu.add_section("Foam")
	_foam_coverage = menu.add_slider("Foam coverage", 0.0, 3.0, solver.foam_coverage,
		func(v: float):
			solver.foam_coverage = v
			solver.request_render_refresh())
	_foam_amount = menu.add_slider("Foam amount", 0.0, 10.0, solver.foam_amount,
		func(v: float): solver.foam_amount = v)
	_foam_persistence = menu.add_slider("Foam persistence", 0.1, 15.0,
		solver.foam_persistence, func(v: float): solver.foam_persistence = v)
	_spray_amount = menu.add_slider("Spray amount", 0.0, 2.0, 0.1, host.set_spray_amount)
	_foam_strength = menu.add_slider("Foam strength", 0.0, 3.0, 1.0,
		func(v: float):
			_foam_strength_override = true
			surface_mat.set_shader_parameter("foam_strength", v))
	_foam_distance = menu.add_slider("Fine foam radius (m)", 16.0, 512.0,
		solver.foam_near_domain * 0.5, func(v: float):
			_foam_distance_override = true
			host.set_foam_distance(v))
	_foam_distance.step = 1.0
	_foam_layout = menu.add_label("")
	sync_foam_layout()
	menu.add_separator()

	menu.add_section("Environment")
	var look_names: Array = []
	for look in looks:
		look_names.append((look as OceanLookPreset).display_name)
	_look_option = menu.add_option_button("Environment", look_names, 0, host.apply_look)
	_mood = menu.add_slider("Storm mood", 0.0, 1.0, storm.mood_target,
		func(v: float): storm.mood_target = v)
	_sun_elevation = menu.add_slider("Sun elevation", 2.0, 80.0, sun_elevation,
		host.set_sun_elevation)
	_sun_azimuth = menu.add_slider("Sun azimuth", 0.0, 360.0, sun_azimuth,
		host.set_sun_azimuth)
	_sun_glitter_intensity = menu.add_slider("Sun glitter intensity", 0.0, 2.0, 0.7,
		func(v: float): surface_mat.set_shader_parameter("sun_glitter_strength", v))
	menu.add_separator()

	menu.add_section("Performance")
	menu.add_debug_toggle("🔮", "SSR", false,
		func(on: bool): world_env.environment.ssr_enabled = on)
	menu.add_debug_toggle("📊", "Profiler overlay", false, profiler.set_enabled)
	host.quality.attach_menu_option(menu)
	_detail_distance = menu.add_slider("Detail distance (m)", 250.0, 4000.0,
		host.detail_distance_m, func(v: float):
			_detail_distance_override = true
			host.set_detail_distance(v))
	_detail_distance.step = 50.0
	menu.add_slider("Render scale", 0.4, 1.0, 1.0, host.set_render_scale)


## Moves every slider a preset carries, so the panel shows what is running. Silently: nothing is
## persisted, and the host applies the preset to the solver with its exact values.
func sync_to_preset(preset: OceanPreset) -> void:
	var values: Array[float] = [preset.wind_speed_mps, preset.fetch_km, preset.swell, preset.swell_height_m,
		preset.swell_period_s, preset.swell_direction_rad, preset.swell_spread, preset.spread, preset.detail,
		preset.jonswap_gamma, preset.choppiness, preset.height_gain, preset.crest_bias, preset.crest_gain,
		preset.foam_coverage, preset.foam_amount, preset.foam_persistence, preset.spray_amount]
	var sliders := _preset_sliders()
	for i in sliders.size():
		_menu.set_slider_value(sliders[i], values[i])
	_menu.set_slider_value(_current_x, preset.current_velocity_m_s.x)
	_menu.set_slider_value(_current_z, preset.current_velocity_m_s.y)
	_mood.set_value_no_signal(preset.storm_mood)


func _preset_sliders() -> Array[HSlider]:
	return [_wind_speed, _fetch, _swell, _swell_height, _swell_period, _swell_direction, _swell_spread,
		_spread, _detail, _jonswap_gamma, _choppiness, _height_gain, _crest_bias, _crest_gain,
		_foam_coverage, _foam_amount, _foam_persistence, _spray_amount]


func _store_preset_values() -> void:
	var sliders := _preset_sliders()
	for key: String in _menu._entries:
		var node: Control = _menu._entries[key].node
		if node is HSlider and node in sliders:
			var section := key.get_slice("/", 0)
			_menu.store_value(section, key.substr(section.length() + 1), node.value)


## On a coast the drawn waves run along +x: wind direction and swell are greyed there.
func set_coast_mode(on_coast: bool) -> void:
	for slider: HSlider in [_wind_direction, _swell_height, _swell_period, _swell_direction, _swell_spread]:
		slider.editable = not on_coast
		(slider.get_parent() as Control).modulate.a = 0.45 if on_coast else 1.0


func sync_preset(index: int) -> void:
	_preset_option.select(index)


func sync_to_look(look: OceanLookPreset) -> void:
	if _look_option == null:
		return
	_look_option.select(host.current_look_index)
	_sun_elevation.set_value_no_signal(look.sun_elevation)
	_sun_azimuth.set_value_no_signal(look.sun_azimuth)
	_sun_glitter_intensity.set_value_no_signal(look.sun_glitter_strength)


## Push the preset-derived foam strength to the slider and report whether the
## host should apply it. Once the user has touched "Foam strength" the slider is
## an override: the value keeps running but presets no longer rewrite it.
func sync_foam_strength(value: float) -> bool:
	if _foam_strength == null or _foam_strength_override:
		return false
	_foam_strength.set_value_no_signal(value)
	return true


func sync_foam_layout() -> void:
	if _foam_layout != null:
		_foam_layout.text = "Foam resolution: %.1f cm/texel | Reach: %.0f m" % [
			solver.foam_near_domain / solver.foam_near_size * 100.0,
			solver.foam_field_domains().z * 0.5]


func sync_foam_distance(value: float) -> bool:
	if _foam_distance_override:
		return false
	if _foam_distance != null:
		_foam_distance.set_value_no_signal(value)
	return true


func sync_detail_distance(value: float) -> bool:
	if _detail_distance_override:
		return false
	if _detail_distance != null:
		_detail_distance.value = value
		_detail_distance_override = false
	return true


## Empty once the scene is on show.
func show_loading(scene_name: String) -> void:
	show_notice("" if scene_name.is_empty() else "Loading %s..." % scene_name)


func show_notice(text: String) -> void:
	if _loading_label == null:
		_loading_label = Label.new()
		_loading_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 24)
		_loading_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_loading_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_loading_label.add_theme_font_size_override("font_size", 22)
		_loading_label.add_theme_color_override("font_outline_color", Color.BLACK)
		_loading_label.add_theme_constant_override("outline_size", 6)
		host.menu.add_child(_loading_label)
	_loading_label.text = text


func select_preset(index: int) -> void:
	_preset_option.select(index)
	_preset_option.item_selected.emit(index)


func select_look(index: int) -> void:
	_look_option.select(index)
	_look_option.item_selected.emit(index)


func sync_wind_direction(value: float) -> void:
	_menu.set_slider_value(_wind_direction, value)


## Emitting item_selected keeps the panel dropdown and the persisted value in sync.
func cycle_preset() -> void:
	if _preset_option == null:
		return
	select_preset((_preset_option.selected + 1) % _preset_option.item_count)


## Action-strip mood cycle: Clear → Building → Storm. The slider's signal owns
## storm.mood_target, so writing the slider is the whole update.
func cycle_mood() -> void:
	if _mood == null:
		return
	var closest := 0
	for i in range(1, MOOD_LEVELS.size()):
		if absf(storm.mood_target - MOOD_LEVELS[i]) \
				< absf(storm.mood_target - MOOD_LEVELS[closest]):
			closest = i
	_mood.value = MOOD_LEVELS[(closest + 1) % MOOD_LEVELS.size()]


## Action-strip palette cycle: Golden Hour → Tropical Day → Storm Overcast → …
func cycle_look() -> void:
	if _look_option == null:
		return
	select_look((_look_option.selected + 1) % _look_option.item_count)


## Spectrum-shaping sliders flip the dirty flag: regeneration is one cheap
## dispatch per cascade and the fixed seeds keep phases continuous. The spectral
## reference integral behind it is not cheap (~0.2 s of GDScript on the main
## thread), so these apply on release instead of on every tick of a drag.
func _spectrum_slider(menu: SimMenu, label: String, lo: float, hi: float, value: float,
		setter: Callable) -> HSlider:
	return menu.add_slider(label, lo, hi, value, func(v: float):
		setter.call(v)
		solver.mark_spectrum_dirty()
	, true, 0.0, true)


## A spectrum slider that only the open sea obeys: on a coast, a restored or reset value is put back.
func _open_sea_slider(menu: SimMenu, label: String, lo: float, hi: float, getter: Callable,
		setter: Callable) -> HSlider:
	var own: Array[HSlider] = []
	var slider := menu.add_slider(label, lo, hi, getter.call(), func(v: float):
		if solver.shore_enabled:
			# Deferred: the menu writes the value label after this callback.
			menu.set_slider_value.call_deferred(own[0], getter.call())
			return
		setter.call(v)
		solver.mark_spectrum_dirty()
	, true, 0.0, true)
	own.append(slider)
	return slider


func sync_scene_mode(index: int) -> void:
	if _scene_option != null:
		_scene_option.select(index)


func sync_foam_texture(index: int) -> void:
	if _foam_texture_option != null:
		_foam_texture_option.select(index)
