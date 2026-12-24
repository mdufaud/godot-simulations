extends Node3D
# Steady river water: no solver, the motion is in the shaders. Everything heavy runs on a thread.
# The host fills reaches (ordered downstream first), rocks (hulls, see flow_rock.gd), bed, domain, micro_normal and
# `configure`, then calls start(). retarget() pours a new discharge in over FILL_S.

signal built
## Level of the drawn water per cell of `rect`, a little into the banks, Bake.DRY where there is none.
signal levels_changed(levels: PackedFloat32Array, size: Vector2i, rect: Rect2)
## The water reached its target.
signal settled
## Once per build, as levels_changed, at the highest water the plates were flooded with.
signal high_water_marked(levels: PackedFloat32Array, size: Vector2i, rect: Rect2)

const Grid := preload("flow_grid.gd")
const Bake := preload("flow_bake.gd")
const Sheet := preload("flow_sheet.gd")
const Reach := preload("flow_reach.gd")
const Spray := preload("flow_spray.gd")
const Filaments := preload("textures/foam_filaments.png")
const Bubbles := preload("textures/foam_bubbles.png")
const Streaks := preload("textures/fall_streaks.png")
const WaterShader := preload("shaders/flow_water.gdshader")
const SheetShader := preload("shaders/flow_sheet.gdshader")
const FILL_S := 2.0
# The field goes on past a tile: the lip of its fall, and the foot, read it there.
const FIELD_MARGIN_M := 8.0

var reaches: Array = []
var rocks: Array[PackedVector3Array] = []
var bed: Callable
var domain := Rect2()
## The part of the domain to draw, whole when empty: a tile, its neighbours drawing the rest from their own domains. A tile
## is built once: it gives no levels, answers no sample() and keeps nothing it was built from.
var drawn := Rect2()
## Distance past which its spray is not drawn, 0 for none.
var spray_range_m := 0.0
## Draw order of the plates; the falls come right after them.
var render_priority := 0
## Side of a lattice cell, see flow_grid.gd.
var cell_m := Grid.CELL_M
var micro_normal: Texture2D
## Take a host's variants of the two shaders, see flow_look.gdshaderinc.
var water_shader: Shader = WaterShader
var sheet_shader: Shader = SheetShader
## (values: Variant) -> void: writes pace, level and discharge into the reaches.
var configure: Callable
var foam_gain := 1.0
## Grades between which a slope turns to rapids, zero for the usual ones.
var steep_slope := Vector2.ZERO
var absorption := Vector3(1.30, 0.48, 0.40)
## Per phase of the last build or retarget on the worker thread, and the longest main-thread hand over.
var phase_ms := {}
var main_ms := 0.0

var _grid := Grid.new()
var _water: ShaderMaterial
var _falling: ShaderMaterial
static var _pattern: Texture2D
var _plates: Array[MeshInstance3D] = []
var _falls: Array[MeshInstance3D] = []
var _spray: Node3D
var _thread: Thread
var _ready_once := false
var _progress := 1.0
var _from := {}
var _to := {}
var _wanted: Variant = null
var _new_rocks: Array[PackedVector3Array] = []


## `shape_values` floods the plates and should be the highest water the host expects.
func start(values: Variant, shape_values: Variant) -> void:
	assert(not reaches.is_empty() and bed.is_valid() and configure.is_valid() and micro_normal != null)
	if _pattern == null:
		_pattern = _noise()
	_water = _material(water_shader, render_priority)
	# After the water, which writes depth and reads the screen: a sheet drawn before it would be painted over.
	_falling = _material(sheet_shader, render_priority + 1)
	_grid.cell_m = cell_m
	_launch(_job.bind(values, shape_values, [], []))


func stop() -> void:
	if _thread != null:
		var result: Dictionary = _thread.wait_to_finish()
		result.spray.free()
		_thread = null
	_ready_once = false
	_wanted = null
	_new_rocks.clear()
	_plates.clear()
	_falls.clear()
	_spray = null
	for child in get_children():
		child.free()


func is_settled() -> bool:
	return _ready_once and _thread == null and _wanted == null and _new_rocks.is_empty() and _progress >= 1.0


func retarget(values: Variant) -> void:
	_wanted = values


func add_rock(rock: PackedVector3Array) -> void:
	_new_rocks.append(rock)


## Whether the plates are drawn; the falls always are.
func show_plates(shown: bool) -> void:
	for plate in _plates:
		plate.visible = shown


## The plates' material, then the falls', from start() on.
func materials() -> Array[ShaderMaterial]:
	return [_water, _falling]


func set_optics(water_absorption: Vector3) -> void:
	absorption = water_absorption
	for material: ShaderMaterial in [_water, _falling]:
		if material != null:
			material.set_shader_parameter("absorption", absorption)


## {height_m, velocity (Vector2), depth_m} of the water over a point, empty where there is none.
func sample(point: Vector2) -> Dictionary:
	if not _ready_once or drawn.has_area():
		return {}
	var cell: int = _grid.id_of(point)
	if cell < 0 or _to.field.owner[cell] == 0:
		return {}
	var index: int = _to.field.owner[cell] - 1
	var share := smoothstep(0.0, 1.0, _progress)
	var now: PackedFloat32Array = _to.field.data
	var before: PackedFloat32Array = _from.field.data
	var at := cell * 4
	var height: float = reaches[index].surface_at(point, _from.states[index].lerp(_to.states[index], share)) \
			+ lerpf(before[at + 3], now[at + 3], share)
	var depth: float = height - bed.call(point)
	if depth <= 0.0:
		return {}
	var velocity := Vector2(before[at], before[at + 1]).lerp(Vector2(now[at], now[at + 1]), share)
	return {height_m = height, velocity = velocity, depth_m = depth}


## Waits for the build under way and takes it at once.
func finish() -> void:
	if _thread != null:
		var result: Dictionary = _thread.wait_to_finish()
		_thread = null
		_take(result)


func _process(delta: float) -> void:
	if _progress < 1.0:
		_progress = minf(_progress + delta / FILL_S, 1.0)
		_pose()
		if _progress >= 1.0:
			settled.emit()
	if _thread != null:
		if _thread.is_alive():
			return
		var result: Dictionary = _thread.wait_to_finish()
		_thread = null
		var started := Time.get_ticks_usec()
		_take(result)
		main_ms = (Time.get_ticks_usec() - started) / 1000.0
	elif _ready_once and _progress >= 1.0 and (_wanted != null or not _new_rocks.is_empty()):
		var dropped := _new_rocks.duplicate()
		_new_rocks.clear()
		_launch(_job.bind(_wanted, null, dropped, _to.falls))
		_wanted = null


func _exit_tree() -> void:
	stop()


func _launch(job: Callable) -> void:
	_thread = Thread.new()
	_thread.start(job, Thread.PRIORITY_LOW)


func _solve(values: Variant) -> void:
	if values != null:
		configure.call(values)
		for reach in reaches:
			reach.solve(bed)


# Worker thread. `values` null keeps the discharge; `shape_values` asks for the first flood.
func _job(values: Variant, shape_values: Variant, dropped: Array, before: Array) -> Dictionary:
	var phases := {}
	var clock := [Time.get_ticks_usec()]
	var lap := func(phase: String) -> void:
		var now := Time.get_ticks_usec()
		phases[phase] = (now - clock[0]) / 1000.0
		clock[0] = now
	for rock: PackedVector3Array in dropped:
		rocks.append(rock)
	var flood := shape_values != null
	var high := Bake.new()
	var marking := -1
	if flood:
		_solve(shape_values)
		_grid.build(reaches, domain, bed, drawn)
		if not drawn.has_area():
			# The mark is laid beside the rest of the build, from the highest states, taken before the next solve.
			var shown := PackedVector3Array()
			for reach in reaches:
				shown.append(reach.state())
			var wet := _flowing(Sheet.falls(reaches, _grid.sheets, bed, [], []))
			marking = WorkerThreadPool.add_task(high.mark.bind(_grid, reaches, shown, wet))
	_solve(values)
	if _grid.outgrown(reaches):
		if marking >= 0:
			WorkerThreadPool.wait_for_task_completion(marking)
			lap.call("mark")
			marking = -1
		_grid.build(reaches, domain, bed, drawn)
		flood = true
	lap.call("flood")
	var falls := Sheet.falls(reaches, _grid.sheets, bed, before, rocks)
	lap.call("falls")
	var landings := []
	for fall: Dictionary in falls:
		for line: PackedVector2Array in fall.landing:
			landings.append([line, fall.direction, 0.05 + 0.10 * fall.strength,
					reaches.find(reaches[fall.reach].downstream) + 1, reaches[fall.reach].jet_m_s])
	# A fall belongs whole to one tile.
	if drawn.has_area():
		falls = falls.filter(func(fall: Dictionary) -> bool: return drawn.has_point(fall.at))
	var window := _grid.cells_of(drawn.grow(FIELD_MARGIN_M)) if drawn.has_area() else Rect2i(Vector2i.ZERO, _grid.size)
	var field := Bake.new()
	if steep_slope != Vector2.ZERO:
		field.steep_slope = steep_slope
	field.bake(_grid, reaches, rocks, landings, foam_gain, _flowing(falls), window, not drawn.has_area())
	var image: Image = _grid.image_of(field.data, window)
	if drawn.has_area():
		image.convert(Image.FORMAT_RGBAH)
	lap.call("field")
	var states := PackedVector3Array()
	for reach in reaches:
		states.append(reach.state())
	var spray := Node3D.new()
	Spray.build(spray, falls, bed, _pattern)
	lap.call("spray")
	if marking >= 0:
		WorkerThreadPool.wait_for_task_completion(marking)
		lap.call("mark")
	return {field = field, states = states, falls = falls, spray = spray, phases = phases, mark = high.levels,
			plates = _grid.sheets.map(func(sheet: Dictionary) -> ArrayMesh: return sheet.mesh) if flood else [],
			window = window, image = image}


# What a tile was built from is a hundred times what it draws with. The reaches' callables hold their host.
func _forget() -> void:
	_grid = null
	_to.field = null
	_to.image = null
	_to.falls = _to.falls.map(func(fall: Dictionary) -> Dictionary: return {reach = fall.reach, direction = fall.direction, drop_m = fall.drop_m})
	reaches = []
	rocks = []
	bed = Callable()


func _flowing(falls: Array) -> PackedVector3Array:
	var points := PackedVector3Array()
	for fall: Dictionary in falls:
		points.append_array(fall.flowing)
	return points


func _take(result: Dictionary) -> void:
	phase_ms = result.phases
	var texture := ImageTexture.create_from_image(result.image)
	result.texture = texture
	_from = _to if _ready_once else result
	_to = result
	_progress = 0.0 if _ready_once else 1.0
	for material: ShaderMaterial in [_water, _falling]:
		material.set_shader_parameter("flow_field_before", _from.texture)
		material.set_shader_parameter("flow_field", texture)
		material.set_shader_parameter("field_origin_m", _grid.origin + (Vector2(result.window.position) - Vector2(0.5, 0.5)) * _grid.cell_m)
		material.set_shader_parameter("field_size_m", Vector2(result.window.size) * _grid.cell_m)
	if not result.plates.is_empty():
		_assign(_plates, result.plates, _water)
	_assign(_falls, result.falls.map(func(fall: Dictionary) -> ArrayMesh: return fall.mesh), _falling)
	_swap_spray(result.spray)
	_pose()
	if not result.mark.is_empty():
		high_water_marked.emit(result.mark, _grid.size, _grid.rect())
	if drawn.has_area():
		_forget()
	else:
		levels_changed.emit(result.field.levels, _grid.size, _grid.rect())
	if not _ready_once:
		_ready_once = true
		built.emit()
		settled.emit()


# The plates and the sheets' first rows slide from the last levels to the new ones while the two fields blend.
func _pose() -> void:
	var share := smoothstep(0.0, 1.0, _progress)
	for material: ShaderMaterial in [_water, _falling]:
		material.set_shader_parameter("progress", share)
	for i in _plates.size():
		_plates[i].set_instance_shader_parameter("surface_state", _from.states[i].lerp(_to.states[i], share))
	for i in _to.falls.size():
		var reach: int = _to.falls[i].reach
		_falls[i].set_instance_shader_parameter("surface_state", _from.states[reach].lerp(_to.states[reach], share))
		var across := (_to.falls[i].direction as Vector2).orthogonal()
		_falls[i].set_instance_shader_parameter("sheet_shape", Vector3(across.x, across.y, _to.falls[i].drop_m))


func _assign(instances: Array[MeshInstance3D], meshes: Array, material: ShaderMaterial) -> void:
	while instances.size() < meshes.size():
		var instance := MeshInstance3D.new()
		instance.material_override = material
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(instance)
		instances.append(instance)
	for i in instances.size():
		instances[i].mesh = meshes[i] if i < meshes.size() else null


# Emitters that stay take the new landing in place, so their particles carry on.
func _swap_spray(next: Node3D) -> void:
	if _spray != null and _spray.get_child_count() == next.get_child_count():
		for i in next.get_child_count():
			var old: GPUParticles3D = _spray.get_child(i)
			var fresh: GPUParticles3D = next.get_child(i)
			old.amount = fresh.amount
			old.process_material = fresh.process_material
			old.visibility_aabb = fresh.visibility_aabb
		next.free()
		return
	if _spray != null:
		_spray.queue_free()
	_spray = next
	add_child(_spray)
	for emitter: GeometryInstance3D in _spray.get_children():
		emitter.visibility_range_end = spray_range_m


func _material(shader: Shader, priority: int) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = shader
	material.render_priority = priority
	var shown := drawn if drawn.has_area() else domain
	material.set_shader_parameter("domain_origin_m", shown.position)
	material.set_shader_parameter("domain_size_m", shown.size)
	material.set_shader_parameter("micro_normal", micro_normal)
	material.set_shader_parameter("foam_filaments", Filaments)
	material.set_shader_parameter("foam_bubbles", Bubbles)
	material.set_shader_parameter("fall_streaks", Streaks)
	material.set_shader_parameter("pattern", _pattern)
	material.set_shader_parameter("absorption", absorption)
	material.set_shader_parameter("drawdown_depths", Reach.DRAWDOWN_DEPTHS)
	material.set_shader_parameter("lip_depth_share", Reach.LIP_DEPTH_SHARE)
	return material


func _noise() -> Texture2D:
	var noise := FastNoiseLite.new()
	noise.seed = 71
	noise.frequency = 0.03
	noise.fractal_octaves = 3
	var image := noise.get_seamless_image(256, 256)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)
