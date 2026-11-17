class_name FractalReference extends RefCounted
## Camera orbit of the 3D fractal distance estimators, for camera-relative
## raymarching.
##
## A float32 shader cannot hold a world position finer than ~1e-7, which ends
## the zoom three decades in. Instead the camera's own orbit through the
## estimator is iterated here in float64 and uploaded; the shader carries only
## the offset of each ray point from the camera through the same maps (every
## step is a translation, a reflection or a sphere inversion, all of which have
## a cancellation-free offset form), so its precision is relative to the ray
## length at any depth. Same idea as the 2D explorer's perturbation orbit.
##
## The maps are those of FractalDE; [method relative_distance] is the CPU
## mirror of the shader's offset form, which tests/fractal_reference_test.gd
## holds equal to FractalDE.
##
## Rows per iteration i (the shader's uniform arrays ref_a..ref_e):
##   Apollonian  a = (folded Z, |folded Z|^2)   e = (Z before the fold, 0)
##   Menger      a = fraction, b = cell (0..5) of 3 * (Z * 3^i mod 2)
##   Kleinian    a = (sheared wrapped x, wrapped z, flipped 0/1, |V|^2)
##               b = W (after the wrap)   c = C - 2W   d = V (after the flip)
##               e = (Z before the step, a - Z.y)
##   Mandelbox   a = (limit - Z, rho)  b = (limit + Z, |V|^2 - min_r^2)
##               c = (V, |V|^2 - fixed_r^2)  e = (Z before the step, |Z|^2 - bailout)
##               with Z the orbit, V its box fold, rho = clamp(|V|^2, min_r^2, fixed_r^2);
##               d[0].x = number of valid rows (the orbit's escape; 0 iterates the
##               absolute point as FractalDE does, past it the shader goes absolute)
##   Amazing Surface  the Mandelbox rows with the unfolded y axis' gaps at UNFOLDED_LIMIT;
##               the steps rotate by "mbox_rotation" and add the sample point with x and z swapped
## with one more e row for the value after the last iteration.
##
## [codeblock]
## reference.update(camera_x, camera_y, camera_z, params)
## material.set_shader_parameter("ref_a", reference.a)
## [/codeblock]

const ROWS := 65

## A/B switch: the Mandelbox rows stay empty, so every sample iterates from the absolute point.
var force_absolute := false

var a := PackedVector4Array()
var b := PackedVector4Array()
var c := PackedVector4Array()
var d := PackedVector4Array()
var e := PackedVector4Array()

# Float64 copies of the rows, which the float32 arrays above cannot stand in
# for in the mirror.
var _a := PackedFloat64Array()
var _b := PackedFloat64Array()
var _c := PackedFloat64Array()
var _d := PackedFloat64Array()
var _e := PackedFloat64Array()


func _init() -> void:
	for rows: PackedVector4Array in [a, b, c, d, e]:
		rows.resize(ROWS)
	for rows: PackedFloat64Array in [_a, _b, _c, _d, _e]:
		rows.resize(ROWS * 4)


func update(x: float, y: float, z: float, params: Dictionary) -> void:
	match int(params.get("fractal_type", 0)):
		0:
			_update_apollonian(x, y, z, params.get("apollonian_scale", 1.3))
		1:
			_update_menger(x, y, z)
		3, 4:
			_update_mandelbox(x, y, z, params)
		_:
			_update_kleinian(x, y, z, params.get("klein_r", 1.95859103011179),
				params.get("klein_i", 0.0112785606117658), params.get("klein_box_x", 1.0),
				params.get("klein_box_z", 1.0))
	for i in ROWS:
		var k := i * 4
		a[i] = Vector4(_a[k], _a[k + 1], _a[k + 2], _a[k + 3])
		b[i] = Vector4(_b[k], _b[k + 1], _b[k + 2], _b[k + 3])
		c[i] = Vector4(_c[k], _c[k + 1], _c[k + 2], _c[k + 3])
		d[i] = Vector4(_d[k], _d[k + 1], _d[k + 2], _d[k + 3])
		e[i] = Vector4(_e[k], _e[k + 1], _e[k + 2], _e[k + 3])


## Distance at the camera plus (dx, dy, dz), through the offset form the shader
## uses. Same iteration counts and stops as FractalDE.evaluate_at.
func relative_distance(dx: float, dy: float, dz: float, params: Dictionary) -> float:
	var iterations: int = params.get("iterations", 12)
	var detail_iterations: int = params.get("detail_iterations", 0)
	match int(params.get("fractal_type", 0)):
		0:
			return _relative_apollonian(dx, dy, dz, iterations, detail_iterations,
				params.get("apollonian_scale", 1.3))
		1:
			return _relative_menger(dx, dy, dz, iterations + detail_iterations)
		3, 4:
			return _relative_mandelbox(dx, dy, dz, iterations + detail_iterations, params)
		_:
			return _relative_kleinian(dx, dy, dz, iterations + detail_iterations,
				params.get("klein_r", 1.95859103011179),
				params.get("klein_i", 0.0112785606117658), params.get("klein_box_x", 1.0),
				params.get("klein_box_z", 1.0))


static func _put(rows: PackedFloat64Array, i: int, x: float, y: float, z: float,
		w: float) -> void:
	rows[i * 4] = x
	rows[i * 4 + 1] = y
	rows[i * 4 + 2] = z
	rows[i * 4 + 3] = w


# Rotation rows of an Amazing Surface, empty for the Mandelbox.
static func _rotation(params: Dictionary) -> PackedFloat64Array:
	if int(params.get("fractal_type", 0)) != 4:
		return PackedFloat64Array()
	return FractalDE.rotation_rows(params.get("mbox_rotation", Basis.IDENTITY))


# (min radius^2, fixed radius^2) of the sphere fold.
static func _sphere_radii2(params: Dictionary) -> PackedFloat64Array:
	if int(params.get("fractal_type", 0)) == 4:
		return PackedFloat64Array([FractalDE.amazing_min_radius(params.get("mbox_min_radius", 0.5)) ** 2, 1.0])
	return PackedFloat64Array([params.get("mbox_min_radius", 0.5) ** 2,
		params.get("mbox_fixed_radius", 1.0) ** 2])


# Scale, rotate (Amazing Surface) and translate the sphere-folded offset by the sample's own
# offset (x and z swapped for the Amazing Surface), in place.
static func _advance(off: PackedFloat64Array, scale: float, rotation: PackedFloat64Array,
		dx: float, dy: float, dz: float) -> void:
	var sx := scale * off[0]
	var sy := scale * off[1]
	var sz := scale * off[2]
	if rotation.is_empty():
		off[0] = sx + dx
		off[1] = sy + dy
		off[2] = sz + dz
	else:
		off[0] = rotation[0] * sx + rotation[1] * sy + rotation[2] * sz + dz
		off[1] = rotation[3] * sx + rotation[4] * sy + rotation[5] * sz + dy
		off[2] = rotation[6] * sx + rotation[7] * sy + rotation[8] * sz + dx


func _update_mandelbox(x: float, y: float, z: float, params: Dictionary) -> void:
	var scale := FractalDE.mbox_clamp_scale(params.get("mbox_scale", -1.5), int(params.get("fractal_type", 0)) == 4)
	var limit: float = params.get("mbox_fold_limit", 1.0)
	var limit_y := limit
	var m2: float = params.get("mbox_min_radius", 0.5) ** 2
	var f2: float = params.get("mbox_fixed_radius", 1.0) ** 2
	var rotation := _rotation(params)
	if not rotation.is_empty():
		limit_y = FractalDE.UNFOLDED_LIMIT
		m2 = FractalDE.amazing_min_radius(params.get("mbox_min_radius", 0.5)) ** 2
		f2 = 1.0
	var px := x
	var py := y
	var pz := z
	var n := 0
	_put(_e, 0, x, y, z, x * x + y * y + z * z - FractalDE.MBOX_BAILOUT_R2)
	while n < FractalDE.MBOX_MAX_ITERATIONS and not force_absolute:
		var vx := clampf(x, -limit, limit) * 2.0 - x
		var vy := clampf(y, -limit_y, limit_y) * 2.0 - y
		var vz := clampf(z, -limit, limit) * 2.0 - z
		var v2 := vx * vx + vy * vy + vz * vz
		var rho := clampf(v2, m2, f2)
		_put(_a, n, limit - x, limit_y - y, limit - z, rho)
		_put(_b, n, limit + x, limit_y + y, limit + z, v2 - m2)
		_put(_c, n, vx, vy, vz, v2 - f2)
		var k := f2 / rho
		var sx := scale * vx * k
		var sy := scale * vy * k
		var sz := scale * vz * k
		if rotation.is_empty():
			x = sx + px
			y = sy + py
			z = sz + pz
		else:
			x = rotation[0] * sx + rotation[1] * sy + rotation[2] * sz + pz
			y = rotation[3] * sx + rotation[4] * sy + rotation[5] * sz + py
			z = rotation[6] * sx + rotation[7] * sy + rotation[8] * sz + px
		n += 1
		var z2 := x * x + y * y + z * z
		_put(_e, n, x, y, z, z2 - FractalDE.MBOX_BAILOUT_R2)
		if z2 > FractalDE.MBOX_BAILOUT_R2:
			break
	_put(_d, 0, float(n), 0.0, 0.0, 0.0)


# d + 2 (lo - up) of the box fold of Z + d, from the gaps gp = limit - Z and
# gm = limit + Z: no subtraction between wall-sized terms.
static func _box_fold_offset(off: float, gp: float, gm: float) -> float:
	var up := 0.0
	var z_over := gp < 0.0
	var w_over := off > gp
	if z_over:
		up = off if w_over else gp
	elif w_over:
		up = off - gp
	var lo := 0.0
	var z_under := gm < 0.0
	var w_under := off < -gm
	if z_under:
		lo = -off if w_under else gm
	elif w_under:
		lo = -off - gm
	return off - 2.0 * up + 2.0 * lo


# One relative iteration i on `off` (x, y, z; in place, before the translation by
# the sample point). Returns the stretch k of the sphere fold, for the derivative.
func _mandelbox_fold(i: int, off: PackedFloat64Array, m2: float, f2: float) -> float:
	for axis in 3:
		off[axis] = _box_fold_offset(off[axis], a[i][axis], b[i][axis])
	var vx := c[i].x
	var vy := c[i].y
	var vz := c[i].z
	var cross := 2.0 * (vx * off[0] + vy * off[1] + vz * off[2]) \
		+ off[0] * off[0] + off[1] * off[1] + off[2] * off[2]
	var below := b[i].w
	var above := c[i].w
	var a_w := below + cross
	var b_w := above + cross
	var zone_z := 0 if below < 0.0 else (2 if above >= 0.0 else 1)
	var zone_w := 0 if a_w < 0.0 else (2 if b_w >= 0.0 else 1)
	var drho := 0.0
	if zone_z == zone_w:
		drho = cross if zone_z == 1 else 0.0
	elif zone_z == 0:
		drho = a_w if zone_w == 1 else f2 - m2
	elif zone_z == 1:
		drho = -below if zone_w == 0 else -above
	else:
		drho = b_w if zone_w == 1 else m2 - f2
	var rho := a[i].w
	var rho_w := rho + drho
	var scale := f2 / (rho * rho_w)
	off[0] = scale * (off[0] * rho - vx * drho)
	off[1] = scale * (off[1] * rho - vy * drho)
	off[2] = scale * (off[2] * rho - vz * drho)
	return f2 / rho_w


## Offset of the sample at the camera plus (dx, dy, dz) from the Mandelbox orbit
## after `steps` iterations (at most the valid rows), through the float32 rows.
func mandelbox_offset(dx: float, dy: float, dz: float, steps: int,
		params: Dictionary) -> PackedFloat64Array:
	var scale := FractalDE.mbox_clamp_scale(params.get("mbox_scale", -1.5), int(params.get("fractal_type", 0)) == 4)
	var radii := _sphere_radii2(params)
	var rotation := _rotation(params)
	var off := PackedFloat64Array([dx, dy, dz])
	for i in mini(steps, int(d[0].x)):
		_mandelbox_fold(i, off, radii[0], radii[1])
		_advance(off, scale, rotation, dx, dy, dz)
	return off


# Reads the float32 rows the shader gets, as _relative_menger does.
func _relative_mandelbox(dx: float, dy: float, dz: float, iterations: int,
		params: Dictionary) -> float:
	var scale := FractalDE.mbox_clamp_scale(params.get("mbox_scale", -1.5), int(params.get("fractal_type", 0)) == 4)
	var limit: float = params.get("mbox_fold_limit", 1.0)
	var radii := _sphere_radii2(params)
	var m2 := radii[0]
	var f2 := radii[1]
	var rotation := _rotation(params)
	var amazing := not rotation.is_empty()
	var limit_y := FractalDE.UNFOLDED_LIMIT if amazing else limit
	var n_ref := int(d[0].x)
	var off := PackedFloat64Array([dx, dy, dz])
	var px := e[0].x + dx
	var py := e[0].y + dy
	var pz := e[0].z + dz
	var x := px
	var y := py
	var z := pz
	var dr := 1.0
	var second := false
	var dist_first := 0.0
	var blend := 1.0
	for i in mini(iterations, FractalDE.MBOX_MAX_ITERATIONS):
		var escaped := false
		if i < n_ref:
			dr *= _mandelbox_fold(i, off, m2, f2)
			_advance(off, scale, rotation, dx, dy, dz)
			dr = dr * absf(scale) + 1.0
			var row := e[i + 1]
			x = row.x + off[0]
			y = row.y + off[1]
			z = row.z + off[2]
			escaped = row.w + 2.0 * (row.x * off[0] + row.y * off[1] + row.z * off[2]) \
				+ off[0] * off[0] + off[1] * off[1] + off[2] * off[2] > 0.0
		else:
			if i == n_ref:
				x = e[i].x + off[0]
				y = e[i].y + off[1]
				z = e[i].z + off[2]
			x = clampf(x, -limit, limit) * 2.0 - x
			y = clampf(y, -limit_y, limit_y) * 2.0 - y
			z = clampf(z, -limit, limit) * 2.0 - z
			var r2 := x * x + y * y + z * z
			var k := 1.0
			if r2 < m2:
				k = f2 / m2
			elif r2 < f2:
				k = f2 / r2
			var sx := scale * x * k
			var sy := scale * y * k
			var sz := scale * z * k
			if amazing:
				x = rotation[0] * sx + rotation[1] * sy + rotation[2] * sz + pz
				y = rotation[3] * sx + rotation[4] * sy + rotation[5] * sz + py
				z = rotation[6] * sx + rotation[7] * sy + rotation[8] * sz + px
			else:
				x = sx + px
				y = sy + py
				z = sz + pz
			dr = dr * k * absf(scale) + 1.0
			escaped = x * x + y * y + z * z > FractalDE.MBOX_BAILOUT_R2
		if escaped:
			if second:
				break
			var radius := sqrt(x * x + y * y + z * z)
			dist_first = radius / absf(dr)
			blend = FractalDE.mbox_escape_blend(radius, scale)
			if blend >= 1.0:
				break
			second = true
	var dist := sqrt(x * x + y * y + z * z) / absf(dr)
	return lerpf(dist, dist_first, blend) if second else dist


func _update_apollonian(x: float, y: float, z: float, scale: float) -> void:
	for i in ROWS:
		_put(_e, i, x, y, z, 0.0)
		x = -1.0 + 2.0 * FractalDE._fract(0.5 * x + 0.5)
		y = -1.0 + 2.0 * FractalDE._fract(0.5 * y + 0.5)
		z = -1.0 + 2.0 * FractalDE._fract(0.5 * z + 0.5)
		var r2 := maxf(x * x + y * y + z * z, 1e-9)
		_put(_a, i, x, y, z, r2)
		var k := scale / r2
		x *= k
		y *= k
		z *= k


func _relative_apollonian(dx: float, dy: float, dz: float, iterations: int,
		detail_iterations: int, scale: float) -> float:
	var s := 1.0
	var x1 := _e[0] + dx + 1.0
	var y1 := _e[1] + dy + 1.0
	var z1 := _e[2] + dz + 1.0
	var x2 := x1 - 2.0
	var y2 := y1 - 2.0
	var z2 := z1 - 2.0
	var total := mini(iterations + detail_iterations, FractalDE.APOLLONIAN_MAX_ITERATIONS)
	var last := 0
	for i in total:
		var k4 := i * 4
		var px := _e[k4] + dx
		var py := _e[k4 + 1] + dy
		var pz := _e[k4 + 2] + dz
		if i >= iterations and ((i - iterations) & 1) == 0:
			var mx := px - x2
			var my := py - y2
			var mz := pz - z2
			if mx * mx + my * my + mz * mz < FractalDE.CYCLE_EPSILON2:
				break
		x2 = x1
		y2 = y1
		z2 = z1
		x1 = px
		y1 = py
		z1 = pz
		# Fold: the offset only changes by the cell the point lands in.
		var fx := _a[k4]
		var fy := _a[k4 + 1]
		var fz := _a[k4 + 2]
		var r2_ref := _a[k4 + 3]
		dx -= 2.0 * floor(0.5 * (fx + dx) + 0.5)
		dy -= 2.0 * floor(0.5 * (fy + dy) + 0.5)
		dz -= 2.0 * floor(0.5 * (fz + dz) + 0.5)
		var wx := fx + dx
		var wy := fy + dy
		var wz := fz + dz
		var r2 := maxf(wx * wx + wy * wy + wz * wz, 1e-9)
		# Inversion: k w - K Z without subtracting two near-equal vectors.
		var cross := 2.0 * (fx * dx + fy * dy + fz * dz) + dx * dx + dy * dy + dz * dz
		var scale_over := scale / (r2_ref * r2)
		dx = scale_over * (dx * r2_ref - fx * cross)
		dy = scale_over * (dy * r2_ref - fy * cross)
		dz = scale_over * (dz * r2_ref - fz * cross)
		s *= scale / r2
		last = i + 1
	return 0.25 * absf(_e[last * 4 + 1] + dy) / absf(s)


func _update_menger(x: float, y: float, z: float) -> void:
	var s := 1.0
	for i in FractalDE.MENGER_MAX_ITERATIONS:
		var ux := 3.0 * fposmod(x * s, 2.0) - 3.0
		var uy := 3.0 * fposmod(y * s, 2.0) - 3.0
		var uz := 3.0 * fposmod(z * s, 2.0) - 3.0
		_put(_a, i, ux - roundf(ux), uy - roundf(uy), uz - roundf(uz), 0.0)
		_put(_b, i, fposmod(roundf(ux), 6.0), fposmod(roundf(uy), 6.0), fposmod(roundf(uz), 6.0), 0.0)
		s *= 3.0


# |1 - |u|| - 1 for u = cell + f (cell in 0..5, period 6), with no subtraction
# between cell-sized terms: every wall of the sponge sits on an integer u.
static func _menger_axis(cell: float, f: float) -> float:
	if cell < 0.5:
		return -absf(f)
	if cell < 1.5 or cell > 4.5:
		return absf(f) - 1.0
	if cell < 2.5:
		return f
	if cell < 3.5:
		return 1.0 - absf(f)
	return -f


# Reads the float32 rows the shader gets: their rounding is part of the check.
func _relative_menger(dx: float, dy: float, dz: float, iterations: int) -> float:
	var dist := -1e10
	var s := 1.0
	for i in mini(iterations, FractalDE.MENGER_MAX_ITERATIONS):
		var fx := a[i].x + 3.0 * dx * s
		var fy := a[i].y + 3.0 * dy * s
		var fz := a[i].z + 3.0 * dz * s
		var gx := _menger_axis(fposmod(b[i].x + roundf(fx), 6.0), fx - roundf(fx))
		var gy := _menger_axis(fposmod(b[i].y + roundf(fy), 6.0), fy - roundf(fy))
		var gz := _menger_axis(fposmod(b[i].z + roundf(fz), 6.0), fz - roundf(fz))
		s *= 3.0
		dist = maxf(dist, minf(maxf(gx, gy), minf(maxf(gy, gz), maxf(gz, gx))) / s)
	return dist


static func _klein_flips(x: float, y: float, a_: float, b_: float) -> bool:
	return y >= a_ * 0.5 + signf(b_) * (2.0 * a_ - 1.95) / 4.0 * signf(x + b_ * 0.5) \
		* (1.0 - exp(-(7.2 - (1.95 - a_) * 15.0) * absf(x + b_ * 0.5)))


func _update_kleinian(x: float, y: float, z: float, a_: float, b_: float, bx: float,
		bz: float) -> void:
	for i in ROWS:
		_put(_e, i, x, y, z, a_ - y)
		var sheared := fposmod(x + b_ / a_ * y + bx, 2.0 * bx) - bx
		z = fposmod(z + bz, 2.0 * bz) - bz
		x = sheared - b_ / a_ * y
		_put(_b, i, x, y, z, 0.0)
		_put(_c, i, -b_ - 2.0 * x, a_ - 2.0 * y, -2.0 * z, 0.0)
		var flips := _klein_flips(x, y, a_, b_)
		if flips:
			x = -b_ - x
			y = a_ - y
			z = -z
		_put(_d, i, x, y, z, 0.0)
		var r2 := maxf(x * x + y * y + z * z, 1e-12)
		_put(_a, i, sheared, _b[i * 4 + 2], 1.0 if flips else 0.0, r2)
		var ir := 1.0 / r2
		x = -b_ + ir * x
		y = a_ - ir * y
		z = -ir * z


func _relative_kleinian(dx: float, dy: float, dz: float, iterations: int, a_: float,
		b_: float, bx: float, bz: float) -> float:
	var lx := _e[0] + dx + 1.0
	var ly := _e[1] + dy + 1.0
	var lz := _e[2] + dz + 1.0
	var llx := lx - 2.0
	var lly := ly - 2.0
	var llz := lz - 2.0
	var df := 1.0
	var last := 0
	for i in mini(iterations, FractalDE.KLEIN_MAX_ITERATIONS):
		var k4 := i * 4
		# Shear, wrap by whole cells, unshear: translations only.
		var sx := dx + b_ / a_ * dy
		sx -= 2.0 * bx * floor((_a[k4] + sx + bx) / (2.0 * bx))
		dz -= 2.0 * bz * floor((_a[k4 + 1] + dz + bz) / (2.0 * bz))
		dx = sx - b_ / a_ * dy
		# Point reflection about C / 2, on the point's own side of the line.
		var flips := _klein_flips(_b[k4] + dx, _b[k4 + 1] + dy, a_, b_)
		var reference_flips := _a[k4 + 2] > 0.5
		if flips and reference_flips:
			dx = -dx
			dy = -dy
			dz = -dz
		elif flips:
			dx = _c[k4] - dx
			dy = _c[k4 + 1] - dy
			dz = _c[k4 + 2] - dz
		elif reference_flips:
			dx -= _c[k4]
			dy -= _c[k4 + 1]
			dz -= _c[k4 + 2]
		# Inversion, then the mirror of x: offsets of -b + ir v.x, a - ir v.y, -ir v.z.
		var vx := _d[k4]
		var vy := _d[k4 + 1]
		var vz := _d[k4 + 2]
		var r2_ref := _a[k4 + 3]
		var wx := vx + dx
		var wy := vy + dy
		var wz := vz + dz
		var r2 := maxf(wx * wx + wy * wy + wz * wz, 1e-12)
		var cross := 2.0 * (vx * dx + vy * dy + vz * dz) + dx * dx + dy * dy + dz * dz
		var over := 1.0 / (r2_ref * r2)
		var qx := over * (dx * r2_ref - vx * cross)
		var qy := over * (dy * r2_ref - vy * cross)
		var qz := over * (dz * r2_ref - vz * cross)
		dx = qx
		dy = -qy
		dz = -qz
		df *= maxf(1.0, 1.0 / r2)
		last = i + 1
		var px := _e[last * 4] + dx
		var py := _e[last * 4 + 1] + dy
		var pz := _e[last * 4 + 2] + dz
		var ex := px - llx
		var ey := py - lly
		var ez := pz - llz
		if ex * ex + ey * ey + ez * ez < 1e-5:
			break
		llx = lx
		lly = ly
		llz = lz
		lx = px
		ly = py
		lz = pz
	var top := minf(_e[last * 4 + 1] + dy, _e[last * 4 + 3] - dy)
	return minf(top, 0.3) / maxf(df, 2.0)
