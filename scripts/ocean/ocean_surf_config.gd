class_name OceanSurfConfig
extends Resource
## Every number that tunes the drawn waves, their foam and their white water.

## Height of the drawn crest over the limits below.
const CREST_OVER_LIMIT := 1.07

@export_group("Swell")
@export var period_s := 7.5
@export var start_jitter_s := 1.8
## In the open sea; the coast raises it before it breaks.
@export var height_m := 1.0
@export var height_spread_m := 0.55
## One wave out of this many is small; 0 for none.
@export var small_every := 0
@export var small_height_m := 1.3
## Directional spread of the swell: the narrower, the longer its crests.
@export var crest_spread_deg := 30.0
## Directional spreading s of the swell that finds its way behind land. Goda 2010: 10 wind sea, 25 young swell, 75 old.
@export var spreading_s := 25.0
## Raggedness of a crest line: tens of metres, then metres.
@export var crest_delay_s := 1.6
@export var crest_ripple_s := 0.35
@export_group("Breaking")
@export var speed_factor := 1.0
@export var speed_depth_offset_m := 0.6
@export var max_height_per_depth := 0.55
@export var max_broken_height_per_depth := 0.85
@export var max_deep_height_per_depth := 0.95
## Still depths between which the shallow-water solver takes over, per metre of wave: past the breaking.
@export var handover_shallow_per_height := 0.35
@export var handover_deep_per_height := 0.59
@export_group("Foam")
@export var foam_life_min_s := 4.0
@export var foam_life_max_s := 8.0
@export var foam_renewal_hz := 12.0
@export var lump_height_m := 0.25
## 1 for heaps of 15 to 60 cm; they grow with the wave.
@export var lump_scale := 1.0
@export_group("White water")
@export var puffs := 13000
@export var drops := 24000
@export var mist := 700
@export var wind_m_s := Vector2(-1.5, 0.6)


func validate() -> String:
	if period_s <= 0.0 or height_m <= 0.0:
		return "period_s and height_m must be positive"
	if crest_spread_deg <= 0.0 or crest_spread_deg > 60.0:
		return "crest_spread_deg must be within 0 to 60"
	if spreading_s <= 0.0:
		return "spreading_s must be positive"
	if handover_shallow_per_height <= 0.0 or handover_deep_per_height <= handover_shallow_per_height:
		return "handover_deep_per_height must exceed a positive handover_shallow_per_height"
	if foam_life_min_s <= 0.0 or foam_life_max_s < foam_life_min_s:
		return "foam_life_max_s must reach a positive foam_life_min_s"
	return ""


func broken_height_per_depth() -> float:
	return max_broken_height_per_depth * CREST_OVER_LIMIT


## Linear dispersion after Fenton and McKee 1990, within 1% up to a third of the deep wavelength, over the
## depth the crest itself adds: drawn_speed() of the shaders is the same.
func speed_m_s(depth_m: float) -> float:
	var depth := maxf(depth_m, 0.0) + speed_depth_offset_m
	var x := TAU / period_s * sqrt(depth / 9.81)
	return speed_factor * sqrt(9.81 * depth) / (1.0 + 0.21 * x * x * x)


func handover_deep_m() -> float:
	return handover_deep_per_height * height_m


## Half the crest length of a short-crested sea, deep wavelength / (2 sin spread).
func crest_half_m() -> float:
	return 9.81 * period_s * period_s / TAU / (4.0 * sin(deg_to_rad(crest_spread_deg)))


## drawn_params of the shaders.
func pack(domain_m: float, far_domain_m: float, heading: Vector2) -> PackedVector4Array:
	return PackedVector4Array([
		Vector4(speed_factor, speed_depth_offset_m, domain_m, crest_half_m()),
		Vector4(max_height_per_depth * CREST_OVER_LIMIT, broken_height_per_depth(),
			max_deep_height_per_depth * CREST_OVER_LIMIT, crest_delay_s),
		Vector4(lump_height_m, far_domain_m, handover_shallow_per_height * height_m, handover_deep_m()),
		Vector4(foam_life_min_s, foam_life_max_s, foam_renewal_hz, crest_ripple_s),
		Vector4(lump_scale, period_s, heading.x, heading.y)])
