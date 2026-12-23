extends "river_layout.gd"
# The meandering river: one reach whose level follows the bed and its three small drops.

const BANK_M := 4.5


func _init(terrain: RiverLandscape) -> void:
	domain = terrain.domain_rect().grow(SOURCE_REACH_M)
	rocks = terrain.obstacles.duplicate()
	var reach := Reach.new()
	reach.grade = func(point: Vector2) -> float: return RiverLandscape.water_height(point, 0.0)
	reach.inside = func(point: Vector2) -> bool:
		return absf(point.x - RiverLandscape.center_x(point.y)) < RiverLandscape.half_width(point.y) + BANK_M
	reach.unit_velocity = func(point: Vector2) -> Vector2: return terrain.reference_velocity(point) / 0.85
	reach.coords = func(point: Vector2) -> Vector3:
		return Vector3(-point.y, point.x - RiverLandscape.center_x(point.y), 1.0)
	var z := domain.position.y + 2.0
	while z < domain.end.y - 2.0:
		reach.seeds.append(Vector2(RiverLandscape.center_x(z), z))
		z += 2.0
	reaches = [reach]


func _apply() -> void:
	reaches[0].base_level_m = flow.level_m
	reaches[0].pace_m_s = flow.speed_m_s
