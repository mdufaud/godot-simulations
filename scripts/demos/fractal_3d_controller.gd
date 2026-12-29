extends Node3D
## 3D Fractal Explorer: drives the raymarch material on a box around a
## captured-mouse FreeFlyCamera. Selecting a fractal loads its first preset
## (parameters and camera pose), so it is always framed and never a black void.
## FractalDE mirrors the estimator on the CPU for the flight speed.

enum Antialiasing { OFF, STILL, ALWAYS }

## Longest average of a still view, in frames, cut shorter while the palette scrolls:
## the average spans this much scrolling at most, in color_speed seconds. The colours
## then run some hundredths of a cycle late, all together.
const STILL_FRAMES := 1024
const STILL_SCROLL := 0.4
const PACKING_SWING := 0.3
const LABEL_FRAMES := 15

@onready var camera: FreeFlyCamera = $FreeFlyCamera
@onready var _fractal_box: MeshInstance3D = $FractalBox
@onready var _sim_menu: SimMenu = $UI/SimMenu
@onready var _ui: CanvasLayer = $UI
@onready var _post_process: ColorRect = $PostProcess/ColorRect
@onready var _world_environment: WorldEnvironment = $WorldEnvironment
@onready var _viewport := ViewportGuard.attach(self)

var config := Fractal3DConfig.new()
var quality := FractalAdaptiveQuality.new()
var antialiasing := Antialiasing.ALWAYS
## Keyed by uniform name; also what FractalDE and FractalReference read.
var params: Dictionary = {}
var post := {"aberration_strength": 0.0, "vignette_strength": 0.35, "grain_strength": 0.0}

var _renderer := FractalRenderer.new()
var _reference := FractalReference.new()
var _menu := Fractal3DMenu.new()
var _presets: Array[Fractal3DPreset] = []
var _preset_index := 0
var _animate_packing := false
var _packing_time := 0.0
var _packing_center := 1.3
var _post_enabled := true
var _base_glow_intensity := 0.0


func _ready() -> void:
	var error := config.validate()
	if error != "":
		push_error("Fractal 3D config: %s" % error)
		return
	quality.set_requested_scale(config.render_scale)
	quality.set_profile(config.quality_profile)
	_renderer.setup(_fractal_box, _post_process, _world_environment)
	camera.de_query = _evaluate_de
	camera.move_speed = config.flight_speed_per_s
	camera.min_flight_distance = config.min_flight_distance_m
	# After the camera: the reference orbit has to be the one of this frame's pose.
	process_priority = 1

	# One box fills the view: MSAA has no edge to smooth and only takes memory.
	_viewport.set_msaa(Viewport.MSAA_DISABLED)
	_viewport.set_measure_render_time(true)
	get_viewport().size_changed.connect(_push_quality)
	# The scene resource is shared between instances of the demo.
	_world_environment.environment = _world_environment.environment.duplicate()
	_base_glow_intensity = _world_environment.environment.glow_intensity

	params = Fractal3DPresets.ALL[0].params()
	params.merge({"epsilon": config.epsilon_m, "color_speed": config.color_speed, "color_offset": 0.0})
	_menu.build(_sim_menu, self)
	Fractal3DMenu.add_overlay(_ui)
	select_fractal(0)
	_push_post()


func _exit_tree() -> void:
	_renderer.stop()


func _process(delta: float) -> void:
	# The raymarch box only gives the shader fragments to run: keep the camera
	# inside it however far it flies.
	_fractal_box.global_position = camera.global_position
	var eye := camera.precise_position
	_reference.update(eye[0], eye[1], eye[2], params)
	_renderer.push_reference(_reference,
		config.orbit_precision * maxf(1.0, maxf(absf(eye[0]), maxf(absf(eye[1]), absf(eye[2])))))
	_renderer.follow_view_scale(camera.flight_distance(), delta)
	_menu.show_speed(camera.move_speed)
	if _animate_packing and params["fractal_type"] == Fractal3DPreset.Type.APOLLONIAN:
		_packing_time += delta
		var value := clampf(_packing_center + sin(_packing_time * 0.55) * PACKING_SWING, 1.0, 2.5)
		_menu.show_param("apollonian_scale", value)
		set_param("apollonian_scale", value)
	# The frame time never drops under the display refresh, so it hides the headroom.
	var time_ms := RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
	if quality.tick(delta, time_ms if time_ms > 0.0 else delta * 1000.0):
		_push_quality()
	# After the quality: the frame's rays and their accumulation have to use the same share.
	_accumulate(delta)
	if Engine.get_process_frames() % LABEL_FRAMES == 0:
		_menu.show_quality(quality.label())


func _accumulate(delta: float) -> void:
	var look := hash([camera.fov, params, antialiasing, quality.profile, quality.enabled, get_window().size])
	var scroll := maxf(float(params["color_speed"]) * delta, 1e-6)
	var window := clampi(int(STILL_SCROLL / scroll), 1, STILL_FRAMES)
	_renderer.accumulate(camera.precise_position, camera.global_basis, camera.fov, quality.scale, look,
		1 if antialiasing == Antialiasing.OFF else window, antialiasing == Antialiasing.ALWAYS)


func _evaluate_de(x: float, y: float, z: float) -> float:
	return FractalDE.evaluate_at(x, y, z, params)


# --- Scenes --------------------------------------------------------------------

func select_fractal(index: int) -> void:
	_reference.force_absolute = false
	params["fractal_type"] = index
	_presets = Fractal3DPresets.of_type(index)
	_menu.show_fractal(index, _presets.map(func(preset: Fractal3DPreset) -> String: return preset.display_name))
	select_preset(0)


func select_preset(index: int) -> void:
	_preset_index = clampi(index, 0, _presets.size() - 1)
	var preset := _presets[_preset_index]
	var error := preset.validate()
	if error != "":
		push_error("3D fractal preset '%s': %s" % [preset.display_name, error])
		return
	# The Endless detail toggle belongs to the user, not to the preset.
	var detail: int = params["detail_iterations"]
	params.merge(preset.params(), true)
	params["detail_iterations"] = detail
	_packing_center = preset.apollonian_scale
	camera.set_pose(preset.camera_position_m, preset.camera_yaw_deg, preset.camera_pitch_deg)
	_renderer.reset_view_scale()
	quality.select(preset.fractal_type, _preset_index, preset.max_steps, preset.iterations)
	_menu.show_preset(_preset_index, params)
	_push()


func reset_view() -> void:
	select_preset(_preset_index)


# --- Capture hooks (tools/capture_demo.gd) ---------------------------------------

func set_capture_scene(index: int) -> void:
	select_fractal(clampi(index, 0, Fractal3DMenu.FRACTAL_NAMES.size() - 1))


func apply_preset(index: int) -> void:
	select_preset(index)


## zoom_m: march the current view ray to the surface with the float64 estimator
## and put the camera that far from it, facing it.
## mbox_force_absolute: 1 iterates the Mandelbox from the absolute point (A/B).
func set_capture_params(overrides: Dictionary) -> void:
	if overrides.has("mbox_force_absolute"):
		_reference.force_absolute = float(overrides["mbox_force_absolute"]) > 0.5
	if overrides.has("zoom_m") and not camera.approach_surface(float(overrides["zoom_m"]), params["max_dist"]):
		push_error("zoom_m: the view ray does not reach a surface")
	_renderer.reset_view_scale()
	await get_tree().process_frame
	await get_tree().process_frame


# --- Menu callbacks --------------------------------------------------------------

func set_param(key: String, value: Variant) -> void:
	params[key] = value
	if key == "iterations" or key == "max_steps":
		quality.request(params["max_steps"], params["iterations"])
	_push()


func set_mbox_scale(value: float) -> void:
	var clamped := FractalDE.mbox_clamp_scale(value,
		params["fractal_type"] == Fractal3DPreset.Type.AMAZING_SURFACE)
	if clamped != value:
		_menu.show_param("mbox_scale", clamped)
	set_param("mbox_scale", clamped)


func set_packing(value: float) -> void:
	_packing_center = value
	set_param("apollonian_scale", value)


func set_animate_packing(on: bool) -> void:
	_animate_packing = on
	_packing_time = 0.0
	_packing_center = params["apollonian_scale"]


func set_glow(value: float) -> void:
	var environment := _world_environment.environment
	environment.glow_enabled = value > 0.0
	environment.glow_intensity = _base_glow_intensity * value


func set_fov(value: float) -> void:
	camera.set_fov(value)
	_push_quality()


func set_render_scale(value: float) -> void:
	quality.set_requested_scale(value)
	_push_quality()


func set_quality_profile(index: int) -> void:
	quality.set_profile(index)
	_push_quality()


func set_adaptive(on: bool) -> void:
	quality.set_enabled(on)
	_push_quality()


func set_post(key: String, value: float) -> void:
	post[key] = value
	_push_post()


func set_post_enabled(on: bool) -> void:
	_post_enabled = on
	_push_post()


# --- Parameter push --------------------------------------------------------------

func _push() -> void:
	params["mbox_rotation"] = FractalDE.amazing_rotation(params["mbox_rot_x_deg"],
		params["mbox_rot_y_deg"], params["mbox_rot_z_deg"])
	_renderer.push_params(params)
	_push_quality()


func _push_quality() -> void:
	_renderer.push_quality(get_window().size.y, _viewport, quality, camera.fov)


func _push_post() -> void:
	_renderer.set_post(post, _post_enabled)
