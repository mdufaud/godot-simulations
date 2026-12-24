extends "res://tests/test_case.gd"
## Contracts of the steady river's sheets, on the four scenes: every plate edge on a lip continues as one sheet edge
## with row 0 equal to the plate's, no wet column stops short of the water below, none runs under the bed.

const Scenes := preload("res://scripts/demos/river/river_scenes.gd")
const Scenery := preload("res://scripts/demos/river/river_scenery.gd")
const Grid := preload("res://addons/river_flow/flow_grid.gd")
const Sheet := preload("res://addons/river_flow/flow_sheet.gd")
const Bake := preload("res://addons/river_flow/flow_bake.gd")
const Reach := preload("res://addons/river_flow/flow_reach.gd")
const RiverFlow := preload("res://addons/river_flow/river_flow.gd")
# Level a dry point may carry over its bed.
const PAINTED_M := 0.301
const WALL_LIMIT_MS := 30000
const PRESETS := ["calm", "natural_flow", "rapids", "high_water"]
const ANGLES := [20.0, 35.0, 50.0, 70.0, 90.0]
const SAME := [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2]


func _initialize() -> void:
	var scenes := Scenes.new()
	for index in Scenes.COUNT:
		for angle: float in ANGLES if index == Scenes.WATERFALL else [50.0]:
			scenes.angle_degrees = angle
			_scene(scenes, index, "scene %d angle %d" % [index, angle])
	scenes.grade_index = Scenes.GRADES.find(0.30)
	_scene(scenes, Scenes.STEEP, "scene %d grade 0.30" % Scenes.STEEP)
	_run_node.call_deferred(scenes)


func _run_node(scenes: RefCounted) -> void:
	await _node(scenes)
	print("river_flow %s (%d failures)" % ["TEST PASS" if _failures == 0 else "TEST FAIL", _failures])
	quit(mini(_failures, 1))


func _scene(scenes: RefCounted, index: int, label: String) -> void:
	var scenery := Scenery.new()
	scenery.field = scenes.ground(index, func(_old: RefCounted) -> void: pass)
	var layout: RefCounted = Scenes.layout(index, scenery.field)
	var bed: Callable = scenery.terrain_height
	var grid := Grid.new()
	var before := []
	_pour(layout, "high_water", bed)
	grid.build(layout.reaches, layout.domain, bed)
	var stray := _stray(layout, grid)
	_check(stray == 0, "%s: %d wet points cut off from their pool" % [label, stray])
	var unbanked := _unbanked(layout, grid, bed) if layout.reaches.size() == 1 else 0
	_check(unbanked == 0, "%s: %d banks beside the water carry no level of it" % [label, unbanked])
	# The single fall's own boulders, as the demo places them.
	var host := Node3D.new()
	if index == Scenes.WATERFALL:
		scenery._host = host
		scenery._build_fall_rocks()
	var rocks: Array[PackedVector3Array] = scenery.field.obstacles
	for preset: String in PRESETS:
		_pour(layout, preset, bed)
		var falls := Sheet.falls(layout.reaches, grid.sheets, bed, before, rocks)
		before = falls
		var poured := 0
		var edges := 0
		var lost := 0
		var sunk := 0
		for fall: Dictionary in falls:
			var reach: RefCounted = layout.reaches[fall.reach]
			edges += _check_edge(grid.sheets[fall.reach].arrays, fall, "%s %s reach %d" % [label, preset, fall.reach])
			lost += fall.lost
			sunk += _sunk(reach, fall, bed)
			poured += 1
		var pouring := 0
		for reach: RefCounted in layout.reaches:
			pouring += int(not reach.lips.is_empty())
		_check(poured == pouring, "%s %s: %d sheets for %d lipped reaches" % [label, preset, poured, pouring])
		_check(lost == 0, "%s %s: %d wet columns never reach the water below" % [label, preset, lost])
		_check(sunk == 0, "%s %s: %d sheet vertices under the bed" % [label, preset, sunk])
		var high := _painted(layout, grid, falls, bed)
		_check(high == 0, "%s %s: %d dry points painted above their bed" % [label, preset, high])
		print("%s %s: sheets %d lip edges %d lost %d under bed %d" % [label, preset, poured, edges, lost, sunk])
	host.free()



# The node on the several-falls scene: start, retarget, add a rock, stop in the middle of a build.
func _node(scenes: RefCounted) -> void:
	var scenery := Scenery.new()
	scenery.field = scenes.ground(Scenes.CASCADE, func(_old: RefCounted) -> void: pass)
	var layout: RefCounted = Scenes.layout(Scenes.CASCADE, scenery.field)
	var water := RiverFlow.new()
	water.reaches = layout.reaches
	water.rocks = layout.rocks
	water.domain = layout.domain
	water.bed = scenery.terrain_height
	water.micro_normal = PlaceholderTexture2D.new()
	water.configure = layout.configure
	root.add_child(water)
	var natural: Resource = load("res://resources/river/presets/natural_flow.tres")
	water.start(natural, load("res://resources/river/presets/high_water.tres"))
	_check(await _settled(water), "node: never settled after start")
	_check_samples(scenery, water, "natural_flow")
	water.retarget(load("res://resources/river/presets/calm.tres"))
	_check(await _settled(water), "node: never settled after retarget")
	_check_samples(scenery, water, "calm")
	var river: Object = scenery.field.rivers[0]
	var at: Vector2 = river.line_point(river.lips_m[1] + 1.0, 0.0)
	var rocks: int = water.rocks.size()
	var hull := PackedVector3Array()
	for corner in 8:
		hull.append(Vector3(at.x, scenery.terrain_height(at), at.y) + AABB(Vector3(-0.6, -0.5, -0.6), Vector3(1.2, 1.2, 1.2)).get_endpoint(corner))
	var before: PackedFloat32Array = water._to.field.data
	water.add_rock(hull)
	_check(await _settled(water), "node: never settled after a rock")
	_check(water.rocks.size() == rocks + 1, "node: the rock is missing")
	var parted: PackedFloat32Array = water._to.field.data
	_check(parted != before, "node: the water ignores a rock standing in it")
	var perched := PackedVector3Array()
	for point in hull:
		perched.append(point + Vector3(0.0, 6.0, 0.0))
	water.add_rock(perched)
	_check(await _settled(water), "node: never settled after a perched rock")
	_check(water._to.field.data == parted, "node: a rock above the water parts it")
	water.retarget(natural)
	var deadline := Time.get_ticks_msec() + WALL_LIMIT_MS
	while water._thread == null and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(water._thread != null, "node: no build to stop")
	water.stop()
	_check(water.get_child_count() == 0 and water._thread == null, "node: stop left %d children" % water.get_child_count())
	_check(water.sample(at).is_empty(), "node: a stopped river still answers")
	water.free()


func _settled(water: Node3D) -> bool:
	var deadline := Time.get_ticks_msec() + WALL_LIMIT_MS
	while not water.is_settled() and Time.get_ticks_msec() < deadline:
		await process_frame
	return water.is_settled()


# Depth over the pool, nothing over a bank; the pool round its centre, away from every inflow, stands level.
func _check_samples(scenery: RefCounted, water: Node3D, label: String) -> void:
	var centre: Vector2 = scenery.field.POOL_CENTER_M
	var heights := PackedFloat32Array()
	for offset: Vector2 in [Vector2.ZERO, Vector2(1.5, 0.0), Vector2(-1.5, 0.0), Vector2(0.0, -1.5)]:
		var found: Dictionary = water.sample(centre + offset)
		_check(found.has("depth_m") and found.depth_m > 0.0, "node %s: no depth over the pool at %s" % [label, offset])
		heights.append(found.get("height_m", INF))
	var bank: Vector2 = centre + Vector2(-scenery.field.POOL_RADIUS_M - scenery.field.BANK_WIDTH_M - 3.0, 0.0)
	_check(water.sample(bank).is_empty(), "node %s: water over a bank" % label)
	var low := Array(heights).min() as float
	var high := Array(heights).max() as float
	_check(high - low < 0.02, "node %s: the pool slopes by %.3f m" % [label, high - low])


# Wet points that no path over the water, or over sills the flood may cross, joins to the seeds of their reach.
func _stray(layout: RefCounted, grid: RefCounted) -> int:
	var count := 0
	for r in layout.reaches.size():
		var sheet: Dictionary = grid.sheets[r]
		var state: Vector3 = layout.reaches[r].state()
		var depths := {}
		for n in sheet.ids.size():
			var depth: float = Reach.surface(sheet.past[n], sheet.grade[n], state) - sheet.bed[n]
			if depth > -0.05:
				depths[sheet.ids[n]] = depth
		var queue: Array[int] = []
		for point: Vector2 in layout.reaches[r].seeds:
			if depths.erase(grid.id_of(point)):
				queue.append(grid.id_of(point))
		while not queue.is_empty():
			var id: int = queue.pop_back()
			for step: int in [-1, 1, -grid.size.x, grid.size.x]:
				if depths.erase(id + step):
					queue.append(id + step)
		for depth: float in depths.values():
			count += int(depth > 0.0)
	return count


func _pour(layout: RefCounted, preset: String, bed: Callable) -> void:
	layout.configure(load("res://resources/river/presets/%s.tres" % preset))
	for reach: RefCounted in layout.reaches:
		reach.solve(bed)


# Levels on dry points whose bed is lower: painted on a face that water never wets.
func _painted(layout: RefCounted, grid: RefCounted, falls: Array, bed: Callable) -> int:
	var states := PackedVector3Array()
	var wet := {}
	var flowing := PackedVector3Array()
	for fall: Dictionary in falls:
		flowing.append_array(fall.flowing)
	for r in layout.reaches.size():
		var state: Vector3 = layout.reaches[r].state()
		states.append(state)
		var sheet: Dictionary = grid.sheets[r]
		for n in sheet.ids.size():
			if sheet.past[n] <= 0.0 and sheet.bed[n] < Reach.surface(sheet.past[n], sheet.grade[n], state):
				wet[sheet.ids[n]] = true
	var high := Bake.new()
	high.mark(grid, layout.reaches, states, flowing)
	var count := 0
	for id in high.levels.size():
		if high.levels[id] > Bake.DRY and not wet.has(id) \
				and bed.call(grid.point_of(id)) < high.levels[id] - PAINTED_M:
			count += 1
	return count


# Wet points of the mark without their level on a neighbouring bank that the water reaches.
func _unbanked(layout: RefCounted, grid: RefCounted, bed: Callable) -> int:
	var states := PackedVector3Array()
	for reach: RefCounted in layout.reaches:
		states.append(reach.state())
	var high := Bake.new()
	high.mark(grid, layout.reaches, states, PackedVector3Array())
	var count := 0
	for r in layout.reaches.size():
		var sheet: Dictionary = grid.sheets[r]
		for n in sheet.ids.size():
			var height: float = Reach.surface(sheet.past[n], sheet.grade[n], states[r])
			if sheet.past[n] > 0.0 or sheet.bed[n] >= height:
				continue
			for step: int in [-1, 1, -grid.size.x, grid.size.x]:
				var other: int = sheet.ids[n] + step
				if other >= 0 and other < high.levels.size() and bed.call(grid.point_of(other)) >= height \
						and absf(high.levels[other] - height) > 0.5:
					count += 1
	return count


# Boundary edges of the plate on the lip, found here from the plate alone, against the sheet's first row.
func _check_edge(plate: Array, fall: Dictionary, label: String) -> int:
	var uvs: PackedVector2Array = plate[Mesh.ARRAY_TEX_UV]
	var indices: PackedInt32Array = plate[Mesh.ARRAY_INDEX]
	var uses := {}
	for t in range(0, indices.size(), 3):
		for k in 3:
			var pair := [indices[t + k], indices[t + (k + 1) % 3]]
			pair.sort()
			uses[pair] = uses.get(pair, 0) + 1
	var wanted := {}
	for pair: Array in uses:
		if uses[pair] == 1 and uvs[pair[0]].x == 0.0 and uvs[pair[1]].x == 0.0:
			wanted[pair] = 0
	var mesh: ArrayMesh = fall.mesh
	var sheet := mesh.surface_get_arrays(0)
	var columns: PackedInt32Array = fall.columns
	var found: PackedInt32Array = sheet[Mesh.ARRAY_INDEX]
	for t in range(0, found.size(), 3):
		var top := []
		for k in 3:
			if found[t + k] % int(fall.rows) == 0:
				top.append(columns[found[t + k] / int(fall.rows)])
		if top.size() == 2:
			top.sort()
			wanted[top] = wanted.get(top, -100) + 1
	var wrong := 0
	for pair: Array in wanted:
		wrong += int(wanted[pair] != 1)
	_check(wrong == 0, "%s: %d lip edges without exactly one sheet edge" % [label, wrong])
	var drawn := ArrayMesh.new()
	drawn.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, plate, [], {}, Grid.PLATE_FORMAT)
	var source := drawn.surface_get_arrays(0)
	var apart := 0
	for c in columns.size():
		for kind: int in SAME:
			apart += int(sheet[kind][c * fall.rows] != source[kind][columns[c]])
		var shade: Color = source[Mesh.ARRAY_COLOR][columns[c]]
		var worn: Color = sheet[Mesh.ARRAY_COLOR][c * fall.rows]
		apart += int(worn.r != shade.r or worn.g != shade.g)
		for channel: int in [Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM1]:
			var values: PackedFloat32Array = sheet[channel]
			var at: int = c * fall.rows * 4
			apart += int(Vector3(values[at], values[at + 1], values[at + 2]) != Vector3.ZERO)
		for part: int in [2, 3]:
			apart += int(sheet[Mesh.ARRAY_CUSTOM3][c * fall.rows * 4 + part] != source[Mesh.ARRAY_CUSTOM3][columns[c] * 4 + part])
	_check(apart == 0, "%s: %d row 0 attributes differ from the plate's" % [label, apart])
	return wanted.size()


func _sunk(reach: RefCounted, fall: Dictionary, bed: Callable) -> int:
	var mesh: ArrayMesh = fall.mesh
	var sheet := mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = sheet[Mesh.ARRAY_VERTEX]
	var offsets: PackedFloat32Array = sheet[Mesh.ARRAY_CUSTOM0]
	var uvs: PackedVector2Array = sheet[Mesh.ARRAY_TEX_UV]
	var count := 0
	for i in vertices.size():
		# Dry columns are not drawn.
		var crest: int = i - i % int(fall.rows)
		if offsets[crest * 4 + 3] <= Sheet.WET_M:
			continue
		# One that closes under a rock standing on the lip starts inside it.
		if uvs[crest].y > reach.lip_level_m + vertices[crest].y:
			continue
		var point := vertices[i] + Vector3(offsets[i * 4], reach.lip_level_m + offsets[i * 4 + 1], offsets[i * 4 + 2])
		var flat := Vector2(point.x, point.z)
		if point.y > reach.downstream.surface_m(flat) and point.y < bed.call(flat) - 0.001:
			count += 1
	return count
