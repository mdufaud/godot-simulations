class_name OceanDrawnWaves
extends RefCounted
## Train of hand-drawn waves: seeded wave table, arrival over the bed and the cross-section,
## shared by the surface shader, the shore solver and the white water. bake() computes on any thread,
## upload() makes the textures on the main thread; build() does both:
##   var waves := OceanDrawnWaves.new()
##   waves.config = preload("res://resources/ocean/surf/big.tres")
##   waves.build(OceanGround.of_points(func(world: Vector2) -> float: return bed_height_m(world)))

const PROFILE_PATH := "res://resources/ocean/wave_profile.bin"
const PROFILE_SIZE := Vector2i(512, 128)
const HOLES_PATH := "res://resources/ocean/foam_holes.bin"
const HOLES_SIZE_PX := 2048
const BILLOW_PATH := "res://resources/ocean/foam_billow.bin"
const BILLOW_SIZE_PX := 1024
const DOMAIN_M := 384.0
const CELLS := 384
const TRAVEL_SIZE := Vector2i(CELLS * 3, CELLS)
## Waves in the repeating train: DRAWN_TRAIN of the shaders.
const TRAIN := 32
const MAX_IMPACTS := 64
## The arrival on a rock is read this far out: against it the travel time is that of the way round.
const IMPACT_LEAD_M := 5
## The one direction of the swell.
const HEADING := Vector2.RIGHT
## A solid narrower than this share of the wavelength does not disturb the wave: MacCamy and Fuchs 1954.
const SLENDER_SHARE := 0.2
const SHELTER_BLUR_M := 3.0
## A wider and coarser map goes on past this one; the two are mixed over the last metres.
const FAR_SCALE := 4
const FAR_JOIN_M := 48.0
const UPRUSH_M := 100.0
## Two parts of a front that a coast has bent across each other die out over this distance.
const CROSSING_FADE_M := 12.0
const CROSSING_RAD := Vector2(0.08, 0.25)
## Two fronts that meet at a low angle do not cross: they join in one stem (Mach reflection, Miles 1977),
## when half the angle in radians is under sqrt(3 height / depth). The stem is about this wide.
const STEM_M := 24.0
## Breaking height of regular waves over a slope: Goda 2010, "Reanalysis of regular and random breaking
## wave statistics", eq. 6; out of its range past a slope of 1 in 10.
const GODA_A := 0.17
const GODA_SLOPE := 11.0
const GODA_MAX_SLOPE := 0.1
## Bed slope is that felt over this distance either way.
const SLOPE_REACH_CELLS := 4
## Refraction gathers or spreads the crest: ray-tube shoaling, forgotten over this distance, within these bounds.
const RAY_MEMORY_M := 60.0
const RAY_BOUNDS := Vector2(0.75, 1.3)
## Limit height over wave height where the drawn face stands vertical is 1; where its lip has landed: drawn_age().
const LANDED_SHARE := 0.69
## Share of its depth a wave loses in the time its height falls freely: while it rises, then while its lip falls.
const RISE_SHARE := 0.12
const FALL_SHARE := 0.27
## Decay of a broken wave towards the stable share of the depth: Dally, Dean and Dalrymple 1985.
const DECAY := 0.17
const STABLE_HEIGHT := 0.5
## Same, per wave height along the crest: neighbours break one after the other, never one without the other.
const ASIDE_SHARE := 0.18
## The last parts of a crest to break have landed once the first ones are this much further on.
const PEEL_SHARE := 0.85
## Passes of the fast sweeping of the arrival; directions of the sea, summed by jobs, over this angle either way.
const EIKONAL_PASSES := 2
const SEA_DIRECTIONS := 32
const SEA_JOBS := 8
const SEA_HALF_RAD := PI / 3.0
const LANE_LEVELS: Array[int] = [16, 8, 4, 2]
const LANE_SWEEPS := 24

## Makes a bake() under way on another thread stop early: its result is then void.
var cancelled := false
var config: OceanSurfConfig
var seed_value := 7
## Places where a front meets something solid: (x, z, lane, open share); then their arrival.
var impacts := PackedVector4Array()
var impact_arrivals := PackedFloat32Array()
var profile_data := PackedByteArray()
var travel_data := PackedByteArray()
var profile_texture: ImageTexture
var travel_texture: ImageTexture
var holes_texture: ImageTexture
var billow_texture: ImageTexture


func build(bed_grid: Callable, solid_grid := Callable()) -> void:
	bake(bed_grid, solid_grid)
	upload()


## Grounds of OceanGround: the bare bed, and with the rocks that waves break on.
func bake(bed_grid: Callable, solid_grid := Callable()) -> void:
	assert(config != null and config.validate().is_empty(), "surf config")
	_load_profile()
	var cell := DOMAIN_M / CELLS
	var near := OceanGround.axis(CELLS, cell, 0.5 * cell - DOMAIN_M * 0.5)
	var bed: PackedFloat32Array = bed_grid.call(near, near)
	var solid: PackedFloat32Array = solid_grid.call(near, near) if solid_grid.is_valid() else bed
	cell *= FAR_SCALE
	var far := OceanGround.axis(CELLS, cell, 0.5 * cell - 0.5 * DOMAIN_M * FAR_SCALE)
	var far_bed: PackedFloat32Array = bed_grid.call(far, far)
	if cancelled:
		return
	var waves: Dictionary = OceanGround.kernel().waves(bed, solid, far_bed, _settings())
	travel_data = waves.travel.to_byte_array()
	impacts = waves.impacts
	impact_arrivals = waves.arrivals


func _load_profile() -> void:
	profile_data = FileAccess.get_file_as_bytes(PROFILE_PATH)
	assert(profile_data.size() == PROFILE_SIZE.x * PROFILE_SIZE.y * 16, "wave profile size")


## `before` lends the foam textures that every coast shares.
func upload(before: OceanDrawnWaves = null) -> void:
	profile_texture = ImageTexture.create_from_image(Image.create_from_data(PROFILE_SIZE.x,
		PROFILE_SIZE.y, false, Image.FORMAT_RGBAF, profile_data))
	travel_texture = ImageTexture.create_from_image(Image.create_from_data(TRAVEL_SIZE.x, TRAVEL_SIZE.y,
		false, Image.FORMAT_RGBAF, travel_data))
	if before != null:
		holes_texture = before.holes_texture
		billow_texture = before.billow_texture
		return
	holes_texture = load_mipmapped(HOLES_PATH, HOLES_SIZE_PX, Image.FORMAT_RGH, 4)
	billow_texture = load_mipmapped(BILLOW_PATH, BILLOW_SIZE_PX, Image.FORMAT_R8, 1)


static func load_mipmapped(path: String, size_px: int, format: Image.Format, texel_bytes: int) -> ImageTexture:
	var data := FileAccess.get_file_as_bytes(path)
	assert(data.size() == size_px * size_px * texel_bytes, "texture size: " + path)
	var image := Image.create_from_data(size_px, size_px, false, format, data)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


func params() -> PackedVector4Array:
	return config.pack(DOMAIN_M, DOMAIN_M * FAR_SCALE, HEADING)


## (jitter s, height m, seed, 1 for a small wave) per wave; the train repeats after TRAIN waves.
func train() -> PackedVector4Array:
	var waves := PackedVector4Array()
	for index in TRAIN:
		var set_share := 0.5 * sin(index * TAU * 6.0 / TRAIN) + (_random(index, 2) - 0.5)
		var small := config.small_every > 0 and index % config.small_every == config.small_every - 1
		var height := config.small_height_m if small else config.height_m + 0.5 * config.height_spread_m * set_share
		waves.append(Vector4((_random(index, 1) - 0.5) * config.start_jitter_s, height, _random(index, 3) * 40.0, float(small)))
	return waves


func buffer_bytes() -> PackedByteArray:
	var values := params()
	values.append_array(train())
	return values.to_byte_array()


func _random(index: int, salt: int) -> float:
	return float(hash(Vector3i(index, salt, seed_value)) % 100000) / 100000.0


## The constants above and the surf config, for OceanCoastKernels.waves().
func _settings() -> Dictionary:
	return {
		cells = CELLS, domain_m = DOMAIN_M, far_scale = FAR_SCALE, far_join_m = FAR_JOIN_M, uprush_m = UPRUSH_M,
		slender_share = SLENDER_SHARE, shelter_blur_m = SHELTER_BLUR_M, crossing_fade_m = CROSSING_FADE_M, stem_m = STEM_M,
		goda_a = GODA_A, goda_slope = GODA_SLOPE, goda_max_slope = GODA_MAX_SLOPE, slope_reach_cells = SLOPE_REACH_CELLS,
		ray_memory_m = RAY_MEMORY_M, landed_share = LANDED_SHARE, rise_share = RISE_SHARE, fall_share = FALL_SHARE,
		decay = DECAY, stable_height = STABLE_HEIGHT, aside_share = ASIDE_SHARE, peel_share = PEEL_SHARE,
		lane_sweeps = LANE_SWEEPS, lane_levels = PackedInt32Array(LANE_LEVELS), max_impacts = MAX_IMPACTS,
		impact_lead_m = IMPACT_LEAD_M, heading = HEADING, crossing_rad = CROSSING_RAD, ray_bounds = RAY_BOUNDS,
		eikonal_passes = EIKONAL_PASSES, sea_directions = SEA_DIRECTIONS,
		sea_jobs = SEA_JOBS, sea_half_rad = SEA_HALF_RAD,
		period_s = config.period_s, speed_factor = config.speed_factor, speed_depth_offset_m = config.speed_depth_offset_m,
		height_m = config.height_m, small_every = config.small_every, small_height_m = config.small_height_m,
		spreading_s = config.spreading_s, broken_height_per_depth = config.broken_height_per_depth(),
		handover_deep_m = config.handover_deep_m(),
	}
