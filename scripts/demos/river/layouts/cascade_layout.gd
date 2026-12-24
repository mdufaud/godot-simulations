extends "river_layout.gd"
# The two terraced rivers and the pool they meet in.

const Cascade := preload("res://scripts/demos/river/river_cascade_landscape.gd")
const COLUMN_M := 6.0

var _cascade: Cascade


func _init(cascade: Cascade) -> void:
	_cascade = cascade
	domain = cascade.domain_rect().grow(SOURCE_REACH_M)
	var pool := _pool(cascade)
	reaches = [pool]
	for river in cascade.rivers:
		var below: RefCounted = pool
		for k in range(river.lips_m.size() - 1, -1, -1):
			var reach := _reach(river, k)
			reach.downstream = below
			reaches.append(reach)
			below = reach
	rocks = cascade.obstacles.duplicate()
	for river in cascade.rivers:
		for island in river.islands:
			var centre: Vector2 = river.line_point(island.x, island.y)
			rocks.append(_column(centre, island.z, cascade.sample_bed(centre)))
		for k in river.lips_m.size():
			for s in river.spurs_m[k].size():
				var spur: Vector2 = river.spur_centre_m(k, s)
				var centre: Vector2 = river.line_point(spur.x - river.spur_shapes[k][s].x * 0.6, spur.y)
				rocks.append(_column(centre, river.spur_shapes[k][s].y, cascade.sample_bed(centre)))


# Ground standing in the current, as the hull of a round column.
func _column(centre: Vector2, radius: float, top: float) -> PackedVector3Array:
	var hull := PackedVector3Array()
	for k in 12:
		var edge := centre + Vector2.from_angle(TAU * k / 12.0) * radius
		hull.append(Vector3(edge.x, top, edge.y))
		hull.append(Vector3(edge.x, top - COLUMN_M, edge.y))
	return hull


# Q per river is the preset's inflow: channel width x (channel depth + level offset) x speed.
func _apply() -> void:
	reaches[0].base_level_m = flow.level_m
	reaches[0].pace_m_s = minf(flow.speed_m_s / 0.85, 1.6)
	var index := 1
	for river in _cascade.rivers:
		var discharge: float = river.half_width_m * 2.0 * (Cascade.DEPTH_M + flow.level_m) * flow.speed_m_s
		for k in river.lips_m.size():
			reaches[index].discharge_m3_s = discharge
			reaches[index].pace_m_s = flow.speed_m_s
			index += 1


func _pool(cascade: Cascade) -> Reach:
	var pool := Reach.new()
	var rivers: Array = cascade.rivers
	pool.inside = func(point: Vector2) -> bool:
		if point.distance_to(Cascade.POOL_CENTER_M) < Cascade.POOL_RADIUS_M + Cascade.BANK_WIDTH_M:
			return true
		for river: Cascade.River in rivers:
			var at: Vector4 = river.locate(point)
			if at.x > river.lip_m(river.lips_m.size() - 1, at.y) - 0.4 and absf(at.y) < river.width_m(at.x) + Cascade.BANK_WIDTH_M \
					and at.x < river.lips_m[-1] + 8.0:
				return true
		return false
	pool.coords = func(point: Vector2) -> Vector3:
		var best := Vector3.ZERO
		var second := 0.0
		for river: Cascade.River in rivers:
			var at: Vector4 = river.locate(point)
			var weight := (1.0 - smoothstep(river.half_width_m, river.half_width_m + 2.5, absf(at.y))) \
					* (1.0 - smoothstep(3.0, 7.0, at.x - river.lips_m[-1])) * float(at.x > river.lips_m[-1] - 2.0)
			if weight > best.z:
				second = best.z
				best = Vector3(at.x, at.y, weight)
			else:
				second = maxf(second, weight)
		best.z -= second
		return best
	pool.unit_velocity = func(point: Vector2) -> Vector2: return cascade.flow_at(point) * 0.5
	pool.seeds = PackedVector2Array([Cascade.POOL_CENTER_M])
	return pool


func _reach(river: Cascade.River, k: int) -> Reach:
	var reach := Reach.new()
	reach.base_level_m = river.levels_m[k] - Cascade.DEPTH_M
	var from: float = river.lips_m[k - 1] if k > 0 else 0.0
	var to: float = river.lips_m[k]
	reach.inside = func(point: Vector2) -> bool:
		var at := river.locate(point)
		return (k == 0 or at.x > river.lip_m(k - 1, at.y) - 0.4) and at.x < river.lip_m(k, at.y) + 0.3 \
			and absf(at.y) < river.width_m(at.x) + Cascade.BANK_WIDTH_M
	reach.coords = func(point: Vector2) -> Vector3:
		var at := river.locate(point)
		return Vector3(at.x, at.y, 1.0)
	reach.past_lip = func(point: Vector2) -> float:
		var at := river.locate(point)
		return at.x - river.lip_m(k, at.y)
	reach.unit_velocity = func(point: Vector2) -> Vector2:
		var at := river.locate(point)
		return river.flow(point, at) * river.half_width_m / river.width_m(at.x)
	for share in [0.25, 0.5, 0.75]:
		for across in [-0.8, 0.0, 0.8]:
			reach.seeds.append(river.line_point(lerpf(from, to, share), across))
	var edges := PackedFloat32Array([-river.half_width_m - 1.2])
	edges.append_array(river.spurs_m[k])
	edges.append(river.half_width_m + 1.2)
	for i in edges.size() - 1:
		var line := PackedVector2Array()
		var steps := ceili((edges[i + 1] - edges[i]) / 0.25)
		for s in steps + 1:
			var across := clampf(lerpf(edges[i], edges[i + 1], float(s) / steps), edges[i] + 0.001, edges[i + 1] - 0.001)
			line.append(river.line_point(river.lip_m(k, across), across))
		reach.lips.append(line)
	return reach
