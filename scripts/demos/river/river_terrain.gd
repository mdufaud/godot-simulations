extends RefCounted
# The ground of one scene: its domain, bed, authored water level and the rocks built on it.

var domain_m := Vector2(72.0, 160.0)
var origin_m := Vector2.ZERO
var surface_slope := 0.0
## Rocks standing in the water, as the points of their hulls in the world.
var obstacles: Array[PackedVector3Array] = []


func sample_bed(_point: Vector2) -> float:
	return -0.64


func sample_height(point: Vector2, level_m: float) -> float:
	return point.y * surface_slope + level_m


func channel_center_x(_z: float) -> float:
	return 0.0


func channel_half_width(_z: float) -> float:
	return domain_m.x * 0.5


func domain_rect() -> Rect2:
	return Rect2(origin_m - domain_m * 0.5, domain_m)
