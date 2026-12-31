class_name ExplosionFx extends Node3D

const RING_SHADER := preload("res://shaders/explosion/shock_ring.gdshader")
const Sparks := preload("res://scripts/demos/explosion/explosion_sparks.gd")
const FLASH_COLOR := Color(1.0, 0.72, 0.4)
const FLASH_BASE_S := 0.3
const FLASH_PER_M_S := 0.01
const FLASH_RANGE_GAIN := 1.5
## Local light of a small blast: it lights the ground around it, and only briefly.
const FLASH_MAX_RANGE_M := 1800.0
const FLASH_MAX_S := 4.0
## Blasts of this radius and above are big: they get a screen flash and the dust front, smaller ones only the local light.
const BIG_BLAST_MIN_M := 500.0
## Below the SimMenu layer, above the 3D view.
const SCREEN_FLASH_LAYER := 0
## The charge's flash energy that whitens the screen at full strength.
const SCREEN_FLASH_ENERGY := 100.0
const SCREEN_FLASH_PEAK := 1.0
const SCREEN_FLASH_RISE_S := 0.05
const SCREEN_FLASH_HOLD_END_S := 0.35
const SCREEN_FLASH_END_S := 1.6
## After the white-out the camera stays stopped down towards the ball and recovers.
const STOPPED_EXPOSURE_SCALE := 0.35
const STOPPED_GLOW_SCALE := 2.5
const EXPOSURE_RECOVER_FROM_S := 1.0
const EXPOSURE_RECOVER_END_S := 5.0
## Flash light of a big blast on the plain: inverse square from the ball surface.
const GROUND_FLASH_COLOR := Color(1.0, 0.97, 0.92)
const GROUND_FLASH_SURFACE_IRRADIANCE := 400.0
const GROUND_FLASH_RANGE_M := 8000.0
const GROUND_FLASH_S := 4.0
## Shell of a big blast: it weakens as (start radius / radius)^exponent and is gone past the second radius.
const SHELL_DECAY_EXPONENT := 0.5
const SHELL_FADE_FROM_M := 1100.0
const SHELL_FADE_TO_M := 2300.0
const SHELL_DISTORTION := 2.0
## Compressed air: a soft band this share of the radius deep, and a faint highlight on its edge.
const SHELL_BAND_SHARE := 0.2
const SHELL_BAND_ALPHA := 0.3
const SHELL_HIGHLIGHT_ALPHA := 0.05
## Condensation cloud behind the front: inner and outer radius as shares of the front's, extinction per radius.
const CLOUD_SHELL_SHARES := Vector2(0.62, 0.95)
const CLOUD_EXTINCTION := 9.0
## The cloud forms from the first to the second age and tears apart from the third to the fourth.
const CLOUD_AGES_S := Vector4(0.5, 0.9, 2.0, 4.5)
## Height above the lens over which the shell fades in, so no line is drawn across the ground before the horizon.
const SHELL_GROUND_FADE_M := 80.0
const SPARK_BARREL_RADIUS_M := 1.2
const SPARK_MAX_SPEED_MPS := 28.0
## Front speed of the visible shock of a small blast at its start: the shell slows down to the blast radius.
const SHOCK_SPEED_MPS := 300.0
const SHOCK_LIFE_S := 0.3
const SHOCK_GLOW := 0.35
const SHOCK_DISTORTION := 8.0

static var _ring_mesh: SphereMesh
static var _ring_material: ShaderMaterial
static var _shell_mesh: SphereMesh


var system: ExplosionSystem
var fragments := ExplosionFragments.new()
var _scenery: ExplosionScenery
var _hearth: OmniLight3D
var _screen_flash: ColorRect
var _screen_flash_tween: Tween
var _exposure_tween: Tween


func _init() -> void:
	add_child(fragments)


## Dresses a thrown ball; its fire burns in the running solver.
func dress(ball: RigidBody3D, preset: ProjectilePreset) -> void:
	ExplosionFireball.attach(ball, preset, system)


## Detonates [param charge]; [param burning] also throws the burning fragments of a fireball that arrived at [param arrival_velocity].
func detonate(origin: Vector3, charge: ExplosionCharge, arrival_velocity: Vector3, burning: bool) -> void:
	system.detonate(origin, charge, arrival_velocity)
	if burning:
		fragments.burst(system, origin, arrival_velocity, _scenery.ground_height_m())


## Wires the effects to [param source]; [param hearth] is the light that follows each detonation.
func attach(source: ExplosionSystem, hearth: OmniLight3D, scenery: ExplosionScenery) -> void:
	system = source
	_scenery = scenery
	_hearth = hearth
	source.detonated.connect(on_detonated)


func on_detonated(origin: Vector3, charge: ExplosionCharge, carry_velocity: Vector3) -> void:
	_hearth.position = origin
	_flash(origin, charge)
	_screen_flash_burst(charge)
	_ring(origin, charge)
	_sparks(origin, charge, carry_velocity)


func clear() -> void:
	if _screen_flash_tween != null:
		_screen_flash_tween.kill()
	_screen_flash_tween = null
	_screen_flash = null
	if _exposure_tween != null:
		_exposure_tween.kill()
	_exposure_tween = null
	if _scenery != null:
		_scenery.scale_exposure(1.0, 1.0)
	fragments.clear()
	for child in get_children():
		if child != fragments:
			child.queue_free()


func _flash(origin: Vector3, charge: ExplosionCharge) -> void:
	if charge.flash_energy <= 0.0:
		return
	if not is_small_blast(charge):
		_ground_flash(origin, charge)
		return
	var light := OmniLight3D.new()
	light.light_color = FLASH_COLOR
	light.light_energy = charge.flash_energy
	light.omni_range = minf(charge.blast_radius_m * FLASH_RANGE_GAIN, FLASH_MAX_RANGE_M)
	light.position = origin
	add_child(light)
	var tween := light.create_tween()
	tween.tween_property(light, "light_energy", 0.0, minf(FLASH_BASE_S + FLASH_PER_M_S * charge.blast_radius_m, FLASH_MAX_S)) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.finished.connect(light.queue_free)


func _ground_flash(origin: Vector3, charge: ExplosionCharge) -> void:
	var light := OmniLight3D.new()
	light.light_color = GROUND_FLASH_COLOR
	light.light_energy = GROUND_FLASH_SURFACE_IRRADIANCE * pow(charge.final_radius_m(), 2.0) \
		* clampf(charge.flash_energy / SCREEN_FLASH_ENERGY, 0.0, 1.0)
	light.omni_range = GROUND_FLASH_RANGE_M
	light.omni_attenuation = 2.0
	light.position = origin
	add_child(light)
	var tween := light.create_tween()
	tween.tween_property(light, "light_energy", 0.0, GROUND_FLASH_S).set_trans(Tween.TRANS_QUART).set_ease(Tween.EASE_OUT)
	tween.finished.connect(light.queue_free)


## Exposure factor at [param age_s] after a big blast: stopped down under the white, back to 1 by EXPOSURE_RECOVER_END_S.
static func exposure_scale(age_s: float) -> float:
	if age_s < SCREEN_FLASH_RISE_S:
		return lerpf(1.0, STOPPED_EXPOSURE_SCALE, age_s / SCREEN_FLASH_RISE_S)
	return lerpf(STOPPED_EXPOSURE_SCALE, 1.0, smoothstep(EXPOSURE_RECOVER_FROM_S, EXPOSURE_RECOVER_END_S, age_s))


func _step_exposure(age_s: float) -> void:
	var scale := exposure_scale(age_s)
	var stopped := (1.0 - scale) / (1.0 - STOPPED_EXPOSURE_SCALE)
	_scenery.scale_exposure(scale, lerpf(1.0, STOPPED_GLOW_SCALE, stopped))


## The omni light cannot reach a camera kilometres away: a big blast also whitens the screen, white first then warm.
func _screen_flash_burst(charge: ExplosionCharge) -> void:
	var strength := clampf(charge.flash_energy / SCREEN_FLASH_ENERGY, 0.0, 1.0)
	if is_small_blast(charge) or strength <= 0.0:
		return
	if _screen_flash == null:
		var layer := CanvasLayer.new()
		layer.layer = SCREEN_FLASH_LAYER
		_screen_flash = ColorRect.new()
		_screen_flash.set_anchors_preset(Control.PRESET_FULL_RECT)
		_screen_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_screen_flash.material = CanvasItemMaterial.new()
		_screen_flash.material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
		layer.add_child(_screen_flash)
		add_child(layer)
	if _screen_flash_tween != null:
		_screen_flash_tween.kill()
	_screen_flash.color = Color(1.0, 1.0, 1.0, 0.0)
	_screen_flash_tween = _screen_flash.create_tween()
	_screen_flash_tween.tween_property(_screen_flash, "color", Color(1.0, 1.0, 1.0, SCREEN_FLASH_PEAK * strength), SCREEN_FLASH_RISE_S)
	_screen_flash_tween.tween_interval(SCREEN_FLASH_HOLD_END_S - SCREEN_FLASH_RISE_S)
	_screen_flash_tween.tween_property(_screen_flash, "color", Color(FLASH_COLOR, 0.0), SCREEN_FLASH_END_S - SCREEN_FLASH_HOLD_END_S) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if _exposure_tween != null:
		_exposure_tween.kill()
	_exposure_tween = create_tween()
	_exposure_tween.tween_method(_step_exposure, 0.0, EXPOSURE_RECOVER_END_S, EXPOSURE_RECOVER_END_S)


static func is_small_blast(charge: ExplosionCharge) -> bool:
	return charge.blast_radius_m < BIG_BLAST_MIN_M


## Fraction of the travel done [param t_s] after the start for a front that starts at [param speed_mps] and slows down.
static func decelerating_front(t_s: float, span_m: float, speed_mps: float) -> float:
	return 1.0 - exp(-t_s * speed_mps / span_m)


## Big blasts: the shell follows the charge's front law. Small blasts: it bursts out at SHOCK_SPEED_MPS, slows down and fades.
func _ring(origin: Vector3, charge: ExplosionCharge) -> void:
	var speed_mps := system.blast_speed_mps(charge)
	if not is_small_blast(charge):
		if speed_mps > 0.0 and charge.blast_radius_m > charge.final_radius_m():
			_shell(origin, charge, speed_mps)
		return
	var from_m := charge.radius_m
	var span_m := charge.blast_radius_m - from_m
	if speed_mps <= 0.0 or span_m <= 0.0:
		return
	var ring := MeshInstance3D.new()
	ring.mesh = _shared_ring_mesh()
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.position = origin
	ring.scale = Vector3.ONE * from_m
	add_child(ring)
	ring.set_instance_shader_parameter("rim_glow", SHOCK_GLOW)
	ring.set_instance_shader_parameter("distortion", SHOCK_DISTORTION)
	var tween := ring.create_tween()
	tween.tween_method(_step_ring.bind(ring, from_m, charge.blast_radius_m, SHOCK_LIFE_S), 0.0, 1.0, SHOCK_LIFE_S)
	tween.finished.connect(ring.queue_free)


func _step_ring(t: float, ring: MeshInstance3D, from_m: float, to_m: float, life_s: float) -> void:
	var front := decelerating_front(t * life_s, to_m - from_m, SHOCK_SPEED_MPS)
	ring.scale = Vector3.ONE * lerpf(from_m, to_m, front)
	ring.set_instance_shader_parameter("progress", t)


func _shell(origin: Vector3, charge: ExplosionCharge, speed_mps: float) -> void:
	var shell := MeshInstance3D.new()
	shell.mesh = _shared_shell_mesh()
	shell.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shell.position = origin
	shell.set_instance_shader_parameter("distortion", SHELL_DISTORTION)
	add_child(shell)
	_step_shell(0.0, shell, charge, speed_mps)
	shell.set_instance_shader_parameter("core_share_m", charge.final_radius_m())
	shell.set_instance_shader_parameter("sun_dir", _scenery.sun.global_basis.z)
	ExplosionDustRing.sun_dir = _scenery.sun.global_basis.z
	var life_s := maxf(CLOUD_AGES_S.w, charge.front_arrival_s(minf(SHELL_FADE_TO_M, charge.blast_radius_m), speed_mps))
	var tween := shell.create_tween()
	tween.tween_method(_step_shell.bind(shell, charge, speed_mps), 0.0, life_s, life_s)
	tween.finished.connect(shell.queue_free)


func _step_shell(age_s: float, shell: MeshInstance3D, charge: ExplosionCharge, speed_mps: float) -> void:
	var radius_m := charge.front_radius_m(age_s, speed_mps)
	shell.scale = Vector3.ONE * radius_m
	shell.set_instance_shader_parameter("shell_strength", pow(charge.final_radius_m() / radius_m, SHELL_DECAY_EXPONENT)
		* (1.0 - smoothstep(SHELL_FADE_FROM_M, SHELL_FADE_TO_M, radius_m)))
	shell.set_instance_shader_parameter("cloud_strength", smoothstep(CLOUD_AGES_S.x, CLOUD_AGES_S.y, age_s)
		* (1.0 - smoothstep(0.5 * (CLOUD_AGES_S.z + CLOUD_AGES_S.w), CLOUD_AGES_S.w, age_s)))
	shell.set_instance_shader_parameter("cloud_tear", smoothstep(CLOUD_AGES_S.z, CLOUD_AGES_S.w, age_s))


func _sparks(origin: Vector3, charge: ExplosionCharge, carry_velocity: Vector3) -> void:
	var size := clampf(charge.radius_m / SPARK_BARREL_RADIUS_M, 0.5, 20.0)
	var speed_mps := clampf(system.blast_speed_mps(charge) * 1.2, 6.0, SPARK_MAX_SPEED_MPS)
	Sparks.burst(self, origin, size, speed_mps, charge.radius_m * 0.3,
		_scenery.ground_height_m(), carry_velocity)


static func _shared_ring_mesh() -> SphereMesh:
	if _ring_mesh == null:
		_ring_material = ShaderMaterial.new()
		_ring_material.shader = RING_SHADER
		_ring_mesh = SphereMesh.new()
		_ring_mesh.radius = 1.0
		_ring_mesh.height = 2.0
		_ring_mesh.radial_segments = 48
		_ring_mesh.rings = 24
		_ring_mesh.material = _ring_material
	return _ring_mesh


## Two passes: the refraction goes under the fire volume, whose pixels the screen texture does not hold; band and cloud go over it.
static func _shared_shell_mesh() -> SphereMesh:
	if _shell_mesh == null:
		var refraction := _shell_material(true, -1)
		refraction.next_pass = _shell_material(false, 1)
		_shell_mesh = SphereMesh.new()
		_shell_mesh.radius = 1.0
		_shell_mesh.height = 2.0
		_shell_mesh.radial_segments = 192
		_shell_mesh.rings = 96
		_shell_mesh.material = refraction
	return _shell_mesh


static func _shell_material(refraction: bool, priority: int) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = RING_SHADER
	material.render_priority = priority
	var values := {big = true, refraction_pass = refraction, band_share = SHELL_BAND_SHARE, band_alpha = SHELL_BAND_ALPHA,
		highlight_alpha = SHELL_HIGHLIGHT_ALPHA, cloud_shares = CLOUD_SHELL_SHARES, cloud_extinction = CLOUD_EXTINCTION,
		ground_fade_m = SHELL_GROUND_FADE_M, puff_noise = ExplosionDustRing.puff_noise(),
		puff_cells = float(ExplosionDustRing.PUFF_CELLS)}
	for key: String in values:
		material.set_shader_parameter(key, values[key])
	return material
