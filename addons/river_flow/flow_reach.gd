extends RefCounted
# One steady reach, described by the host; solve() sets its level from its downstream lip.

const WEIR := 1.7
const LIP_DEPTH_SHARE := 0.715
const DRAWDOWN_DEPTHS := 4.0
const LIP_STEP_M := 0.15
# Where the bed under a lip point is read: just upstream, never on the face past it.
const UPSTREAM_M := 0.15

## Lip crest height, or the still level of a reach without a lip.
var base_level_m := 0.0
var discharge_m3_s := 0.0
## (point: Vector2) -> bool: the ground this reach's water may cover, running a little past its lip.
var inside: Callable
## (point) -> float: metres downstream of the lip, negative upstream.
var past_lip: Callable = func(_point: Vector2) -> float: return -10.0
## (point) -> Vector2: the current per unit of `pace_m_s`.
var unit_velocity: Callable
var pace_m_s := 1.0
## (point) -> Vector3: metres along and across the channel, and how much they hold (0 in a still pool).
var coords: Callable
## Optional (point) -> float added to the level, for a reach whose surface follows the grade of its bed.
var grade: Callable
var seeds := PackedVector2Array()
## One polyline across the lip per stretch between rock spurs, reaching into the banks.
var lips: Array[PackedVector2Array] = []
var downstream: RefCounted

var level_m := 0.0
var critical_depth_m := 0.0
var lip_level_m := 0.0
## Per wet run of a lip: points every LIP_STEP_M.
var runs: Array[PackedVector2Array] = []


# The downstream reach must be solved first.
func solve(bed: Callable) -> void:
	level_m = maxf(base_level_m, downstream.level_m if downstream != null else base_level_m)
	if lips.is_empty():
		lip_level_m = level_m
		return
	var threshold := base_level_m + 0.5
	var head := 0.0
	for pass_index in 2:
		_find_runs(bed, threshold)
		var unit := discharge_m3_s / maxf(_wet_width_m(), 0.5)
		head = pow(unit / WEIR, 2.0 / 3.0)
		critical_depth_m = pow(unit * unit / 9.81, 1.0 / 3.0)
		threshold = base_level_m + LIP_DEPTH_SHARE * critical_depth_m
	lip_level_m = maxf(threshold, level_m if downstream != null else threshold)
	level_m = maxf(maxf(base_level_m + head, level_m), lip_level_m)


## Level, lip level and critical depth: what surface() draws, here and in flow_surface.gdshaderinc.
func state() -> Vector3:
	return Vector3(level_m, lip_level_m, critical_depth_m)


static func surface(past_m: float, grade_m: float, shown: Vector3) -> float:
	var length := maxf(DRAWDOWN_DEPTHS * shown.z, 0.1)
	if past_m >= 0.0:
		return shown.y - 2.0 * (shown.x - shown.y) / length * past_m + grade_m
	var rest := 1.0 - minf(-past_m / length, 1.0)
	return shown.y + (shown.x - shown.y) * (1.0 - rest * rest) + grade_m


func surface_at(point: Vector2, shown: Vector3) -> float:
	return surface(past_lip.call(point), grade.call(point) if grade.is_valid() else 0.0, shown)


func surface_m(point: Vector2) -> float:
	return surface_at(point, state())


## Down the channel, whatever the current does around rocks and however the lip bends around its spurs.
func channel_direction(point: Vector2) -> Vector2:
	return Vector2(coords.call(point + Vector2(0.05, 0.0)).x - coords.call(point - Vector2(0.05, 0.0)).x,
			coords.call(point + Vector2(0.0, 0.05)).x - coords.call(point - Vector2(0.0, 0.05)).x).normalized()


func bed_under(bed: Callable, lip_point: Vector2) -> float:
	return bed.call(lip_point - channel_direction(lip_point) * UPSTREAM_M)


## 0 where no water pours and at the ends of a pouring stretch, 1 inside it.
func crest_share(lip_point: Vector2) -> float:
	for run in runs:
		for other in run:
			if lip_point.distance_squared_to(other) < 0.06:
				return smoothstep(0.0, 0.35, minf(lip_point.distance_to(run[0]), lip_point.distance_to(run[run.size() - 1])))
	return 0.0


func velocity(point: Vector2) -> Vector2:
	return unit_velocity.call(point) * pace_m_s


func launch_speed_m_s() -> float:
	return discharge_m3_s / maxf(_wet_width_m(), 0.5) / maxf(LIP_DEPTH_SHARE * critical_depth_m, 0.05)


## Downstream slope of the surface where it meets the lip.
func lip_slope() -> float:
	return 2.0 * (level_m - lip_level_m) / maxf(DRAWDOWN_DEPTHS * critical_depth_m, 0.1)


func _wet_width_m() -> float:
	var width := 0.0
	for run in runs:
		width += run.size() * LIP_STEP_M
	return width


func _find_runs(bed: Callable, below_m: float) -> void:
	runs.clear()
	for lip in lips:
		var run := PackedVector2Array()
		for i in lip.size() - 1:
			var steps := maxi(roundi(lip[i].distance_to(lip[i + 1]) / LIP_STEP_M), 1)
			for s in steps:
				var point := lip[i].lerp(lip[i + 1], float(s) / steps)
				if bed_under(bed, point) < below_m:
					run.append(point)
				else:
					_close_run(run)
					run = PackedVector2Array()
		_close_run(run)


func _close_run(run: PackedVector2Array) -> void:
	if run.size() >= 3:
		runs.append(run)
