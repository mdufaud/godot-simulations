extends Node3D
# What the player throws into the water: floating crates and boulders.

const Crate := preload("floating_crate.gd")
const MAX_CRATES := 8
const MAX_DROPPED_ROCKS := 12
const DROP_RAY_M := 200.0

var camera: Camera3D
var scenery: RefCounted
var water: Node3D
var rocks_allowed := true
var crates: Array[RigidBody3D] = []
var _drop_at := Vector2.INF


func throw_crate() -> void:
	var body := Crate.new()
	body.water = water
	add_child(body)
	var forward := -camera.global_basis.z
	body.global_position = camera.global_position + forward * 2.0
	body.linear_velocity = forward * 9.0 + Vector3.UP * 2.0
	body.angular_velocity = Vector3(0.7, 1.2, -0.6)
	crates.append(body)
	if crates.size() > MAX_CRATES:
		crates.pop_front().queue_free()


func drop_rock(screen_point := Vector2.INF) -> void:
	_drop_at = get_viewport().get_visible_rect().size * 0.5 if screen_point == Vector2.INF else screen_point


func clear() -> void:
	for body in crates:
		body.queue_free()
	crates.clear()
	_drop_at = Vector2.INF


func _unhandled_input(event: InputEvent) -> void:
	var click := event as InputEventMouseButton
	if click != null and click.pressed and click.shift_pressed and click.button_index == MOUSE_BUTTON_LEFT:
		drop_rock(click.position)
		get_viewport().set_input_as_handled()


func _physics_process(delta: float) -> void:
	for rock: PackedVector3Array in scenery.settle_rocks(delta):
		water.add_rock(rock)
	if _drop_at == Vector2.INF:
		return
	var point := _drop_at
	_drop_at = Vector2.INF
	if not rocks_allowed or scenery.dropped_rocks >= MAX_DROPPED_ROCKS:
		return
	var origin := camera.project_ray_origin(point)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + camera.project_ray_normal(point) * DROP_RAY_M)
	var excluded: Array[RID] = []
	for crate in crates:
		excluded.append(crate.get_rid())
	query.exclude = excluded
	var hit := camera.get_world_3d().direct_space_state.intersect_ray(query)
	if not hit.is_empty() and hit.collider is StaticBody3D:
		scenery.add_dropped_rock(hit.position, hit.normal)
