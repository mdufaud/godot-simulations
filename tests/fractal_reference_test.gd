extends "res://tests/test_case.gd"
## The camera-relative form of the 3D distance estimators (FractalReference,
## the CPU mirror of the shader) against the absolute float64 one (FractalDE).

const Controller := preload("res://scripts/demos/fractal_3d_controller.gd")
const CASES := 400


func _initialize() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261110
	var names := ["apollonian", "menger", "kleinian", "mandelbox", "amazing"]
	var box_rng := RandomNumberGenerator.new()
	box_rng.seed = 20261117
	for fractal_type in 5:
		var reference := FractalReference.new()
		var worst := 0.0
		var off := 0
		for case in CASES:
			var params := {
				fractal_type = fractal_type,
				iterations = rng.randi_range(4, 10),
				detail_iterations = rng.randi_range(0, 6),
				apollonian_scale = rng.randf_range(1.1, 1.9),
				klein_r = rng.randf_range(1.84, 1.96),
				klein_i = rng.randf_range(-0.15, 0.15),
				klein_box_x = rng.randf_range(0.6, 1.2),
				klein_box_z = rng.randf_range(0.6, 1.4),
				mbox_scale = box_rng.randf_range(1.2, 3.0) * (1.0 if box_rng.randf() < 0.5 else -1.0),
				mbox_fold_limit = box_rng.randf_range(0.6, 1.4),
				mbox_min_radius = box_rng.randf_range(0.2, 0.9),
				mbox_fixed_radius = box_rng.randf_range(1.0, 1.6),
				mbox_rotation = FractalDE.amazing_rotation(35.0, 0.0, 20.0),
			}
			var x := rng.randf_range(-1.5, 1.5)
			var y := rng.randf_range(0.1, 1.7)
			var z := rng.randf_range(-1.5, 1.5)
			# Offsets from a ray step next to the camera to one across the scene.
			# The Mandelbox orbit stretches by up to 3 per step: past a tenth the float32
			# rows' rounding is amplified to the size of the offset itself.
			var reach := pow(10.0, rng.randf_range(-7.0, -1.0 if fractal_type >= 3 else 0.5))
			var dx := rng.randf_range(-1.0, 1.0) * reach
			var dy := rng.randf_range(-1.0, 1.0) * reach
			var dz := rng.randf_range(-1.0, 1.0) * reach
			reference.update(x, y, z, params)
			var relative := reference.relative_distance(dx, dy, dz, params)
			var absolute := FractalDE.evaluate_at(x + dx, y + dy, z + dz, params)
			var error := absf(relative - absolute) / maxf(absf(absolute), 1e-9)
			worst = maxf(worst, error)
			if error > (1e-3 if fractal_type >= 3 else 1e-5):
				off += 1
		print("REFERENCE %s worst relative error %.3f%%, %d / %d cases off" % [
			names[fractal_type], worst * 100.0, off, CASES])
		# A point rounding onto the other side of a fold lands on another branch.
		_check(off <= CASES / 100, "%s: %d cases disagree with the absolute estimator" % [
			names[fractal_type], off])

	# The camera itself: a zero offset is the estimator at the camera.
	var check := FractalReference.new()
	for fractal_type in 5:
		var params := {fractal_type = fractal_type, iterations = 12, detail_iterations = 20,
			mbox_rotation = FractalDE.amazing_rotation(35.0, 0.0, 20.0)}
		check.update(0.31, 0.77, -0.42, params)
		var at_camera := FractalDE.evaluate_at(0.31, 0.77, -0.42, params)
		_check(absf(check.relative_distance(0.0, 0.0, 0.0, params) - at_camera)
			<= 1e-6 * maxf(absf(at_camera), 1e-12),
			"%s: zero offset is the camera's own distance" % names[fractal_type])

	# A camera 1e-7 from a wall: the rows must still resolve offsets below that.
	for fractal_type in 5:
		var params := {fractal_type = fractal_type, iterations = 8, detail_iterations = 18,
			mbox_rotation = FractalDE.amazing_rotation(35.0, 0.0, 20.0)}
		var dir := Vector3(0.36, -0.48, -0.8)
		var along := 0.0
		for i in 4000:
			var step := FractalDE.evaluate_at(0.31 + dir.x * along, 0.77 + dir.y * along,
				-0.42 + dir.z * along, params)
			if step < 1e-13:
				break
			along += step * 0.9
		along -= 1e-7
		var x := 0.31 + dir.x * along
		var y := 0.77 + dir.y * along
		var z := -0.42 + dir.z * along
		check.update(x, y, z, params)
		var worst := 0.0
		for i in 200:
			var dx := rng.randf_range(-1.0, 1.0) * 5e-8
			var dy := rng.randf_range(-1.0, 1.0) * 5e-8
			var dz := rng.randf_range(-1.0, 1.0) * 5e-8
			worst = maxf(worst, absf(check.relative_distance(dx, dy, dz, params)
				- FractalDE.evaluate_at(x + dx, y + dy, z + dz, params)))
		print("REFERENCE %s near-wall worst error %.3f%% of the 1e-7 view" % [
			names[fractal_type], worst / 1e-7 * 100.0])
		_check(worst <= 2e-9, "%s: offsets next to a wall drift from the estimator" % names[
			fractal_type])
	_test_mandelbox_offsets()
	_test_mandelbox_fold_regions()
	_test_mandelbox_near_surface()
	_test_amazing_offsets()
	_test_amazing_fold_regions()
	_test_amazing_near_surface()
	_finish("fractal_reference")


const MBOX := {fractal_type = 3, iterations = 12, detail_iterations = 52, mbox_scale = 2.0,
	mbox_fold_limit = 1.0, mbox_min_radius = 0.7, mbox_fixed_radius = 1.0}


# Offset of the point w from the orbit of z after `steps` iterations, both in float64 and
# the point's own constant added at each step.
static func _absolute_offset(z: Array, w: Array, steps: int, params: Dictionary) -> Array:
	var limit: float = params.mbox_fold_limit
	var m2: float = params.mbox_min_radius ** 2
	var f2: float = params.mbox_fixed_radius ** 2
	var scale: float = params.mbox_scale
	var bases := [z.duplicate(), w.duplicate()]
	var orbits := [z, w]
	for step in steps:
		for which in 2:
			var orbit: Array = orbits[which]
			var base: Array = bases[which]
			var v := []
			for axis in 3:
				v.append(clampf(orbit[axis], -limit, limit) * 2.0 - orbit[axis])
			var r2: float = v[0] * v[0] + v[1] * v[1] + v[2] * v[2]
			var k := 1.0
			if r2 < m2:
				k = f2 / m2
			elif r2 < f2:
				k = f2 / r2
			for axis in 3:
				orbit[axis] = scale * v[axis] * k + base[axis]
	return [w[0] - z[0], w[1] - z[1], w[2] - z[2]]


func _offset_error(camera: Array, offset: Array, steps: int, params: Dictionary,
		reference: FractalReference) -> float:
	var want := _absolute_offset(camera.duplicate(), [camera[0] + offset[0],
		camera[1] + offset[1], camera[2] + offset[2]], steps, params)
	var got := reference.mandelbox_offset(offset[0], offset[1], offset[2], steps, params)
	var size := sqrt(want[0] * want[0] + want[1] * want[1] + want[2] * want[2])
	return sqrt((got[0] - want[0]) ** 2 + (got[1] - want[1]) ** 2
		+ (got[2] - want[2]) ** 2) / maxf(size, 1e-300)


# The offset of a point from the orbit, five iterations in, at 1e-4 down to 1e-8 from the camera.
func _test_mandelbox_offsets() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261118
	var reference := FractalReference.new()
	for exponent in range(4, 9):
		var worst := 0.0
		for case in 100:
			var params := MBOX.duplicate()
			params.mbox_scale = rng.randf_range(1.3, 3.0) * (1.0 if rng.randf() < 0.5 else -1.0)
			params.mbox_fold_limit = rng.randf_range(0.6, 1.4)
			params.mbox_min_radius = rng.randf_range(0.2, 0.9)
			params.mbox_fixed_radius = rng.randf_range(1.0, 1.6)
			var camera := [rng.randf_range(-1.5, 1.5), rng.randf_range(-1.5, 1.5),
				rng.randf_range(-1.5, 1.5)]
			var reach := pow(10.0, -exponent)
			var offset := [rng.randf_range(-1.0, 1.0) * reach, rng.randf_range(-1.0, 1.0) * reach,
				rng.randf_range(-1.0, 1.0) * reach]
			reference.update(camera[0], camera[1], camera[2], params)
			# An orbit escaping inside the five steps is handed to the absolute form.
			if reference.d[0].x < 5.0:
				continue
			worst = maxf(worst, _offset_error(camera, offset, 5, params, reference))
		print("REFERENCE mandelbox offset after 5 steps at 1e-%d: worst error %.5f%%" % [
			exponent, worst * 100.0])
		_check(worst <= 1e-5, "mandelbox: offsets at 1e-%d drift from the orbit difference" % exponent)


# Z and Z + d on either side of a box wall and of a sphere-fold radius, 1e-9 apart: the
# regions differ and the folded offset must still be the difference of the two folds.
func _test_mandelbox_fold_regions() -> void:
	var reference := FractalReference.new()
	var params := MBOX.duplicate()
	var limit: float = params.mbox_fold_limit
	var m2: float = params.mbox_min_radius ** 2
	var f2: float = params.mbox_fixed_radius ** 2
	var cases := []
	# Outer sphere zone to mid zone, with the point past the x wall and the camera short of it.
	for e_sign in [1.0, -1.0]:
		var x := limit - 1e-9
		cases.append([[x, 0.0, sqrt(f2 + e_sign * 1e-9 - x * x)], [3e-9, 0.0, 0.0]])
		cases.append([[-x, 0.0, -sqrt(f2 + e_sign * 1e-9 - x * x)], [-3e-9, 0.0, 0.0]])
	# Mid to inner and inner to mid, inside the box, across the min radius.
	for e_sign in [1.0, -1.0]:
		var r := sqrt(m2 + e_sign * 1e-9)
		cases.append([[0.6 * r, 0.64 * r, 0.48 * r], [-0.6e-8 * e_sign, -0.64e-8 * e_sign, -0.48e-8 * e_sign]])
	# Camera past the wall, point back inside it, and across the whole box.
	cases.append([[limit + 1e-9, 0.3, 0.2], [-3e-9, 1e-9, 0.0]])
	cases.append([[limit + 1e-9, 0.1, -0.2], [-2.0 * limit - 5e-9, 0.0, 0.0]])
	var crossings := 0
	for entry: Array in cases:
		var camera: Array = entry[0]
		var offset: Array = entry[1]
		reference.update(camera[0], camera[1], camera[2], params)
		var other := [camera[0] + offset[0], camera[1] + offset[1], camera[2] + offset[2]]
		if _zone(camera, limit, m2, f2) != _zone(other, limit, m2, f2):
			crossings += 1
		for steps in [1, 3]:
			var error := _offset_error(camera, offset, steps, params, reference)
			print("REFERENCE mandelbox fold regions %s -> %s, %d step(s): error %.5f%%" % [
				_zone(camera, limit, m2, f2), _zone(other, limit, m2, f2), steps, error * 100.0])
			_check(error <= 1e-5, "mandelbox: offset across fold regions after %d steps" % steps)
	_check(crossings >= cases.size() - 1, "mandelbox: the constructed cases cross fold regions")


# Box walls crossed per axis and the sphere zone (0 inner, 1 mid, 2 outer) of the folded point.
static func _zone(point: Array, limit: float, m2: float, f2: float) -> String:
	var walls := ""
	var v2 := 0.0
	for axis in 3:
		walls += "o" if point[axis] > limit else ("u" if point[axis] < -limit else "-")
		var v: float = clampf(point[axis], -limit, limit) * 2.0 - point[axis]
		v2 += v * v
	return "%s/%d" % [walls, 0 if v2 < m2 else (2 if v2 >= f2 else 1)]


# A camera 1e-4 .. 1e-8 off a surface point found with the absolute estimator: the distance
# through the float32 rows against the absolute one.
func _test_mandelbox_near_surface() -> void:
	var reference := FractalReference.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261119
	var dir := Vector3(0.42, -0.31, -0.85).normalized()
	var start := Vector3(-0.6, 0.5, 6.0)
	var along := 0.0
	var found := false
	for i in 4000:
		var step := FractalDE.evaluate_at(start.x + dir.x * along, start.y + dir.y * along,
			start.z + dir.z * along, MBOX)
		if step < 1e-13:
			found = true
			break
		along += step * 0.5
	_check(found, "mandelbox: the probe ray reaches a surface")
	for exponent in range(4, 9):
		var back := pow(10.0, -exponent)
		var x := start.x + dir.x * (along - back)
		var y := start.y + dir.y * (along - back)
		var z := start.z + dir.z * (along - back)
		reference.update(x, y, z, MBOX)
		var worst := 0.0
		for i in 200:
			var dx := rng.randf_range(-1.0, 1.0) * back
			var dy := rng.randf_range(-1.0, 1.0) * back
			var dz := rng.randf_range(-1.0, 1.0) * back
			worst = maxf(worst, absf(reference.relative_distance(dx, dy, dz, MBOX)
				- FractalDE.evaluate_at(x + dx, y + dy, z + dz, MBOX)))
		print("REFERENCE mandelbox surface at 1e-%d: worst distance error %.4f%% of the view" % [
			exponent, worst / back * 100.0])
		_check(worst <= 0.02 * back, "mandelbox: distances at 1e-%d drift from the estimator" % exponent)


# --- Amazing Surface: the Mandelbox kernel with y unfolded, a rotation per step and x, z swapped ---

func _amazing(x_deg := 35.0, y_deg := 0.0, z_deg := 20.0) -> Dictionary:
	var params := MBOX.duplicate()
	params.fractal_type = 4
	params.mbox_scale = 1.15
	params.mbox_min_radius = 0.7
	params.mbox_rotation = FractalDE.amazing_rotation(x_deg, y_deg, z_deg)
	return params


static func _amazing_absolute_offset(z: Array, w: Array, steps: int, params: Dictionary) -> Array:
	var limit: float = params.mbox_fold_limit
	var m2: float = FractalDE.amazing_min_radius(params.mbox_min_radius) ** 2
	var scale: float = params.mbox_scale
	var rot := FractalDE.rotation_rows(params.mbox_rotation)
	var bases := [z.duplicate(), w.duplicate()]
	var orbits := [z, w]
	for step in steps:
		for which in 2:
			var orbit: Array = orbits[which]
			var base: Array = bases[which]
			var v := [clampf(orbit[0], -limit, limit) * 2.0 - orbit[0], orbit[1],
				clampf(orbit[2], -limit, limit) * 2.0 - orbit[2]]
			var r2: float = v[0] * v[0] + v[1] * v[1] + v[2] * v[2]
			var k := 1.0
			if r2 < m2:
				k = 1.0 / m2
			elif r2 < 1.0:
				k = 1.0 / r2
			var sx: float = scale * v[0] * k
			var sy: float = scale * v[1] * k
			var sz: float = scale * v[2] * k
			orbit[0] = rot[0] * sx + rot[1] * sy + rot[2] * sz + base[2]
			orbit[1] = rot[3] * sx + rot[4] * sy + rot[5] * sz + base[1]
			orbit[2] = rot[6] * sx + rot[7] * sy + rot[8] * sz + base[0]
	return [w[0] - z[0], w[1] - z[1], w[2] - z[2]]


func _amazing_offset_error(camera: Array, offset: Array, steps: int, params: Dictionary,
		reference: FractalReference) -> float:
	var want := _amazing_absolute_offset(camera.duplicate(), [camera[0] + offset[0],
		camera[1] + offset[1], camera[2] + offset[2]], steps, params)
	var got := reference.mandelbox_offset(offset[0], offset[1], offset[2], steps, params)
	var size := sqrt(want[0] * want[0] + want[1] * want[1] + want[2] * want[2])
	return sqrt((got[0] - want[0]) ** 2 + (got[1] - want[1]) ** 2
		+ (got[2] - want[2]) ** 2) / maxf(size, 1e-300)


func _test_amazing_offsets() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261120
	var reference := FractalReference.new()
	for exponent in range(4, 9):
		var worst := 0.0
		var used := 0
		for case in 100:
			var params := _amazing(rng.randf_range(-180.0, 180.0), rng.randf_range(-180.0, 180.0),
				rng.randf_range(-180.0, 180.0))
			params.mbox_scale = rng.randf_range(FractalDE.AMAZING_MIN_SCALE, FractalDE.AMAZING_MAX_SCALE) * (1.0 if rng.randf() < 0.5 else -1.0)
			params.mbox_fold_limit = rng.randf_range(0.6, 1.4)
			params.mbox_min_radius = rng.randf_range(0.35, 0.95)
			var camera := [rng.randf_range(-1.5, 1.5), rng.randf_range(-1.5, 1.5),
				rng.randf_range(-1.5, 1.5)]
			var reach := pow(10.0, -exponent)
			var offset := [rng.randf_range(-1.0, 1.0) * reach, rng.randf_range(-1.0, 1.0) * reach,
				rng.randf_range(-1.0, 1.0) * reach]
			reference.update(camera[0], camera[1], camera[2], params)
			if reference.d[0].x < 5.0:
				continue
			used += 1
			worst = maxf(worst, _amazing_offset_error(camera, offset, 5, params, reference))
		print("REFERENCE amazing offset after 5 steps at 1e-%d: worst error %.5f%% (%d cases)" % [
			exponent, worst * 100.0, used])
		_check(used >= 50, "amazing: too few cases survive five steps")
		_check(worst <= 1e-5, "amazing: offsets at 1e-%d drift from the orbit difference" % exponent)


static func _amazing_zone(point: Array, limit: float, m2: float) -> String:
	var walls := ""
	var v2 := 0.0
	for axis in 3:
		var v: float = point[axis]
		if axis != 1:
			walls += "o" if point[axis] > limit else ("u" if point[axis] < -limit else "-")
			v = clampf(point[axis], -limit, limit) * 2.0 - point[axis]
		v2 += v * v
	return "%s/%d" % [walls, 0 if v2 < m2 else (2 if v2 >= 1.0 else 1)]


# Walls of the folded axes, the unfolded y axis past the fold limit, and both sphere radii, 1e-9 apart.
func _test_amazing_fold_regions() -> void:
	var reference := FractalReference.new()
	var params := _amazing()
	var limit: float = params.mbox_fold_limit
	var m2: float = params.mbox_min_radius ** 2
	var cases := []
	cases.append([[limit - 1e-9, 0.3, 0.2], [3e-9, 0.0, 0.0]])
	cases.append([[-0.2, 0.3, -limit + 1e-9], [0.0, 0.0, -3e-9]])
	cases.append([[limit + 1e-9, 0.1, -0.2], [-2.0 * limit - 5e-9, 0.0, 0.0]])
	cases.append([[0.2, limit + 1e-9, 0.3], [0.0, -3e-9, 0.0]])
	cases.append([[0.2, -limit + 1e-9, 0.3], [0.0, -3e-9, 1e-9]])
	cases.append([[0.2, 2.0 * limit + 0.5, -0.4], [1e-9, -2.0 * limit - 1.0, 0.0]])
	for e_sign in [1.0, -1.0]:
		var r := sqrt(m2 + e_sign * 1e-9)
		cases.append([[0.6 * r, 0.64 * r, 0.48 * r], [-0.6e-8 * e_sign, -0.64e-8 * e_sign, -0.48e-8 * e_sign]])
		var outer := sqrt(1.0 + e_sign * 1e-9)
		cases.append([[0.6 * outer, 0.64 * outer, 0.48 * outer], [-0.6e-8 * e_sign, -0.64e-8 * e_sign, -0.48e-8 * e_sign]])
	var crossings := 0
	for entry: Array in cases:
		var camera: Array = entry[0]
		var offset: Array = entry[1]
		reference.update(camera[0], camera[1], camera[2], params)
		var other := [camera[0] + offset[0], camera[1] + offset[1], camera[2] + offset[2]]
		if _amazing_zone(camera, limit, m2) != _amazing_zone(other, limit, m2):
			crossings += 1
		for steps in [1, 3]:
			var error := _amazing_offset_error(camera, offset, steps, params, reference)
			print("REFERENCE amazing fold regions %s -> %s, %d step(s): error %.5f%%" % [
				_amazing_zone(camera, limit, m2), _amazing_zone(other, limit, m2), steps, error * 100.0])
			_check(error <= 1e-5, "amazing: offset across fold regions after %d steps" % steps)
	_check(crossings >= cases.size() - 4, "amazing: the constructed cases cross fold regions")


func _test_amazing_near_surface() -> void:
	var reference := FractalReference.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261121
	var preset: Dictionary = Controller.PRESETS[4][0]
	var params: Dictionary = Controller.BASE_PARAMS.duplicate(true)
	for key in preset:
		params[key] = preset[key]
	params.fractal_type = 4
	params.detail_iterations = 52
	params.mbox_rotation = FractalDE.amazing_rotation(params.mbox_rot_x_deg, params.mbox_rot_y_deg,
		params.mbox_rot_z_deg)
	var dir := Basis.from_euler(Vector3(deg_to_rad(preset["pitch"]), deg_to_rad(preset["yaw"]), 0.0)) * Vector3.FORWARD
	var start: Vector3 = preset["cam"]
	var along := 0.0
	var found := false
	for i in 12000:
		var step := FractalDE.evaluate_at(start.x + dir.x * along, start.y + dir.y * along,
			start.z + dir.z * along, params)
		if step < 1e-9:
			found = true
			break
		along += step * 0.5
	_check(found, "amazing: the probe ray reaches a surface")
	for exponent in range(4, 9):
		var back := pow(10.0, -exponent)
		var x := start.x + dir.x * (along - back)
		var y := start.y + dir.y * (along - back)
		var z := start.z + dir.z * (along - back)
		reference.update(x, y, z, params)
		var worst := 0.0
		for i in 200:
			var dx := rng.randf_range(-1.0, 1.0) * back
			var dy := rng.randf_range(-1.0, 1.0) * back
			var dz := rng.randf_range(-1.0, 1.0) * back
			worst = maxf(worst, absf(reference.relative_distance(dx, dy, dz, params)
				- FractalDE.evaluate_at(x + dx, y + dy, z + dz, params)))
		print("REFERENCE amazing surface at 1e-%d: worst distance error %.4f%% of the view" % [
			exponent, worst / back * 100.0])
		_check(worst <= 0.02 * back, "amazing: distances at 1e-%d drift from the estimator" % exponent)
