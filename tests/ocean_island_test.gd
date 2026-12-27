extends "res://tests/test_case.gd"
## Runtime contract of the ocean demo's coast scenes: boot, water, queries, crates, scene and quality changes.

const TextureReadback := preload("res://scripts/core/texture_readback.gd")
const Island := preload("res://scripts/demos/ocean/ocean_island.gd")
const Coast := OceanSceneConfig.Coast
const STEP_S := 1.0 / 30.0
const STEPS_PER_FRAME := 8
const SETTLE_S := 4.0
const DRY_GROUND_M := 1.2
const LOAD_TIMEOUT_MS := 45000
const STORE_ID := "ocean_island_test"
const FREE_TIMEOUT_MS := 1000
const COAST_PATH := "res://scripts/demos/ocean/ocean_coast.gd"
# Every coast ends inside the 256 m of simulated water, less its absorbing rim.
const FAR_LAND_M := 118
const FAR_LAND_DEPTH_M := -1.0
const LAND_REACH_M := 120
const LAND_STRIDE_M := 2
const LAND_STEP_M := 0.1
const SHORE_HEIGHT_M := 0.3
const LOBE_HALF_WINDOW_M := 12
const MIN_LOBE_DEVIATION_M := 0.25

var _demo


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_check_rock_sampling()
	_check_coast_land(load(COAST_PATH))
	var manager := root.get_node("GameManager")
	var old_tier: int = manager.get_setting("ocean_quality_profile", 2)
	var old_scene: int = manager.get_setting("ocean_scene_mode", 0)
	manager.set_setting("ocean_quality_profile", 0)
	manager.set_setting("ocean_scene_mode", 1)
	await _check_relaunch()
	_demo = load("res://scenes/ocean_demo.tscn").instantiate()
	root.add_child(_demo)
	if await _wait_scene(1):
		_check(is_equal_approx(_demo.solver.water_depth, 80.0), "the offshore spectrum depth moved")
		await _check_crate()
		for index in range(1, _demo.SCENES.size()):
			if _demo.SCENES[index].coast == Coast.NONE:
				await _check_ride(index)
			else:
				await _check_coast(index)
		await _check_switching()
		await _check_pending_loads()
		await _check_quality()
	await _check_leaving_during_load()
	await RenderingServer.frame_post_draw
	manager.set_setting("ocean_quality_profile", old_tier)
	manager.set_setting("ocean_scene_mode", old_scene)
	_finish("ocean_island")


func _check_coast_land(script: GDScript) -> void:
	for kind: String in OceanCoast.Kind:
		var coast: Node3D = script.new(OceanCoast.Kind[kind])
		var land := Callable(coast, "_height_at")
		var worst := 0.0
		for i in range(-LAND_REACH_M, LAND_REACH_M + 1, LAND_STRIDE_M):
			for j in range(-LAND_REACH_M, LAND_REACH_M, LAND_STRIDE_M):
				worst = maxf(worst, _land_step(land, Vector2(j, i), Vector2(j + LAND_STRIDE_M, i)))
				worst = maxf(worst, _land_step(land, Vector2(i, j), Vector2(i, j + LAND_STRIDE_M)))
		var highest_rim := -INF
		for side in range(-FAR_LAND_M, FAR_LAND_M + 1, 2):
			for at: Vector2 in [Vector2(-FAR_LAND_M, side), Vector2(FAR_LAND_M, side), Vector2(side, -FAR_LAND_M), Vector2(side, FAR_LAND_M)]:
				highest_rim = maxf(highest_rim, land.call(at))
		_check(highest_rim < FAR_LAND_DEPTH_M, "%s: ground at %.2f m on the rim of the simulated water" % [kind, highest_rim])
		print("land %s: worst step %.3f m" % [kind, worst])
		_check(worst < LAND_STEP_M, "%s: the bare land has a step of %.3f m" % [kind, worst])
		if kind == "COVE":
			_check_lobes(land)
		coast.free()


## Halves towards the larger change down to 2 cm: a step keeps its height, a slope fades.
static func _land_step(land: Callable, from: Vector2, to: Vector2) -> float:
	var low: float = land.call(from)
	var high: float = land.call(to)
	while from.distance_to(to) > 0.021:
		var middle := (from + to) * 0.5
		var height: float = land.call(middle)
		if absf(height - low) > absf(high - height):
			to = middle
			high = height
		else:
			from = middle
			low = height
	return absf(high - low)


func _check_lobes(land: Callable) -> void:
	var shore := PackedFloat32Array()
	for z in range(-26 - LOBE_HALF_WINDOW_M, 27 + LOBE_HALF_WINDOW_M):
		var x := 15.0
		while x < 60.0 and land.call(Vector2(x + 0.25, z)) < SHORE_HEIGHT_M:
			x += 0.25
		shore.append(x + 0.25 * inverse_lerp(land.call(Vector2(x, z)), land.call(Vector2(x + 0.25, z)), SHORE_HEIGHT_M))
	var squares := 0.0
	var count := shore.size() - 2 * LOBE_HALF_WINDOW_M
	for index in range(LOBE_HALF_WINDOW_M, LOBE_HALF_WINDOW_M + count):
		var mean := 0.0
		for side in range(-LOBE_HALF_WINDOW_M, LOBE_HALF_WINDOW_M + 1):
			mean += shore[index + side]
		squares += pow(shore[index] - mean / (2 * LOBE_HALF_WINDOW_M + 1), 2.0)
	var deviation := sqrt(squares / count)
	print("land COVE: shore line deviation %.3f m" % deviation)
	_check(deviation >= MIN_LOBE_DEVIATION_M, "Beach Cove: the shore line is straight (%.3f m)" % deviation)


func _check_rock_sampling() -> void:
	var island := Island.new()
	_check(absf(island._height_at(Vector2.ZERO) - Island.BACK_BEACH_M - Island.CENTER_RISE_M) < 0.1
		and is_equal_approx(island._height_at(Vector2(Island.LAND_RADIUS_M, 0.0)), -OceanCoastProfile.MAX_DEPTH_M),
		"island elevation changed the beach/boundary or did not raise the center")
	island.prepare()
	island._rock_heights.fill(-1000.0)
	var x := Island.ROCK_SIZE / 2
	var z := Island.ROCK_SIZE / 2
	island._rock_heights[z * Island.ROCK_SIZE + x] = 4.0
	var grid_step := Island.ROCK_DOMAIN_M / float(Island.ROCK_SIZE - 1)
	var rock_point := Vector2(float(x), float(z)) * grid_step \
		- Vector2.ONE * Island.ROCK_DOMAIN_M * 0.5
	_check(is_equal_approx(_rock_over(island, rock_point + Vector2(0.2, 0.0), 0.25), 4.0),
		"sentinel samples diluted a nearby valid rock height")
	_check(is_equal_approx(_rock_over(island, rock_point, 0.5), 4.0),
		"coast-cell rock footprint missed a rasterized rock height")
	_check(_rock_over(island, rock_point + Vector2(0.76, 0.0), 0.5) == -1000.0,
		"coast-cell rock footprint widened beyond its local footprint")
	island.position = Vector3(12.0, 2.0, -4.0)
	_check(is_equal_approx(island.sample_bed(rock_point + Vector2(12.0, -4.0)), 6.0),
		"translated island bathymetry did not preserve the rock footprint and elevation")
	island.free()


static func _rock_over(island: OceanIsland, at: Vector2, footprint_m: float) -> float:
	return island.over_rocks(PackedFloat32Array([-1000.0]), PackedFloat32Array([at.x]), PackedFloat32Array([at.y]), footprint_m)[0]


func _wait_scene(index: int) -> bool:
	var deadline := Time.get_ticks_msec() + LOAD_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if _demo.current_scene_index == index and _demo.solver.initialized and _demo.texture_bound \
				and not _demo.scene_loading():
			var coastal: bool = _demo.SCENES[index].coast != Coast.NONE
			_check(_demo.solver.shore_enabled == coastal and (_demo.coast.island != null) == coastal
				and (_demo.solver.shore_solver.drawn != null) == coastal,
				"scene %d is on show without its own coast" % index)
			return true
	_check(false, "scene %d never came on show" % index)
	return false


## Stored sea and sliders win over the scene's own at launch; on a coast the wind stays along the waves.
func _check_relaunch() -> void:
	var settings := root.get_node("UserSettings")
	# On the slider steps, as the menu stores them.
	var wind_m_s := 0.5 + 48.0 * 0.345
	var wind_rad := 32.0 * TAU / 100.0
	settings.clear_sim(STORE_ID)
	settings.set_sim_value(STORE_ID, "Sea state/Preset", 3)
	settings.set_sim_value(STORE_ID, "Sea state/Wind speed (m/s)", wind_m_s)
	settings.set_sim_value(STORE_ID, "Sea state/Wind direction", wind_rad)
	settings.set_sim_value(STORE_ID, "Swell and current/Swell period (s)", 27.0)
	_demo = load("res://scenes/ocean_demo.tscn").instantiate()
	_demo.get_node("UI/SimMenu").persist_id = STORE_ID
	root.add_child(_demo)
	if await _wait_scene(1):
		await process_frame
		var menu: OceanMenu = _demo._menu_builder
		_check(_demo.current_preset_index == 3 and menu._preset_option.selected == 3
			and _demo.coast.drawn.config == _demo.PRESETS[3].surf, "relaunch lost the stored sea preset")
		_check(is_equal_approx(_demo.solver.wind_speed, wind_m_s), "relaunch lost a stored slider")
		_check(is_zero_approx(_demo.solver.wind_direction) and is_zero_approx(menu._wind_direction.value)
			and _demo.solver.swell_period_s < 26.0 and not menu._swell_period.editable
			and not menu._wind_direction.editable, "a coast took a stored wind direction or swell")
		_check(is_equal_approx(float(settings.get_sim_value(STORE_ID, "Sea state/Wind direction", 0.0)), wind_rad),
			"a coast overwrote the stored open-sea wind direction")
		_demo.set_scene_mode(0, false)
		await _wait_scene(0)
		_check(menu._swell_period.editable and menu._wind_direction.editable
			and is_equal_approx(_demo.solver.wind_direction, wind_rad), "the open sea did not get its sliders back")
	_demo.queue_free()
	await process_frame
	await RenderingServer.frame_post_draw
	settings.clear_sim(STORE_ID)


func _check_pending_loads() -> void:
	var drawn: OceanDrawnWaves = _demo.coast.drawn
	var own: int = _demo.current_preset_index
	var other := -1
	for index in _demo.PRESETS.size():
		if _demo.PRESETS[index].surf != drawn.config:
			other = index
			break
	_check(other >= 0, "no preset with another surf")
	_demo.apply_preset(other)
	_check(_demo.scene_loading(), "another surf did not load a coast")
	_demo.apply_preset(own)
	_check(not _demo.scene_loading() and _demo._menu_builder._loading_label.text.is_empty(),
		"going back to the preset on show did not drop the load")
	for frame in 5:
		await process_frame
	_check(_demo.coast.drawn == drawn, "going back to the preset on show recomputed the coast")

	_demo.clear_crates()
	_demo.throw_crate()
	await physics_frame
	var crate: RigidBody3D = _demo._crates[0]
	crate.linear_velocity = Vector3.ZERO
	crate.angular_velocity = Vector3.ZERO
	crate.global_position = Vector3(-70.0, 0.5, 0.0)
	for frame in 120:
		await physics_frame
	_demo.apply_preset(other)
	await _wait_scene(2)
	var kept: bool = is_instance_valid(crate) and _demo._crates.has(crate)
	_check(kept, "a coast reloaded for another preset lost its crate")
	if kept:
		var low := INF
		var high := -INF
		for frame in 240:
			await physics_frame
			low = minf(low, crate.global_position.y)
			high = maxf(high, crate.global_position.y)
		_check(not crate.freeze and low > -2.5 and high < 5.0, "a kept crate fell through or shot up: %.2f %.2f" % [low, high])
		print("OCEAN COAST kept crate y %.2f..%.2f" % [low, high])
	_demo.apply_preset(own)
	await _wait_scene(2)

	# Out to the open sea while a new sea is computed over the land on show.
	_demo.apply_preset(other)
	_check(_demo.coast.busy(), "the sea was not being computed")
	_demo.set_scene_mode(0)
	await _wait_scene(0)
	_demo.set_scene_mode(2)
	await _wait_scene(2)

	_demo.set_scene_mode(3)
	_check(_demo.scene_loading(), "scene 3 was not loading")
	_demo.reset_scene()
	_check(_demo._crates.is_empty(), "Reset kept the crates")
	for frame in 30:
		await process_frame
	await _wait_scene(2)
	_check(_demo._wanted_scene_index == 2 and _demo._menu_builder._scene_option.selected == 2
		and int(root.get_node("GameManager").get_setting("ocean_scene_mode", -1)) == 2,
		"Reset during a load did not drop the pending scene")


func _check_leaving_during_load() -> void:
	_demo.set_process(false)
	_demo.coast.discard()
	_demo._coast_due = false
	_demo.set_scene_mode(1, false)
	await process_frame
	_check(_demo.coast.busy(), "no load under way when leaving")
	var start := Time.get_ticks_msec()
	_demo.queue_free()
	await process_frame
	var took := Time.get_ticks_msec() - start
	_check(took < FREE_TIMEOUT_MS, "leaving during a load took %d ms" % took)
	print("OCEAN COAST freed during a load in %d ms" % took)


func _step(seconds: float) -> void:
	for frame in int(seconds / STEP_S):
		_demo._sim_time += STEP_S
		_demo.solver.sim_time = _demo._sim_time
		RenderingServer.call_on_render_thread(_demo.solver.step_render.bind(STEP_S, _demo._sim_time, Vector2.ZERO))
		if frame % STEPS_PER_FRAME == STEPS_PER_FRAME - 1:
			await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw


func _query(points: PackedVector2Array) -> PackedVector4Array:
	var id: int = _demo.solver.submit_queries(points)
	RenderingServer.call_on_render_thread(_demo.solver.query_render)
	for frame in 120:
		await process_frame
		var batch: OceanQueryBatch = _demo.solver.take_query_batch()
		if batch != null and batch.id == id:
			return batch.results
	_check(false, "coast query was not returned")
	return PackedVector4Array()


## A camera that rides the sea stays over it, whatever the waves.
func _check_ride(index: int) -> void:
	var scene: OceanSceneConfig = _demo.SCENES[index]
	_demo.set_scene_mode(index, false)
	if not await _wait_scene(index):
		return
	_check(_demo.PRESETS[_demo.current_preset_index] == scene.sea_preset
		and _demo.LOOKS[_demo.current_look_index] == scene.look, "%s did not get its own sea and look" % scene.display_name)
	var lowest := INF
	var highest := -INF
	var nearest := INF
	_demo.set_capture_fixed_delta(1.0 / 30.0)
	# Two periods of the longest swell: less can miss its crest or its trough.
	for frame in 900:
		await process_frame
		if frame > 60 and _demo._camera_water_valid:
			lowest = minf(lowest, _demo._camera_water.x)
			highest = maxf(highest, _demo._camera_water.x)
			nearest = minf(nearest, root.get_camera_3d().global_position.y - _demo._camera_water.x)
	_demo.set_capture_fixed_delta(0.0)
	print("OCEAN ISLAND ride %s water %.1f..%.1f m, camera at least %.1f m over it" % [
		scene.display_name, lowest, highest, nearest])
	_check(not scene.camera_rides_water or nearest > 0.0, "%s: the camera went under water" % scene.display_name)
	_check(highest - lowest > scene.sea_preset.swell_height_m * 0.5, "%s: the sea is flat" % scene.display_name)


func _check_coast(index: int) -> void:
	var scene: OceanSceneConfig = _demo.SCENES[index]
	_demo.set_scene_mode(index, false)
	if not await _wait_scene(index):
		return
	_check(_demo.PRESETS[_demo.current_preset_index] == scene.sea_preset
		and _demo.LOOKS[_demo.current_look_index] == scene.look
		and _demo.orbit_cam.target.is_equal_approx(scene.camera_target)
		and is_equal_approx(_demo.orbit_cam.distance, scene.camera_distance_m),
		"%s did not get its own sea, look and framing" % scene.display_name)
	_demo.set_process(false)
	_demo.set_physics_process(false)
	await _step(SETTLE_S)
	var shore: OceanShoreSolver = _demo.solver.shore_solver
	var size := shore.grid_size
	var tallest := 3.0 * shore.drawn.config.height_m
	var state := await _read(shore.get_water_state_rid(), size)
	var shape := await _read(shore.get_water_shape_rid(), size)
	if state.is_empty() or shape.is_empty():
		return
	var broken := 0
	var highest := 0.0
	var dry := PackedVector2Array()
	var deep := PackedVector2Array()
	var deepest := 0.0
	for cell in size * size:
		deepest = minf(deepest, shape[cell * 4 + 3])
	for cell in size * size:
		var at := cell * 4
		var bed := shape[at + 3]
		if not is_finite(state[at]) or not is_finite(state[at + 3]) or state[at + 3] < 0.0:
			broken += 1
		if state[at + 3] > 0.05:
			highest = maxf(highest, state[at] - maxf(bed, 0.0))
		var world := (Vector2(cell % size, cell / size) + Vector2(0.5, 0.5)) * (shore.config.domain_m / size) \
			- Vector2.ONE * shore.config.domain_m * 0.5
		if bed > DRY_GROUND_M and cell % 7 == 0 and _dry_around(state, cell, size):
			dry.append(world)
		elif bed < 0.7 * deepest and cell % 97 == 0:
			deep.append(world)
	_check(broken == 0, "%s: %d broken water cells" % [scene.display_name, broken])
	_check(highest < tallest, "%s: water stands %.2f m high" % [scene.display_name, highest])
	_check(deep.size() > 10, "%s has no deep water" % scene.display_name)
	deep.resize(mini(deep.size(), 24))
	dry.resize(mini(dry.size(), 24))
	for result in await _query(deep):
		_check(result.w > 0.5 and absf(result.x) < tallest, "%s: deep water reads dry or out of bounds" % scene.display_name)
	_check(dry.size() > 0, "%s has no dry ground" % scene.display_name)
	if not dry.is_empty():
		for result in await _query(dry):
			_check(result.w < 0.5, "%s: high ground reads as water" % scene.display_name)
	print("OCEAN COAST %s grid=%d highest=%.2f dry-points=%d" % [scene.display_name, size, highest, dry.size()])
	_demo.set_process(true)
	_demo.set_physics_process(true)


static func _dry_around(state: PackedFloat32Array, cell: int, size: int) -> bool:
	for beside: int in [cell, cell - 1, cell + 1, cell - size, cell + size, cell - size - 1, cell - size + 1, cell + size - 1, cell + size + 1]:
		if beside < 0 or beside >= size * size or state[beside * 4 + 3] > 0.0:
			return false
	return true


## A crate dropped on the coast water floats there.
func _check_crate() -> void:
	_demo.throw_crate()
	await physics_frame
	_check(_demo._crates.size() == 1, "no crate was thrown")
	if _demo._crates.is_empty():
		return
	var crate: RigidBody3D = _demo._crates[0]
	crate.linear_velocity = Vector3.ZERO
	crate.global_position = Vector3(-70.0, 2.0, 0.0)
	for frame in 300:
		await physics_frame
	_check(is_instance_valid(crate) and crate.global_position.y > -2.5 and crate.global_position.y < 5.0,
		"a crate does not float on the drawn waves")
	print("OCEAN COAST crate after 5 s: %s" % crate.global_position)


## Hurried scene changes end on the last one asked for.
func _check_switching() -> void:
	_demo.set_scene_mode(2, false)
	for press in 4:
		_demo.next_scene()
		await process_frame
	await _wait_scene(6)
	_demo.set_scene_mode(3, false)
	await process_frame
	_demo.set_scene_mode(0, false)
	await _wait_scene(0)
	_check(_demo.solver.shore_solver.estimate_vram_bytes() == 0, "Open Ocean kept the coast resources")
	_check((_demo.get_node("Rocks/NearRock") as Node3D).is_visible_in_tree(), "Open Ocean lost its rocks")
	_demo.set_scene_mode(2, false)
	await _wait_scene(2)
	_demo.orbit_cam.distance *= 2.0
	_demo.reset_scene()
	await process_frame
	await _wait_scene(2)
	_check(is_equal_approx(_demo.orbit_cam.distance, _demo.SCENES[2].camera_distance_m), "Reset did not frame the scene again")


func _check_quality() -> void:
	_demo.set_quality_profile(1)
	await _wait_scene(2)
	_check(_demo.solver.shore_solver.grid_size == OceanCoastalConfig.new().sim_grid_sizes_cells[1],
		"Medium quality did not rebuild the coast")


func _read(texture: RID, size: int) -> PackedFloat32Array:
	var bytes: PackedByteArray = await TextureReadback.new().read_layer(texture, 0, size * size * 16)
	_check(bytes.size() == size * size * 16, "incomplete shoreline readback")
	return bytes.to_float32_array()
