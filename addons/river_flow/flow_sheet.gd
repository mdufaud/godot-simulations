extends RefCounted
# One sheet per reach that pours. Its first row is the plate's own edge on the lip; each column is the flight and
# slide of the water from there until it is under the water below. flow_surface.gdshaderinc moves row 0 as the plate.

const Grid := preload("flow_grid.gd")
const Rock := preload("flow_rock.gd")
const FORMAT := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT \
		| Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT \
		| Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT \
		| Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT
const MIN_ROWS := 48
const MAX_ROWS := 240
const ROW_M := 0.35
const STEP_M := 0.05
const LENGTH_M := 160.0
const STEPS := 4000
const UNDER_M := 0.5
const GRAVITY := 9.81
const TERMINAL_M_S := 8.0
const MIN_SPEED_M_S := 0.3
# Error between the bed function and the drawn ground.
const LIFT_M := 0.02
const SLOPE_STEP_M := 0.05
const HIT_M_S := 4.0
const WET_M := 0.01
# Water drags along the rock at the ends of a passage: it leaves there at this share of the speed, so the sheet falls
# against the wall on both sides and nothing opens behind it.
const WALL_PACE := 0.12
const WALL_REACH_M := 1.3
# A sheet opens out as it falls: what its sides gain on its middle.
const SPREAD_M_S := 0.25
# How far from its sides a sheet still frays.
const SIDE_M := 2.0
# The last column of a lip against its bank still pours.
const END_M := 0.05
# Length of the white trail below a rock standing in the sheet.
const TRAIL_M := 1.2


# `before` holds the falls of the last build, whose columns the new ones slide from.
static func falls(reaches: Array, sheets: Array[Dictionary], bed: Callable, before: Array,
		rocks: Array[PackedVector3Array]) -> Array:
	var out := []
	var balls := PackedVector4Array()
	for rock in rocks:
		balls.append(Rock.ball(rock))
	for r in reaches.size():
		if not is_instance_valid(reaches[r].downstream) or sheets[r].mesh.get_surface_count() == 0:
			continue
		var last := {}
		for fall: Dictionary in before:
			if fall.reach == r:
				last = fall
		var fall := _fall(reaches[r], sheets[r], bed, last, balls)
		if not fall.is_empty():
			fall.reach = r
			out.append(fall)
	return out


# The plate's boundary edges lying on the lip, as vertex index pairs.
static func _lip_edges(plate: Array) -> Array[Vector2i]:
	var uvs: PackedVector2Array = plate[Mesh.ARRAY_TEX_UV]
	var indices: PackedInt32Array = plate[Mesh.ARRAY_INDEX]
	var uses := {}
	var ordered := {}
	for t in range(0, indices.size(), 3):
		for k in 3:
			var from := indices[t + k]
			var to := indices[t + (k + 1) % 3]
			if uvs[from].x == 0.0 and uvs[to].x == 0.0:
				var key := Vector2i(mini(from, to), maxi(from, to))
				uses[key] = uses.get(key, 0) + 1
				ordered[key] = Vector2i(from, to)
	var edges: Array[Vector2i] = []
	for key: Vector2i in uses:
		if uses[key] == 1:
			edges.append(ordered[key])
	return edges


static func _fall(reach: RefCounted, sheet: Dictionary, bed: Callable, last: Dictionary,
		rocks: PackedVector4Array) -> Dictionary:
	var plate: Array = sheet.arrays
	var edges := _lip_edges(plate)
	var column_of := {}
	var lip := PackedInt32Array()
	for edge in edges:
		for vertex: int in [edge.x, edge.y]:
			if not column_of.has(vertex):
				column_of[vertex] = lip.size()
				lip.append(vertex)
	if lip.is_empty():
		return {}
	var vertices: PackedVector3Array = plate[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = plate[Mesh.ARRAY_TEX_UV]
	var columns := []
	columns.resize(lip.size())
	var speed: float = reach.launch_speed_m_s()
	var sides := _sides(reach, vertices, lip, edges, column_of)
	var middle := Vector2.ZERO
	for vertex in lip:
		middle += Vector2(vertices[vertex].x, vertices[vertex].z) / lip.size()
	var half := 0.1
	for vertex in lip:
		half = maxf(half, middle.distance_to(Vector2(vertices[vertex].x, vertices[vertex].z)))
	WorkerThreadPool.wait_for_group_task_completion(WorkerThreadPool.add_group_task(func(c: int) -> void:
		var pace := speed * lerpf(WALL_PACE, 1.0, smoothstep(0.0, WALL_REACH_M, sides[c]))
		columns[c] = _column(reach, bed, vertices[lip[c]], uvs[lip[c]].y if sides[c] > 0.0 else INF, pace, middle, half),
		lip.size()))
	var ids := PackedInt32Array()
	var longest := 0.0
	for c in lip.size():
		ids.append(sheet.ids[lip[c]])
		longest = maxf(longest, columns[c].along[-1] if columns[c].depth >= WET_M else 0.0)
	var rows := clampi(ceili(longest / ROW_M), MIN_ROWS, MAX_ROWS)
	for column: Dictionary in columns:
		_lay(column, rows, rocks)
	var mesh := _mesh(plate, lip, columns, edges, column_of, ids, last, reach.lip_level_m, rows, sides)
	var fall := {mesh = mesh, columns = lip, rows = rows, ids = ids, lost = 0,
			hits = PackedVector3Array(), flowing = PackedVector3Array(), landing = _landing(columns, edges, column_of),
			offsets = PackedVector3Array(), thickness = PackedFloat32Array()}
	var direction := Vector2.ZERO
	fall.at = reach.fall_at if reach.fall_at != Vector2.INF else middle
	fall.drop_m = 0.0
	var level: float = reach.downstream.level_m
	for column: Dictionary in columns:
		fall.offsets.append_array(column.offsets)
		fall.thickness.append_array(column.thickness)
		if column.depth < WET_M:
			continue
		direction += column.direction
		fall.drop_m = maxf(fall.drop_m, column.drop_m)
		fall.lost += int(not column.arrived)
		fall.hits.append_array(column.hits)
		fall.flowing.append_array(column.flowing)
	fall.direction = direction.normalized()
	fall.level = level
	fall.strength = clampf(sqrt(maxf(reach.lip_level_m - level, 0.0) * speed * reach.LIP_DEPTH_SHARE * reach.critical_depth_m) / 1.5, 0.35, 1.3)
	return fall



# Metres along the lip from each column to the nearest dry one, or to the end of the lip.
static func _sides(reach: RefCounted, vertices: PackedVector3Array, lip: PackedInt32Array, edges: Array[Vector2i],
		column_of: Dictionary) -> PackedFloat32Array:
	var away := PackedFloat32Array()
	for vertex in lip:
		var dry: bool = reach.off_pour(Vector2(vertices[vertex].x, vertices[vertex].z)) > reach.LIP_STEP_M * 1.5
		away.append(0.0 if dry else INF)
	var ends := PackedInt32Array()
	ends.resize(lip.size())
	for edge in edges:
		ends[column_of[edge.x]] += 1
		ends[column_of[edge.y]] += 1
	for c in lip.size():
		if ends[c] < 2:
			away[c] = minf(away[c], END_M)
	var changed := true
	while changed:
		changed = false
		for edge in edges:
			var a: int = column_of[edge.x]
			var b: int = column_of[edge.y]
			var step := vertices[edge.x].distance_to(vertices[edge.y])
			for pair: Vector2i in [Vector2i(a, b), Vector2i(b, a)]:
				if away[pair.x] + step < away[pair.y] - 1.0e-4:
					away[pair.y] = away[pair.x] + step
					changed = true
	return away


static func _column(reach: RefCounted, bed: Callable, start: Vector3, upstream_bed: float, speed: float,
		middle: Vector2, half: float) -> Dictionary:
	var lip_point := Vector2(start.x, start.z)
	# Columns leave side by side: the pool's current fans out around rocks and would cross them.
	var direction: Vector2 = reach.channel_direction(lip_point)
	# The plate's own depth on the lip.
	var depth := 0.0
	if upstream_bed < INF:
		depth = maxf(reach.lip_level_m + start.y - upstream_bed, reach.LEAST_SHARE * reach.critical_depth_m)
	var discharge := speed * depth
	var below: RefCounted = reach.downstream
	var top := Vector3(start.x, reach.lip_level_m + start.y, start.z)
	var at := top
	var velocity := Vector3(direction.x * speed, -reach.lip_slope() * speed, direction.y * speed)
	# The air holds the water back but not its opening out.
	var out := direction.orthogonal() * (lip_point - middle).dot(direction.orthogonal()) / half * SPREAD_M_S
	var aside := Vector3(out.x, 0.0, out.y)
	var path := PackedVector3Array([at])
	var along := PackedFloat32Array([0.0])
	var thick := PackedFloat32Array([depth])
	var hits := PackedVector3Array()
	var landing := Vector2.INF
	var fell := 0.0
	var flowing := PackedVector3Array()
	var length := 0.0
	var under := 0.0
	var contact := true
	for step in STEPS:
		var pace := velocity.length()
		var dt := STEP_M / maxf(pace, 1.0)
		velocity += (Vector3(0.0, -GRAVITY, 0.0) - velocity * (GRAVITY * pace / (TERMINAL_M_S * TERMINAL_M_S))) * dt
		var next := at + (velocity + aside * smoothstep(0.0, 1.0, top.y - at.y)) * dt
		var thickness := discharge / maxf(velocity.length(), MIN_SPEED_M_S)
		var flat := Vector2(next.x, next.z)
		var ground: float = bed.call(flat)
		# The bed holds water only: a dry column, often starting inside a wall, falls free.
		var touches := depth > 0.0 and next.y < ground + LIFT_M + thickness
		if touches:
			var slope := Vector2(bed.call(flat + Vector2(SLOPE_STEP_M, 0.0)) - bed.call(flat - Vector2(SLOPE_STEP_M, 0.0)),
					bed.call(flat + Vector2(0.0, SLOPE_STEP_M)) - bed.call(flat - Vector2(0.0, SLOPE_STEP_M))) / (2.0 * SLOPE_STEP_M)
			var normal := Vector3(-slope.x, 1.0, -slope.y).normalized()
			var into := velocity.dot(normal)
			if into < 0.0:
				if not contact and into < -HIT_M_S and under == 0.0 and next.y > below.level_m:
					hits.append(next)
				velocity -= normal * into
			# Out along the bed's normal, so a wall pushes aside instead of lifting the water to its top.
			next += normal * ((ground + LIFT_M + thickness - next.y) * normal.y)
			flat = Vector2(next.x, next.z)
			next.y = maxf(next.y, bed.call(flat) + LIFT_M + thickness)
		contact = touches
		var moved := at.distance_to(next)
		at = next
		length += moved
		path.append(at)
		along.append(length)
		thick.append(thickness if depth > 0.0 else 0.0)
		if under > 0.0 or at.y < top.y - 0.02:
			var water: float = below.surface_m(flat)
			if under > 0.0 or (at.y < water and (depth == 0.0 or bed.call(flat) < water)):
				if landing == Vector2.INF:
					landing = flat
					fell = top.y - water
				under += moved
		if under == 0.0 and depth >= WET_M:
			flowing.append(at)
		if under >= UNDER_M or length >= LENGTH_M:
			break
	return {direction = direction, depth = depth, arrived = under >= UNDER_M, hits = hits, landing = landing,
			drop_m = fell, flowing = flowing, path = path, along = along, thick = thick, below = below}


# The column as `rows` points, evenly down its length.
static func _lay(column: Dictionary, rows: int, rocks: PackedVector4Array) -> void:
	column.merge({offsets = PackedVector3Array(), thickness = PackedFloat32Array(), normals = PackedVector3Array(),
			extra = PackedVector2Array(), struck = PackedFloat32Array()})
	var path: PackedVector3Array = column.path
	var along: PackedFloat32Array = column.along
	var thick: PackedFloat32Array = column.thick
	var length := along[along.size() - 1]
	var direction: Vector2 = column.direction
	var points := PackedVector3Array()
	var right := Vector3(-direction.y, 0.0, direction.x)
	var trail := 0.0
	var k := 0
	for row in rows:
		var goal := length * row / (rows - 1)
		while k < along.size() - 2 and along[k + 1] < goal:
			k += 1
		var share := clampf((goal - along[k]) / maxf(along[k + 1] - along[k], 1.0e-6), 0.0, 1.0)
		var point := path[k].lerp(path[k + 1], share)
		points.append(point)
		var flat := Vector2(point.x, point.z)
		var water: float = column.below.surface_m(flat)
		column.offsets.append(point - path[0])
		column.thickness.append(lerpf(thick[k], thick[k + 1], share))
		trail = maxf(trail * exp(-length / (rows - 1) / TRAIL_M), _strike(point, rocks))
		column.struck.append(trail)
		column.extra.append(Vector2(point.y - water, goal))
	for row in rows:
		var tangent := points[mini(row + 1, rows - 1)] - points[maxi(row - 1, 0)]
		column.normals.append(right.cross(tangent).normalized())


# How much a rock (x, z, radius, top) stands in the way of the water at a point of the sheet.
static func _strike(point: Vector3, rocks: PackedVector4Array) -> float:
	var most := 0.0
	for rock in rocks:
		if point.y < rock.w:
			var away := Vector2(point.x - rock.x, point.z - rock.y).length() / rock.z
			most = maxf(most, 1.0 - smoothstep(0.8, 1.3, away))
	return most


# Lines where neighbouring columns enter the water below.
static func _landing(columns: Array, edges: Array[Vector2i], column_of: Dictionary) -> Array[PackedVector2Array]:
	var near: Array[PackedInt32Array] = []
	near.resize(columns.size())
	for edge in edges:
		var a: int = column_of[edge.x]
		var b: int = column_of[edge.y]
		near[a].append(b)
		near[b].append(a)
	var lines: Array[PackedVector2Array] = []
	var seen := {}
	var order := range(columns.size())
	# Open ends first, so a stretch of lip makes one line.
	for wanted_ends in [true, false]:
		for first: int in order:
			if seen.has(first) or (wanted_ends and near[first].size() > 1):
				continue
			var line := PackedVector2Array()
			var here := first
			while here >= 0:
				seen[here] = true
				var column: Dictionary = columns[here]
				if column.depth >= WET_M and column.landing != Vector2.INF:
					line.append(column.landing)
				else:
					if line.size() > 1:
						lines.append(line)
					line = PackedVector2Array()
				var next := -1
				for other in near[here]:
					if not seen.has(other):
						next = other
				here = next
			if line.size() > 1:
				lines.append(line)
	return lines


# Row 0 carries the plate vertex's own attributes; so does every row below it. COLOR blue: how far from its sides. CUSTOM0 and 1: offset from row 0 and
# thickness, after and before. CUSTOM2: flight normal, how much a rock breaks it. CUSTOM3: height over the
# water below, metres of path, then where the plate vertex reads the field.
static func _mesh(plate: Array, lip: PackedInt32Array, columns: Array, edges: Array[Vector2i], column_of: Dictionary,
		ids: PackedInt32Array, last: Dictionary, lip_level: float, rows: int,
		sides: PackedFloat32Array) -> ArrayMesh:
	var previous := {}
	if not last.is_empty() and last.rows == rows:
		for c in last.ids.size():
			previous[last.ids[c]] = c * rows
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var colors := PackedColorArray()
	var custom: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
	var indices := PackedInt32Array()
	var reads: PackedFloat32Array = plate[Mesh.ARRAY_CUSTOM3]
	var raised := Vector3(0.0, lip_level, 0.0)
	var box := AABB(plate[Mesh.ARRAY_VERTEX][lip[0]] + raised, Vector3.ZERO)
	for c in lip.size():
		var source := lip[c]
		var column: Dictionary = columns[c]
		var start: Vector3 = plate[Mesh.ARRAY_VERTEX][source]
		var from: int = previous.get(ids[c], -1)
		var shade: Color = plate[Mesh.ARRAY_COLOR][source]
		var uv: Vector2 = plate[Mesh.ARRAY_TEX_UV][source]
		for row in rows:
			vertices.append(start)
			normals.append(plate[Mesh.ARRAY_NORMAL][source])
			# Under the crest it is as deep as what pours, whatever stands on the lip there.
			uvs.append(uv if row == 0 else Vector2(uv.x, raised.y + start.y - column.depth))
			uv2s.append(plate[Mesh.ARRAY_TEX_UV2][source])
			colors.append(Color(shade.r, shade.g, minf(sides[c] / SIDE_M, 1.0)))
			var after: Vector3 = column.offsets[row]
			var before: Vector3 = after if from < 0 else last.offsets[from + row]
			var thickness: float = column.thickness[row]
			var normal: Vector3 = column.normals[row]
			var extra: Vector2 = column.extra[row]
			custom[0].append_array(PackedFloat32Array([after.x, after.y, after.z, thickness]))
			custom[1].append_array(PackedFloat32Array([before.x, before.y, before.z,
					thickness if from < 0 else last.thickness[from + row]]))
			custom[2].append_array(PackedFloat32Array([normal.x, normal.y, normal.z, column.struck[row]]))
			custom[3].append_array(PackedFloat32Array([extra.x, extra.y, reads[source * 4 + 2], reads[source * 4 + 3]]))
			box = box.expand(start + raised + after).expand(start + raised + before)
	# The plate's triangle has its edge one way, so the quad continuing it takes it the other: one winding for both.
	for edge in edges:
		var a: int = column_of[edge.x] * rows
		var b: int = column_of[edge.y] * rows
		for row in rows - 1:
			indices.append_array(PackedInt32Array([b + row, a + row, a + row + 1, b + row, a + row + 1, b + row + 1]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = colors
	for i in 4:
		arrays[Mesh.ARRAY_CUSTOM0 + i] = custom[i]
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, FORMAT)
	# The surface level of the reach moves row 0 in the shader.
	mesh.custom_aabb = box.grow(2.0)
	return mesh
