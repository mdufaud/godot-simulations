extends Node3D

const RiverFlow := preload("res://addons/river_flow/river_flow.gd")
const Scenery := preload("res://scripts/demos/river/river_scenery.gd")
const Scenes := preload("res://scripts/demos/river/river_scenes.gd")
const Views := preload("res://scripts/demos/river/river_views.gd")
const MenuBuilder := preload("res://scripts/demos/river/river_menu.gd")
const QualityApply := preload("res://scripts/demos/river/river_quality_apply.gd")
const Interactions := preload("res://scripts/demos/river/river_interactions.gd")
const MicroNormal := preload("res://resources/ocean/micro_normal.png")
const PRESETS := [
	preload("res://resources/river/presets/calm.tres"),
	preload("res://resources/river/presets/natural_flow.tres"),
	preload("res://resources/river/presets/rapids.tres"),
	preload("res://resources/river/presets/high_water.tres"),
]
const HIGH_WATER := preload("res://resources/river/presets/high_water.tres")
const DEFAULT_FOAM := 0.65
const ABSORPTION := Vector3(1.30, 0.48, 0.40)  # Light lost per metre.
const MURK := Vector2(2.6, 1.0)

@onready var orbit: OrbitCamera = $CameraPivot
@onready var camera: Camera3D = $CameraPivot/Camera3D
@onready var sun: DirectionalLight3D = $Sun
@onready var world_environment: WorldEnvironment = $WorldEnvironment
@onready var menu: SimMenu = $UI/SimMenu
@onready var viewport_guard := ViewportGuard.attach(self)

var config: RiverPreset
var preset_index := 1
var scene_index := 0
var scenes := Scenes.new()
var terrain: RefCounted
var layout: RefCounted
var water: Node3D
var scenery := Scenery.new()
var interactions := Interactions.new()
var quality := SimQualityState.new()
var _menu_builder := MenuBuilder.new()
var _time_s := 0.0


func _ready() -> void:
	world_environment.environment = world_environment.environment.duplicate() as Environment
	scene_index = clampi(int(menu.stored_value("River", "Scene", 0)), 0, Scenes.COUNT - 1)
	scenes.angle_degrees = clampf(float(menu.stored_value("River", "Angle (°)", 50.0)), 20.0, 90.0)
	config = PRESETS[preset_index].duplicate()
	LoadingPump.stage("Applying quality profile")
	quality.setup(RiverQualityProfile, "river_quality_profile",
		QualityApply.apply.bind(viewport_guard, world_environment, scenery))
	quality.restore()
	camera.cull_mask |= 4
	interactions.camera = camera
	interactions.scenery = scenery
	add_child(interactions)
	_menu_builder.build(menu, self, PRESETS)
	_menu_builder.sync_preset(config, preset_index)
	_build_scene()
	set_capture_view("default")


func _process(delta: float) -> void:
	_time_s += delta
	Views.keep_in_bounds(orbit, scene_index, terrain)
	scenery.tick(_time_s)


func apply_preset(index: int) -> void:
	preset_index = clampi(index, 0, PRESETS.size() - 1)
	config = PRESETS[preset_index].duplicate()
	_menu_builder.sync_preset(config, preset_index)
	_pour()


func cycle_preset() -> void:
	apply_preset((preset_index + 1) % PRESETS.size())


func set_capture_scene(index: int) -> void:
	set_scene(index)


func set_scene(index: int) -> void:
	index = clampi(index, 0, Scenes.COUNT - 1)
	if index == scene_index:
		return
	scene_index = index
	_build_scene()
	set_capture_view("default")


func cycle_scene() -> void:
	set_scene((scene_index + 1) % Scenes.COUNT)


func set_waterfall_angle(value: float) -> void:
	if scene_index == Scenes.WATERFALL and is_finite(value):
		scenes.angle_degrees = clampf(value, 20.0, 90.0)
		_build_scene()
		set_capture_view("default")


func set_channel_grade(index: int) -> void:
	scenes.grade_index = clampi(index, 0, Scenes.GRADES.size() - 1)
	if scene_index == Scenes.STEEP:
		_build_scene()


func set_channel_heading(index: int) -> void:
	scenes.heading_index = clampi(index, 0, Scenes.HEADINGS.size() - 1)
	if scene_index == Scenes.STEEP:
		_build_scene()


func set_fall_rocks(enabled: bool) -> void:
	scenery.fall_rocks = enabled
	if scene_index == Scenes.WATERFALL:
		_build_scene()


func reset_river() -> void:
	_build_scene()


func reset_defaults() -> void:
	scenes.angle_degrees = 50.0
	scene_index = Scenes.MEANDER
	apply_preset(1)
	_build_scene()
	set_capture_view("default")


func set_speed(value: float) -> void:
	config.speed_m_s = value
	_pour()


func set_level(value: float) -> void:
	config.water_level_m = value
	_pour()


func set_foam(value: float) -> void:
	config.foam_amount = value
	_pour()


func set_clarity(value: float) -> void:
	config.clarity = value
	_tint()


func set_grass_enabled(enabled: bool) -> void:
	scenery.set_grass_enabled(enabled)


func set_render_scale(value: float) -> void:
	viewport_guard.set_render_scale(Viewport.SCALING_3D_MODE_FSR, value)


func set_quality_profile(tier: int) -> void:
	quality.set_tier(tier)
	_menu_builder.quality_option.select(quality.requested)


func quality_profile_label() -> String:
	return quality.label()


func set_capture_view(view: String) -> void:
	Views.apply(orbit, scene_index, terrain, view, config)


func move_capture_camera(offset: Vector3) -> void:
	orbit.target += offset


func set_capture_ui(visible_ui: bool) -> void:
	menu.visible = visible_ui


func capture_ready() -> bool:
	return water.is_settled()


func set_capture_params(parameters: Dictionary) -> void:
	for key: String in parameters:
		var value: Variant = parameters[key]
		match key:
			"angle": set_waterfall_angle(float(value))
			"speed": set_speed(float(value))
			"level": set_level(float(value))
			"foam": set_foam(float(value))
			"grass": set_grass_enabled(bool(value))
			"grade": set_channel_grade(int(value))
			"heading": set_channel_heading(int(value))
			"rocks": set_fall_rocks(bool(value))
			"drop": interactions.drop_rock()
			"crates":
				for i in int(value):
					interactions.throw_crate()


func _build_scene() -> void:
	interactions.clear()
	if water != null:
		water.stop()
		water.free()
	scenery.clear()
	terrain = scenes.ground(scene_index, func(old: RefCounted) -> void: scenery.ground_cache.erase(old))
	scenery.build(self, terrain)
	layout = Scenes.layout(scene_index, terrain)
	water = RiverFlow.new()
	water.reaches = layout.reaches
	water.rocks = layout.rocks
	water.domain = layout.domain
	# The drawn ground, which runs on past the domain: rivers enter the scene from there as water.
	water.bed = scenery.terrain_height
	water.micro_normal = MicroNormal
	water.configure = layout.configure
	_tint()
	water.levels_changed.connect(_on_water_levels)
	water.high_water_marked.connect(scenery.set_high_water)
	add_child(water)
	water.start(config.duplicate(), HIGH_WATER)
	interactions.water = water
	interactions.rocks_allowed = scene_index != Scenes.STEEP
	_menu_builder.sync_scene(scene_index, scenes.angle_degrees)
	menu.store_value("River", "Scene", scene_index)
	menu.store_value("River", "Angle (°)", scenes.angle_degrees)


func _pour() -> void:
	_tint()
	water.retarget(config.duplicate())


# Foam and clearness of the preset, before the water is built or poured with them.
func _tint() -> void:
	water.foam_gain = config.foam_amount / DEFAULT_FOAM
	water.set_optics(ABSORPTION * lerpf(MURK.x, MURK.y, config.clarity))


func _on_water_levels(levels: PackedFloat32Array, size: Vector2i, rect: Rect2) -> void:
	scenery.set_water_levels(levels, size, rect)
