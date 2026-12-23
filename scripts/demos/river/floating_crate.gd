extends RigidBody3D
# A wooden crate buoyed and carried by the steady water, sampled under its four corners.

const PROBES := [Vector3(-0.25, 0.0, -0.25), Vector3(0.25, 0.0, -0.25),
	Vector3(-0.25, 0.0, 0.25), Vector3(0.25, 0.0, 0.25)]
const SIZE_M := Vector3(0.7, 0.7, 0.7)
const BODY_DENSITY_KG_M3 := 350.0
const WATER_DENSITY_KG_M3 := 1000.0
const DRAG := 0.8

var water: Node3D


func _ready() -> void:
	mass = BODY_DENSITY_KG_M3 * SIZE_M.x * SIZE_M.y * SIZE_M.z
	can_sleep = false
	continuous_cd = true
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = SIZE_M
	mesh.mesh = box
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.42, 0.25, 0.12)
	wood.roughness = 0.85
	mesh.material_override = wood
	add_child(mesh)
	var shape := CollisionShape3D.new()
	var collision := BoxShape3D.new()
	collision.size = SIZE_M
	shape.shape = collision
	add_child(shape)


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if not is_instance_valid(water):
		return
	var area := SIZE_M.x * SIZE_M.z / PROBES.size()
	var span := absf(state.transform.basis.x.y) * SIZE_M.x + absf(state.transform.basis.y.y) * SIZE_M.y \
		+ absf(state.transform.basis.z.y) * SIZE_M.z
	for probe: Vector3 in PROBES:
		var offset: Vector3 = state.transform.basis * probe
		var point := state.transform.origin + offset
		var sample: Dictionary = water.sample(Vector2(point.x, point.z))
		if sample.is_empty():
			continue
		var immersion := clampf((sample.height_m - point.y) / span + 0.5, 0.0, 1.0) * SIZE_M.y
		# Water far overhead belongs to the reach above this one.
		if immersion <= 0.0 or sample.height_m - point.y > sample.depth_m + span:
			continue
		state.apply_force(-state.total_gravity * WATER_DENSITY_KG_M3 * area * immersion, offset)
		var relative := state.linear_velocity + state.angular_velocity.cross(offset) \
			- Vector3(sample.velocity.x, 0.0, sample.velocity.y)
		var gain := 0.5 * WATER_DENSITY_KG_M3 * DRAG * area * immersion / SIZE_M.y * relative.length()
		state.apply_force(-relative * gain / (1.0 + gain * state.step * PROBES.size() / mass), offset)
