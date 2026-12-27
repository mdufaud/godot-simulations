extends "res://tests/test_case.gd"
## The arrival map of the drawn waves over coasts it was never tuned for: same rules everywhere.

const WAVES_PATH := "res://scripts/ocean/ocean_drawn_waves.gd"
const SurfConfig := preload("res://scripts/ocean/ocean_surf_config.gd")
const DEEP_M := 12.0
# The foam pattern keeps its size within a factor of two, both ways.
const MIN_LANE := 0.5
const MAX_LANE := 2.0
const MAX_TURN_RAD_PER_M := 0.25
# No open wave runs along or around the coast; on its flanks the bed turns low ones to the beach.
const MAX_BEND_RAD := 1.25
const FLANK_DEPTH_M := 5.0
const FLANK_OPEN := 0.6
# From a swell to a vertical face, in times of a free fall from the crest.
const RISEN_FROM := 1.6
const MIN_RISE_FALLS := 3.0
# Change of the breaking depth from one metre of crest to the next.
const MAX_CREST_STEP := 0.25
# Height over still depth of breaking waves on beaches: Goda 2010, figures 1 to 4.
const BREAKER_INDEX := Vector2(0.65, 1.3)
const SLENDER_RADIUS_M := 1.6
const LEE_BED_M := 4.0
const LEE_RECOVERED := 0.75
const MAX_LEE_STEP := 0.35
# Behind an island the sea comes back over several of its widths, never in one stroke.
const LEE_CALM := 0.15
const LEE_BACK := 0.6
const LEE_REACH_M := 40
const LEE_ASIDE_M := 12
# Dry sand the uprush covers on the side of the swell.
const BEACH_TOP_M := -0.4
const MIN_BEACH_OPEN := 0.85
# Where the wide map takes over from the fine one.
const MAX_SEAM_S := 0.1
const MAX_SEAM_OPEN := 0.05
const ROCKS := [[-20.0, 10.0, 5.0], [5.0, -30.0, 3.0], [-45.0, 48.0, 8.0]]


var _coasts_done := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var coasts := {"straight": _straight, "round island": _island, "bay": _bay, "steep oblique": _oblique,
		"two islands": _twins, "crescent": _crescent, "reef": _reef}
	var path := OS.get_environment("DRAWN_WAVES") if OS.has_environment("DRAWN_WAVES") else WAVES_PATH
	for coast: String in coasts:
		_check_coast(load(path).new(), coast, coasts[coast])
	_check(_coasts_done == coasts.size(), "a coast stopped before its checks")
	for grade: float in [0.25, 1.0 / 12.0, 1.0 / 30.0]:
		for height_m: float in [1.2, 4.0]:
			_check_fall(load(path).new(), grade, height_m)
	_check_slender_lee(load(path).new())
	for coast: String in ["round island", "two islands"]:
		_check_lee(load(path).new(), coast, coasts[coast])
	_finish("ocean_drawn_waves")


static func _slope(seaward: float, grade: float) -> float:
	return clampf(-seaward * grade, -DEEP_M, 6.0)


static func _straight(at: Vector2) -> float:
	return _slope(40.0 - at.x, 1.0 / 12.0)


static func _island(at: Vector2) -> float:
	return _slope(at.length() - 45.0 - 6.0 * sin(3.0 * at.angle()), 1.0 / 8.0)


static func _bay(at: Vector2) -> float:
	return _slope(60.0 - 40.0 * smoothstep(10.0, 80.0, absf(at.y)) - at.x, 1.0 / 14.0)


static func _oblique(at: Vector2) -> float:
	return _slope(70.0 - at.dot(Vector2.from_angle(0.6)), 1.0 / 5.0)


static func _twins(at: Vector2) -> float:
	return _slope(minf(at.distance_to(Vector2(0.0, 40.0)) - 28.0, at.distance_to(Vector2(10.0, -36.0)) - 22.0), 1.0 / 6.0)


static func _crescent(at: Vector2) -> float:
	return _slope(at.distance_to(Vector2.from_angle(clampf(at.angle(), -2.0, 2.0)) * 46.0) - 14.0, 1.0 / 6.0)


static func _reef(at: Vector2) -> float:
	return -clampf(1.5 + (at.length() - 28.0) / 6.0, 1.5, DEEP_M)


## The wave rises for long enough to be seen coming, then its lip falls in the time of a fall, whatever the slope.
func _check_fall(waves: RefCounted, grade: float, height_m: float) -> void:
	waves.config = SurfConfig.new()
	waves.config.height_m = height_m
	waves.build(OceanGround.of_points(func(at: Vector2) -> float: return _slope(150.0 - at.x, grade)))
	var data: PackedFloat32Array = waves.travel_data.to_float32_array()
	var size: int = waves.CELLS
	var onset: float = height_m
	var rises_s := -1.0
	var breaks_s := -1.0
	var index_there := 0.0
	var lands_s := -1.0
	var row: int = size / 2 * waves.TRAVEL_SIZE.x
	for x in range(1, size - 1):
		var stage := data[(row + size + x) * 4 + 2]
		var before := data[(row + size + x - 1) * 4 + 2]
		var arrival := data[(row + x) * 4]
		var cell_s := arrival - data[(row + x - 1) * 4]
		if rises_s < 0.0 and stage < RISEN_FROM * onset:
			rises_s = arrival - cell_s * inverse_lerp(stage, before, RISEN_FROM * onset)
		if breaks_s < 0.0 and stage < onset:
			index_there = height_m * data[(row + size + x) * 4 + 3] / data[(row + x) * 4 + 1]
			breaks_s = arrival - cell_s * inverse_lerp(stage, before, onset)
		if stage < waves.LANDED_SHARE * onset:
			lands_s = arrival - cell_s * inverse_lerp(stage, before, waves.LANDED_SHARE * onset)
			break
	var share: float = -log(waves.LANDED_SHARE) / waves.FALL_SHARE
	var falls := (lands_s - breaks_s) / sqrt(2.0 * height_m / 9.81)
	var rise := (breaks_s - rises_s) / sqrt(2.0 * height_m / 9.81)
	print("slope %.3f height %.1f: rises for %.2f falls, lands after %.2f, height over depth %.2f where it breaks" % [grade, height_m, rise, falls, index_there])
	if grade < 0.1:
		_check(index_there > BREAKER_INDEX.x and index_there < BREAKER_INDEX.y,
			"slope %.3f, height %.1f: breaks out of the published range" % [grade, height_m])
	_check(rise > MIN_RISE_FALLS, "slope %.3f, height %.1f: the wave jumps up" % [grade, height_m])
	_check(absf(falls - share) < 0.35, "slope %.3f, height %.1f: the lip does not fall by its own weight" % [grade, height_m])


static func _with_rocks(bed: Callable, at: Vector2) -> float:
	var height: float = bed.call(at)
	for rock: Array in ROCKS:
		if at.distance_to(Vector2(rock[0], rock[1])) < rock[2]:
			height = maxf(height, 2.0)
	return height


func _check_slender_lee(waves: RefCounted) -> void:
	waves.config = SurfConfig.new()
	waves.build(OceanGround.of_points(func(_at: Vector2) -> float: return -LEE_BED_M),
		OceanGround.of_points(func(at: Vector2) -> float: return 2.0 if at.length() < SLENDER_RADIUS_M else -LEE_BED_M))
	var data: PackedFloat32Array = waves.travel_data.to_float32_array()
	var size: int = waves.CELLS
	var open := func(x: int, z: int) -> float:
		return data[((z + size / 2) * waves.TRAVEL_SIZE.x + size + x + size / 2) * 4 + 1]
	var behind: float = open.call(3, 0)
	var beside: float = open.call(3, 10)
	var far: float = open.call(13, 0)
	var jump := 0.0
	for x in range(-2, 30):
		for z in range(-15, 15):
			var at := Vector2(x + 0.5, z + 0.5)
			if minf(at.length(), (at + Vector2(0.0, 1.0)).length()) > SLENDER_RADIUS_M + 0.5:
				jump = maxf(jump, absf(open.call(x, z + 1) - open.call(x, z)))
	print("slender rock: open behind %.2f, beside %.2f, 12 m behind %.2f, worst side step %.2f" % [behind, beside, far, jump])
	_check(behind < beside - 0.15, "slender rock: no lee behind it")
	_check(far > LEE_RECOVERED, "slender rock: the lee never fills")
	_check(jump < MAX_LEE_STEP, "slender rock: the lee has hard sides")


## No wave is born behind an island, and the fine and wide maps tell the same sea where they meet.
func _check_lee(waves: RefCounted, coast: String, bed: Callable) -> void:
	waves.config = SurfConfig.new()
	waves.build(OceanGround.of_points(bed))
	var data: PackedFloat32Array = waves.travel_data.to_float32_array()
	var size: int = waves.CELLS
	var wide: int = waves.TRAVEL_SIZE.x
	var highest := func(x: int, z: int) -> float:
		var most := 0.0
		for row in range(maxi(z - LEE_ASIDE_M, 0), mini(z + LEE_ASIDE_M, size - 1) + 1):
			most = maxf(most, data[(row * wide + size + x) * 4 + 1])
		return most
	var born := 0
	for z in range(0, size, 4):
		for x in range(size / 2, size - LEE_REACH_M, 4):
			born += int(highest.call(x, z) < LEE_CALM and highest.call(x + LEE_REACH_M, z) > LEE_BACK)
	_check(born == 0, "%s: waves born out of a calm sea at %d places" % [coast, born])
	if waves.get("FAR_SCALE") == null:
		return
	# Facing the sea the wide map lets the foam run up to the sand and onto it.
	var dimmed := 1.0
	var origin: int = (size - size / int(waves.FAR_SCALE)) / 2
	for x in size:
		var depth := data[(size / 2 * wide + x) * 4 + 1]
		var ashore := data[((size / 2 / int(waves.FAR_SCALE) + origin) * wide + 2 * size + x / int(waves.FAR_SCALE) + origin) * 4 + 1]
		dimmed = minf(dimmed, ashore)
		if depth < BEACH_TOP_M:
			print("%s: open share down to %.2f on the beach that faces the sea" % [coast, dimmed])
			_check(dimmed > MIN_BEACH_OPEN, coast + ": the shelter of the land reaches the beach that faces the sea")
			break
	var seam_s := 0.0
	var seam_open := 0.0
	var scale: int = waves.FAR_SCALE
	var first := (size - size / scale) / 2
	for i in range(2, size / scale - 2):
		for at: Vector2i in [Vector2i(size - 2, i * scale + 1), Vector2i(i * scale + 1, 1)]:
			var near := (at.y * wide + at.x) * 4
			var far := ((at.y / scale + first) * wide + 2 * size + at.x / scale + first) * 4
			# Half a cell of the wide map lies between the two readings.
			seam_open = maxf(seam_open, absf(data[near + size * 4 + 1] - data[far + 1]))
			var off := Vector2(at) + Vector2(0.5, 0.5) - (Vector2(at / scale) + Vector2(0.5, 0.5)) * scale
			var heading := Vector2(data[near + 2], data[near + 3])
			seam_s = maxf(seam_s, absf(data[near] - data[far + 2] - off.dot(heading) / waves.config.speed_m_s(data[near + 1])))
	print("%s: seam of the maps %.3f s, %.3f of the open height" % [coast, seam_s, seam_open])
	_check(seam_s < MAX_SEAM_S, coast + ": the fronts break at the edge of the fine map")
	_check(seam_open < MAX_SEAM_OPEN, coast + ": the height jumps at the edge of the fine map")


func _check_coast(waves: RefCounted, coast: String, bed: Callable) -> void:
	waves.config = SurfConfig.new()
	waves.build(OceanGround.of_points(bed), OceanGround.of_points(func(at: Vector2) -> float: return _with_rocks(bed, at)))
	var data: PackedFloat32Array = waves.travel_data.to_float32_array()
	var size: int = waves.CELLS
	var row: int = waves.TRAVEL_SIZE.x * 4
	var lanes := PackedFloat32Array()
	var crossings := 0
	var turned := 0
	var off_axis := 0
	var torn := 0
	for z in range(1, size - 1):
		for x in range(1, size - 1):
			var near: int = (z * waves.TRAVEL_SIZE.x + x) * 4
			var far: int = near + size * 4
			var depth := data[near + 1]
			var open := data[far + 1]
			var at := Vector2(x + 0.5, z + 0.5) - Vector2.ONE * size * 0.5
			if depth < 0.6 or open < 0.2 or _near_rock(at):
				continue
			var heading := Vector2(data[near + 2], data[near + 3])
			if absf(heading.angle()) > MAX_BEND_RAD and (depth > FLANK_DEPTH_M or open > FLANK_OPEN):
				turned += 1
			if maxf(absf(heading.angle_to(Vector2(data[near + 6], data[near + 7]))),
					absf(heading.angle_to(Vector2(data[near + row + 2], data[near + row + 3])))) > MAX_TURN_RAD_PER_M:
				crossings += 1
			if x < 3 and depth > 0.95 * DEEP_M and absf(heading.angle()) > 0.05:
				off_axis += 1
			# Along the crest only: towards the sand the stage may drop at the pace of a fall.
			var beside := row if absf(heading.x) > 0.9 else 4 if absf(heading.y) > 0.9 else 0
			if beside > 0 and depth > waves.config.handover_deep_m():
				var step := absf(log(maxf(data[far + 2], 0.05) / maxf(data[far + beside + 2], 0.05)))
				torn += int(step > MAX_CREST_STEP and maxf(data[far + 2], data[far + beside + 2]) > 1.0)
			if depth < 5.0:
				lanes.append(Vector2(data[far + 4] - data[far - 4], data[far + row] - data[far - row]).length() * 0.5)
	lanes.sort()
	var least := lanes[int(0.01 * lanes.size())]
	var most := lanes[int(0.99 * lanes.size())]
	print("%s: lane %.2f..%.2f m/m, crossings %d, turned %d, off axis %d, torn %d" % [coast, least, most, crossings, turned, off_axis, torn])
	_check(least > MIN_LANE and most < MAX_LANE, coast + ": the foam pattern is stretched along the crest")
	_check(crossings == 0, coast + ": open waves whose heading jumps")
	_check(torn == 0, coast + ": a crest torn in two")
	_check(turned == 0, coast + ": waves running around the coast")
	_check(off_axis == 0, coast + ": the open sea is not one plane swell")
	_coasts_done += 1


static func _near_rock(at: Vector2) -> bool:
	for rock: Array in ROCKS:
		if at.distance_to(Vector2(rock[0], rock[1])) < rock[2] + 2.0:
			return true
	return false
