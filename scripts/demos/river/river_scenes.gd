extends RefCounted
# The four scenes: their parameters, grounds (kept once computed) and water layouts.

const Waterfall := preload("river_waterfall_landscape.gd")
const Torrent := preload("river_torrent_landscape.gd")
const Cascade := preload("river_cascade_landscape.gd")
const MeanderLayout := preload("layouts/meander_layout.gd")
const WaterfallLayout := preload("layouts/waterfall_layout.gd")
const CascadeLayout := preload("layouts/cascade_layout.gd")
const SteepLayout := preload("layouts/steep_layout.gd")
const MEANDER := 0
const WATERFALL := 1
const CASCADE := 2
const STEEP := 3
const COUNT := 4
const GRADES := [0.05, 0.15, 0.30]
const HEADINGS := [Vector2(0.0, -1.0), Vector2(1.0, 0.0), Vector2(1.0, -1.0)]
const CACHE_SIZE := 6

var angle_degrees := 50.0
var grade_index := 1
var heading_index := 2
var _grounds: Dictionary = {}


## `dropped` receives a ground falling out of the cache.
func ground(index: int, dropped: Callable) -> RefCounted:
	var key := [index, angle_degrees] if index == WATERFALL else ([index, grade_index, heading_index] if index == STEEP else [index])
	var found: RefCounted = _grounds.get(key)
	if found == null:
		match index:
			MEANDER: found = RiverLandscape.new()
			WATERFALL: found = Waterfall.new(angle_degrees)
			CASCADE: found = Cascade.new()
			_: found = Torrent.new(GRADES[grade_index], HEADINGS[heading_index], Vector2(56.0, 56.0))
	_grounds.erase(key)
	_grounds[key] = found
	if _grounds.size() > CACHE_SIZE:
		var oldest: Array = _grounds.keys()[0]
		dropped.call(_grounds[oldest])
		_grounds.erase(oldest)
	return found


static func layout(index: int, terrain: RefCounted) -> RefCounted:
	match index:
		MEANDER: return MeanderLayout.new(terrain)
		WATERFALL: return WaterfallLayout.new(terrain)
		CASCADE: return CascadeLayout.new(terrain)
		_: return SteepLayout.new(terrain)
