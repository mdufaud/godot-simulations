extends RefCounted
# The field of one discharge, per lattice point: current (RG), foam (B), surface offset in metres (A).

const Reach := preload("flow_reach.gd")
const Grid := preload("flow_grid.gd")
const Rock := preload("flow_rock.gd")
# A level no ground reaches.
const DRY := -1000.0
# A dry point under a level by more than this is not a bank of that water.
const BANK_SLACK_M := 0.3
const BANK_CELLS := 12
# Fall of the level per point going up a bank, so its mark is gone before it stops being carried.
const BANK_FALL_M := 0.045
const FOAM_DECAY_S := 0.9
const FOAM_STEP_S := 0.12
const FOAM_STEPS := 50
const JET_M_S := 0.9
const JET_REACH_M := 2.2
const CREST_M := 0.06
const STEEP_SLOPE := Vector2(0.08, 0.35)
const STEEP_FOAM := 0.7
const TONGUE_M := 1.5
const ROLL_LENGTH_M := 1.6
const ROLL_HEIGHT_M := 0.05

var owner := PackedByteArray()
var data := PackedFloat32Array()
## Level of the drawn water per point, a little into the banks, DRY where there is none.
var levels := PackedFloat32Array()

var _grid: RefCounted
var _velocity := PackedVector2Array()
var _source := PackedFloat32Array()
# Where falling water strikes it is white whatever the discharge.
var _struck := PackedFloat32Array()
var _offset := PackedFloat32Array()
var _surface := PackedFloat32Array()
var _past := PackedFloat32Array()
var _steep := PackedFloat32Array()
var _coords := PackedVector2Array()
var _uneven := FastNoiseLite.new()


## `landings` is [landing line, direction, boil height, owner id of the water struck]; `rocks` are
## hulls as flow_rock.gd takes them; `flowing` are the points of the falling water.
func bake(grid: RefCounted, reaches: Array, rocks: Array[PackedVector3Array], landings: Array, foam_gain: float,
		flowing: PackedVector3Array) -> void:
	_grid = grid
	_uneven.frequency = 0.7
	_claim(reaches)
	for rock in rocks:
		_part(rock)
	for landing: Array in landings:
		_land(landing[0], landing[1], landing[2], landing[3])
	var rows := []
	rows.resize(grid.size.y)
	WorkerThreadPool.wait_for_group_task_completion(WorkerThreadPool.add_group_task(
			func(y: int) -> void: rows[y] = _carry(y, foam_gain), grid.size.y))
	data = PackedFloat32Array()
	for row: PackedFloat32Array in rows:
		data.append_array(row)
	levels.resize(owner.size())
	for i in owner.size():
		levels[i] = _surface[i] if owner[i] > 0 else DRY
	_raise(flowing)


## The levels alone, for the mark the highest water leaves.
func mark(grid: RefCounted, reaches: Array, states: PackedVector3Array, flowing: PackedVector3Array) -> void:
	_grid = grid
	levels.resize(grid.size.x * grid.size.y)
	levels.fill(DRY)
	for r in reaches.size():
		var sheet: Dictionary = grid.sheets[r]
		var state := states[r]
		for n in sheet.ids.size():
			var id: int = sheet.ids[n]
			if levels[id] == DRY:
				levels[id] = _level(sheet, n, state)
	_raise(flowing)


# The level of a reach over one of its points, DRY where it does not cover it.
static func _level(sheet: Dictionary, n: int, state: Vector3) -> float:
	if sheet.past[n] > 0.0:
		return DRY
	var height := Reach.surface(sheet.past[n], sheet.grade[n], state)
	return height if sheet.bed[n] < height else DRY


# Adds the ground under falling water, wet at its own height, then the banks.
func _raise(flowing: PackedVector3Array) -> void:
	for point in flowing:
		var id: int = _grid.id_of(Vector2(point.x, point.z))
		if id >= 0:
			levels[id] = maxf(levels[id], _grid.bed_at(id))
	_spread_to_banks()


# The first reach whose water covers a point owns it; reaches come downstream first.
func _claim(reaches: Array) -> void:
	var count: int = _grid.size.x * _grid.size.y
	owner.resize(count)
	_velocity.resize(count)
	_source.resize(count)
	_struck.resize(count)
	_offset.resize(count)
	_surface.resize(count)
	_past.resize(count)
	_steep.resize(count)
	_coords.resize(count)
	for r in reaches.size():
		var reach: RefCounted = reaches[r]
		var sheet: Dictionary = _grid.sheets[r]
		var state: Vector3 = reach.state()
		for n in sheet.ids.size():
			var id: int = sheet.ids[n]
			var height := _level(sheet, n, state)
			if owner[id] > 0 or height == DRY:
				continue
			var past: float = sheet.past[n]
			owner[id] = r + 1
			_velocity[id] = sheet.unit[n] * reach.pace_m_s
			_surface[id] = height
			_past[id] = past
			_steep[id] = sheet.slope[n]
			# White water on a slope drifts on into the pool below.
			_source[id] = STEEP_FOAM * smoothstep(STEEP_SLOPE.x, STEEP_SLOPE.y, sheet.slope[n])
			_coords[id] = Vector2(sheet.coords[n].x, sheet.coords[n].y)
			if not reach.lips.is_empty() and past > -0.8:
				var point: Vector2 = _grid.point_of(id)
				var lip_point: Vector2 = point - sheet.unit[n].normalized() * past
				_offset[id] = CREST_M * crest(lip_point) * smoothstep(-0.8, -0.1, past) * reach.crest_share(lip_point)


## Unevenness of a crest, -1 (shallow) to 1 (deep), about a metre long along any lip.
static func crest(point: Vector2) -> float:
	return clampf(sin(point.x * 5.3 + point.y * 2.1) * 0.6 + sin(point.y * 4.4 - point.x * 3.2 + 1.7) * 0.4
			+ sin(point.x * 9.7 + point.y * 8.3) * 0.25, -1.0, 1.0)


func _around(bounds: Rect2) -> Array[int]:
	var from := Vector2i(((bounds.position - _grid.origin) / Grid.CELL_M).floor()).clamp(Vector2i.ZERO, _grid.size - Vector2i.ONE)
	var to := Vector2i(((bounds.end - _grid.origin) / Grid.CELL_M).ceil()).clamp(Vector2i.ZERO, _grid.size - Vector2i.ONE)
	var out: Array[int] = []
	for y in range(from.y, to.y + 1):
		for x in range(from.x, to.x + 1):
			if owner[y * _grid.size.x + x] > 0:
				out.append(y * _grid.size.x + x)
	return out


# Emerged, a rock parts the current, raises a bow and a wake and foams along its waterline; just under water it humps
# the surface.
func _part(rock: PackedVector3Array) -> void:
	var ball := Rock.ball(rock)
	var centre := Vector2(ball.x, ball.y)
	var flow := Vector2.ZERO
	var level := DRY
	var nearest := INF
	var ground := Rect2(centre, Vector2.ZERO)
	for point in rock:
		ground = ground.expand(Vector2(point.x, point.z))
	for id in _around(ground.grow(0.4)):
		if _velocity[id].length() > flow.length():
			flow = _velocity[id]
		var from_centre := centre.distance_to(_grid.point_of(id))
		if from_centre < nearest:
			nearest = from_centre
			level = _surface[id]
	var line := Rock.outline(rock, level)
	if level == DRY or line.is_empty():
		return
	var speed := minf(flow.length(), 1.5)
	var direction := flow.normalized()
	var side := direction.orthogonal()
	var bounds := Rect2(line[0].dot(direction), line[0].dot(side), 0.0, 0.0)
	for point in line:
		bounds = bounds.expand(Vector2(point.dot(direction), point.dot(side)))
	var middle := bounds.get_center()
	var half := maxf(bounds.size.y * 0.5, 0.1)
	for id in _around(Rect2(centre, Vector2.ZERO).grow(ball.z * 4.0 + 0.7)):
		var at: Vector2 = _grid.point_of(id)
		var along := at.dot(direction) - middle.x
		var across := absf(at.dot(side) - middle.y)
		var out := Vector3(0.0, 0.0, INF)
		if at.distance_to(centre) < ball.z * 2.5 + 0.8:
			out = Rock.away(at, line)
		var normal := Vector2(out.x, out.y)
		var facing := -normal.dot(direction)
		var sunk := _surface[id] - ball.w
		var emerged := 1.0 - smoothstep(0.02, 0.25, sunk)
		var fade := smoothstep(0.1, 0.8, -_past[id])
		var bow := 0.10 * exp(-pow((out.z - 0.1) / 0.35, 2.0)) * smoothstep(-0.2, 1.0, facing)
		var arm := across - half * 0.8 - maxf(along, 0.0) * 0.45
		var wake := 0.05 * exp(-pow(arm / 0.35, 2.0) - maxf(along, 0.0) / (1.5 * half)) \
				* smoothstep(-0.2, half, along) * (1.0 - smoothstep(half * 2.0, half * 3.0, along))
		var pillow := 0.06 * exp(-maxf(sunk, 0.0) / 0.35 - pow(maxf(out.z, 0.0) / 0.4, 2.0)) * smoothstep(0.0, 0.1, sunk)
		_offset[id] += speed * fade * ((bow + wake) * emerged + pillow)
		var rim := exp(-pow(out.z / 0.2, 2.0))
		_source[id] = maxf(_source[id], rim * clampf(facing * 0.9 + 0.2, 0.0, 0.6) * clampf(speed - 0.15, 0.0, 1.0) * emerged)
		# Fast water breaks behind what stands in it: thick against it, then torn between the two seams of its wake.
		var behind := maxf(along / half, 0.0)
		var beside := across / half / (1.0 + 0.15 * behind)
		var lee := smoothstep(-0.3, 0.5, along / half) * exp(-behind / 2.6) * (1.0 - smoothstep(0.85, 1.45, beside)) \
				* (0.62 + 0.38 * exp(-pow((beside - 1.0) / 0.25, 2.0)))
		_source[id] = maxf(_source[id], lee * clampf((speed - 0.6) / 0.9, 0.0, 1.0) * (1.0 - smoothstep(0.05, 0.5, sunk)))
		var parted := (1.0 - smoothstep(0.0, half * 1.2, out.z)) * emerged
		_velocity[id] -= normal * minf(_velocity[id].dot(normal), 0.0) * parted


# A landing line foams, boils and pushes the water away downstream.
func _land(line: PackedVector2Array, direction: Vector2, boil_m: float, struck: int) -> void:
	var coarse := PackedVector2Array()
	for k in range(0, line.size() - 1, 4):
		coarse.append(line[k])
	coarse.append(line[line.size() - 1])
	var bounds := Rect2(line[0], Vector2.ZERO)
	for point in coarse:
		bounds = bounds.expand(point)
	for id in _around(bounds.grow(JET_REACH_M * 1.5)):
		if owner[id] != struck:
			continue
		var point: Vector2 = _grid.point_of(id)
		var nearest := Vector2.INF
		for k in coarse.size() - 1:
			var on := Geometry2D.get_closest_point_to_segment(point, coarse[k], coarse[k + 1])
			if point.distance_squared_to(on) < point.distance_squared_to(nearest):
				nearest = on
		var distance := point.distance_to(nearest)
		var ragged := 1.0 + 0.45 * sin(point.x * 6.1 + point.y * 2.7) * sin(point.y * 5.3 - point.x * 1.9)
		_source[id] = maxf(_source[id], 1.0 - smoothstep(0.25, 1.1 * ragged, distance))
		# Shut in between the fall and the rock behind it, the water is white all over.
		var shut_in := (point - nearest).dot(direction) < 0.0
		_struck[id] = maxf(_struck[id], 1.0 - smoothstep(0.2, 2.0 if shut_in else 0.7 * ragged, distance))
		_offset[id] = maxf(_offset[id], boil_m * ragged * (1.0 - smoothstep(0.1, 1.2, distance)))
		var ahead := smoothstep(-0.3, 0.5, (point - line[line.size() / 2]).dot(direction))
		_velocity[id] += direction * JET_M_S * exp(-distance / JET_REACH_M) * ahead


# The bumps without their corners: the lattice is coarser than the light that falls on them.
func _smooth_offset(x: int, y: int) -> float:
	var width: int = _grid.size.x
	var i := y * width + x
	if x == 0 or y == 0 or x == width - 1 or y == _grid.size.y - 1:
		return _offset[i]
	var beside := _offset[i - 1] + _offset[i + 1] + _offset[i - width] + _offset[i + width]
	var corners := _offset[i - width - 1] + _offset[i - width + 1] + _offset[i + width - 1] + _offset[i + width + 1]
	return (4.0 * _offset[i] + 2.0 * beside + corners) / 16.0


# Foam drifts down from its sources; steep water adds standing waves below a clear tongue, white on their backs.
func _carry(y: int, foam_gain: float) -> PackedFloat32Array:
	var row := PackedFloat32Array()
	row.resize(_grid.size.x * 4)
	for x in _grid.size.x:
		var i: int = y * _grid.size.x + x
		row[x * 4] = _velocity[i].x
		row[x * 4 + 1] = _velocity[i].y
		if owner[i] == 0:
			continue
		var point: Vector2 = _grid.point_of(i)
		var foam := 0.0
		for step in FOAM_STEPS:
			var index: int = _grid.id_of(point)
			if index < 0:
				break
			foam = maxf(foam, _source[index] * exp(-step * FOAM_STEP_S / FOAM_DECAY_S))
			point -= _velocity[index] * FOAM_STEP_S
		var wave := 0.0
		if _steep[i] > STEEP_SLOPE.x:
			var tongue := lerpf(TONGUE_M * 0.2, TONGUE_M, smoothstep(0.2, 0.5, _steep[i]))
			var above: int = _grid.id_of(_grid.point_of(i) - _velocity[i].normalized() * tongue)
			var steep := smoothstep(STEEP_SLOPE.x, STEEP_SLOPE.y, minf(_steep[i], _steep[above] if above >= 0 else 0.0))
			# Uneven across the channel in spacing, phase and strength, or the crests line up into chevrons.
			var at := Vector2(_coords[i].x * 0.45, _coords[i].y * 1.3)
			var phase := TAU * _coords[i].x / ROLL_LENGTH_M + 7.0 * _uneven.get_noise_2dv(at)
			wave = ROLL_HEIGHT_M * steep * sin(phase) * clampf(1.0 + 1.8 * _uneven.get_noise_2dv(at + Vector2(31.0, 17.0)), 0.2, 1.8)
			# On the slope the waves alone decide; what drifts down shows once past it.
			foam = lerpf(foam, steep * (0.22 + 0.6 * smoothstep(-0.2, 0.9, -cos(phase))),
					smoothstep(STEEP_SLOPE.x, STEEP_SLOPE.y, _steep[i]))
		row[x * 4 + 2] = clampf(maxf(foam * foam_gain, _struck[i]), 0.0, 1.0)
		row[x * 4 + 3] = _smooth_offset(x, y) + wave
	return row


# Dry points near the water take the nearest level, or the ground switches between wet and dry by the cell.
func _spread_to_banks() -> void:
	var width: int = _grid.size.x
	var away := PackedByteArray()
	away.resize(levels.size())
	away.fill(BANK_CELLS + 1)
	for i in levels.size():
		if levels[i] > DRY:
			away[i] = 0
	for step: int in [1, -1]:
		var i := 0 if step == 1 else levels.size() - 1
		while i >= 0 and i < levels.size():
			if away[i] > 0:
				var back := i - step
				if back >= 0 and back < levels.size() and away[back] + 1 < away[i] and _grid.bed_at(i) >= levels[back] - BANK_SLACK_M:
					away[i] = away[back] + 1
					levels[i] = levels[back] - BANK_FALL_M
				back = i - step * width
				if back >= 0 and back < levels.size() and away[back] + 1 < away[i] and _grid.bed_at(i) >= levels[back] - BANK_SLACK_M:
					away[i] = away[back] + 1
					levels[i] = levels[back] - BANK_FALL_M
			i += step
