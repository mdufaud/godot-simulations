extends RefCounted
# A rock standing in the water, given by the points of its convex hull in the world.

const DROWNED_M := 0.15


## (x, z, radius, top).
static func ball(hull: PackedVector3Array) -> Vector4:
	var bounds := AABB(hull[0], Vector3.ZERO)
	for point in hull:
		bounds = bounds.expand(point)
	var centre := bounds.get_center()
	return Vector4(centre.x, centre.z, (bounds.size.x + bounds.size.z) * 0.25, bounds.end.y)


## Its waterline: the hull cut at a height, seen from above. A little under its top when the water covers it, nothing
## when it hangs above.
static func outline(hull: PackedVector3Array, height: float) -> PackedVector2Array:
	var top := -INF
	for point in hull:
		top = maxf(top, point.y)
	height = minf(height, top - DROWNED_M)
	var points := PackedVector2Array()
	for a in hull:
		for b in hull:
			if a.y <= height and b.y > height:
				var cut := a.lerp(b, (height - a.y) / (b.y - a.y))
				points.append(Vector2(cut.x, cut.z))
	return Geometry2D.convex_hull(points)


## Way out of an outline (normal, and metres from it, negative inside).
static func away(point: Vector2, line: PackedVector2Array) -> Vector3:
	var nearest := Vector2.INF
	for k in line.size() - 1:
		var on := Geometry2D.get_closest_point_to_segment(point, line[k], line[k + 1])
		if point.distance_squared_to(on) < point.distance_squared_to(nearest):
			nearest = on
	var side := -1.0 if Geometry2D.is_point_in_polygon(point, line) else 1.0
	var normal := (point - nearest).normalized() * side
	return Vector3(normal.x, normal.y, point.distance_to(nearest) * side)
