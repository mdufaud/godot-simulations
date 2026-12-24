class_name ExplosionFragments extends Node3D

const CHARGE := preload("res://resources/explosion/presets/fireball_fragment.tres")
const MAX_FRAGMENTS := 5
const SPEED_MPS := Vector2(10.0, 16.0)
## Vertical share of a fragment's direction.
const UP_SHARE := Vector2(0.3, 0.75)
const ARRIVAL_SHARE := 0.4
## Fragments start at the skin of the fireball: from its centre their fuel would keep it burning.
const START_M := 2.2
const DRAG_PER_S := 0.4
const RNG_SEED := 7
const VELOCITY_META := &"velocity_mps"

var _rng := RandomNumberGenerator.new()
var _ground_height_m := 0.0


func _init() -> void:
	_rng.seed = RNG_SEED


## Throws burning fragments from [param origin], as many as [param system] has source slots for.
func burst(system: ExplosionSystem, origin: Vector3, arrival_velocity: Vector3, ground_height_m: float) -> void:
	_ground_height_m = ground_height_m
	var carried := Vector3(arrival_velocity.x, 0.0, arrival_velocity.z) * ARRIVAL_SHARE
	for i in MAX_FRAGMENTS:
		var azimuth := TAU * (float(i) + _rng.randf()) / float(MAX_FRAGMENTS)
		var up := _rng.randf_range(UP_SHARE.x, UP_SHARE.y)
		var flat := sqrt(1.0 - up * up)
		var fragment := Node3D.new()
		var direction := Vector3(cos(azimuth) * flat, up, sin(azimuth) * flat)
		fragment.position = origin + direction * START_M
		fragment.set_meta(VELOCITY_META, direction * _rng.randf_range(SPEED_MPS.x, SPEED_MPS.y) + carried)
		add_child(fragment)
		if not system.attach_source(CHARGE, fragment):
			fragment.free()
			return


func clear() -> void:
	for fragment in get_children():
		fragment.queue_free()
	_rng.seed = RNG_SEED


func _process(delta: float) -> void:
	var gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)
	for fragment: Node3D in get_children():
		var velocity: Vector3 = fragment.get_meta(VELOCITY_META)
		velocity.y -= gravity * delta
		velocity *= exp(-DRAG_PER_S * delta)
		fragment.set_meta(VELOCITY_META, velocity)
		fragment.position += velocity * delta
		if fragment.position.y <= _ground_height_m:
			fragment.queue_free()
