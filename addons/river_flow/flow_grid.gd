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
const CUT_FADE_M := 2.4
const TONGUE_STEP_M := 0.2
# Water crosses ground no higher over it than this: more, and puddles show on the banks.
const CROSS_M := 0.01
const PUDDLE_M2 := 4.0
# Upstream of a stretch of lip that does not pour the water runs out over this length.
const DRY_LIP_M := Vector2(-1.4, -0.3)
const PLATE_FORMAT := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT
const NEIGHBOURS: Array[Vector2i] = [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]

## Side of a cell. Wide calm water does without the fine ones that a fall, a rapid or a stream wants.
var cell_m := CELL_M
var origin := Vector2.ZERO
var size := Vector2i.ZERO
## Per reach: parallel arrays over its wet and shore points.
var sheets: Array[Dictionary] = []
## Reach states the sheets were flooded at.
var states := PackedVector3Array()
# The bed per lattice point, NAN until asked for: it never changes.
var _beds := PackedFloat32Array()
var _bed: Callable
var _drawn := Rect2i()


## Only the cells inside `drawn` are meshed, the whole domain when it is empty.
func build(reaches: Array, domain: Rect2, bed: Callable, drawn := Rect2()) -> void:
	origin = domain.position
	size = Vector2i((domain.size / cell_m).round()) + Vector2i.ONE
	states.clear()
	_bed = bed
	_drawn = cells_of(drawn if drawn.has_area() else domain)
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
	return origin + Vector2(id % size.x, id / size.x) * cell_m


func id_of(point: Vector2) -> int:
	var cell := Vector2i(((point - origin) / cell_m).round())
	if cell.x < 0 or cell.y < 0 or cell.x >= size.x or cell.y >= size.y:
		return -1
	return cell.y * size.x + cell.x


func bed_at(id: int) -> float:
	var height := _beds[id]
	if is_nan(height):
		height = _bed.call(point_of(id))
		_beds[id] = height
	return height


## The lattice cells a rect of whole cells holds, by their low corners.
func cells_of(rect: Rect2) -> Rect2i:
	return Rect2i(Vector2i(((rect.position - origin) / cell_m).round()), Vector2i((rect.size / cell_m).round())) \
			.intersection(Rect2i(Vector2i.ZERO, size - Vector2i.ONE))


## A field over the lattice (four floats per point) as an image of the points in `window`.
func image_of(field: PackedFloat32Array, window: Rect2i) -> Image:
	return Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBAF, field.to_byte_array()).get_region(window)


## The rect whose texel centres are the lattice points.
func rect() -> Rect2:
	return Rect2(origin - Vector2.ONE * cell_m * 0.5, Vector2(size) * cell_m)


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
			if sheet.bed[index] < Reach.surface(sheet.past[index], sheet.grade[index], state) + CROSS_M:
				queue.append(next)
			else:
				shore.append(id)
	_dry_puddles(sheet, local, queue, state)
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


# Water cut off from the rest by its banks, too small to be a pool: it would show as scraps beside the river.
func _dry_puddles(sheet: Dictionary, local: Dictionary, wet: Array[Vector2i], state: Vector3) -> void:
	var seen := {}
	for start in wet:
		var first := start.y * size.x + start.x
		if seen.has(first) or not _covered(sheet, local[first], state):
			continue
		seen[first] = true
		var patch := PackedInt32Array([first])
		var cut := false
		var head := 0
		while head < patch.size():
			var id := patch[head]
			head += 1
			@warning_ignore("integer_division")
			var cell := Vector2i(id % size.x, id / size.x)
			cut = cut or cell.x == 0 or cell.y == 0 or cell.x == size.x - 1 or cell.y == size.y - 1
			for offset: int in [-1, 1, -size.x, size.x]:
				var next := id + offset
				if local.has(next) and not seen.has(next) and _covered(sheet, local[next], state):
					seen[next] = true
					patch.append(next)
		if not cut and patch.size() * cell_m * cell_m < PUDDLE_M2:
			for id in patch:
				var index: int = local[id]
				sheet.bed[index] = Reach.surface(sheet.past[index], sheet.grade[index], state) + 0.05


static func _covered(sheet: Dictionary, index: int, state: Vector3) -> bool:
	return sheet.bed[index] < Reach.surface(sheet.past[index], sheet.grade[index], state)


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
	var rings := roundi(CUT_FADE_M / cell_m)
	for ring in rings:
		var next: Array[int] = []
		for index in front:
			if shares[index] > 0.0:
				continue
			shares[index] = 1.0 - float(ring) / rings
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
		var gone := cut[i]
		if reach.fade.is_valid():
			gone = maxf(gone, reach.fade.call(point))
		if past > DRY_LIP_M.x and not reach.lips.is_empty():
			gone = maxf(gone, smoothstep(DRY_LIP_M.x, DRY_LIP_M.y, past) * smoothstep(0.1, 0.6, reach.off_pour(point - direction * minf(past, 0.0))))
		colors.append(Color(at.z, gone, 0.0))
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
	# The falls hang from the whole plate, drawn or not.
	sheet.arrays = arrays
	var shown := _shown(arrays, sheet.ids)
	if (shown[Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
		return mesh
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, shown, [], {}, PLATE_FORMAT)
	mesh.custom_aabb = box.grow(1.0)
	return mesh


# The part of a plate over the drawn cells, on its own vertices.
func _shown(arrays: Array, ids: PackedInt32Array) -> Array:
	if _drawn == Rect2i(Vector2i.ZERO, size - Vector2i.ONE):
		return arrays
	var kept := PackedInt32Array()
	var place := PackedInt32Array()
	place.resize(ids.size())
	place.fill(-1)
	var indices := PackedInt32Array()
	var all: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for q in range(0, all.size(), 6):
		var id := ids[all[q]]
		@warning_ignore("integer_division")
		if not _drawn.has_point(Vector2i(id % size.x, id / size.x)):
			continue
		for k in range(q, q + 6):
			var vertex := all[k]
			if place[vertex] < 0:
				place[vertex] = kept.size()
				kept.append(vertex)
			indices.append(place[vertex])
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_INDEX] = indices
	for channel: int in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2, Mesh.ARRAY_COLOR]:
		var from: Variant = arrays[channel]
		var to: Variant = from.duplicate()
		to.resize(kept.size())
		for k in kept.size():
			to[k] = from[kept[k]]
		out[channel] = to
	var reads: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM3]
	var some := PackedFloat32Array()
	for vertex in kept:
		some.append_array(reads.slice(vertex * 4, vertex * 4 + 4))
	out[Mesh.ARRAY_CUSTOM3] = some
	return out
