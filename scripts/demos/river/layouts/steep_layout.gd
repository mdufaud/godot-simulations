extends "river_layout.gd"
# The steep channel: one reach running down the grade.

const BANK_M := 1.5


func _init(terrain: RefCounted) -> void:
	# The slope fades with the domain's edge: nothing is added beyond it.
	domain = terrain.domain_rect()
	rocks = terrain.obstacles.duplicate()
	var reach := Reach.new()
	var grade: float = terrain.grade
	reach.grade = func(point: Vector2) -> float: return terrain.sample_height(point, 0.0)
	reach.inside = func(point: Vector2) -> bool: return terrain.channel_edge_m(point) < BANK_M
	reach.unit_velocity = func(point: Vector2) -> Vector2:
		var lateral: float = terrain.channel_edge_m(point)
		return terrain.tangent_at(point) * (1.0 + grade * 5.0) * lerpf(1.0, 0.45, smoothstep(-0.8, 0.3, lateral))
	reach.coords = func(point: Vector2) -> Vector3:
		return Vector3(point.dot(terrain.downstream), point.dot(terrain.downstream.orthogonal()), 1.0)
	var rect: Rect2 = terrain.domain_rect().grow(-0.5)
	for i in range(-18, 19):
		var point: Vector2 = terrain.point_at(i * 2.0, 0.0)
		if rect.has_point(point):
			reach.seeds.append(point)
	reaches = [reach]


func _apply() -> void:
	reaches[0].base_level_m = flow.level_m
	reaches[0].pace_m_s = flow.speed_m_s
