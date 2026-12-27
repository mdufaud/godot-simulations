class_name OceanCoastStage
extends Node3D
## The coast on show: its land, its drawn waves and their white water. The next one is computed on
## threads while the present scene keeps running: begin(), then poll() until true, then swap() or discard().
## cancel() cuts the wait short; what it leaves can only be discarded.

const FAR_BED_DOMAIN_M := 1024.0
const FAR_BED_SIZE := 512

var island: OceanIsland
var drawn: OceanDrawnWaves
var whitewater: OceanWhitewater
var far_bed := PackedFloat32Array()
var far_bed_texture: ImageTexture
## Bed of the simulated ring, at the quality tier it was sampled for.
var shore_bed := PackedFloat32Array()
## The same cells without the rocks.
var shore_land := PackedFloat32Array()
var shore_bed_tier := -1
var _kind := OceanSceneConfig.Coast.NONE
## The land on show when only the sea changes.
var _next_island: OceanIsland
var _next_kind := OceanSceneConfig.Coast.NONE
var _next_drawn: OceanDrawnWaves
var _next_far_bed := PackedFloat32Array()
var _next_shore_bed := PackedFloat32Array()
var _next_shore_land := PackedFloat32Array()
var _next_shore_bed_tier := -1
var _threads: Array[Thread] = []


static func shore_footprint_m(config: OceanCoastalConfig, tier: int) -> float:
	return config.domain_m / float(config.resolution_cells(tier)) * 0.5


static func shore_bed_of(ground: Callable, config: OceanCoastalConfig, tier: int) -> PackedFloat32Array:
	return OceanShoreSolver.bed_from(ground, config.resolution_cells(tier), config.domain_m,
		-OceanShoreSolver.RING_DEPTH_M)


func begin(scene: OceanSceneConfig, surf: OceanSurfConfig, tier: int) -> void:
	assert(_threads.is_empty(), "a coast is already being computed")
	_next_kind = scene.coast
	_next_drawn = OceanDrawnWaves.new()
	_next_drawn.config = surf
	if _kind == scene.coast and shore_bed_tier == tier:
		_next_island = island
		_start([_bake_waves.bind(_cancellable(island.land_grid()), _cancellable(island.bed_grid(0.25)))])
		return
	_next_island = scene.create_coast()
	_next_island.name = "Island"
	_next_island.prepare()
	var land := _next_island.land_grid()
	var solid := _next_island.bed_grid(0.25)
	var shore := OceanCoastalConfig.new()
	shore.use_sim_surface()
	_next_shore_bed_tier = tier
	var ring := _next_island.bed_grid(shore_footprint_m(shore, tier))
	_start([_next_island.bake,
			_bake_waves.bind(_cancellable(land), _cancellable(solid)),
			_bake_far_bed.bind(_cancellable(land)),
			_bake_shore_bed.bind(_cancellable(ring), _cancellable(land), shore, tier)])


func _start(jobs: Array[Callable]) -> void:
	for work in jobs:
		var thread := Thread.new()
		thread.start(work)
		_threads.append(thread)


func busy() -> bool:
	return not _threads.is_empty()


func poll() -> bool:
	return busy() and _threads.all(func(thread: Thread) -> bool: return not thread.is_alive())


## Waves of the coast being computed, null once it is cancelled.
func next_surf() -> OceanSurfConfig:
	return null if _next_drawn.cancelled else _next_drawn.config


func cancel() -> void:
	if _next_drawn != null:
		_next_drawn.cancelled = true
	if _next_island != island and _next_island != null:
		_next_island.cancelled = true


func discard() -> void:
	cancel()
	_join()
	if _next_island != island and _next_island != null:
		_next_island.free()
	_next_island = null
	_next_drawn = null
	_next_far_bed = PackedFloat32Array()
	_next_shore_bed = PackedFloat32Array()
	_next_shore_land = PackedFloat32Array()


func swap() -> void:
	_join()
	var before := drawn
	if _next_island != island:
		clear()
		island = _next_island
		far_bed = _next_far_bed
		shore_bed = _next_shore_bed
		shore_land = _next_shore_land
		shore_bed_tier = _next_shore_bed_tier
		island.finish()
		add_child(island)
		far_bed_texture = ImageTexture.create_from_image(Image.create_from_data(FAR_BED_SIZE, FAR_BED_SIZE,
			false, Image.FORMAT_RF, far_bed.to_byte_array()))
	elif whitewater != null:
		whitewater.queue_free()
	_kind = _next_kind
	drawn = _next_drawn
	_next_shore_bed = PackedFloat32Array()
	_next_shore_land = PackedFloat32Array()
	_next_island = null
	_next_drawn = null
	drawn.upload(before)
	whitewater = OceanWhitewater.new()
	add_child(whitewater)
	whitewater.build(drawn)


func clear() -> void:
	if island != null and _next_island == island:
		# Threads still read this land: discard() frees it once they are done.
		remove_child(island)
		island = null
		cancel()
	for node: Node3D in [island, whitewater]:
		if node != null:
			node.queue_free()
	island = null
	_kind = OceanSceneConfig.Coast.NONE
	whitewater = null
	drawn = null
	far_bed_texture = null
	shore_bed = PackedFloat32Array()
	shore_land = PackedFloat32Array()
	shore_bed_tier = -1


## Past cancel() a ground costs nothing.
func _cancellable(ground: Callable) -> Callable:
	var waves := _next_drawn
	return func(xs: PackedFloat32Array, zs: PackedFloat32Array) -> PackedFloat32Array:
		if not waves.cancelled:
			return ground.call(xs, zs)
		var nothing := PackedFloat32Array()
		nothing.resize(xs.size() * zs.size())
		return nothing


func _bake_shore_bed(ground: Callable, land: Callable, config: OceanCoastalConfig, tier: int) -> void:
	_next_shore_land = shore_bed_of(land, config, tier)
	_wait_for_rocks()
	_next_shore_bed = shore_bed_of(ground, config, tier)


## The island posts once; each waiter hands it on.
func _wait_for_rocks() -> void:
	_next_island.rocks_ready.wait()
	_next_island.rocks_ready.post()


func _bake_waves(land: Callable, solid: Callable) -> void:
	_wait_for_rocks()
	_next_drawn.bake(land, solid)


func _bake_far_bed(land: Callable) -> void:
	_next_far_bed = OceanShoreSolver.bed_from(land, FAR_BED_SIZE, FAR_BED_DOMAIN_M, -OceanShoreSolver.RING_DEPTH_M)


func _join() -> void:
	for thread in _threads:
		thread.wait_to_finish()
	_threads.clear()


func _exit_tree() -> void:
	discard()
