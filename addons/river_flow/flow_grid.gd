extends RefCounted
# One lattice over the domain: each reach floods it once at the highest water, samples every wet point once, and
# keeps a static plate mesh whose height flow_surface.gdshaderinc sets from the reach state.

const Reach := preload("flow_reach.gd")
const CELL_M := 0.2
const SHORE_CELLS := 3
# Seen from above, the water below a lip starts where the one above it stops: near the lip a reach reads the field from
# this far upstream, clear of the other water's cells.
const READ_BACK_M := CELL_M * 1.6
const PAST_LIP_M := CELL_M * 1.5
# Where a pool stops only because its host ground ends, it fades out over this length.
const CUT_FADE_CELLS := 12
const TONGUE_STEP_M := 0.2
const PLATE_FORMAT := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT
const NEIGHBOURS: Array[Vector2i] = [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]

var origin := Vector2.ZERO
var size := Vector2i.ZERO
## Per reach: parallel arrays over its wet and shore points.
var sheets: Array[Dictionary] = []
## Reach states the sheets were flooded at.
var states := PackedVector3Array()
# The bed per lattice point, NAN until asked for: it never changes.
var _beds := PackedFloat32Array()
var _bed: Callable


func build(reaches: Array, domain: Rect2, bed: Callable) -> void:
	origin = domain.position
	size = Vector2i(domain.size / CELL_M) + Vector2i.ONE
	states.clear()
	_bed = bed
	if _beds.size() != size.x * size.y:
		_beds.resize(size.x * size.y)
		_beds.fill(NAN)
	for reach in reaches:
		states.append(reach.state())
	sheets.resize(reaches.size())
	WorkerThreadPool.wait_for_group_task_completion(WorkerThreadPool.add_group_task(
			func(index: int) -> void: sheets[index] = _flood(reaches[index], bed), reaches.size()))


func point_of(id: int) -> Vector2:
	@warning_ignore("integer_division")
	return origin + Vector2(id % size.x, id / size.x) * CELL_M


func id_of(point: Vector2) -> int:
	var cell := Vector2i(((point - origin) / CELL_M).round())
	if cell.x < 0 or cell.y < 0 or cell.x >= size.x or cell.y >= size.y:
		return -1
	return cell.y * size.x + cell.x


func bed_at(id: int) -> float:
	var height := _beds[id]
	if is_nan(height):
		height = _bed.call(point_of(id))
		_beds[id] = height
	return height


## The rect whose texel centres are the lattice points.
func rect() -> Rect2:
	return Rect2(origin - Vector2.ONE * CELL_M * 0.5, Vector2(size) * CELL_M)


## True when some reach now stands above the water it was flooded with.
func outgrown(reaches: Array) -> bool:
	for i in reaches.size():
		if reaches[i].level_m > states[i].x + 0.05:
			return true
	return false


func _flood(reach: RefCounted, bed: Callable) -> Dictionary:
	var sheet := {ids = PackedInt32Array(), bed = PackedFloat32Array(), past = PackedFloat32Array(),
			grade = PackedFloat32Array(), slope = PackedFloat32Array(), unit = PackedVector2Array(),
			coords = PackedVector3Array()}
	var local := {}
	var queue: Array[Vector2i] = []
	var shore := PackedInt32Array()
	var cut: Array[int] = []
	var state: Vector3 = reach.state()
	for seed_point: Vector2 in reach.seeds:
		var id := id_of(seed_point)
		if id >= 0 and not local.has(id):
			local[id] = _sample(reach, bed, id, sheet)
			queue.append(Vector2i(id % size.x, floori(float(id) / size.x)))
	var head := 0
	var seen := {}
	while head < queue.size():
		var cell := queue[head]
		head += 1
		for offset in NEIGHBOURS:
			var next := cell + offset
			var id := next.y * size.x + next.x
			if local.has(id) or seen.has(id) or next.x < 0 or next.y < 0 or next.x >= size.x or next.y >= size.y:
				continue
			seen[id] = true
			var point := point_of(id)
			if not reach.inside.call(point):
				var here: int = local[cell.y * size.x + cell.x]
				if reach.lips.is_empty() and bed.call(point) < Reach.surface(sheet.past[here], sheet.grade[here], state) - 0.05:
					cut.append(here)
				continue
			if reach.past_lip.call(point) > PAST_LIP_M:
				continue
			var index := _sample(reach, bed, id, sheet)
			local[id] = index
			if sheet.bed[index] < Reach.surface(sheet.past[index], sheet.grade[index], state) + 0.05:
				queue.append(next)
			else:
				shore.append(id)
	for ring in SHORE_CELLS:
		var grown := PackedInt32Array()
		for id in shore:
			for x in range(-1, 2):
				for y in range(-1, 2):
					var next := id + y * size.x + x
					var point := point_of(next)
					if next >= 0 and next < size.x * size.y and not local.has(next) and reach.inside.call(point) \
							and reach.past_lip.call(point) <= PAST_LIP_M:
						var index := _sample(reach, bed, next, sheet)
						# Past the bank is not water, however low the ground falls behind it.
						sheet.bed[index] = maxf(sheet.bed[index], Reach.surface(sheet.past[index], sheet.grade[index], state) + 0.05)
						local[next] = index
						grown.append(next)
		shore = grown
	sheet.local = local
	sheet.mesh = _plate(reach, sheet, _cut_shares(sheet, local, cut))
	return sheet


func _sample(reach: RefCounted, bed: Callable, id: int, sheet: Dictionary) -> int:
	var point := point_of(id)
	var unit: Vector2 = reach.unit_velocity.call(point)
	var height := 0.0
	var slope := 0.0
	if reach.grade.is_valid():
		height = reach.grade.call(point)
		slope = maxf(height - reach.grade.call(point + unit.normalized() * TONGUE_STEP_M), 0.0) / TONGUE_STEP_M
	var past: float = reach.past_lip.call(point)
	sheet.ids.append(id)
	# The water going over a lip stands on its crest, wherever the cell falls on the drop.
	if past > -Reach.UPSTREAM_M and not reach.lips.is_empty():
		sheet.bed.append(reach.bed_under(bed, point - unit.normalized() * past))
	else:
		sheet.bed.append(bed_at(id))
	sheet.past.append(past)
	sheet.grade.append(height)
	sheet.slope.append(slope)
	sheet.unit.append(unit)
	sheet.coords.append(reach.coords.call(point - unit.normalized() * maxf(past, 0.0) if not reach.lips.is_empty() else point))
	return sheet.ids.size() - 1


func _cut_shares(sheet: Dictionary, local: Dictionary, cut: Array[int]) -> PackedFloat32Array:
	var shares := PackedFloat32Array()
	shares.resize(sheet.ids.size())
	var front := cut
	for ring in CUT_FADE_CELLS:
		var next: Array[int] = []
		for index in front:
			if shares[index] > 0.0:
				continue
			shares[index] = 1.0 - float(ring) / CUT_FADE_CELLS
			for offset: int in [-1, 1, -size.x, size.x]:
				var other: int = local.get(sheet.ids[index] + offset, -1)
				if other >= 0:
					next.append(other)
		front = next
	return shares


# Vertex: xz on the lattice (on the lip if past it), y = grade. UV: metres past the lip, bed height.
# UV2: metres across, along. COLOR: channel weight, share cut off. CUSTOM3 zw: where it reads the field.
func _plate(reach: RefCounted, sheet: Dictionary, cut: PackedFloat32Array) -> ArrayMesh:
	var count: int = sheet.ids.size()
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var colors := PackedColorArray()
	var reads := PackedFloat32Array()
	var indices := PackedInt32Array()
	var box := AABB()
	for i in count:
		var point := point_of(sheet.ids[i])
		var past: float = sheet.past[i]
		var direction: Vector2 = sheet.unit[i].normalized()
		if past > 0.0:
			point -= direction * past
		var at: Vector3 = sheet.coords[i]
		vertices.append(Vector3(point.x, sheet.grade[i], point.y))
		normals.append(Vector3(direction.x * sheet.slope[i], 1.0, direction.y * sheet.slope[i]).normalized())
		uvs.append(Vector2(minf(past, 0.0), sheet.bed[i]))
		uv2s.append(Vector2(at.y, at.x))
		colors.append(Color(at.z, cut[i], 0.0))
		var read := point
		if past > -READ_BACK_M and not reach.lips.is_empty():
			read -= reach.channel_direction(point) * (READ_BACK_M + minf(past, 0.0))
		reads.append_array(PackedFloat32Array([0.0, 0.0, read.x, read.y]))
		var tall := Vector3(point.x, maxf(sheet.bed[i], reach.level_m + sheet.grade[i]), point.y)
		box = AABB(tall, Vector3.ZERO) if i == 0 else box.expand(tall)
		box = box.expand(Vector3(point.x, sheet.grade[i] + reach.lip_level_m - 0.5, point.y))
	for i in count:
		var id: int = sheet.ids[i]
		var b: int = sheet.local.get(id + 1, -1)
		var c: int = sheet.local.get(id + size.x + 1, -1)
		var d: int = sheet.local.get(id + size.x, -1)
		if id % size.x < size.x - 1 and b >= 0 and c >= 0 and d >= 0:
			indices.append_array(PackedInt32Array([i, b, c, i, c, d]))
	var mesh := ArrayMesh.new()
	if indices.is_empty():
		return mesh
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_CUSTOM3] = reads
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, PLATE_FORMAT)
	sheet.arrays = arrays
	mesh.custom_aabb = box.grow(1.0)
	return mesh

