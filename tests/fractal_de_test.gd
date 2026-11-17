extends "res://tests/test_case.gd"

const FractalDEScript := preload("res://scripts/fractal_3d/fractal_de.gd")
const Controller := preload("res://scripts/demos/fractal_3d_controller.gd")


func _initialize() -> void:
	_test_fractal_types_are_finite()
	_test_iterations_and_parameters_change_distance()
	_test_mandelbox_distance_is_continuous()
	_test_mandelbox_scale_floor()
	_test_amazing_presets_leave_the_plane()
	_test_amazing_distance_is_continuous()
	_test_amazing_scale_floor()
	_test_amazing_scale_ceiling()
	_test_amazing_range_is_solid()
	_test_amazing_continuous_across_the_scale_range()
	_finish("fractal_de")


func _test_fractal_types_are_finite() -> void:
	var points := [Vector3(0.2, -0.35, 0.7), Vector3(-1.1, 0.4, 0.15)]
	for fractal_type in 5:
		for point: Vector3 in points:
			var value: float = FractalDEScript.evaluate(point, {
				fractal_type = fractal_type,
				iterations = 12,
			})
			_check(is_finite(value), "fractal type %d returned a non-finite distance" % fractal_type)

	var menger_center: float = FractalDEScript.evaluate(Vector3.ZERO, {
		fractal_type = 1,
		iterations = 1,
	})
	_check(is_equal_approx(menger_center, 1.0 / 3.0), "Menger first iteration distance")

	var box := {fractal_type = 3, iterations = 12, mbox_scale = 2.0}
	var box_far: float = FractalDEScript.evaluate(Vector3(30.0, 5.0, -8.0), box)
	_check(is_finite(box_far) and box_far > 1.0, "Mandelbox far point is outside the set")
	var box_origin: float = FractalDEScript.evaluate(Vector3.ZERO, box)
	_check(is_finite(box_origin) and box_origin >= 0.0 and box_origin < 1e-3,
		"Mandelbox origin (scale 2) is inside the set")
	box.mbox_scale = -1.5
	_check(is_finite(FractalDEScript.evaluate(Vector3(-1.0, 0.0, 5.0), box))
		and FractalDEScript.evaluate(Vector3(-1.0, 0.0, 5.0), box) > 1.0,
		"Mandelbox scale -1.5 camera pose is in empty space")


func _test_iterations_and_parameters_change_distance() -> void:
	var point := Vector3(0.37, -0.21, 0.46)
	var apollonian_low: float = FractalDEScript.evaluate(point, {
		fractal_type = 0,
		iterations = 4,
		apollonian_scale = 1.1,
	})
	var apollonian_high: float = FractalDEScript.evaluate(point, {
		fractal_type = 0,
		iterations = 12,
		apollonian_scale = 1.7,
	})
	_check(absf(apollonian_low - apollonian_high) > 1e-6,
		"Apollonian iterations and scale affect distance")

	var klein_default: float = FractalDEScript.evaluate(point, {
		fractal_type = 2,
		iterations = 16,
	})
	var klein_variant: float = FractalDEScript.evaluate(point, {
		fractal_type = 2,
		iterations = 16,
		klein_r = 1.84,
		klein_i = 0.18,
		klein_box_x = 0.55,
		klein_box_z = 1.45,
	})
	_check(absf(klein_default - klein_variant) > 1e-6,
		"Kleinian parameters affect distance")


# A step of 1e-4 may move the estimate by about that much; a jump where the
# escape count changes is a share of the estimate itself.
func _test_mandelbox_distance_is_continuous() -> void:
	var was_enabled := Native.enabled
	for native in [false, true]:
		Native.enabled = native
		var box := {fractal_type = 3, iterations = 12, detail_iterations = 52, mbox_scale = -1.5}
		var step := 1e-4
		var worst := 0.0
		var previous := -1.0
		for i in 60000:
			var value: float = FractalDEScript.evaluate_at(-2.0 + 0.05 * i * step, 0.3 * i * step * 0.1,
				6.0 - i * step, box)
			if previous >= 0.0 and value < 0.5 and previous < 0.5:
				worst = maxf(worst, absf(value - previous) / step)
			previous = value
		_check(worst < 4.0, "Mandelbox estimate is continuous (native=%s, worst slope %.2f)" % [native, worst])
	Native.enabled = was_enabled


func _test_mandelbox_scale_floor() -> void:
	_check(FractalDEScript.mbox_clamp_scale(0.3) == FractalDEScript.MBOX_MIN_SCALE, "scale floor, positive")
	_check(FractalDEScript.mbox_clamp_scale(-0.3) == -FractalDEScript.MBOX_MIN_SCALE, "scale floor, negative")
	_check(FractalDEScript.mbox_clamp_scale(-2.0) == -2.0, "scale above the floor is kept")
	var was_enabled := Native.enabled
	for native in [false, true]:
		Native.enabled = native
		var point := Vector3(0.4, -0.3, 0.9)
		var low: float = FractalDEScript.evaluate(point, {fractal_type = 3, iterations = 12, mbox_scale = 0.2})
		var floor_value: float = FractalDEScript.evaluate(point, {fractal_type = 3, iterations = 12,
			mbox_scale = FractalDEScript.MBOX_MIN_SCALE})
		_check(low == floor_value, "scale under the floor evaluates at the floor (native=%s)" % native)
	Native.enabled = was_enabled


# Surface points off y = 0 of a solid Amazing Surface (the presets give 1400 to 2300 of 13824 cells);
# a sheet gives none and dust (scale 1.5 and up) a handful.
const OFF_PLANE_MIN := 500


func _amazing_params(preset: Dictionary) -> Dictionary:
	var params: Dictionary = Controller.BASE_PARAMS.duplicate(true)
	for key in preset:
		params[key] = preset[key]
	params["fractal_type"] = 4
	params["mbox_rotation"] = FractalDEScript.amazing_rotation(params["mbox_rot_x_deg"],
		params["mbox_rot_y_deg"], params["mbox_rot_z_deg"])
	return params


# Grid points off the y = 0 plane that lie on the set (distance under 2 cm). With no rotation, or
# one about the unfolded y axis, every such point escapes and the set is a sheet of zero thickness.
func _off_plane_surface_points(params: Dictionary) -> int:
	var count := 0
	var cells := 24
	for ix in cells:
		for iy in cells:
			for iz in cells:
				var p := Vector3(-3.0 + 6.0 * (ix + 0.5) / cells, -3.0 + 6.0 * (iy + 0.5) / cells,
					-3.0 + 6.0 * (iz + 0.5) / cells)
				if absf(p.y) > 0.05 and FractalDEScript.evaluate(p, params) < 0.02:
					count += 1
	return count


func _test_amazing_presets_leave_the_plane() -> void:
	for preset: Dictionary in Controller.PRESETS[4]:
		var points := _off_plane_surface_points(_amazing_params(preset))
		print("AMAZING %s: %d surface points off the plane" % [preset["name"], points])
		_check(points >= OFF_PLANE_MIN, "Amazing Surface preset %s is a sheet or dust: %d surface points off y = 0" % [
			preset["name"], points])
	var sheet := _amazing_params(Controller.PRESETS[4][0])
	for rotation_deg: Vector3 in [Vector3(0.0, 0.0, 0.0), Vector3(0.0, 40.0, 0.0)]:
		sheet["mbox_rotation"] = FractalDEScript.amazing_rotation(rotation_deg.x, rotation_deg.y, rotation_deg.z)
		_check(_off_plane_surface_points(sheet) == 0,
			"Amazing Surface rotated by %s should be a sheet" % rotation_deg)


func _test_amazing_distance_is_continuous() -> void:
	var preset: Dictionary = Controller.PRESETS[4][0]
	var was_enabled := Native.enabled
	var dir := Basis.from_euler(Vector3(deg_to_rad(preset["pitch"]), deg_to_rad(preset["yaw"]), 0.0)) * Vector3.FORWARD
	var start: Vector3 = preset["cam"]
	for native in [false, true]:
		Native.enabled = native
		var params := _amazing_params(preset)
		var step := 1e-4
		var worst := 0.0
		var previous := -1.0
		for i in 60000:
			var p := start + dir * (3.5 + i * step)
			var value: float = FractalDEScript.evaluate(p, params)
			if previous >= 0.0 and value < 0.5 and previous < 0.5:
				worst = maxf(worst, absf(value - previous) / step)
			previous = value
		_check(worst < 4.0, "Amazing Surface estimate is continuous (native=%s, worst slope %.2f)" % [native, worst])
	Native.enabled = was_enabled


func _test_amazing_scale_floor() -> void:
	var was_enabled := Native.enabled
	for native in [false, true]:
		Native.enabled = native
		var params := _amazing_params(Controller.PRESETS[4][0])
		var point := Vector3(0.4, -0.3, 0.9)
		params["mbox_scale"] = 0.2
		var low: float = FractalDEScript.evaluate(point, params)
		params["mbox_scale"] = FractalDEScript.AMAZING_MIN_SCALE
		var floor_value: float = FractalDEScript.evaluate(point, params)
		params["mbox_scale"] = -0.2
		var low_negative: float = FractalDEScript.evaluate(point, params)
		params["mbox_scale"] = -FractalDEScript.AMAZING_MIN_SCALE
		var floor_negative: float = FractalDEScript.evaluate(point, params)
		_check(low == floor_value and low_negative == floor_negative and low != low_negative,
			"Amazing Surface scale under the floor evaluates at the floor, both signs (native=%s)" % native)
	Native.enabled = was_enabled


func _test_amazing_scale_ceiling() -> void:
	_check(FractalDEScript.mbox_clamp_scale(3.0, true) == FractalDEScript.AMAZING_MAX_SCALE, "Amazing scale ceiling, positive")
	_check(FractalDEScript.mbox_clamp_scale(-3.0, true) == -FractalDEScript.AMAZING_MAX_SCALE, "Amazing scale ceiling, negative")
	_check(FractalDEScript.mbox_clamp_scale(3.0) == 3.0, "Mandelbox scale has no ceiling")
	var was_enabled := Native.enabled
	for native in [false, true]:
		Native.enabled = native
		var params := _amazing_params(Controller.PRESETS[4][0])
		var point := Vector3(0.4, -0.3, 0.9)
		params["mbox_scale"] = 3.0
		var high: float = FractalDEScript.evaluate(point, params)
		params["mbox_scale"] = FractalDEScript.AMAZING_MAX_SCALE
		_check(high == FractalDEScript.evaluate(point, params),
			"Amazing Surface scale over the ceiling evaluates at the ceiling (native=%s)" % native)
	Native.enabled = was_enabled


func _test_amazing_range_is_solid() -> void:
	for preset: Dictionary in Controller.PRESETS[4]:
		for scale in [FractalDEScript.AMAZING_MIN_SCALE, FractalDEScript.AMAZING_MAX_SCALE]:
			var params := _amazing_params(preset)
			params["mbox_scale"] = scale
			var points := _off_plane_surface_points(params)
			print("AMAZING %s at scale %.2f: %d surface points off the plane" % [preset["name"], scale, points])
			_check(points >= OFF_PLANE_MIN, "Amazing Surface preset %s at scale %.2f is dust: %d surface points off y = 0" % [
				preset["name"], scale, points])


# The escape blend must keep the estimate continuous at both ends of the scale range.
func _test_amazing_continuous_across_the_scale_range() -> void:
	var was_enabled := Native.enabled
	Native.enabled = true
	for preset: Dictionary in Controller.PRESETS[4]:
		for scale in [FractalDEScript.AMAZING_MIN_SCALE, FractalDEScript.AMAZING_MAX_SCALE]:
			var params := _amazing_params(preset)
			params["mbox_scale"] = scale
			var worst := 0.0
			for yaw_offset in [0.0, -6.0, 6.0]:
				var dir := Basis.from_euler(Vector3(deg_to_rad(preset["pitch"] - 4.0),
					deg_to_rad(preset["yaw"] + yaw_offset), 0.0)) * Vector3.FORWARD
				var previous := -1.0
				for i in 40000:
					var value: float = FractalDEScript.evaluate(preset["cam"] + dir * (0.5 + i * 1e-4), params)
					if previous >= 0.0 and value < 0.5 and previous < 0.5:
						worst = maxf(worst, absf(value - previous) / 1e-4)
					previous = value
			print("AMAZING %s at scale %.2f: worst slope %.2f" % [preset["name"], scale, worst])
			_check(worst < 4.0, "Amazing Surface %s estimate is continuous at scale %.2f (worst slope %.2f)" % [
				preset["name"], scale, worst])
	Native.enabled = was_enabled
