class_name OceanIsland
extends Node3D
## Sandy island of the coast scenes: sea bed, terrain, rocks and their wet look.
## prepare() on the main thread, bake() on any thread, then finish() on the main thread; build() does all three.

const TERRAIN_DOMAIN_M := 140.0
const TERRAIN_SIZE := 281
## Footprint of the rocks in the sea bed, half a metre a cell.
const ROCK_DOMAIN_M := 220.0
const ROCK_SIZE := 441
const APRON_STEP_M := 4.0
const APRON_HALF_M := 240.0
const SHELF_RADIUS_M := 110.0
const SHELF_DEPTH_M := 24.0
const SHELF_BLEND_M := 6.0
const ISLAND_BEACH_SLOPE := 0.16
const SOLID_ROCK_WIDTH_M := 4.0
## Past this distance every profile has reached the offshore depth.
const LAND_RADIUS_M := 200.0
# A storm runs up to 3 m: the back beach keeps its top dry.
const BACK_BEACH_M := 3.0
const COLLISION_SIZE := 241
const ISLAND_RADIUS_M := Vector2(35.0, 25.0)
const CENTER_RISE_M := 0.65
const SHORE_RELIEF_M := 0.2
const SHORE_RELIEF_WIDTH_M := 13.0
const ISLAND_SHADER := preload("res://shaders/ocean/ocean_island.gdshader")
const ROCK_SHADER := preload("res://shaders/ocean/ocean_island_rock.gdshader")
const ROCK_WET_SHADER := preload("res://shaders/ocean/ocean_rock_wet.gdshader")
const BOULDER_ROCK := preload("res://resources/rocks/boulder_01/boulder_01_2k.gltf")
const DESERT_ROCK := preload("res://resources/rocks/namaqualand_boulder_03/namaqualand_boulder_03_2k.gltf")
# x, z, width m, yaw, tilt, buried share; beach and shallows.
const PEBBLES: Array[Array] = [
	[-24.0, 14.0, 1.7, 0.4, 0.25, 0.45], [-19.0, 18.5, 0.9, 2.1, -0.3, 0.4],
	[-8.0, 22.0, 1.2, 1.2, 0.35, 0.4],
	[6.0, 26.5, 2.6, 5.2, -0.2, 0.35], [15.0, 19.0, 1.0, 3.3, 0.3, 0.45],
	[27.0, 17.5, 2.0, 0.9, -0.25, 0.4], [37.0, 6.0, 1.5, 2.7, 0.2, 0.3],
	[-37.0, -3.0, 2.8, 1.8, -0.15, 0.3], [21.0, 11.0, 0.8, 4.6, 0.4, 0.5],
]

static var _shore_noise := _make_shore_noise()

var terrain_material: ShaderMaterial
var rock_wet_material: ShaderMaterial
var rock_materials: Array[ShaderMaterial] = []
var _rock_material_by_source := {}
var _built := false
var _solid_rock_width_m := SOLID_ROCK_WIDTH_M
var rocks_ready := Semaphore.new()
## Makes a bake() under way on another thread stop early: the island can then only be freed.
var cancelled := false
var _rock_heights := PackedFloat32Array()
var _rock_faces: Array[PackedVector3Array] = []
var _surfaces: Array[Array] = []
var _collision_heights := PackedFloat32Array()


func _ready() -> void:
	build()


func build() -> void:
	if _built:
		return
	prepare()
	bake()
	finish()


## Materials and rocks: the rocks join the sea bed at the start of bake(), then rocks_ready is posted.
func prepare() -> void:
	if terrain_material != null:
		return
	_rock_heights.resize(ROCK_SIZE * ROCK_SIZE)
	_rock_heights.fill(-1000.0)
	rock_wet_material = ShaderMaterial.new()
	rock_wet_material.shader = ROCK_WET_SHADER
	_build_terrain_material()
	_place_rocks()


## Mesh and collision data only: any thread.
func bake() -> void:
	_raster_rocks()
	rocks_ready.post()
	_bake_surfaces()
	if cancelled:
		return
	var at := OceanGround.axis(COLLISION_SIZE, 1.0, -(COLLISION_SIZE - 1) * 0.5)
	_collision_heights = land_heights(at, at)


func _raster_rocks() -> void:
	_rock_heights = OceanGround.kernel().raster_rocks(_rock_faces, _rock_heights, ROCK_SIZE, ROCK_DOMAIN_M)
	_rock_faces.clear()


func finish() -> void:
	if _built:
		return
	_built = true
	for index in _surfaces.size():
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surfaces[index])
		var terrain := MeshInstance3D.new()
		terrain.name = "IslandTerrain%d" % index
		terrain.mesh = mesh
		terrain.material_override = terrain_material
		add_child(terrain)
	_surfaces.clear()
	var ground := HeightMapShape3D.new()
	ground.map_width = COLLISION_SIZE
	ground.map_depth = COLLISION_SIZE
	ground.map_data = _collision_heights
	var collider := CollisionShape3D.new()
	collider.shape = ground
	var body := StaticBody3D.new()
	body.add_child(collider)
	add_child(body)


func _place_rocks() -> void:
	_add_rock(BOULDER_ROCK, "CentralRock", Vector2(-3.5, -3.0), 25.0, 0.38, -0.5503)
	_add_rock(BOULDER_ROCK, "CentralBoulder", Vector2(9.0, -2.0), 11.0, -0.6, 1.4066)
	for index in range(6):
		var angle := deg_to_rad(-146.0 + index * 22.0)
		var point := Vector2(cos(angle) * 31.0, sin(angle) * 22.0)
		_add_rock(DESERT_ROCK if index % 2 == 1 else BOULDER_ROCK, "RockyCoast%d" % index, point,
			11.5 + 2.5 * sin(float(index) * 2.7), -angle + 0.5 + sin(float(index) * 4.1), -1.0,
			Vector3(1.0 + 0.2 * sin(float(index) * 1.9), 0.8 + 0.35 * absf(sin(float(index) * 3.3)),
				1.0 - 0.15 * sin(float(index) * 2.2)), 0.12 * sin(float(index) * 5.1))
	# Stands clear of the highest run-up: a rock the surf breaks on, not one it hides.
	var shore_point := Vector2(-33.0, 9.0)
	_add_rock(BOULDER_ROCK, "ShoreBoulder", shore_point, 4.2, 4.0,
		_height_at(shore_point) - 0.35, Vector3(1.0, 1.15, 0.9), 0.1)
	for index in range(PEBBLES.size()):
		var pebble := PEBBLES[index]
		var point := Vector2(pebble[0], pebble[1])
		var squash := Vector3(1.0, 0.65 + 0.2 * sin(float(index) * 2.4), 0.75 + 0.2 * sin(float(index) * 1.3))
		_add_rock(DESERT_ROCK if index % 3 == 0 else BOULDER_ROCK, "Pebble%d" % index, point, pebble[2] * 1.35, pebble[3],
			_height_at(point) - pebble[2] * squash.y * pebble[5] * 0.25,
			squash, pebble[4])


## The textures ocean_water.gdshaderinc reads.
func bind_water(state: Texture2D, shape: Texture2D, cover: Texture2D, window: Vector4,
		far_bed: Texture2D, far_domain_m: float) -> void:
	for material: ShaderMaterial in [terrain_material, rock_wet_material]:
		material.set_shader_parameter("water_state", state)
		material.set_shader_parameter("water_shape", shape)
		material.set_shader_parameter("water_cover", cover)
		material.set_shader_parameter("water_window", window)
		material.set_shader_parameter("water_far_bed", far_bed)
		material.set_shader_parameter("water_far_domain_m", far_domain_m)


func sample_bed(world: Vector2, footprint_radius_m: float = 0.25) -> float:
	return bed_grid(footprint_radius_m).call(PackedFloat32Array([world.x]), PackedFloat32Array([world.y]))[0]


## The bare land as a ground of OceanGround; a node's position is read here, on the main thread.
func land_grid() -> Callable:
	var offset := position
	return func(xs: PackedFloat32Array, zs: PackedFloat32Array) -> PackedFloat32Array:
		return _lifted(land_heights(_moved(xs, offset.x), _moved(zs, offset.z)), offset.y)


## The land with the rocks that reach within `footprint_m` of each place.
func bed_grid(footprint_m: float) -> Callable:
	prepare()
	var offset := position
	return func(xs: PackedFloat32Array, zs: PackedFloat32Array) -> PackedFloat32Array:
		xs = _moved(xs, offset.x)
		zs = _moved(zs, offset.z)
		return _lifted(over_rocks(land_heights(xs, zs), xs, zs, footprint_m), offset.y)


static func _moved(values: PackedFloat32Array, offset_m: float) -> PackedFloat32Array:
	if offset_m == 0.0:
		return values
	var moved := PackedFloat32Array()
	for value in values:
		moved.append(value - offset_m)
	return moved


static func _lifted(heights: PackedFloat32Array, offset_m: float) -> PackedFloat32Array:
	if offset_m != 0.0:
		for index in heights.size():
			heights[index] += offset_m
	return heights


## What OceanCoastKernels has to know of this land; its shape is there.
func _settings() -> Dictionary:
	return {
		coast = OceanSceneConfig.Coast.ROCKY_ISLAND, noise = _shore_noise, headlands = [],
		relief_m = SHORE_RELIEF_M, relief_width_m = SHORE_RELIEF_WIDTH_M,
		beach_slope = 0.0, face_m = 0.0, terrace_slope = 0.0, terrace_m = 0.0, outer_slope = 0.0, deep_m = 0.0,
		meeting_m = 0.0, cliff_slope = 0.0, cliff_reach_m = 0.0, cove_curve_m = 0.0,
		cove_center_m = Vector2.ZERO, cove_half_m = Vector2.ZERO,
		island_radius_m = ISLAND_RADIUS_M, island_slope = ISLAND_BEACH_SLOPE, back_beach_m = BACK_BEACH_M,
		shelf_radius_m = SHELF_RADIUS_M, shelf_depth_m = SHELF_DEPTH_M, shelf_blend_m = SHELF_BLEND_M,
		center_rise_m = CENTER_RISE_M, land_radius_m = LAND_RADIUS_M,
		dean_a = OceanCoastProfile.DEAN_A, shore_slope = OceanCoastProfile.SHORE_SLOPE,
		deepen_from_m = OceanCoastProfile.DEEPEN_FROM_M, deepen_slope = OceanCoastProfile.DEEPEN_SLOPE,
		deepen_round_m = OceanCoastProfile.DEEPEN_ROUND_M, max_depth_m = OceanCoastProfile.MAX_DEPTH_M,
	}


## Heights of the bare land and of the bed around it.
func land_heights(xs: PackedFloat32Array, zs: PackedFloat32Array) -> PackedFloat32Array:
	return OceanGround.kernel().heights(_settings(), xs, zs)


func over_rocks(land: PackedFloat32Array, xs: PackedFloat32Array, zs: PackedFloat32Array, footprint_m: float) -> PackedFloat32Array:
	return OceanGround.kernel().over_rocks(land, _rock_heights, ROCK_SIZE, ROCK_DOMAIN_M, xs, zs, footprint_m)


func _height_at(point: Vector2) -> float:
	return OceanGround.kernel().height_at(_settings(), point)


static func _make_shore_noise() -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.frequency = 1.0
	noise.fractal_octaves = 3
	return noise


func _build_terrain_material() -> void:
	terrain_material = ShaderMaterial.new()
	terrain_material.shader = ISLAND_SHADER
	if ResourceLoader.exists("res://resources/ocean/island_sand.png"):
		terrain_material.set_shader_parameter("sand_albedo",
			load("res://resources/ocean/island_sand.png"))
	terrain_material.set_shader_parameter("rock_albedo",
		load("res://resources/rocks/rock_face_02/textures/rock_face_02_diff_2k.jpg"))


func _bake_surfaces() -> void:
	_surfaces.append(_relief_surface(TERRAIN_SIZE, TERRAIN_DOMAIN_M / float(TERRAIN_SIZE - 1),
		TERRAIN_DOMAIN_M * 0.5, 0.25, -1.0, -1.0))
	if cancelled:
		return
	# Coarse seabed out past the shelf, so clear water never shows a mesh edge. It
	# tucks under the fine terrain to hide the resolution seam.
	_surfaces.append(_relief_surface(int(APRON_HALF_M * 2.0 / APRON_STEP_M) + 1, APRON_STEP_M, APRON_HALF_M, 1.0,
		TERRAIN_DOMAIN_M * 0.5, TERRAIN_DOMAIN_M * 0.5 - APRON_STEP_M))


## A square of `size` vertices a side from -half_m, its slopes read reach_m either way: lowered within under_m,
## left open within hole_m.
func _relief_surface(size: int, step_m: float, half_m: float, reach_m: float, under_m: float, hole_m: float) -> Array:
	return _surface.callv(OceanGround.kernel().relief_surface(_settings(), size, step_m, half_m, reach_m, under_m, hole_m))


static func _surface(vertices: PackedVector3Array, normals: PackedVector3Array, colors: PackedColorArray,
		indices: PackedInt32Array) -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	return arrays


func _add_rock(scene: PackedScene, rock_name: String, point: Vector2,
		width_m: float, yaw: float, base_m: float, stretch := Vector3.ONE, tilt := 0.0) -> void:
	var rock := scene.instantiate() as Node3D
	rock.name = rock_name
	var meshes: Array[Dictionary] = []
	_collect_meshes(rock, Transform3D.IDENTITY, meshes)
	var bounds := AABB()
	for index in range(meshes.size()):
		var entry: Dictionary = meshes[index]
		var mesh_bounds: AABB = entry.transform * entry.mesh.get_aabb()
		bounds = mesh_bounds if index == 0 else bounds.merge(mesh_bounds)
	var scale_factor := width_m / maxf(bounds.size.x, bounds.size.z)
	var center := bounds.get_center()
	var basis := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, tilt) * Basis.from_scale(stretch * scale_factor)
	var offset := basis * Vector3(center.x, bounds.position.y, center.z)
	rock.transform = Transform3D(basis, Vector3(point.x, base_m, point.y) - offset)
	add_child(rock)
	for entry in meshes:
		var mesh_instance: MeshInstance3D = entry.node
		mesh_instance.material_override = _rock_material(entry.mesh)
		mesh_instance.material_overlay = rock_wet_material
		# Pebbles are scenery: no collider, no footprint in the sea bed.
		if width_m < _solid_rock_width_m:
			continue
		var mesh_transform: Transform3D = rock.transform * entry.transform
		var faces: PackedVector3Array = entry.mesh.get_faces()
		faces = mesh_transform * faces
		_add_collision(faces)
		_rock_faces.append(faces)


func _rock_material(mesh: Mesh) -> ShaderMaterial:
	var source := mesh.surface_get_material(0) as BaseMaterial3D
	if source == null:
		return null
	if not _rock_material_by_source.has(source):
		var material := ShaderMaterial.new()
		material.shader = ROCK_SHADER
		material.set_shader_parameter("albedo_map", source.albedo_texture)
		material.set_shader_parameter("normal_map", source.normal_texture)
		material.set_shader_parameter("roughness_map", source.roughness_texture)
		_rock_material_by_source[source] = material
		rock_materials.append(material)
	return _rock_material_by_source[source]


## Jolt rejects stretched bodies, so the collider takes world-space faces.
func _add_collision(faces: PackedVector3Array) -> void:
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var collider := CollisionShape3D.new()
	collider.shape = shape
	var body := StaticBody3D.new()
	body.add_child(collider)
	add_child(body)


func _collect_meshes(node: Node3D, parent_transform: Transform3D,
		meshes: Array[Dictionary]) -> void:
	var node_transform := parent_transform * node.transform
	if node is MeshInstance3D and node.mesh != null:
		meshes.append({"node": node, "mesh": node.mesh, "transform": node_transform})
	for child in node.get_children():
		if child is Node3D:
			_collect_meshes(child, node_transform, meshes)
