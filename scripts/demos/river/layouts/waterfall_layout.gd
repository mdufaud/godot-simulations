extends "river_layout.gd"
# The single fall: two pools and a lip, whatever the angle of the face between them.

const Waterfall := preload("res://scripts/demos/river/river_waterfall_landscape.gd")
const BANK_M := 1.2


func _init(terrain: Waterfall) -> void:
	domain = terrain.domain_rect()
	rocks = terrain.obstacles.duplicate()
	var crest: float = terrain.CREST_Z_M
	var half: float = terrain.WIDTH_M * 0.5
	var coords := func(point: Vector2) -> Vector3: return Vector3(-point.y, point.x, 1.0)
	var angle := deg_to_rad(terrain.angle_degrees)
	var foot: float = crest - terrain.run_m()
	var lower := Reach.new()
	lower.coords = coords
	# Into the cliff, or a sheer one passes for the end of the ground and the pool fades out against it.
	lower.inside = func(point: Vector2) -> bool: return absf(point.x) < half + BANK_M and point.y < crest + 0.4
	lower.unit_velocity = func(point: Vector2) -> Vector2:
		var jet := smoothstep(foot - 5.0, foot, point.y) * (1.0 - smoothstep(foot, foot + 0.6, point.y))
		return Vector2(0.0, -(0.6 + 3.0 * sin(angle) * jet))
	for i in range(-23, int(crest), 2):
		lower.seeds.append(Vector2(0.0, float(i)))
	var upper := Reach.new()
	upper.base_level_m = terrain.HEIGHT_M - terrain.BED_DEPTH_M
	upper.downstream = lower
	upper.coords = coords
	upper.unit_velocity = func(_point: Vector2) -> Vector2: return Vector2.UP
	upper.inside = func(point: Vector2) -> bool: return absf(point.x) < half + BANK_M and point.y > crest - 0.4
	upper.past_lip = func(point: Vector2) -> float: return crest - point.y
	for z in range(int(crest) + 2, 24, 3):
		upper.seeds.append(Vector2(0.0, float(z)))
	var line := PackedVector2Array()
	for i in 29:
		line.append(Vector2(lerpf(half + 0.5, -half - 0.5, i / 28.0), crest))
	upper.lips = [line]
	reaches = [lower, upper]


func _apply() -> void:
	reaches[0].base_level_m = flow.level_m
	for reach in reaches:
		reach.pace_m_s = flow.speed_m_s
	reaches[1].discharge_m3_s = Waterfall.WIDTH_M * (Waterfall.BED_DEPTH_M + flow.level_m) * flow.speed_m_s
