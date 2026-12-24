class_name ExplosionFx extends Node3D

const RING_SHADER := preload("res://shaders/explosion/shock_ring.gdshader")
const Sparks := preload("res://scripts/demos/explosion/explosion_sparks.gd")
const FLASH_COLOR := Color(1.0, 0.72, 0.4)
const FLASH_BASE_S := 0.3
const FLASH_PER_M_S := 0.01
const FLASH_RANGE_GAIN := 1.5
## A huge charge lights the ground around it, not the whole plain, and only briefly.
const FLASH_MAX_RANGE_M := 1800.0
const FLASH_MAX_S := 4.0
## Blasts of this radius and above are big: they get a screen flash and the dust front, smaller ones only the local light.
const BIG_BLAST_MIN_M := 500.0
## Below the SimMenu layer, above the 3D view.
const SCREEN_FLASH_LAYER := 0
## The charge's flash energy that whitens the screen at full strength.
const SCREEN_FLASH_ENERGY := 100.0
const SCREEN_FLASH_PEAK := 0.7
const SCREEN_FLASH_RISE_S := 0.05
const SCREEN_FLASH_DECAY_S := 0.6
const SPARK_BARREL_RADIUS_M := 1.2
const SPARK_MAX_SPEED_MPS := 28.0
## Front speed of the visible shock of a small blast at its start: the shell slows down to the blast radius.
const SHOCK_SPEED_MPS := 300.0
const SHOCK_LIFE_S := 0.3
const SHOCK_GLOW := 0.35
const SHOCK_DISTORTION := 8.0

static var _ring_mesh: SphereMesh
static var _ring_material: ShaderMaterial


var system: ExplosionSystem
var fragments := ExplosionFragments.new()
var _scenery: ExplosionScenery
var _hearth: OmniLight3D
var _screen_flash: ColorRect
var _screen_flash_tween: Tween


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
	fragments.clear()
	for child in get_children():
		if child != fragments:
			child.queue_free()


func _flash(origin: Vector3, charge: ExplosionCharge) -> void:
	if charge.flash_energy <= 0.0:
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
	_screen_flash_tween.tween_property(_screen_flash, "color", Color(FLASH_COLOR, 0.0), SCREEN_FLASH_DECAY_S) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)


static func is_small_blast(charge: ExplosionCharge) -> bool:
	return charge.blast_radius_m < BIG_BLAST_MIN_M


## Fraction of the travel done [param t_s] after the start for a front that starts at [param speed_mps] and slows down.
static func decelerating_front(t_s: float, span_m: float, speed_mps: float) -> float:
	return 1.0 - exp(-t_s * speed_mps / span_m)


## Big blasts: the shell grows at the real blast speed. Small blasts: it bursts out at SHOCK_SPEED_MPS, slows down and fades.
func _ring(origin: Vector3, charge: ExplosionCharge) -> void:
	var small := is_small_blast(charge)
	var from_m := charge.radius_m if small else charge.final_radius_m()
	var span_m := charge.blast_radius_m - from_m
	var speed_mps := system.blast_speed_mps(charge)
	if speed_mps <= 0.0 or span_m <= 0.0:
		return
	var ring := MeshInstance3D.new()
	ring.mesh = _shared_ring_mesh()
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.position = origin
	ring.scale = Vector3.ONE * from_m
	add_child(ring)
	var life_s := SHOCK_LIFE_S if small else span_m / speed_mps
	if small:
		ring.set_instance_shader_parameter("rim_glow", SHOCK_GLOW)
		ring.set_instance_shader_parameter("distortion", SHOCK_DISTORTION)
	var tween := ring.create_tween()
	tween.tween_method(_step_ring.bind(ring, from_m, charge.blast_radius_m, life_s, SHOCK_SPEED_MPS if small else 0.0),
		0.0, 1.0, life_s)
	tween.finished.connect(ring.queue_free)


func _step_ring(t: float, ring: MeshInstance3D, from_m: float, to_m: float, life_s: float, front_speed_mps: float) -> void:
	var front := t if front_speed_mps <= 0.0 else decelerating_front(t * life_s, to_m - from_m, front_speed_mps)
	ring.scale = Vector3.ONE * lerpf(from_m, to_m, front)
	ring.set_instance_shader_parameter("progress", t)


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
