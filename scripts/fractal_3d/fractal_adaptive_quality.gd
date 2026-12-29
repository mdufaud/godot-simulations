class_name FractalAdaptiveQuality extends RefCounted
## Holds the 3D fractal raymarch to a GPU time: gives up rays per frame (their share
## per side of the view, which FractalAccumulator spreads back to full resolution),
## then march steps, then iterations, and takes them back in the same order. What a scene
## settled on is remembered for the next visit.
##
## The host calls [method select] on a scene change and [method tick] once per
## frame with the measured GPU time, and pushes [member scale], [member steps],
## [member iterations], [method ao_samples] and [method pixel_tolerance] when
## tick() returns true or after any setter.

const PROFILE_NAMES := ["Quality · 60 FPS", "Balanced · 90 FPS", "Performance · 120 FPS"]
## Arrays are indexed by Fractal3DPreset.Type.
const PROFILES := [
	{"target_fps": 60.0, "start_scales": [1.0, 1.0, 0.45, 1.0, 0.85], "scale_floors": [0.25, 0.25, 0.2, 0.25, 0.25], "step_floors": [200, 140, 480, 200, 200], "iteration_floors": [10, 6, 20, 8, 24], "ao_samples": 5, "pixel_tolerance": 0.08},
	{"target_fps": 90.0, "start_scales": [1.0, 1.0, 0.4, 1.0, 0.7], "scale_floors": [0.25, 0.25, 0.2, 0.25, 0.25], "step_floors": [160, 120, 420, 160, 160], "iteration_floors": [9, 5, 18, 7, 22], "ao_samples": 3, "pixel_tolerance": 0.18},
	{"target_fps": 120.0, "start_scales": [0.9, 1.0, 0.35, 1.0, 0.6], "scale_floors": [0.25, 0.25, 0.2, 0.25, 0.25], "step_floors": [120, 100, 380, 120, 120], "iteration_floors": [8, 5, 16, 6, 20], "ao_samples": 2, "pixel_tolerance": 0.22},
]
const WARMUP_FRAMES := 120
const INTERVAL_S := 0.25
const RECOVERY_DELAY_S := 1.5
## Shares of the target over which quality is lowered and under which it is raised. One scale step costs up to
## 27 % more GPU time (0.40 to 0.45 squared): nearer the target it is undone at once.
const LIMIT := 0.95
const HEADROOM := 0.75
const SCALE_STEP := 0.05

var enabled := true
var profile := 0

## What runs now.
var scale := 1.0
var steps := 480
var iterations := 12
var gpu_time_ms := 0.0

var _fractal_type := -1
var _preset := 0
var _requested_scale := 1.0
var _requested_steps := 480
var _requested_iterations := 12
var _warmup := WARMUP_FRAMES
var _timer := 0.0
var _headroom_time := 0.0
var _settled: Dictionary = {}


## Switches to a scene: back to what it settled on, else to its start scale.
func select(fractal_type: int, preset: int, requested_steps: int, requested_iterations: int) -> void:
	_remember()
	_fractal_type = fractal_type
	_preset = preset
	_requested_steps = requested_steps
	_requested_iterations = requested_iterations
	_restore()


## The user asked for other limits on the same scene: what runs stays under them.
func request(requested_steps: int, requested_iterations: int) -> void:
	_requested_steps = requested_steps
	_requested_iterations = requested_iterations
	_keep()


func set_requested_scale(value: float) -> void:
	_requested_scale = value
	_keep()


func set_enabled(on: bool) -> void:
	enabled = on
	_keep()


func set_profile(index: int) -> void:
	_remember()
	profile = clampi(index, 0, PROFILES.size() - 1)
	_restore()


func ao_samples() -> int:
	return int(PROFILES[profile if enabled else 0]["ao_samples"])


func pixel_tolerance() -> float:
	return float(PROFILES[profile if enabled else 0]["pixel_tolerance"])


## Feeds one frame of GPU time. Returns true when what runs has changed.
func tick(delta: float, time_ms: float) -> bool:
	if _warmup > 0:
		_warmup -= 1
		return false
	gpu_time_ms = time_ms if gpu_time_ms <= 0.0 \
		else lerpf(gpu_time_ms, time_ms, 1.0 - exp(-delta / 0.5))
	_timer += delta
	if _timer < INTERVAL_S:
		return false
	_timer = 0.0
	if not enabled:
		return false
	var target_ms := 1000.0 / float(PROFILES[profile]["target_fps"])
	if gpu_time_ms > target_ms * LIMIT:
		_headroom_time = 0.0
		return _lower()
	if gpu_time_ms >= target_ms * HEADROOM:
		_headroom_time = 0.0
		return false
	_headroom_time += INTERVAL_S
	if _headroom_time < RECOVERY_DELAY_S:
		return false
	_headroom_time = 0.0
	return _raise()


func label() -> String:
	return "Rays: %d%% per side · %d steps · %d iter · GPU %.1f ms" % [
		roundi(scale * 100.0), steps, iterations, gpu_time_ms]


func _key() -> String:
	return "%d:%d:%d" % [_fractal_type, _preset, profile]


func _remember() -> void:
	if _fractal_type < 0:
		return
	_settled[_key()] = [scale, steps, iterations]


func _restore() -> void:
	if _fractal_type < 0:
		return
	var settled: Array = _settled.get(_key(), [_table("start_scales"), _requested_steps,
		_requested_iterations])
	scale = settled[0]
	steps = settled[1]
	iterations = settled[2]
	_keep()


func _keep() -> void:
	if enabled:
		scale = minf(scale, _requested_scale)
		steps = mini(steps, _requested_steps)
		iterations = mini(iterations, _requested_iterations)
	else:
		scale = _requested_scale
		steps = _requested_steps
		iterations = _requested_iterations
	_warmup = WARMUP_FRAMES
	_timer = 0.0
	_headroom_time = 0.0
	gpu_time_ms = 0.0


func _table(key: String) -> float:
	return float((PROFILES[profile][key] as Array)[_fractal_type])


func _lower() -> bool:
	if scale > _table("scale_floors") + 0.001:
		scale = maxf(_table("scale_floors"), scale - SCALE_STEP)
	elif steps > int(_table("step_floors")):
		steps = maxi(int(_table("step_floors")), steps - 10)
	elif iterations > int(_table("iteration_floors")):
		iterations -= 1
	else:
		return false
	return true


func _raise() -> bool:
	if scale < _requested_scale - 0.001:
		scale = minf(_requested_scale, scale + SCALE_STEP)
	elif steps < _requested_steps:
		steps = mini(_requested_steps, steps + 20)
	elif iterations < _requested_iterations:
		iterations += 1
	else:
		return false
	return true
